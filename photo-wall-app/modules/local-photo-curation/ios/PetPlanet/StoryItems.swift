// Input boxes use 0...1000 coordinates in the EXIF-corrected image, origin at top left.
import Foundation
import ImageIO
import CoreGraphics
import Vision

@available(iOS 17, macOS 14, *)
private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
    var xywh: [Int] { [Int(minX), Int(minY), Int(width), Int(height)] }
}

@available(iOS 17, macOS 14, *)
extension PetPlanetTemplate.Items {
    private typealias Row = [String: Any]

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static func readImage(_ path: String) throws -> CGImage {
        let url = URL(fileURLWithPath: path)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 5600,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard path.hasPrefix("/"), let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw Failure("image_decode_failed") }
        return image
    }

    private static func cropImage(_ original: CGImage, _ window: CGRect) throws -> CGImage {
        guard let crop = original.cropping(to: window) else { throw Failure("crop_failed") }
        let scale = 1760 / max(window.width, window.height)
        if scale >= 1 { return crop }
        let w = max(1, Int((window.width * scale).rounded()))
        let h = max(1, Int((window.height * scale).rounded()))
        guard let context = bitmap(w, h) else { throw Failure("bitmap_allocation_failed") }
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let result = context.makeImage() else { throw Failure("resize_failed") }
        return result
    }

    private static func bitmap(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func alphaBytes(_ mask: CVPixelBuffer, _ w: Int, _ h: Int) throws -> [UInt8] {
        guard CVPixelBufferGetWidth(mask) == w, CVPixelBufferGetHeight(mask) == h,
              CVPixelBufferLockBaseAddress(mask, .readOnly) == kCVReturnSuccess
        else { throw Failure("invalid_vision_mask") }
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let data = CVPixelBufferGetBaseAddress(mask) else { throw Failure("empty_mask") }
        let stride = CVPixelBufferGetBytesPerRow(mask)
        let type = CVPixelBufferGetPixelFormatType(mask)
        var alpha = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = data.advanced(by: y * stride)
            if type == kCVPixelFormatType_OneComponent32Float {
                let values = row.assumingMemoryBound(to: Float.self)
                for x in 0..<w {
                    alpha[y * w + x] = UInt8(max(0, min(255, values[x] * 255 + 0.5)))
                }
            } else if type == kCVPixelFormatType_OneComponent8 {
                let values = row.assumingMemoryBound(to: UInt8.self)
                for x in 0..<w { alpha[y * w + x] = values[x] }
            } else { throw Failure("unsupported_mask_format_\(type)") }
        }
        return alpha
    }

    // Deliberately conservative, mutually exclusive chromatic seeds. These are
    // only region proposals: identity still requires local Vision evidence.
    private static func band(_ r:Int,_ g:Int,_ b:Int) -> Int {
        if r>118 && g>76 && g*10>r*5 && min(r,g)>b+38 && r+26>g {return 0}
        if r>114 && b>85 && r>g+32 && b>g+14 {return 1}
        if r>125 && r>g+56 && r>b+42 {return 2}
        if g>115 && g>r+25 && g>b+46 {return 3}
        if b>112 && b>r+46 && b>g+30 {return 4}
        return -1
    }

    // Complete person masks and hand-keypoint exclusions are applied before
    // connected-component selection. The crop may overlap the human detection box,
    // but exported foreground pixels must not overlap the protected regions.
    private struct Protection {
        let bodies:[UInt8],w,h:Int
        let regions:[CGRect]
        init(_ source:CGImage,_ job:Row) throws {
            var disallow=[CGRect]()
            for face in (job["faces"] as? [[Int]]) ?? [] {
                guard face.count == 4, face.allSatisfy({ (0...1000).contains($0) }) else { throw Failure("invalid_bbox") }
                disallow.append(CGRect(x:face[0],y:face[1],width:face[2]-face[0],height:face[3]-face[1])
                                 .applying(CGAffineTransform(scaleX:0.001,y:0.001)))
            }
            guard job["nearPerson"] as? Bool == true else {
                bodies=[];w=0;h=0;regions=disallow;return
            }
            let m=VNGeneratePersonSegmentationRequest(), hands=VNDetectHumanHandPoseRequest()
            m.qualityLevel = .accurate
            m.outputPixelFormat=kCVPixelFormatType_OneComponent8
            hands.maximumHandCount=6
            try VNImageRequestHandler(cgImage:source).auditedPerform([m,hands])
            guard let mask=m.results?.first?.pixelBuffer else { try VisionAudit.missing("Person mask missing") }
            w=CVPixelBufferGetWidth(mask);h=CVPixelBufferGetHeight(mask)
            bodies=try alphaBytes(mask,w,h)
            for hand in hands.results ?? [] {
                let points=try VisionAudit.read("handPoints") { try hand.recognizedPoints(.all) }.values.filter{$0.confidence>0.28}
                if points.count<4 {continue}
                var rect=CGRect.null
                for p in points {rect=rect.union(CGRect(x:p.location.x,y:1-p.location.y,width:0.001,height:0.001))}
                disallow.append(rect.insetBy(dx:-max(0.009,rect.width*0.18),dy:-max(0.009,rect.height*0.18)))
            }
            regions=disallow
        }
        func exclude(_ image:CGImage,_ window:CGRect) -> [UInt8] {
            if bodies.isEmpty && regions.isEmpty {return []}
            let width=image.width,height=image.height
            var output=[UInt8](repeating:0,count:width*height)
            if !bodies.isEmpty {
                let xs=(0..<width).map {x in min(w-1,max(0,Int((window.minX+CGFloat(x)*window.width/CGFloat(width))*CGFloat(w))))}
                for y in 0..<height {
                    let yy=min(h-1,max(0,Int((window.minY+CGFloat(y)*window.height/CGFloat(height))*CGFloat(h))))
                    for x in 0..<width where bodies[yy*w+xs[x]]>42 {output[y*width+x]=255}
                }
            }
            for face in regions {
                let b=face.intersection(window)
                if b.isNull || b.isEmpty {continue}
                let l=max(0,Int((b.minX-window.minX)*CGFloat(width)/window.width))
                let r=min(width,Int(ceil((b.maxX-window.minX)*CGFloat(width)/window.width)))
                let t=max(0,Int((b.minY-window.minY)*CGFloat(height)/window.height))
                let bottom=min(height,Int(ceil((b.maxY-window.minY)*CGFloat(height)/window.height)))
                if l>=r || t>=bottom {continue}
                for y in t..<bottom {for x in l..<r {output[y*width+x]=255}}
            }
            return output
        }
    }

    // Local color-based salvage for saturated botanical subjects. The mask is
    // derived entirely from measured source pixels; no drawn silhouette is used.
    private static func blossom(_ im:CGImage,_ channel:Int) throws -> [UInt8] {
        let w=im.width,h=im.height
        guard let ctx=bitmap(w,h),let b=ctx.data?.assumingMemoryBound(to:UInt8.self) else {throw Failure("bitmap_allocation_failed")}
        defer {withExtendedLifetime(ctx){}}
        ctx.draw(im,in:CGRect(x:0,y:0,width:w,height:h))
        var prefix=[Int32](repeating:0,count:(w+1)*(h+1)), out=[UInt8](repeating:0,count:w*h)
        for y in 0..<h {
            var row:Int32=0
            for x in 0..<w {
                let i=(y*w+x)*4
                if band(Int(b[i]),Int(b[i+1]),Int(b[i+2]))==channel {row+=1}
                prefix[(y+1)*(w+1)+x+1]=prefix[y*(w+1)+x+1]+row
            }
        }
        let r=max(2,min(w,h)/172)
        for y in 0..<h {
            let t=max(0,y-r)*(w+1),bottom=min(h,y+r+1)*(w+1)
            for x in 0..<w {
                let l=max(0,x-r),right=min(w,x+r+1)
                let count=prefix[bottom+right]-prefix[t+right]-prefix[bottom+l]+prefix[t+l]
                let frac=Double(count)/Double((right-l)*((bottom-t)/(w+1)))
                out[y*w+x]=UInt8(min(255,max(0,(frac-0.16)*660)))
            }
        }
        return out
    }
    private static func validate(_ data:Data,_ risky:Bool) throws {
        guard let src=CGImageSourceCreateWithData(data as CFData,nil),
              let im=CGImageSourceCreateThumbnailAtIndex(src,0,[kCGImageSourceThumbnailMaxPixelSize:720,kCGImageSourceCreateThumbnailFromImageAlways:true] as CFDictionary),
              let ctx=bitmap(im.width,im.height) else {throw Failure("qc_unreadable")}
        let rect=CGRect(x:0,y:0,width:im.width,height:im.height)
        ctx.setFillColor(gray:0.55,alpha:1);ctx.fill(rect);ctx.draw(im,in:rect)
        guard let gray=ctx.makeImage() else{throw Failure("qc_unreadable")}
        let face=VNDetectFaceRectanglesRequest(),human=VNDetectHumanRectanglesRequest()
        let hands=VNDetectHumanHandPoseRequest(),labels=VNClassifyImageRequest(),animal=VNRecognizeAnimalsRequest()
        let requests:[VNRequest]=[face,human,hands,labels,animal]
        try VNImageRequestHandler(cgImage:gray).auditedPerform(requests)
        let reject:Set<String>=["hand","skin","finger","palm","fingers","arm","leg","human","body","cat","dog","person","portrait","adult","child","face","baby","people","head","selfie","man","woman","foot"]
        guard face.results?.isEmpty==true, human.results?.isEmpty==true,
              !(animal.results ?? []).contains(where:{($0.labels.first?.confidence ?? 0)>0.25}),
              !(labels.results ?? []).contains(where:{$0.confidence>(risky ? 0.075:0.18) && reject.contains($0.identifier.lowercased())})
        else {throw Failure("cutout_contains_subject")}
        for hand in hands.results ?? [] {
            if try VisionAudit.read("handPoints", { try hand.recognizedPoints(.all) }).values.filter({$0.confidence>0.3}).count>=5 {throw Failure("cutout_contains_hand")}
        }
    }

    private struct Candidate {
        let score: Double
        let source: CGImage
        let alpha: [UInt8]
        let bounds: CGRect

        func png() throws -> Data {
            let w = source.width, h = source.height
            guard let bytes = CGDataProvider(data: Data(alpha) as CFData),
                  let mask = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8,
                                     bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                     bitmapInfo: CGBitmapInfo(rawValue: 0), provider: bytes,
                                     decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                  let context = bitmap(w, h)
            else { throw Failure("mask_render_failed") }
            let canvas = CGRect(x: 0, y: 0, width: w, height: h)
            context.clip(to: canvas, mask: mask)
            context.draw(source, in: canvas)
            let data = NSMutableData()
            guard let image = context.makeImage()?.cropping(to: bounds),
                  let output = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
            else { throw Failure("png_creation_failed") }
            CGImageDestinationAddImage(output, image, nil)
            guard CGImageDestinationFinalize(output) else { throw Failure("png_write_failed") }
            return data as Data
        }
    }


    // Keep the connected foreground most strongly supported by the proposed box.
    // Low-alpha antialiasing is preserved, but cannot dominate the score.
    private static func evaluate(_ bytes:[UInt8],_ protect:[UInt8],_ image:CGImage,_ target:CGRect,
                          _ log: inout Row) throws -> Candidate {
        let w = image.width, h = image.height
        var alpha=bytes
        if !protect.isEmpty { for i in alpha.indices where protect[i]>0 {alpha[i]=0} }
        let canvas = CGRect(x: 0, y: 0, width: w, height: h)
        let near = target.insetBy(dx: -target.width * 0.08, dy: -target.height * 0.08)
        let left = Int(near.minX), right = Int(near.maxX)
        let top = Int(near.minY), bottom = Int(near.maxY)
        var labels = [Int32](repeating: 0, count: w * h)
        var queue = [Int]()
        var label: Int32 = 0, selected: Int32 = 0
        var bestSupport = 0.0
        for seed in alpha.indices where labels[seed] == 0 && alpha[seed] >= 100 {
            label += 1
            queue.removeAll(keepingCapacity: true)
            queue.append(seed)
            labels[seed] = label
            var cursor = 0, inside = 0
            while cursor < queue.count {
                let i = queue[cursor]
                cursor += 1
                let x = i % w, y = i / w
                if x >= left && x < right && y >= top && y < bottom { inside += 1 }
                for ny in max(0, y - 1)...min(h - 1, y + 1) {
                    for nx in max(0, x - 1)...min(w - 1, x + 1) {
                        let n = ny * w + nx
                        if labels[n] == 0 && alpha[n] >= 24 {
                            labels[n] = label
                            queue.append(n)
                        }
                    }
                }
            }
            let support = Double(inside) * Double(inside) / Double(queue.count)
            if support > bestSupport { bestSupport = support; selected = label }
        }
        guard selected != 0 else { throw Failure("no_foreground_near_target") }
        var x0 = w, y0 = h, x1 = 0, y1 = 0
        var opaque = 0, inside = 0, soft = 0
        var edges = [0, 0, 0, 0]
        for i in alpha.indices {
            guard labels[i] == selected else { alpha[i] = 0; continue }
            let x = i % w, y = i / w
            // Compress weak fringes without replacing the Vision silhouette by a rectangle.
            alpha[i] = UInt8(min(255, (Int(alpha[i]) - 18) * 255 / 222))
            guard alpha[i] >= 128 else { soft += 1; continue }
            opaque += 1
            if x >= left && x < right && y >= top && y < bottom { inside += 1 }
            x0 = min(x0, x); y0 = min(y0, y)
            x1 = max(x1, x + 1); y1 = max(y1, y + 1)
            if x == 0 { edges[0] += 1 }
            if x == w - 1 { edges[1] += 1 }
            if y == 0 { edges[2] += 1 }
            if y == h - 1 { edges[3] += 1 }
        }
        guard opaque >= 300, min(x1 - x0, y1 - y0) >= 14 else { throw Failure("mask_too_small") }
        let rect = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        let intersection = rect.intersection(target).area
        let iou = intersection / (rect.area + target.area - intersection)
        let precision = Double(inside) / Double(opaque)
        let fill = Double(opaque) / rect.area
        let softness = Double(soft) / Double(opaque + soft)
        let vertical = Double(max(edges[0], edges[1])) / rect.height
        let horizontal = Double(max(edges[2], edges[3])) / rect.width
        let clipped = max(vertical, horizontal)
        log["bounds"] = rect.xywh
        log["iou"] = iou
        log["inside"] = precision
        log["fill"] = fill
        log["edgeContact"] = clipped
        guard clipped < 0.12 else { throw Failure("cut_off_by_image_edge") }
        guard fill < 0.985 && fill > 0.04 else { throw Failure("degenerate_silhouette") }
        guard iou >= 0.31, precision >= 0.64 else { throw Failure("poor_box_match") }
        guard softness < 0.40 else { throw Failure("uncertain_edges") }
        let centerError = hypot((rect.midX - target.midX) / target.width,
                                (rect.midY - target.midY) / target.height)
        let fit = 0.53 * iou + 0.21 * precision + 0.15 * max(0, 1 - centerError * 2)
        let score = max(0, min(1, fit + 0.11 * (1 - softness) - 1.7 * clipped))
        guard score >= 0.54 else { throw Failure("low_score") }
        let tight = rect.insetBy(dx: -3, dy: -3).intersection(canvas)
        return Candidate(score: score, source: image, alpha: alpha, bounds: tight)
    }

    private static func select(_ original: CGImage, _ box: [Double],_ job:Row, _ checks: inout [Row]) throws -> Candidate {
        let skip=try Protection(original,job)
        let channel=job["spectral"] as? Int ?? -1
        let isFlower=job["name"] as? String == "flower"
        let width = Double(original.width), height = Double(original.height)
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        let target = CGRect(x: box[0] * width / 1000, y: box[1] * height / 1000,
                            width: (box[2] - box[0]) * width / 1000,
                            height: (box[3] - box[1]) * height / 1000)
        guard min(target.width, target.height) >= 14 else { throw Failure("target_too_small") }
        var best: Candidate?
        var windows = [CGRect]()
        for margin in [0.16,0.40,0.76,0.07,1.35] {
            if let picked=best, picked.score>0.89 || (margin<0.1 && picked.score>0.73) {break}
            let floor = min(120, max(target.width, target.height) * 0.4)
            let window = target.insetBy(dx: -max(floor, target.width) * margin,
                                        dy: -max(floor, target.height) * margin).integral.intersection(frame)
            if windows.contains(window) { continue }
            windows.append(window)
            try autoreleasepool {
                do {
                    let image = try cropImage(original, window)
                    let sx = Double(image.width) / window.width
                    let sy = Double(image.height) / window.height
                    let local = CGRect(x: (target.minX - window.minX) * sx,
                                       y: (target.minY - window.minY) * sy,
                                       width: target.width * sx, height: target.height * sy)
                    let normalized=window.applying(CGAffineTransform(scaleX:1/width,y:1/height))
                    let protect=skip.exclude(image,normalized)
                    if isFlower && channel>=0 && margin<0.5 {
                        var note:Row=["window":window.xywh,"spectral":channel]
                        do {
                            let mode=try blossom(image,channel)
                            let found=try evaluate(mode,protect,image,local,&note)
                            if found.score>(best?.score ?? 0) { best=found }
                            note["score"]=found.score
                        } catch let error as Failure {note["reason"]=error.localizedDescription}
                        checks.append(note)
                    }
                    let handler = VNImageRequestHandler(cgImage: image)
                    let request = VNGenerateForegroundInstanceMaskRequest()
                    try handler.auditedPerform([request])
                    guard let obs = request.results?.first, !obs.allInstances.isEmpty
                    else { throw Failure("no_instances") }
                    for index in obs.allInstances {
                        var record: Row = ["window": window.xywh, "instance": index]
                        do {
                            let candidate = try autoreleasepool {
                                let mask = try VisionAudit.read("generateScaledMaskForImage") { try obs.generateScaledMaskForImage(forInstances: [index], from: handler) }
                                return try evaluate(alphaBytes(mask,image.width,image.height),protect,image,local,&record)
                            }
                            record["score"] = candidate.score
                            if candidate.score > (best?.score ?? 0) { best = candidate }
                        } catch let error as Failure { record["reason"] = error.localizedDescription }
                        checks.append(record)
                    }
                } catch let error as Failure { checks.append(["window": window.xywh, "reason": error.localizedDescription]) }
            }
        }
        guard let result = best else { throw Failure("no_acceptable_instance") }
        return result
    }

    static func run(manifest: URL, directory: URL) throws {
        defer { VisionAudit.finish() }
        let input = try Data(contentsOf: manifest)
        guard let jobs = try JSONSerialization.jsonObject(with: input) as? [Any]
        else { throw Failure("expected_jobs_array") }
        let output = directory
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var ids = Set<String>(), items = [Row](), reports = [Row]()
        for (i, value) in jobs.enumerated() {
            try autoreleasepool {
                let job = value as? Row ?? [:]
                let id = job["id"] as? String ?? ""
                VisionAudit.subject = id
                var report: Row = ["id": id, "index": i, "ok": false]
                var checks = [Row]()
                do {
                    guard !id.isEmpty, id.utf8.count <= 180, !id.contains("/"), !id.contains("\\"),
                          !id.contains("\0"), !id.hasPrefix(".") else { throw Failure("invalid_id") }
                    guard ids.insert(id.lowercased()).inserted else { throw Failure("duplicate_id") }
                    guard let path = job["path"] as? String, path.hasPrefix("/") else { throw Failure("invalid_path") }
                    guard let box = job["bbox"] as? [Double], box.count == 4,
                          box.allSatisfy({ (0...1000).contains($0) }),
                          box[0] < box[2], box[1] < box[3] else { throw Failure("invalid_bbox") }
                    report["bbox"] = box
                    let image = try readImage(path)
                    let best = try select(image,box,job,&checks)
                    let encoded=try best.png()
                    try validate(encoded,job["nearPerson"] as? Bool ?? false)
                    let filename = id + ".png"
                    try encoded.write(to: output.appendingPathComponent(filename), options: .atomic)
                    let item: Row = ["id": id, "file": filename, "score": best.score,
                                     "w": Int(best.bounds.width), "h": Int(best.bounds.height)]
                    items.append(item)
                    report.merge(item) { _, new in new }
                    report["ok"] = true
                } catch let error as Failure { report["reason"] = error.localizedDescription }
                report["attempts"] = checks
                reports.append(report)
            }
        }
        for (name, records) in [("items.json", items), ("item-checks.json", reports)] {
            let data = try JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: output.appendingPathComponent(name), options: .atomic)
        }
    }
}
