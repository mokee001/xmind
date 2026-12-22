import AppKit
import Vision
import ImageIO
import UniformTypeIdentifiers
import CoreImage
import CryptoKit

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
func dict(_ url: URL) throws -> [String: Any] {
    guard let value = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    else { throw Failure("Expected JSON object: \(url.lastPathComponent)") }
    return value
}
func saveJSON(_ value: Any, _ url: URL) throws {
    try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: url, options: .atomic)
}
func n(_ d: [String: Any], _ key: String, _ fallback: Double = 0) -> Double {
    (d[key] as? NSNumber)?.doubleValue ?? fallback
}
func context(_ width: Int, _ height: Int) throws -> CGContext {
    guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw Failure("Cannot allocate \(width)x\(height) RGBA buffer") }
    ctx.interpolationQuality = .high
    return ctx
}
func decode(_ url: URL, maxSize: Int = 1600) throws -> CGImage {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize,
            kCGImageSourceShouldCacheImmediately: true
          ] as CFDictionary) else { throw Failure("IMAGE_DECODE_FAILED: \(url.lastPathComponent)") }
    // EXIF orientation is applied once by ImageIO; Vision and rendering share this image.
    let ctx = try context(image.width, image.height)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard let normalized = ctx.makeImage() else { throw Failure("IMAGE_NORMALIZE_FAILED") }
    return normalized
}
func writePNG(_ image: CGImage, _ url: URL) throws {
    guard let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw Failure("PNG_DESTINATION_FAILED: \(url.path)") }
    CGImageDestinationAddImage(dst, image, nil)
    guard CGImageDestinationFinalize(dst) else { throw Failure("PNG_WRITE_FAILED") }
}
func errorInfo(_ error: Error) -> [String: Any] {
    let e = error as NSError
    var value: [String: Any] = ["domain": e.domain, "code": e.code, "message": e.localizedDescription]
    if let underlying = e.userInfo[NSUnderlyingErrorKey] as? NSError { value["underlying"] = errorInfo(underlying) }
    return value
}
func box(_ rect: CGRect) -> [String: Double] {
    ["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height]
}
func rect(_ d: [String: Any]) -> CGRect {
    CGRect(x: n(d,"x"), y: n(d,"y"), width: n(d,"width"), height: n(d,"height"))
}
func scan(_ gallery: URL, _ output: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: output.appendingPathComponent("thumbnails"), withIntermediateDirectories: true)
    var enumerationErrors: [[String:Any]] = []
    guard let enumerator = fm.enumerator(at: gallery, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles], errorHandler: { url, error in
        enumerationErrors.append(["path":url.path,"error":errorInfo(error)])
        return true
    })
    else { throw Failure("GALLERY_UNREADABLE") }
    let paths = enumerator.compactMap { $0 as? URL }.filter {
        let values = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return values?.isRegularFile == true && values?.isSymbolicLink != true
    }.sorted { $0.path < $1.path }
    if !enumerationErrors.isEmpty {
        try saveJSON(["status":"enumeration_failed","errors":enumerationErrors],output.appendingPathComponent("enumeration-failure.json"))
        throw Failure("GALLERY_ENUMERATION_FAILED: some directories could not be read")
    }
    let supported: Set<String> = ["jpg","jpeg","png","heic","heif","webp","tif","tiff","bmp","avif"]
    let videos: Set<String> = ["mov","mp4","m4v","avi","mkv"]
    var records: [[String: Any]] = [], calls: [[String: Any]] = []
    for (index, url) in paths.enumerated() {
        autoreleasepool {
            let relative = String(url.path.dropFirst(gallery.path.count + 1))
            var row: [String: Any] = ["relativePath": relative, "index": index, "semanticReview": "not_manually_reviewed"]
            if videos.contains(url.pathExtension.lowercased()) { row["status"] = "excluded_video"; records.append(row); return }
            if !supported.contains(url.pathExtension.lowercased()) { row["status"] = "unsupported_media"; records.append(row); return }
            do {
                row["id"] = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
                let image = try decode(url)
                row["width"] = image.width; row["height"] = image.height
                let thumb = "thumbnails/\(row["id"] as! String).png"
                try writePNG(decode(url, maxSize: 250), output.appendingPathComponent(thumb))
                row["thumbnail"] = thumb; row["status"] = "decoded"
                let animals = VNRecognizeAnimalsRequest()
                let faces = VNDetectFaceRectanglesRequest()
                let text = VNRecognizeTextRequest(); text.recognitionLevel = .fast
                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                for (name, request) in [("VNRecognizeAnimalsRequest", animals as VNRequest), ("VNDetectFaceRectanglesRequest", faces), ("VNRecognizeTextRequest", text)] {
                    let start = Date()
                    do {
                        try handler.perform([request])
                        calls.append(["sourceID": row["id"]!, "request": name, "revision": request.revision, "status": "succeeded", "seconds": Date().timeIntervalSince(start)])
                    } catch {
                        calls.append(["sourceID": row["id"]!, "request": name, "revision": request.revision, "status": "failed", "error": errorInfo(error)])
                        throw error
                    }
                }
                let found = (animals.results ?? []).compactMap { animal -> [String: Any]? in
                    guard let label = animal.labels.first else { return nil }
                    return ["species": label.identifier.lowercased(), "confidence": label.confidence, "box": box(animal.boundingBox)]
                }
                row["animals"] = found; row["humanFaceCount"] = faces.results?.count ?? 0
                row["textArea"] = (text.results ?? []).reduce(0.0) { $0 + Double($1.boundingBox.width * $1.boundingBox.height) }
                // No OCR strings are persisted: only aggregate areas for screenshot filtering.
                if !found.isEmpty {
                    let classification = VNClassifyImageRequest()
                    do {
                        try handler.perform([classification])
                        calls.append(["sourceID": row["id"]!, "request": "VNClassifyImageRequest", "revision": classification.revision, "status": "succeeded"])
                        row["classification"] = (classification.results ?? []).prefix(20).map { ["label": $0.identifier, "confidence": $0.confidence] as [String:Any] }
                    } catch {
                        calls.append(["sourceID": row["id"]!, "request": "VNClassifyImageRequest", "revision": classification.revision, "status": "failed", "error": errorInfo(error)])
                        throw error
                    }
                    let pose = VNDetectAnimalBodyPoseRequest()
                    let start = Date()
                    do {
                        try handler.perform([pose])
                        row["poses"] = try (pose.results ?? []).map { observation -> [String: Any] in
                            var points: [String: Any] = [:]
                            for (name,key) in [("nose", VNAnimalBodyPoseObservation.JointName.nose), ("leftEye", .leftEye), ("rightEye", .rightEye), ("leftEarTop", .leftEarTop), ("rightEarTop", .rightEarTop), ("neck", .neck)] {
                                let p = try observation.recognizedPoint(key)
                                points[name] = ["x": p.x, "y": p.y, "confidence": p.confidence]
                            }
                            return points
                        }
                        calls.append(["sourceID": row["id"]!, "request": "VNDetectAnimalBodyPoseRequest", "revision": pose.revision, "status": "succeeded", "seconds": Date().timeIntervalSince(start)])
                    } catch {
                        calls.append(["sourceID": row["id"]!, "request": "VNDetectAnimalBodyPoseRequest", "revision": pose.revision, "status": "failed", "error": errorInfo(error)])
                        throw error
                    }
                }
            } catch {
                row["status"] = row["status"] as? String == "decoded" ? "analysis_failed" : "decode_failed"
                row["error"] = errorInfo(error)
            }
            records.append(row)
            print("[\(index + 1)/\(paths.count)] \(relative) \(row["status"] ?? "") animals=\((row["animals"] as? [Any])?.count ?? 0)")
            fflush(stdout)
        }
        if (index + 1) % 12 == 0 {
            try saveJSON(["records": records, "modelCalls": calls, "complete": false], output.appendingPathComponent("scan.partial.json"))
        }
    }
    let failures = records.filter { ["decode_failed","analysis_failed"].contains($0["status"] as? String ?? "") }.count
    try saveJSON(["gallery": gallery.path, "records": records, "modelCalls": calls, "complete": true, "failures": failures,
        "normalization": "ImageIO EXIF transform, <=1600px, 8-bit sRGB", "privacy": "local processing only; not a general privacy classifier", "os": ProcessInfo.processInfo.operatingSystemVersionString], output.appendingPathComponent("scan.private.json"))
    if fm.fileExists(atPath: output.appendingPathComponent("scan.partial.json").path) { try fm.removeItem(at: output.appendingPathComponent("scan.partial.json")) }
    if failures > 0 { throw Failure("SCAN_INCOMPLETE: \(failures) images failed; inspect scan.private.json") }
}

func cutout(_ input: URL, _ specURL: URL, _ output: URL) throws {
    let spec = try dict(specURL)
    var stage = "source_verification"
    var call: [String: Any] = ["request":"VNGenerateForegroundInstanceMaskRequest", "runID":spec["runID"] ?? "", "sourceID":spec["sourceID"] ?? "", "invoked":false, "status":"not_called"]
    let started=Date()
    do {
    let actualID = SHA256.hash(data: try Data(contentsOf: input)).map { String(format: "%02x", $0) }.joined()
    guard actualID == spec["sourceID"] as? String else { throw Failure("SOURCE_CHANGED_SINCE_SCAN") }
    let image = try decode(input, maxSize: 2400)
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    let request = VNGenerateForegroundInstanceMaskRequest()
    stage="foreground_request"
    call["invoked"]=true; call["status"]="running"; call["revision"]=request.revision
    try saveJSON(call, output.appendingPathComponent("model-call.json"))
    try handler.perform([request])
    stage="foreground_instance_selection"
    guard let observation = request.results?.first, !observation.allInstances.isEmpty else { throw Failure("NO_FOREGROUND_INSTANCE") }
    let target = rect(spec["box"] as! [String: Any])
    let low = observation.instanceMask
    CVPixelBufferLockBaseAddress(low, .readOnly)
    var inside: [Int: Int] = [:], total: [Int: Int] = [:]
    let w = CVPixelBufferGetWidth(low), h = CVPixelBufferGetHeight(low), stride = CVPixelBufferGetBytesPerRow(low)
    let bytes = CVPixelBufferGetBaseAddress(low)!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<h { for x in 0..<w {
        let label = Int(bytes[y * stride + x]); if label == 0 { continue }
        total[label, default: 0] += 1
        if target.contains(CGPoint(x: (Double(x) + 0.5) / Double(w), y: 1 - (Double(y) + 0.5) / Double(h))) { inside[label, default: 0] += 1 }
    } }
    CVPixelBufferUnlockBaseAddress(low, .readOnly)
    guard let chosen = observation.allInstances.max(by: {
        Double(inside[$0, default: 0] * inside[$0, default: 0]) / Double(max(total[$0, default: 1],1)) < Double(inside[$1, default: 0] * inside[$1, default: 0]) / Double(max(total[$1, default: 1],1))
    }), inside[chosen, default: 0] > 50 else { throw Failure("NO_INSTANCE_MATCHING_PET") }
    stage="scaled_mask_generation"
    let mask = try observation.generateScaledMaskForImage(forInstances: IndexSet(integer: chosen), from: handler)
    call["status"]="succeeded";call["seconds"]=Date().timeIntervalSince(started)
    try saveJSON(call,output.appendingPathComponent("model-call.json"))
    let ci = CIContext(options: [.workingColorSpace: srgb, .outputColorSpace: srgb])
    let base = CIImage(cgImage: image)
    let composite = base.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: base.extent), kCIInputMaskImageKey: CIImage(cvPixelBuffer: mask)])
    guard let result = ci.createCGImage(composite, from: base.extent, format: .RGBA8, colorSpace: srgb),
          let maskImage = ci.createCGImage(CIImage(cvPixelBuffer: mask), from: base.extent, format: .RGBA8, colorSpace: srgb)
    else { throw Failure("MASK_RENDER_FAILED") }
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    stage="exposure_and_edge_processing"
    let (enhanced,refinedMask,corrected,photoProcessing)=try enhancePhoto(image,maskImage,spec)
    try writePNG(result, output.appendingPathComponent("cutout-raw.png"))
    try writePNG(maskImage, output.appendingPathComponent("mask-raw.png"))
    try writePNG(enhanced, output.appendingPathComponent("cutout.png"))
    try writePNG(refinedMask, output.appendingPathComponent("mask.png"))
    try writePNG(corrected, output.appendingPathComponent("source-corrected.png"))
    try writePNG(image, output.appendingPathComponent("source-normalized.png"))
    // Evaluate actual alpha extent in the exported RGBA image.
    let c = try context(result.width, result.height)
    c.draw(result, in: CGRect(x: 0, y: 0, width: result.width, height: result.height))
    let data = c.data!.assumingMemoryBound(to: UInt8.self)
    var minX = result.width, minY = result.height, maxX = -1, maxY = -1, alphaCount = 0
    for y in 0..<result.height { for x in 0..<result.width {
        if data[(y * result.width + x) * 4 + 3] > 32 {
            minX = min(minX,x); minY = min(minY,y); maxX = max(maxX,x); maxY = max(maxY,y); alphaCount += 1
        }
    } }
    guard maxX > minX && maxY > minY else { throw Failure("EMPTY_ALPHA_MASK") }
    stage="record_processing"
    try saveJSON(["runID":spec["runID"] ?? "", "sourceID":actualID, "request": "VNGenerateForegroundInstanceMaskRequest", "revision": request.revision, "status": "succeeded", "instance": chosen,
        "width": result.width, "height": result.height, "alphaFraction": Double(alphaCount) / Double(result.width * result.height),
        "alphaBoundsPixelsTopLeft": [minX,minY,maxX-minX+1,maxY-minY+1], "source": input.lastPathComponent,
        "photoProcessing":photoProcessing,
        "method": "Original photo + native mask + deterministic exposure/edge correction; no generative editing", "instanceOverlap": Double(inside[chosen,default:0]) / Double(total[chosen,default:1])], output.appendingPathComponent("processing.json"))
    call["status"]="succeeded";call["seconds"]=Date().timeIntervalSince(started)
    try saveJSON(call,output.appendingPathComponent("model-call.json"))
    } catch {
        if call["status"] as? String == "running" {call["status"]="failed"}
        call["processingStatus"]="failed"
        call["stage"]=stage;call["error"]=errorInfo(error);call["seconds"]=Date().timeIntervalSince(started)
        try? saveJSON(call,output.appendingPathComponent("model-call.json"))
        try? saveJSON(["status":"failed","stage":stage,"error":errorInfo(error)],output.appendingPathComponent("processing-failure.json"))
        throw error
    }
}
