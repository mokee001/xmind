// Christmas 1.0.0. Keep boxes, classification labels and pixel measurements on the phone.
// Only the candidate's nine scores, role matches, family and deduplication data leave the scan.
import CoreGraphics
import CoreVideo
import CryptoKit
import Foundation
import ImageIO
import Vision

@available(iOS 17.0, macOS 14.0, *)
extension ChristmasTemplate {
    private struct Window {
        let name: String
        let role: String
        let width, height: Double
        var pixelWidth: Int { Int(width.rounded()) }
        var pixelHeight: Int { Int(height.rounded()) }
    }

    // The scan runs before the artwork arrives. Pin just the scoring geometry here.
    // At composition time cross-check against the full, hash-pinned source layout.
    private static let windows = [
        Window(name: "image_bg", role: "background", width: 1800, height: 2400),
        Window(name: "image_01", role: "free", width: 381.665833, height: 415.675323),
        Window(name: "image_02", role: "food", width: 485.059631, height: 510.365326),
        Window(name: "image_03", role: "single", width: 568.118835, height: 597.757629),
        Window(name: "image_04", role: "free", width: 253.271942, height: 266.485168),
        Window(name: "image_05", role: "single", width: 359.380127, height: 378.128998),
        Window(name: "image_06", role: "group", width: 412.191498, height: 277.1008),
        Window(name: "image_07", role: "group", width: 442.842529, height: 317.245056),
        Window(name: "image_08", role: "free", width: 414, height: 522),
    ]
    private static let personThreshold = 0.3
    private static let foodThreshold = 0.16

    private struct Candidate {
        let width, height: Int
        let metrics: PixelMetrics
        let quality, block, warmth: Double
        let vision: Observation
    }

    private struct Prediction {
        var tag: String
        var confidence: Double
    }
    private struct Observation {
        let labels: [Prediction]
        let people, faces, pets: [CGRect]
        let food, person, animal, landscape, privacy, textArea: Double
        var count: Int { max(people.count,faces.count) }
        var focus: CGRect? {
            let boxes = !faces.isEmpty ? faces : (!people.isEmpty ? people : pets)
            return boxes.reduce(nil as CGRect?) { box, r in box?.union(r) ?? r }
        }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format:"%02x", $0) }.joined()
    }

    private static func appearance(_ img:CGImage) throws -> (String,Double,Double) {
        let s=24, ctx=try makeContext(width:s,height:s)
        ctx.interpolationQuality = .high
        ctx.draw(img,in:CGRect(x:0,y:0,width:s,height:s))
        guard let buffer=ctx.data else {try fail("no_pixels")}
        let p=buffer.assumingMemoryBound(to:UInt8.self)
        var histogram=[Int:Int](), warmth=0, border=0
        for y in 0..<s {
            for x in 0..<s {
                let i=(y*s+x)*4
                let r=Int(p[i]),g=Int(p[i+1]),b=Int(p[i+2])
                if (r>g+36 && r>b+30) || (g>r+16 && g>b+12) {warmth+=1}
                if min(x,y,s-1-x,s-1-y)<3 {
                    histogram[(r>>6)*16+(g>>6)*4+(b>>6),default:0]+=1
                    border+=1
                }
            }
        }
        let digest = digest(Data(bytes: buffer, count: s*s*4))
        return (digest, Double(histogram.values.sorted(by:>).prefix(3).reduce(0,+))/Double(border),Double(warmth)/Double(s*s))
    }

    private static func cpuBuffer(_ image:CGImage, gray:Bool = false) throws -> CVPixelBuffer {
        let n=299
        var pix:CVPixelBuffer?
        let status=CVPixelBufferCreate(nil,n,n,gray ? kCVPixelFormatType_OneComponent8 : kCVPixelFormatType_32BGRA,
            [kCVPixelBufferCGImageCompatibilityKey:true,kCVPixelBufferCGBitmapContextCompatibilityKey:true] as CFDictionary,&pix)
        guard status == kCVReturnSuccess, let buf=pix, CVPixelBufferLockBaseAddress(buf,[]) == kCVReturnSuccess
            else { try fail("vision_buffer_failed_\(status)") }
        defer { CVPixelBufferUnlockBaseAddress(buf,[]) }
        guard let address=CVPixelBufferGetBaseAddress(buf),
              let ctx=CGContext(data:address,width:n,height:n,bitsPerComponent:8,
                     bytesPerRow:CVPixelBufferGetBytesPerRow(buf),space:gray ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name:CGColorSpace.sRGB)!,
                     bitmapInfo:gray ? CGImageAlphaInfo.none.rawValue : (CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue))
              else { try fail("vision_bitmap_failed") }
        ctx.interpolationQuality = .high
        ctx.draw(image,in:CGRect(x:0,y:0,width:n,height:n))
        return buf
    }


    private static func observe(_ image: CGImage) throws -> Observation {
        let handler = VNImageRequestHandler(cvPixelBuffer: try cpuBuffer(image), options: [:])
        let classify = VNClassifyImageRequest(), human = VNDetectHumanRectanglesRequest()
        let faces = VNDetectFaceRectanglesRequest(), pets = VNRecognizeAnimalsRequest()
        let text = VNDetectTextRectanglesRequest()
        let requests: [VNRequest] = [classify, human, faces, pets, text]
        human.upperBodyOnly = false
        for (request, revision) in zip(requests, [1, 2, 2, 2, 1]) {
            try Task.checkCancellation()
            guard type(of: request).supportedRevisions.contains(revision) else {
                try fail("unsupported_revision")
            }
            request.revision = revision
            // The delivery uses CPU inference and a separate 299px gray text buffer.
            request.usesCPUOnly = true
            if request === text {
                let gray = try cpuBuffer(image, gray: true)
                try VNImageRequestHandler(cvPixelBuffer: gray, options: [:]).perform([request])
            } else {
                try handler.perform([request])
            }
            guard let results = request.results, request !== classify || !results.isEmpty else {
                try fail("no_model_output")
            }
        }
        let labels=(classify.results ?? []).filter{$0.confidence >= 0.035}.map {
            Prediction(tag:$0.identifier.lowercased(),confidence:Double($0.confidence))
        }.sorted{ $0.confidence > $1.confidence }
        func confidence(_ keys:Set<String>)->Double {
            labels.first{keys.contains($0.tag)}?.confidence ?? 0
        }
        func boxes(_ observations:[VNDetectedObjectObservation],_ threshold:Double)->[CGRect] {
            let rect=CGRect(x:0,y:0,width:1,height:1)
            return observations.filter{Double($0.confidence)>=threshold}.compactMap {
                let b=$0.boundingBox
                let r=CGRect(x:b.minX,y:1-b.maxY,width:b.width,height:b.height).intersection(rect)
                return r.isEmpty || r.width*r.height<0.001 ? nil:r
            }
        }
        return Observation(labels:Array(labels.prefix(10)),people:boxes(human.results ?? [], personThreshold),
            faces:boxes(faces.results ?? [],0.3),pets:boxes(pets.results ?? [],0.28),
            food:confidence(["food","dish","meal","dessert","burger","hamburger","pastry","sandwich","cake","pizza","breakfast","lunch","dinner","beverage","drink","coffee","baked_goods","fruit","sushi","bread","ice_cream"]),
            person:confidence(["people","person","portrait","adult","child","selfie","baby","man","woman"]),
            animal:confidence(["animal","dog","cat","pet","bird","mammal","fish","insect","wildlife","reptile"]),
            landscape:confidence(["landscape","sky","grass","forest","scenery","mountain","sea","ocean","nature","sunset","cloud","horizon","architecture","beach","field"]),
            privacy:confidence(["screenshot","document","receipt","license_plate","passport","id_card","identity_card","credit_card","medical_record","text_document","screen_capture","pornography","nudity","gore","x_ray"]),
            textArea:(text.results ?? []).reduce(0){$0 + Double($1.boundingBox.width * $1.boundingBox.height)})
    }

    private static func fit(_ item: Candidate, slot: Window) -> [String: Any] {
        let v = item.vision, m = item.metrics, role = slot.role
        let ratio=Double(item.width)/Double(item.height)
        let scale=ratio/(slot.width/slot.height)
        let keep=min(scale,1/scale)
        let visibleWidth=min(1,1/scale), visibleHeight=min(1,scale)
        let box=v.focus ?? .zero
        let cut=max(0,box.width-visibleWidth)+max(0,box.height-visibleHeight)
        var score=270*keep + 305*item.quality + 55*item.warmth - 1200*cut
        var status="free"
        if role=="background" {
            let clean=v.count==0 && v.pets.isEmpty && v.person<0.12 && v.animal<0.1
            status=clean ? "clear_scene":"relaxed_scene"
            score += (clean ? 1000000:0) + 540*item.block + 310*v.landscape
            score += 160*min(Double(min(item.width,item.height))/1800,1) - 200*v.textArea
            score -= 175*max(0,m.meanLuminance-0.43)
        } else if role=="food" {
            let ok=v.food>=foodThreshold
            status=ok ? "food":"daily_substitute"
            score += (ok ? 20000:0)+240*v.food
            if v.labels.contains(where:{["dish","dinner","meal","dessert","pastry","cake","coffee","bread","sandwich","pizza","drink","tableware"].contains($0.tag)}) {score+=120}
        } else if role=="single" || role=="group" {
            let primary=slot.name=="image_03"
            // Hands or clothes alone sometimes produce a single body rectangle.
            // Require a face or independent support from the image classifier.
            let personEvidence = !v.faces.isEmpty || v.person >= 0.50
            let ok=role=="single" ? (v.count==1 && personEvidence):v.count>=2
            status=ok ? role:"daily_substitute"
            if ok {
                score += 20000 + (primary ? 2:1)*(145*v.person + min(80,box.width*100) + (v.faces.isEmpty ? 0:190))
                if role=="group" { score += min(5,Double(v.count))*15 }
            } else if role=="single" && v.count<=1 {score+=130*v.person}
            if role=="group" && v.count<2 { score += 85*keep }
        } else {
            if !v.pets.isEmpty {score += slot.name=="image_08" ? 320:215}
            if slot.name=="image_04" {score+=65*item.block}
        }
        return ["score": Int(score.rounded()), "match": status]
    }

    private static func focus(_ v:Observation, _ image:CGImage, _ role:String) throws -> (Double,Double) {
        if let r=v.focus {
            // Face centres stay above the vertical middle to leave room for shoulders.
            let dy = v.faces.isEmpty ? 0.0 : min(0.08,r.height*0.28)
            return (r.midX, min(1,r.midY+dy))
        }
        if role=="background" {return (0.5,0.5)}
        // Within object/food pictures favour local contrast, using a centre prior.
        let n=48, ctx=try makeContext(width:n,height:n)
        ctx.interpolationQuality = .high
        ctx.draw(image,in:CGRect(x:0,y:0,width:n,height:n))
        guard let base=ctx.data?.assumingMemoryBound(to:UInt8.self) else {try fail("no_pixels")}
        var sx=0.0,sy=0.0,sum=0.0
        for y in 1..<(n-1) {
            for x in 1..<(n-1) {
                let i=4*(y*n+x), u=(Double(x)+0.5)/Double(n), t=(Double(y)+0.5)/Double(n)
                var e=0
                for j in i..<(i+3) {
                    e+=abs(Int(base[j-4])-Int(base[j+4]))+abs(Int(base[j-4*n])-Int(base[j+4*n]))
                }
                let w=min(450.0,Double(e))*(0.35+u*(1-u)*t*(1-t)*10)
                sx+=w*u; sy+=w*t;sum+=w
            }
        }
        let weight = v.food>=0.15 ? 1.20 : (v.landscape>=0.50 ? 0.40:0.92)
        return sum>0 ? (0.5+(sx/sum-0.5)*weight,0.5+(sy/sum-0.5)*weight) : (0.5,0.5)
    }


    private static func dimensions(_ data: Data) throws -> (Int, Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else {
            try fail("invalid_image")
        }
        return (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 ? (h, w) : (w, h)
    }

    private static func scores(_ candidate: Candidate) -> [String: [String: Any]] {
        Dictionary(uniqueKeysWithValues: windows.map { ($0.name, fit(candidate, slot: $0)) })
    }

    static func analyze(_ data: Data) throws -> [String: Any] {
        try autoreleasepool {
            try Task.checkCancellation()
            // The service has already decoded and bound these bytes to a candidate.
            // A broken payload is a transport error, not an empty gallery.
            let (width, height) = try dimensions(data)
            guard min(width, height) >= 600 else { return ["status": "insufficient_resolution"] }
            let image = try loadImage(data: data, maxSize: 1200)
            let m = try metrics(image)
            let (quality, issues) = qualityScore(image: image, values: m)
            if let reason = issues.first(where: { $0 != "insufficient_resolution" }) {
                return ["status": reason]
            }
            let (signature, block, warmth) = try appearance(image)
            let v = try observe(image)
            if v.privacy >= 0.70 || v.textArea > 0.60 || (v.textArea > 0.28 && v.privacy >= 0.20) {
                return ["status": "risk_or_text", "signature": signature]
            }
            let family: String
            if v.count > 0 || v.person > 0.55 { family = "people" }
            else if !v.pets.isEmpty || v.animal > 0.4 { family = "animal" }
            else if v.food >= foodThreshold { family = "food" }
            else if v.landscape > 0.3 || v.labels.contains(where: { ["tree", "flower", "plant", "outdoor"].contains($0.tag) }) {
                family = "nature"
            } else { family = "object" }
            let candidate = Candidate(width: width, height: height, metrics: m, quality: quality,
                                      block: block, warmth: warmth, vision: v)
            return ["status": "eligible", "family": family, "signature": signature,
                    "hasSubject": v.count > 0 || !v.pets.isEmpty, "fits": scores(candidate)]
        }
    }

    private static func opaquePNG(_ image: CGImage) throws -> Data {
        // Inputs have already passed the host's transparency filter. Drop the
        // redundant alpha channel before sending the lossless 1800×2400 background.
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: image.width, height: image.height,
                                  bitsPerComponent: 8, bytesPerRow: image.width * 4, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { try fail("background_context_failed") }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let result = ctx.makeImage() else { try fail("background_encoding_failed") }
        return try pngData(result)
    }

    static func process(_ data: Data, spec: [String: Any]) throws -> [String: Any] {
        try autoreleasepool {
            try Task.checkCancellation()
            guard let name = spec["slot"] as? String, let slot = windows.first(where: { $0.name == name }),
                  let hasSubject = spec["hasSubject"] as? Bool else { try fail("invalid_slot_request") }
            let (w, h) = (slot.pixelWidth, slot.pixelHeight)
            let image = try loadImage(data: data, maxSize: max(2700, 2 * max(w, h)))
            let obs = try observe(image)
            let (x, y) = try focus(obs, image, slot.role)
            let output = try cropForFill(image, targetWidth: w, targetHeight: h, focusX: x, focusY: y)
            let m = try metrics(output)
            if m.highlightFraction > 0.32 || m.sharpness < 0.009 || obs.privacy > 0.75 || obs.textArea > 0.65 {
                return ["status": "processing_review_failed"]
            }
            if slot.role == "background", !hasSubject, obs.count > 0 || !obs.pets.isEmpty {
                // Keep the original scan metrics. Only the Vision observation changes.
                let (width, height) = try dimensions(data)
                let sample = try loadImage(data: data, maxSize: 1200)
                let original = try metrics(sample)
                let (_, block, warmth) = try appearance(sample)
                let candidate = Candidate(width: width, height: height, metrics: original,
                                          quality: qualityScore(image: sample, values: original).0,
                                          block: block, warmth: warmth, vision: obs)
                return ["status": "reassign", "fits": scores(candidate)]
            }
            try Task.checkCancellation()
            let png = try opaquePNG(output)
            return ["status": "processed", "png": png.base64EncodedString(), "before": m.meanLuminance]
        }
    }

    private static func configuration(_ assets: [String: Data]) throws -> TemplateConfig {
        guard let raw = assets["layout.json"],
              digest(raw) == "d61767d1741e3e68388b5c608dde6c5f8e17486a3f40ab5c61d1ec9b592ab3c0"
        else { try fail("layout_changed") }
        let cfg = try JSONDecoder().decode(TemplateConfig.self, from: raw)
        guard cfg.templateID == "christmas_model_1", cfg.version == "1.0.0",
              cfg.canvasWidth == 1800, cfg.canvasHeight == 2400,
              cfg.policy.foodConfidence == foodThreshold, cfg.policy.personConfidence == personThreshold,
              cfg.slots.count == windows.count,
              zip(cfg.slots, windows).allSatisfy({ slot, win in
                  slot.name == win.name && slot.window.width == win.width && slot.window.height == win.height
                      && cfg.policy.roles[win.name] == win.role
              }) else { try fail("invalid_template_config") }
        return cfg
    }

    static func render(plan: [String: Any], assets: [String: Data], processed: [String: Data], nickname: String) throws -> Data {
        try Task.checkCancellation()
        let cfg = try configuration(assets)
        guard plan["version"] as? String == cfg.version,
              let year = plan["year"] as? Int, (1900...9999).contains(year),
              let selected = plan["slots"] as? [String: [String: Any]],
              Set(selected.keys) == Set(processed.keys),
              Set(selected.keys).isSubset(of: windows.map(\.name)),
              plan["status"] as? String == (selected.count == 9 ? "standard" : selected.isEmpty ? "empty" : "partial"),
              (selected["image_bg"] != nil) == (selected.count == 9)
        else { try fail("invalid_assignment") }

        var ids = Set<String>()
        var means = [String: Double]()
        for (slot, entry) in selected {
            guard let id = entry["candidate_id"] as? String, !id.isEmpty, ids.insert(id).inserted,
                  let mean = entry["before"] as? Double, (0...1).contains(mean)
            else { try fail("invalid_assignment") }
            means[slot] = mean
        }
        let values = means.values.sorted()
        let policy = cfg.policy
        let target = values.isEmpty ? 0.0 : min(policy.maxLight, max(policy.minLight, values[values.count / 2]))
        var layers = [String: CGImage]()
        for slot in windows {
            try Task.checkCancellation()
            guard let before = means[slot.name], let bytes = processed[slot.name] else { continue }
            layers[slot.name] = try autoreleasepool {
                let image = try loadImage(data: bytes, maxSize: 4096)
                guard image.width == slot.pixelWidth, image.height == slot.pixelHeight else {
                    try fail("processed_dimensions")
                }
                let ev = min(policy.maxGain, max(-policy.maxGain, log2(target / max(before, 0.04))))
                let adjusted = try exposureAdjusted(image, ev: ev)
                guard try metrics(adjusted).highlightFraction <= 0.32 else { try fail("highlight_review_failed") }
                return adjusted
            }
        }
        return try compose(cfg: cfg, assets: assets, layers: layers, year: year, nickname: nickname)
    }
}
