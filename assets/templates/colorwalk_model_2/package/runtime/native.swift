import Foundation
import AppKit
import Vision
import ImageIO
import UniformTypeIdentifiers
import CoreGraphics
import CoreText
import CoreImage

// All image work is performed on current inputs. No cloud credentials here.
struct NativeFailure: Error { let code: String }
func fail(_ code: String) throws -> Never { throw NativeFailure(code: code) }
func readJSON(_ path: String) throws -> [String: Any] {
    guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any] else { try fail("json_object_required") }
    return object
}
func writeJSON(_ value: [String: Any], _ path: String) throws {
    try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: path), options: .atomic)
}
func context(_ width: Int, _ height: Int) throws -> CGContext {
    guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { try fail("bitmap_allocation_failed") }
    return c
}
func load(_ path: String, maxSize: Int) throws -> CGImage {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxSize] as CFDictionary) else { try fail("image_decode_failed") }
    let c = try context(image.width, image.height)
    c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard let converted = c.makeImage() else { try fail("image_color_conversion_failed") }
    return converted
}
func saveImage(_ image: CGImage, _ path: String, jpeg: Bool = false) throws {
    guard let target = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, (jpeg ? UTType.jpeg.identifier : UTType.png.identifier) as CFString, 1, nil) else { try fail("image_encoder_creation_failed") }
    CGImageDestinationAddImage(target, image, jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary : nil)
    guard CGImageDestinationFinalize(target) else { try fail("image_encode_failed") }
}
func resized(_ image: CGImage, _ width: Int, _ height: Int) throws -> CGImage {
    let c = try context(width, height); c.interpolationQuality = .high
    c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let output = c.makeImage() else { try fail("resize_failed") }; return output
}
func normalized(_ rect: CGRect) -> [Double] { [rect.minX, 1 - rect.maxY, rect.maxX, 1 - rect.minY] }
func matches(_ pattern: String, _ text: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }

func analyze(_ arguments: [String]) throws {
    guard arguments.count == 5 else { try fail("analyze_arguments") }
    let image = try load(arguments[1], maxSize: 4096)
    let small = try resized(image, 64, 64), pixels = try context(64, 64)
    pixels.draw(small, in: CGRect(x: 0, y: 0, width: 64, height: 64))
    let bytes = pixels.data!.assumingMemoryBound(to: UInt8.self)
    var maximum = 0
    for i in stride(from: 0, to: 64 * 64 * 4, by: 4) { maximum = max(maximum, Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2])) }
    guard maximum > 0 else { try fail("decoded_all_black_verify_original_and_decoder") }
    try saveImage(image, arguments[2], jpeg: true)
    let preview = try load(arguments[2], maxSize: 512)
    try saveImage(preview, arguments[3], jpeg: true)
    let ocrImage = try load(arguments[2], maxSize: 1600)
    let classify = VNClassifyImageRequest(), faces = VNDetectFaceRectanglesRequest()
    let ocr = VNRecognizeTextRequest(); ocr.recognitionLevel = .accurate
    ocr.recognitionLanguages = ["zh-Hans", "en-US"]
    try VNImageRequestHandler(cgImage: preview).perform([classify, faces])
    try VNImageRequestHandler(cgImage: ocrImage).perform([ocr])
    let recognized = (ocr.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    // Store only risk categories and rectangles, never recognized private text.
    let patterns = ["credential": "(?:api.?key|secret.?key|access.?key|password|密码|验证码|私钥)",
                    "contact": "(?:\\b1[3-9][0-9]{9}\\b|[A-Z0-9._%+-]+@[A-Z0-9.-]+\\.[A-Z]{2,})",
                    "document": "(?:身份证|银行卡|诊断报告|检验报告|病历|身份证号码|银行账号)",
                    "numeric_identifier": "(?:\\b[0-9]{15,19}\\b)"]
    let risks = patterns.keys.sorted().filter { matches(patterns[$0]!, recognized) }
    let classification = (classify.results ?? []).prefix(8).map { ["label": $0.identifier, "confidence": $0.confidence] as [String: Any] }
    try writeJSON(["width": image.width, "height": image.height, "local_gate": risks.isEmpty ? "clear" : "held",
                   "risk_categories": risks, "classification": classification,
                   "faces": (faces.results ?? []).map { normalized($0.boundingBox) },
                   "text_bounds": (ocr.results ?? []).map { normalized($0.boundingBox) },
                   "pixels_rgba64": Data(bytes: bytes, count: 64 * 64 * 4).base64EncodedString(),
                   "vision_requests": ["VNClassifyImageRequest", "VNDetectFaceRectanglesRequest", "VNRecognizeTextRequest"]], arguments[4])
}

func crop(_ arguments: [String]) throws {
    guard arguments.count == 3 else { try fail("crop_arguments") }
    let plan = try readJSON(arguments[1]), image = try load(plan["source"] as! String, maxSize: 4096)
    let box = plan["box"] as! [Double], size = plan["size"] as! [Int]
    let rect = CGRect(x: box[0] * Double(image.width), y: box[1] * Double(image.height), width: (box[2] - box[0]) * Double(image.width), height: (box[3] - box[1]) * Double(image.height)).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard rect.minX >= 0, rect.minY >= 0, rect.maxX <= Double(image.width), rect.maxY <= Double(image.height), let cut = image.cropping(to: rect) else { try fail("crop_out_of_bounds") }
    let output = try resized(cut, size[0], size[1])
    let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
    try VNImageRequestHandler(cgImage: output).perform([saliency])
    try saveImage(output, plan["output"] as! String)
    var report: [String: Any] = ["file": plan["output"]!, "size": size, "crop": box,
                               "vision_requests": ["VNGenerateAttentionBasedSaliencyImageRequest"],
                               "salient_objects": (saliency.results?.first?.salientObjects ?? []).map { normalized($0.boundingBox) },
                               "object_stars": [], "decoration_status": "not_requested"]
    if plan["decorate"] as? Bool == true {
        if #available(macOS 14.0, *) {
            let request = VNGenerateForegroundInstanceMaskRequest(), handler = VNImageRequestHandler(cgImage: output)
            try handler.perform([request])
            report["vision_requests"] = ["VNGenerateAttentionBasedSaliencyImageRequest", "VNGenerateForegroundInstanceMaskRequest"]
            if let observation = request.results?.first, !observation.allInstances.isEmpty {
                let mask = try observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler)
                let maskImage = CIImage(cvPixelBuffer: mask)
                let ci = CIContext(options: [.useSoftwareRenderer: true])
                guard let maskCG = ci.createCGImage(maskImage, from: maskImage.extent) else { try fail("foreground_mask_export_failed") }
                let maskPath = URL(fileURLWithPath: plan["output"] as! String).deletingPathExtension().path + "-mask.png"
                try saveImage(maskCG, maskPath)
                let contours = VNDetectContoursRequest(); contours.detectsDarkOnLight = false; contours.maximumImageDimension = 512
                try VNImageRequestHandler(cgImage: maskCG).perform([contours])
                report["vision_requests"] = ["VNGenerateAttentionBasedSaliencyImageRequest", "VNGenerateForegroundInstanceMaskRequest", "VNDetectContoursRequest"]
                let candidates = contours.results?.first?.topLevelContours ?? []
                if let contour = candidates.max(by: { $0.pointCount < $1.pointCount }), contour.pointCount >= 12 {
                    let points = contour.normalizedPoints.map { CGPoint(x: Double($0.x), y: 1 - Double($0.y)) }
                    var lengths: [Double] = [0]
                    for i in points.indices { let next = points[(i + 1) % points.count]; lengths.append(lengths.last! + hypot(next.x - points[i].x, next.y - points[i].y)) }
                    let total = lengths.last!, cx = points.map(\.x).reduce(0, +) / Double(points.count), cy = points.map(\.y).reduce(0, +) / Double(points.count)
                    let text = plan["text_bounds"] as? [[Double]] ?? []
                    let maskContext = try context(128, 128); maskContext.draw(maskCG, in: CGRect(x: 0, y: 0, width: 128, height: 128))
                    let data = maskContext.data!.assumingMemoryBound(to: UInt8.self)
                    var stars: [[String: Double]] = []
                    if total > 0.3 {
                        for index in 0..<20 {
                            let target = (Double(index) + 0.5) / 20 * total
                            let j = min(points.count - 1, max(0, (lengths.firstIndex(where: { $0 > target }) ?? points.count) - 1))
                            let fraction = (target - lengths[j]) / max(1e-8, lengths[j + 1] - lengths[j]), a = points[j], b = points[(j + 1) % points.count]
                            var x = a.x + (b.x - a.x) * fraction, y = a.y + (b.y - a.y) * fraction
                            let norm = max(0.001, hypot(x - cx, y - cy)); x += (x - cx) / norm * 0.045; y += (y - cy) / norm * 0.045
                            let radius = index % 3 == 0 ? 0.022 : 0.016
                            guard x > radius + 0.03, y > radius + 0.03, x < 0.97 - radius, y < 0.97 - radius else { continue }
                            let onText = text.contains { x > $0[0] - radius && x < $0[2] + radius && y > $0[1] - radius && y < $0[3] + radius }
                            let px = min(127, Int(x * 128)), py = min(127, Int(y * 128))
                            if !onText && data[(py * 128 + px) * 4] < 64 { stars.append(["x": x, "y": y, "size": radius * 2]) }
                        }
                    }
                    if stars.count >= 8 { report["object_stars"] = stars; report["decoration_status"] = "contour_stars_created" }
                    else { report["decoration_status"] = "insufficient_clear_contour_space" }
                    report["mask_file"] = maskPath
                } else { report["decoration_status"] = "no_suitable_contour" }
            } else { report["decoration_status"] = "no_foreground_instance" }
        } else { try fail("foreground_requires_macos14") }
    }
    try writeJSON(report, arguments[2])
}

func color(_ value: String) -> CGColor {
    let raw = value.replacingOccurrences(of: "#", with: "")
    let n = UInt32(raw, radix: 16) ?? 0
    return CGColor(srgbRed: Double((n >> 16) & 255) / 255, green: Double((n >> 8) & 255) / 255, blue: Double(n & 255) / 255, alpha: 1)
}
func star(_ c: CGContext, _ x: Double, _ y: Double, _ width: Double, _ height: Double, _ fill: CGColor) {
    let p = CGMutablePath()
    for index in 0..<8 {
        let a = -Double.pi / 2 + Double(index) * Double.pi / 4, radius = index % 2 == 0 ? 1.0 : 0.3819660246372223
        let point = CGPoint(x: x + width / 2 + cos(a) * width / 2 * radius, y: y + height / 2 + sin(a) * height / 2 * radius)
        if index == 0 { p.move(to: point) } else { p.addLine(to: point) }
    }
    p.closeSubpath(); c.addPath(p); c.setFillColor(fill); c.fillPath()
}
func svgPath(_ tokens: [String]) throws -> CGPath {
    let p = CGMutablePath(); var i = 0, command = "", current = CGPoint.zero
    func number() throws -> Double { guard i < tokens.count, let n = Double(tokens[i]) else { try fail("fixed_vector_invalid_number") }; i += 1; return n }
    while i < tokens.count {
        if tokens[i].range(of: "^[A-Za-z]$", options: .regularExpression) != nil { command = tokens[i]; i += 1 }
        switch command {
        case "M", "L":
            current = CGPoint(x: try number(), y: try number())
            if command == "M" { p.move(to: current); command = "L" } else { p.addLine(to: current) }
        case "H": current.x = try number(); p.addLine(to: current)
        case "V": current.y = try number(); p.addLine(to: current)
        case "C":
            let a = CGPoint(x: try number(), y: try number()), b = CGPoint(x: try number(), y: try number())
            current = CGPoint(x: try number(), y: try number()); p.addCurve(to: current, control1: a, control2: b)
        case "Z", "z": p.closeSubpath(); command = ""
        default: try fail("unsupported_fixed_vector_command")
        }
    }; return p
}
// Native artwork for a missing background or missing cell. Never loads an old photo.
func fillArtwork(_ arguments: [String]) throws {
    guard arguments.count == 3 else { try fail("fill_arguments") }
    let plan = try readJSON(arguments[1])
    guard let colors = plan["colors"] as? [String], [1,3].contains(colors.count),
          colors.allSatisfy({ matches("^#[0-9a-f]{6}$", $0) }),
          let file = plan["output"] as? String else { try fail("invalid_fill_plan") }
    let width = colors.count == 3 ? 1800 : 940, height = colors.count == 3 ? 2400 : 940
    let c = try context(width, height)
    if colors.count == 3 {
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                        colors: colors.map(color) as CFArray, locations: [0, 0.55, 1])
        else { try fail("background_gradient_failed") }
        c.drawLinearGradient(gradient, start: CGPoint(x: 0, y: height), end: .zero, options: [])
    } else {
        c.setFillColor(color(colors[0]))
        c.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    guard let image = c.makeImage() else { try fail("artwork_render_failed") }
    try saveImage(image, file)
    try writeJSON(["file": file, "size": [width, height], "colors": colors, "vision_requests": [] as [String],
                   "object_stars": [] as [Int], "decoration_status": "not_applicable",
                   "kind": colors.count == 3 ? "gradient" : "swatch"], arguments[2])
}

func render(_ arguments: [String]) throws {
    guard arguments.count == 4 else { try fail("render_arguments") }
    let plan = try readJSON(arguments[1]), spec = try readJSON(arguments[2]), design = try readJSON(arguments[3])
    let c = try context(1800, 2400); c.translateBy(x: 0, y: 2400); c.scaleBy(x: 1, y: -1)
    func roundRect(_ rect: CGRect, _ radius: Double, _ fill: CGColor) { c.setFillColor(fill); c.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)); c.fillPath() }
    func drawImage(_ file: String, _ rect: CGRect, _ radius: Double = 0) throws {
        let image = try load(file, maxSize: 4096); c.saveGState()
        if radius > 0 { c.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)); c.clip() }
        c.translateBy(x: rect.minX, y: rect.maxY); c.scaleBy(x: 1, y: -1); c.draw(image, in: CGRect(origin: .zero, size: rect.size)); c.restoreGState()
    }
    func text(_ value: String, _ x: Double, _ y: Double, _ size: Double, _ name: String, _ fill: CGColor) throws {
        let font = CTFontCreateWithName(name as CFString, size, nil)
        guard (CTFontCopyFamilyName(font) as String).contains("PingFang") else { try fail("required_system_font_missing_PingFang_SC") }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): fill]))
        c.saveGState(); c.translateBy(x: x, y: y); c.scaleBy(x: 1, y: -1); c.textMatrix = .identity; c.textPosition = .zero; CTLineDraw(line, c); c.restoreGState()
    }
    try drawImage(plan["background_file"] as! String, CGRect(x: 0, y: 0, width: 1800, height: 2400))
    guard let photos = plan["photos"] as? [[String: Any]], let mode = plan["mode"] as? String,
          ["empty", "partial", "standard"].contains(mode),
          mode == "empty" ? photos.isEmpty : photos.count == 9 else { try fail("invalid_render_plan") }
    var fontSize = 0.0
    if mode != "empty" {
        let white = CGColor(gray: 1, alpha: 1), blue = color("#3C87FF")
        roundRect(CGRect(x: 166, y: 195, width: 1490, height: 2063), 32, white)
        roundRect(CGRect(x: 194, y: 223, width: 1434, height: 391), 32, color(plan["card_color"] as! String))
        // Archived Figma inner-shadow parameters; inset on the top edge, clipped to header.
        c.saveGState(); c.addPath(CGPath(roundedRect: CGRect(x: 194, y: 223, width: 1434, height: 391), cornerWidth: 32, cornerHeight: 32, transform: nil)); c.clip()
        let space = CGColorSpaceCreateDeviceRGB()
        if let gradient = CGGradient(colorsSpace: space, colors: [CGColor(gray: 0, alpha: 0.23), CGColor(gray: 0, alpha: 0)] as CFArray, locations: [0, 1]) { c.drawLinearGradient(gradient, start: CGPoint(x: 194, y: 223), end: CGPoint(x: 194, y: 231), options: []) }; c.restoreGState()
        try text("Select all images with", 258, 337, 60, "PingFangSC-Thin", white)
        let name = plan["color_name"] as! String
        fontSize = 200.0
        while fontSize > 80 {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: name, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("PingFangSC-Regular" as CFString, fontSize, nil)]))
            if CTLineGetTypographicBounds(line, nil, nil, nil) <= 900 { break }; fontSize -= 2
        }
        try text(name, 247, 537, fontSize, "PingFangSC-Regular", white)
        let slots = spec["slots"] as! [[String: Any]]
        for slot in slots {
            guard let photo = photos.first(where: { $0["slot"] as? String == slot["name"] as? String }) else { try fail("slot_missing") }
            let x = (slot["x"] as! NSNumber).doubleValue, y = (slot["y"] as! NSNumber).doubleValue
            try drawImage(photo["file"] as! String, CGRect(x: x, y: y, width: 470, height: 470), 12)
            for point in photo["object_stars"] as? [[String: Double]] ?? [] {
                let size = point["size"]! * 470
                star(c, x + point["x"]! * 470 - size / 2, y + point["y"]! * 470 - size / 2, size, size, white)
            }
        }
        for (index, icon) in (design["icons"] as! [[String: Any]]).enumerated() {
            c.saveGState(); c.translateBy(x: Double(194 + 138 * index), y: 2125)
            for item in icon["paths"] as! [[String: Any]] {
                c.addPath(try svgPath(item["tokens"] as! [String])); c.setFillColor(color(item["fill"] as! String))
                c.drawPath(using: item["fill_rule"] as? String == "evenodd" ? .eoFill : .fill)
            }; c.restoreGState()
        }
        c.addPath(CGPath(roundedRect: CGRect(x: 1326, y: 2110, width: 302, height: 120), cornerWidth: 32, cornerHeight: 32, transform: nil)); c.setStrokeColor(blue); c.setLineWidth(4); c.strokePath()
        try text("Verity", 1394, 2195, 60, "PingFangSC-Medium", blue)
    }
    for item in design["stars"] as! [[String: Any]] {
        let rgb = item["color"] as! [Double]
        star(c, item["x"] as! Double, item["y"] as! Double, item["width"] as! Double, item["height"] as! Double, CGColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1))
    }
    guard let image = c.makeImage() else { try fail("poster_image_creation_failed") }
    try saveImage(image, plan["poster_file"] as! String)
    try saveImage(try resized(image, 750, 1000), plan["preview_file"] as! String, jpeg: true)
    try writeJSON(["status": "rendered", "dimensions": [1800, 2400], "font_size": fontSize, "processed_files": photos.map { $0["file"]! }], plan["render_report"] as! String)
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard let mode = arguments.first else { try fail("mode_required") }
    if mode == "analyze" { try analyze(arguments) }
    else if mode == "crop" { try crop(arguments) }
    else if mode == "fill" { try fillArtwork(arguments) }
    else if mode == "render" { try render(arguments) }
    else { try fail("unsupported_mode") }
} catch let error as NativeFailure {
    fputs("NATIVE_FAILED: \(error.code)\n", stderr); exit(2)
} catch {
    let error = error as NSError
    // Do not emit user photo text, paths, request data or private SDK descriptions.
    fputs("NATIVE_FAILED: domain=\(error.domain) code=\(error.code)\n", stderr); exit(2)
}
