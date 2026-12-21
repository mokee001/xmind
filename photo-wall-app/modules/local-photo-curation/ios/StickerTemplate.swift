// Native port of the sticker 0.2.5 worker and renderer. The server assigns
// slots and reviews the returned measurements before requesting composition.
import CoreGraphics
import CoreImage
import CoreVideo
import CryptoKit
import Foundation
import ImageIO
import Vision

@available(iOS 17.0, macOS 14.0, *)
enum StickerTemplate {
    enum Failure: Error {
        case invalidInput, invalidResult, invalidPlan, invalidAsset
        case noForeground, invalidMask, graphics, encoding
    }

    private static func load(_ data: Data, maximum: Int? = nil) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw Failure.invalidInput }
        if let maximum {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximum,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
                throw Failure.invalidInput
            }
            return image
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure.invalidInput }
        return image
    }

    private static func png(_ image: CGImage) throws -> Data {
        let bytes = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil) else {
            throw Failure.encoding
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw Failure.encoding }
        return bytes as Data
    }

    private static func context(_ width: Int, _ height: Int, forAnalysis: Bool = false) throws -> CGContext {
        let colorSpace: CGColorSpace
        if forAnalysis {
            colorSpace = CGColorSpaceCreateDeviceRGB()
        } else {
            guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { throw Failure.graphics }
            colorSpace = srgb
        }
        guard
            let ctx = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            ctx.data != nil
        else { throw Failure.graphics }
        if !forAnalysis { ctx.interpolationQuality = .high }
        return ctx
    }

    private static func rect(_ r: CGRect) -> [Double] {
        [Double(r.minX), Double(1 - r.maxY), Double(r.width), Double(r.height)]
    }

    private static func validated(_ fields: [String: Any]) throws -> [String: Any] {
        guard JSONSerialization.isValidJSONObject(fields) else { throw Failure.invalidResult }
        return fields
    }

    /// The caller tracks IDs and hashes. No filenames, raw images or text accompany these measurements.
    static func analyze(_ data: Data) throws -> [String: Any] {
        try autoreleasepool {
            try Task.checkCancellation()
            let image = try load(data, maximum: 640)
            let faces = VNDetectFaceRectanglesRequest()
            let quality = VNDetectFaceCaptureQualityRequest()
            let humans = VNDetectHumanRectanglesRequest()
            let full = VNDetectHumanRectanglesRequest()
            let classes = VNClassifyImageRequest()
            let pose = VNDetectHumanBodyPoseRequest()
            full.upperBodyOnly = false
            try VNImageRequestHandler(cgImage: image).perform([faces, quality, humans, full, classes, pose])
            let observations = quality.results ?? []
            let faceFacts = (faces.results ?? []).map { face -> [String: Any] in
                let match = observations.max { a, b in
                    let left = a.boundingBox.intersection(face.boundingBox)
                    let right = b.boundingBox.intersection(face.boundingBox)
                    return left.width * left.height < right.width * right.height
                }
                return [
                    "box": rect(face.boundingBox), "confidence": face.confidence,
                    "roll": face.roll?.doubleValue ?? 0, "yaw": face.yaw?.doubleValue ?? 0,
                    "quality": Double(match?.faceCaptureQuality ?? 0.2),
                ]
            }
            let ctx = try context(64, 64, forAnalysis: true)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
            guard let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { throw Failure.graphics }
            var light = 0.0
            var edge = 0.0
            for y in 0..<64 {
                var previous = 0.0
                for x in 0..<64 {
                    let i = (y * 64 + x) * 4
                    let value = (Double(pixels[i]) + Double(pixels[i + 1]) + Double(pixels[i + 2])) / 765
                    light += value
                    if x > 0 { edge += abs(value - previous) }
                    previous = value
                }
            }
            let joints: [(String, VNHumanBodyPoseObservation.JointName)] = [
                ("leftAnkle", .leftAnkle), ("rightAnkle", .rightAnkle), ("leftShoulder", .leftShoulder),
                ("rightShoulder", .rightShoulder), ("leftHip", .leftHip), ("rightHip", .rightHip),
            ]
            let poses = (pose.results ?? []).map { observation in
                var points = [String: [Double]]()
                for (name, key) in joints {
                    if let point = try? observation.recognizedPoint(key) {
                        points[name] = [
                            Double(point.location.x), Double(1 - point.location.y), Double(point.confidence),
                        ]
                    }
                }
                return points
            }
            let labels: [[String: Any]] = (classes.results ?? []).prefix(30).map {
                ["label": $0.identifier, "confidence": $0.confidence]
            }
            return try validated([
                "size": [image.width, image.height], "faces": faceFacts, "poses": poses,
                "humans": (humans.results ?? []).map { rect($0.boundingBox) },
                "full_bodies": (full.results ?? []).filter { !$0.upperBodyOnly }.map { rect($0.boundingBox) },
                "classes": labels, "brightness": light / 4096, "edge": edge / 4096,
            ])
        }
    }

    private static func vector(_ value: Any?, count: Int) throws -> [Double] {
        guard let input = value as? [NSNumber], input.count == count,
            input.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue.isFinite })
        else {
            throw Failure.invalidPlan
        }
        return input.map(\.doubleValue)
    }

    /// For single portraits use the instance nearest the target face, weighted by foreground area.
    private static func bestInstance(_ map: CVPixelBuffer, x x0: Double, y y0: Double) throws -> IndexSet {
        guard CVPixelBufferLockBaseAddress(map, .readOnly) == kCVReturnSuccess else { throw Failure.invalidMask }
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_OneComponent8,
            let base = CVPixelBufferGetBaseAddress(map)
        else { throw Failure.invalidMask }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let w = CVPixelBufferGetWidth(map)
        let h = CVPixelBufferGetHeight(map)
        let stride = CVPixelBufferGetBytesPerRow(map)
        var scores = [Int: Double]()
        for y in 0..<h {
            for x in 0..<w {
                let id = Int(bytes[y * stride + x])
                if id > 0 {
                    let dx = Double(x) / Double(w) - x0
                    let dy = Double(y) / Double(h) - y0
                    scores[id, default: 0] += exp(-(dx * dx + dy * dy) * 12)
                }
            }
        }
        guard let best = scores.max(by: { $0.value < $1.value })?.key else { throw Failure.noForeground }
        return IndexSet(integer: best)
    }

    /// Only an explicit photo slot skips segmentation. A Vision failure must abort the task.
    static func process(_ data: Data, request: [String: Any]) throws -> (Data?, [String: Any]) {
        try autoreleasepool {
            try Task.checkCancellation()
            let crop = try vector(request["crop"], count: 4)
            let target = try vector(request["target"], count: 2)
            guard let mode = request["mode"] as? String, ["photo", "person", "group"].contains(mode),
                (crop + target).allSatisfy({ (0...1).contains($0) }), crop[2] > 0, crop[3] > 0,
                crop[0] + crop[2] <= 1.000001, crop[1] + crop[3] <= 1.000001
            else { throw Failure.invalidPlan }
            let image = try load(data, maximum: 3600)
            let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            let box = CGRect(
                x: crop[0] * bounds.width, y: crop[1] * bounds.height,
                width: crop[2] * bounds.width, height: crop[3] * bounds.height
            ).intersection(bounds).integral
            guard !box.isEmpty, let cropped = image.cropping(to: box) else { throw Failure.invalidPlan }
            if mode == "photo" {
                let meta = try validated([
                    "model": "ImageIO/CoreGraphics crop", "crop": crop, "size": [cropped.width, cropped.height],
                ])
                return (try png(cropped), meta)
            }
            let segmentation = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: cropped)
            try handler.perform([segmentation])
            guard let mask = segmentation.results?.first, !mask.allInstances.isEmpty else {
                throw Failure.noForeground
            }
            let chosen =
                mode == "group"
                ? mask.allInstances
                : try bestInstance(
                    mask.instanceMask,
                    x: (target[0] - crop[0]) / crop[2], y: (target[1] - crop[1]) / crop[3])
            let buffer = try mask.generateMaskedImage(
                ofInstances: chosen, from: handler, croppedToInstancesExtent: false)
            let ci = CIImage(cvPixelBuffer: buffer)
            let context = CIContext(options: [.cacheIntermediates: false])
            guard let masked = context.createCGImage(ci, from: ci.extent) else { throw Failure.invalidMask }
            var (trimmed, meta) = try trim(masked)
            let faces = VNDetectFaceRectanglesRequest()
            try VNImageRequestHandler(cgImage: trimmed).perform([faces])
            meta["model"] = "Apple Vision VNGenerateForegroundInstanceMaskRequest"
            meta["revision"] = segmentation.revision
            meta["instances_detected"] = mask.allInstances.count
            meta["instances_selected"] = Array(chosen)
            meta["crop"] = crop
            meta["crop_pixel_size"] = [cropped.width, cropped.height]
            meta["faces"] = (faces.results ?? []).map { rect($0.boundingBox) }
            return (try png(trimmed), try validated(meta))
        }
    }

    private static func trim(_ masked: CGImage) throws -> (CGImage, [String: Any]) {
        let w = masked.width
        let h = masked.height
        let ctx = try context(w, h, forAnalysis: true)
        ctx.draw(masked, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self) else { throw Failure.graphics }
        var left = w
        var top = h
        var right = 0
        var bottom = 0
        var area = 0
        var cx = 0.0
        var cy = 0.0
        for y in 0..<h {
            for x in 0..<w where bytes[(y * w + x) * 4 + 3] > 20 {
                left = min(left, x)
                top = min(top, y)
                right = max(right, x)
                bottom = max(bottom, y)
                area += 1
                cx += Double(x)
                cy += Double(y)
            }
        }
        let width = right - left + 1
        let height = bottom - top + 1
        guard width > 1, height > 1, area > 0,
            let image = ctx.makeImage()?.cropping(to: CGRect(x: left, y: top, width: width, height: height))
        else {
            throw Failure.invalidMask
        }
        let centroid = [
            (cx / Double(area) - Double(left)) / Double(width), (cy / Double(area) - Double(top)) / Double(height),
        ]
        return (
            image,
            [
                "touches_crop_edges": [left < 3, top < 3, right >= w - 3, bottom >= h - 3],
                "trim_box": [left, top, width, height],
                "size": [width, height], "alpha_centroid": centroid,
            ]
        )
    }
}

@available(iOS 17.0, macOS 14.0, *)
extension StickerTemplate {
    private static let assetDigests = [
        "config.json": "028258a0d395ec2b7421c08bcadc743ae7d6a855699448a4754558031ddf7e28",
        "assets/background.png": "9f42c77fdff2646519dc5ee1aa1bf858c24559491663122fdb12e35dd07c50c1",
        "assets/silver-glitter.png": "6e1b34b15d77ca06401b77df1dbabc6eede00ddf52367009b86e1e7741ad1981",
        "assets/fallback/photo1.png": "208fd678563f48145b29db905d7b49ac72e2734330e8f26a48e57bc4554c30ff",
        "assets/fallback/photo3.png": "f9e14300da55dcfd836e0d416e9900b581c82a5848bc6f0737c694713e6c0886",
        "assets/fallback/photo4.png": "0894c25f417e889377615919b1892c05ebb593bd0aab3ab2beb5500eb3b33b16",
        "assets/fallback/photo5.png": "f8541bdf3afe2efc91571c55efccfa002bbfaee143af355c15927705303a5700",
        "assets/fallback/photo2.png": "38ba8fc6cbe864fb441690f7a934b162565a233ed88a96b46608052822111b11",
    ]

    // Measure visible color without counting transparent background or cutout edges.
    private static func medianLuma(_ image: CGContext, in region: CGRect) -> Int? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let sample = region.integral.intersection(bounds)
        guard !sample.isEmpty else { return nil }
        guard let pixels = image.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var histogram = [Int](repeating: 0, count: 256)
        var sampleCount = 0
        for y in stride(from: Int(sample.minY), to: Int(sample.maxY), by: 2) {
            for x in stride(from: Int(sample.minX), to: Int(sample.maxX), by: 2) {
                let offset = y * image.bytesPerRow + x * 4
                let alpha = Int(pixels[offset + 3])
                guard alpha >= 230 else { continue }
                let weighted =
                    54 * Int(pixels[offset]) + 183 * Int(pixels[offset + 1]) + 19 * Int(pixels[offset + 2])
                let luma = min(255, (weighted * 255 / alpha + 128) / 256)
                histogram[luma] += 1
                sampleCount += 1
            }
        }
        guard sampleCount >= 16 else { return nil }
        var cumulative = 0
        for (luma, frequency) in histogram.enumerated() {
            cumulative += frequency
            if cumulative * 2 >= sampleCount { return luma }
        }
        return nil
    }

    // Give dark photos a common midtone floor, with a shoulder that preserves highlights.
    private static func liftDarkPhoto(_ image: CGContext, sampleRegions: [CGRect]) -> [String: Double] {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let samples = sampleRegions.compactMap { region -> (CGRect, Int)? in
            medianLuma(image, in: region).map { (region, $0) }
        }
        guard
            let (region, before) = samples.min(by: { $0.1 < $1.1 })
                ?? medianLuma(image, in: bounds).map({ (bounds, $0) })
        else { return [:] }
        let target = 110.0
        let input = Double(max(before, 1))
        let gain = min(3.6, max(1, target * (255 - input) / (input * (255 - target))))
        if gain > 1 {
            let curve = (0...255).map { code -> Int in
                let value = Double(code)
                return Int((gain * value / (1 + (gain - 1) * value / 255)).rounded())
            }
            guard let pixels = image.data?.assumingMemoryBound(to: UInt8.self) else { return [:] }
            for y in 0..<image.height {
                for x in 0..<image.width {
                    let offset = y * image.bytesPerRow + x * 4
                    let alpha = Int(pixels[offset + 3])
                    guard alpha > 0 else { continue }
                    for channel in 0..<3 {
                        let straight = min(255, (Int(pixels[offset + channel]) * 255 + alpha / 2) / alpha)
                        pixels[offset + channel] = UInt8((curve[straight] * alpha + 127) / 255)
                    }
                }
            }
        }
        let after = gain > 1 ? medianLuma(image, in: region) ?? before : before
        return ["sample_luma_before": Double(before), "sample_luma_after": Double(after), "gain": gain]
    }

    // Exact squared Euclidean distance transform: expand silhouette with a circular radius.
    private static func edt(_ f: [Double]) -> [Double] {
        let n = f.count
        var v = [Int](repeating: 0, count: n)
        var z = [Double](repeating: 0, count: n + 1)
        var d = [Double](repeating: 0, count: n)
        var k = 0
        z[0] = -Double.infinity
        z[1] = Double.infinity
        for q in 1..<n {
            var s: Double = 0
            while true {
                let p = v[k]
                s = ((f[q] + Double(q * q)) - (f[p] + Double(p * p))) / Double(2 * (q - p))
                if s > z[k] || k == 0 { break }
                k -= 1
            }
            k += 1
            v[k] = q
            z[k] = s
            z[k + 1] = Double.infinity
        }
        k = 0
        for q in 0..<n {
            while z[k + 1] < Double(q) { k += 1 }
            let delta = q - v[k]
            d[q] = Double(delta * delta) + f[v[k]]
        }
        return d
    }

    private struct Design: Decodable {
        let template: String
        let version: String
        let slots: [String: [Int]]
        let border_px: [String: Int]
        let layout_margin_px: [String: Int]
        let fallback_bounds: [String: [Double]]
    }

    private static func asset(_ name: String, in assets: [String: Data]) throws -> Data {
        guard let bytes = assets[name], let digest = assetDigests[name],
            SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == digest
        else {
            throw Failure.invalidAsset
        }
        return bytes
    }

    /// Assets use the package-relative names in assets.sha256.json. Processed PNGs
    /// are keyed by slot after the caller has matched the approved candidate ID.
    static func render(plan: [String: Any], assets: [String: Data], processed: [String: Data]) throws -> Data {
        try autoreleasepool {
            let design = try JSONDecoder().decode(Design.self, from: asset("config.json", in: assets))
            guard design.template == "sticker", design.version == "0.2.5",
                let slots = plan["slots"] as? [String: [String: Any]],
                Set(slots.keys) == Set(design.slots.keys)
            else { throw Failure.invalidPlan }
            let canvas = try context(1800, 2400)
            let background = try load(asset("assets/background.png", in: assets))
            canvas.draw(background, in: CGRect(x: 0, y: 0, width: 1800, height: 2400))
            let texture = try load(asset("assets/silver-glitter.png", in: assets))
            for name in ["photo1", "photo3", "photo4", "photo5", "photo2"] {
                try Task.checkCancellation()
                try autoreleasepool {
                    guard let frame = design.slots[name], frame.count == 4,
                        let choice = slots[name], let status = choice["status"] as? String
                    else {
                        throw Failure.invalidPlan
                    }
                    let source: CGImage
                    switch status {
                    case "fallback":
                        source = try load(asset("assets/fallback/\(name).png", in: assets))
                    case "generated":
                        guard let png = processed[name] else { throw Failure.invalidPlan }
                        source = try load(png)
                    default:
                        throw Failure.invalidPlan
                    }
                    let w = frame[2]
                    let h = frame[3]
                    let box = CGRect(x: frame[0], y: 2400 - frame[1] - h, width: w, height: h)
                    if name == "photo2" {
                        let tile = try photoTile(source, width: w, height: h, lift: status == "generated")
                        canvas.draw(tile, in: box)
                    } else if status == "fallback" {
                        guard let b = design.fallback_bounds[name], b.count == 4 else {
                            throw Failure.invalidAsset
                        }
                        canvas.draw(source, in: CGRect(x: b[0], y: 2400 - b[1] - b[3], width: b[2], height: b[3]))
                    } else {
                        guard let radius = design.border_px[name], let margin = design.layout_margin_px[name],
                            let meta = choice["meta"] as? [String: Any], let boxes = meta["faces"] as? [Any],
                            !boxes.isEmpty
                        else { throw Failure.invalidPlan }
                        let faces = try boxes.map { box -> [Double] in
                            let face = try vector(box, count: 4)
                            guard face[2] > 0, face[3] > 0, face.allSatisfy({ (-0.01...1.01).contains($0) }) else {
                                throw Failure.invalidPlan
                            }
                            return face
                        }
                        let tile = try stickerTile(
                            source, width: w, height: h, margin: margin, radius: radius,
                            faces: faces, fullLength: name == "photo1", texture: texture)
                        canvas.saveGState()
                        canvas.clip(to: box)
                        canvas.draw(tile, in: box)
                        canvas.restoreGState()
                    }
                }
            }
            guard let poster = canvas.makeImage() else { throw Failure.graphics }
            return try png(poster)
        }
    }

    private static func photoTile(_ photo: CGImage, width w: Int, height h: Int, lift: Bool) throws -> CGImage {
        let tile = try context(w, h)
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        let scale = max(bounds.width / CGFloat(photo.width), bounds.height / CGFloat(photo.height))
        let width = CGFloat(photo.width) * scale
        let height = CGFloat(photo.height) * scale
        tile.draw(
            photo,
            in: CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height))
        if lift {
            let center = bounds.insetBy(dx: bounds.width * 0.22, dy: bounds.height * 0.20)
            _ = liftDarkPhoto(tile, sampleRegions: [center])
        }
        guard let image = tile.makeImage() else { throw Failure.graphics }
        return image
    }

    private static func stickerTile(
        _ photo: CGImage, width w: Int, height h: Int, margin: Int, radius: Int,
        faces: [[Double]], fullLength: Bool, texture: CGImage
    ) throws -> CGImage {
        let inside = CGRect(x: margin, y: margin, width: w - 2 * margin, height: h - 2 * margin)
        let subject = try context(w, h)
        let iw = CGFloat(photo.width)
        let ih = CGFloat(photo.height)
        let dest: CGRect
        if fullLength {
            let width = min(inside.width, iw * (inside.height / ih))
            dest = CGRect(x: inside.midX - width / 2, y: inside.minY, width: width, height: inside.height)
        } else {
            let bottom = faces.map { $0[1] + $0[3] }.max() ?? 1
            let scale = min(
                max(inside.width / iw, inside.height / ih), inside.height / (ih * CGFloat(bottom + 0.05)))
            let width = iw * scale
            let height = ih * scale
            dest = CGRect(x: inside.midX - width / 2, y: inside.maxY - height, width: width, height: height)
        }
        subject.saveGState()
        subject.clip(to: inside)
        subject.draw(photo, in: dest)
        subject.restoreGState()
        let faceRegions = faces.map { face in
            let region = CGRect(
                x: dest.minX + face[0] * dest.width, y: CGFloat(h) - dest.maxY + face[1] * dest.height,
                width: face[2] * dest.width, height: face[3] * dest.height)
            return region.insetBy(dx: region.width * 0.12, dy: region.height * 0.10)
        }
        _ = liftDarkPhoto(subject, sampleRegions: faceRegions)
        guard let image = subject.makeImage() else { throw Failure.graphics }
        let mask = try silhouette(subject, radius: radius)
        let sticker = try context(w, h)
        let box = CGRect(x: 0, y: 0, width: w, height: h)
        sticker.saveGState()
        sticker.clip(to: box, mask: mask)
        for x in stride(from: 0, to: w, by: texture.width) {
            for y in stride(from: 0, to: h, by: texture.height) {
                sticker.draw(texture, in: CGRect(x: x, y: y, width: texture.width, height: texture.height))
            }
        }
        sticker.restoreGState()
        sticker.draw(image, in: box)
        guard let result = sticker.makeImage() else { throw Failure.graphics }
        return result
    }

    /// Flood the exterior, fill enclosed gaps, and dilate the silhouette with a circular 15px border.
    private static func silhouette(_ subject: CGContext, radius: Int) throws -> CGImage {
        guard let pixels = subject.data?.assumingMemoryBound(to: UInt8.self) else { throw Failure.graphics }
        let w = subject.width
        let h = subject.height
        let count = w * h
        var exterior = [Bool](repeating: false, count: count)
        var queue = [Int]()
        queue.reserveCapacity(count)
        func push(_ i: Int) {
            if !exterior[i] && pixels[i * 4 + 3] <= 20 {
                exterior[i] = true
                queue.append(i)
            }
        }
        for x in 0..<w {
            push(x)
            push((h - 1) * w + x)
        }
        for y in 0..<h {
            push(y * w)
            push(y * w + w - 1)
        }
        var head = 0
        while head < queue.count {
            let i = queue[head]
            head += 1
            let x = i % w
            let y = i / w
            if x > 0 { push(i - 1) }
            if x < w - 1 { push(i + 1) }
            if y > 0 { push(i - w) }
            if y < h - 1 { push(i + w) }
        }
        var distance = [Double](repeating: 0, count: count)
        for y in 0..<h {
            let d = edt((0..<w).map { exterior[y * w + $0] ? 1e12 : 0 })
            for x in 0..<w { distance[y * w + x] = d[x] }
        }
        for x in 0..<w {
            let d = edt((0..<h).map { distance[$0 * w + x] })
            for y in 0..<h { distance[y * w + x] = d[y] }
        }
        let ctx = try context(w, h)
        guard let mask = ctx.data?.assumingMemoryBound(to: UInt8.self) else { throw Failure.graphics }
        for i in 0..<count {
            let a: UInt8 = distance[i] <= Double(radius * radius) ? 255 : 0
            mask[i * 4] = a
            mask[i * 4 + 1] = a
            mask[i * 4 + 2] = a
            mask[i * 4 + 3] = a
        }
        guard let result = ctx.makeImage() else { throw Failure.graphics }
        return result
    }
}
