// 我的日常 · dailylife_model_1 v0.5.15. Original 1800 × 2400 archived frame
// geometry, raster layers, mask paths and Gaussian group shadow.
import CryptoKit
// Daily deterministic local compositor. No networking, photo selection or model calls.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

private enum RenderError: Error, CustomStringConvertible {
    case invalid(String)
    var description: String { if case let .invalid(s) = self { return s }; return "render_error" }
}
private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw RenderError.invalid(message) }
}

private struct Photo: Decodable {
    let path: String  // A verified photo ID. Never treat server values as a filesystem path.
    let source_sha256: String?
    let fit_mode: String?
    let crop_center: [Double]?
    let crop_rect_source_pixels: [Double]
}
private struct Config: Decodable {
    let schema: String?
    let input_status: String
    let slots: [String: Photo]
    let show_slots: [String]
}

private let lifeResourceHashes = [
    "background-original.png": "9c3b1e3d9f9f634e1a6118205124412a3bbd4a781967ef3db09caacde9cbae5b",
    "static_1-100.png": "46d564e27d7870c20f5db494386f140feb46821acf7b74a90b7c2d6082b3f7af",
    "static_1-101.png": "5649cf804934111fad2da71010ce36e013879086d6afc71b79ed32dc165336ca",
    "static_1-102.png": "09a048c5de4569d6239d03a9e44ddd7f84266c1d117d0b65c74c684a38b7df10",
    "static_1-103.png": "686194eac3fc2197dddf0bf6ea459040e2d92f126a391c645fc5be257ebf19bb",
    "static_1-104.png": "375831cf07ed2bbcb7d9f99a424a319d94f167a0e4a3817dcb0f62e20abded59",
    "static_1-106.png": "b38f6a60e6de7b2bdf2ed28d413a53cb10466952b91ee30cafe9cc091c676b90",
    "static_1-108.png": "d028e98d0909ca1d3dc86e65937d6b96527a1258823d8dc53824b5de19bde8e6",
    "static_1-109.png": "dcde91fe3938d57c279fd0b116f103ebf75cb23b1e0b5d710d934cfbda9cd311",
    "static_1-113.png": "5e57d419fe053d7c7b71523ccaab33c14ae551e7692da7e9a1e107ff60c2ff5b",
    "static_1-115.png": "edfbf349c7ed975127b16bf17b837a5fd579d7f72d51c797ec0288cfb715ac89",
    "static_1-117.png": "255c4295634ca120ae82debd6f84fa6970284c6f0dd90334f6989fa3a1dedd73",
    "static_1-118.png": "e0775116de178a17687ab63ad4852b2836974fd09539590d412fa2b098105d77",
    "static_1-119.png": "12728cacf4ac9f149a3235e16c351a0ae5f9960a3d269bda3a594e3e69b0b57a",
    "static_1-120.png": "3c52ca96acc62e1d5c82c925545f6fb90a9b6fe7fad6f4077909b23efd682581",
    "static_1-166.png": "0bda9606c1d222715cc622ce49614e94b1cea5dca74940a04c327b8d398eadb7",
    "static_1-167.png": "9405caf5d4ec9a62473dbf133c968e73f6668cf6309902d5eb9cd3bf18900b01",
    "static_1-86.png": "ae518ad819fc34ea8b4d6c5781032a12531904ee65d2d0886f04d205a4780785",
    "static_1-87.png": "8c87e3c7fb709742a02658bea319f75fd3ed0c875f89cb1257301d3365b88193",
    "static_1-88.png": "89193d2cd39c4a5cfd0830a37d0f58868762d9afa36b705352fef892c193a7db",
    "static_1-92.png": "c76ee23113cba17e6b56e7684252a00763517ed7cbf0c073b4cbc3d44830a9a5",
    "static_1-95.png": "2fd40eac1b57e94ef489c260b931bdf96379055d6dbb633b01884e63e91b6e44",
    "static_manifest.json": "8784290e9ab355be4d055401abe692b94c454229fb7b1208644b72a0e0d2ee60",
    "facts.json": "6da105199caf30d8f6deaee6c1aed34b409e863544df1d8301d5f474111e2efb",
    "nodes.json": "dc33c8b2eb71ac74473fe971b060e28da5fd86ae9ec104a947ae49ca2128ccb6",
]
private func lifeHash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private struct Size: Decodable { let x: Double; let y: Double }
private struct GeometryPath: Decodable { let path: String; let windingRule: String }
private struct Slot: Decodable {
    let report_alias_only_not_figma_name: String
    let node_id: String
    let local_size_from_api: Size
    let canvas_transform_derived: [[Double]]
    let fill_geometry_from_api: [GeometryPath]
}
private struct Facts: Decodable {
    struct Evidence: Decodable { let version: String; let nodes_sha256: String }
    let evidence: Evidence
    let candidate_slots_in_report_order: [Slot]
}
private struct Asset: Decodable { let node_id: String; let path: String }

private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
private let width = 1800, height = 2400
private let canvasRect = CGRect(x: 0, y: 0, width: width, height: height)
private func context() throws -> CGContext {
    guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4, space: colorSpace,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw RenderError.invalid("bitmap_context_unavailable")
    }
    c.translateBy(x: 0, y: CGFloat(height)); c.scaleBy(x: 1, y: -1)
    c.interpolationQuality = .high
    c.setShouldAntialias(true)
    c.clip(to: canvasRect)
    return c
}
// CGContext is in top-left canvas coordinates; locally undo the image-only Y flip.
private func draw(_ image: CGImage, rect: CGRect, on c: CGContext) {
    c.saveGState()
    c.translateBy(x: rect.minX, y: rect.maxY); c.scaleBy(x: 1, y: -1)
    c.draw(image, in: CGRect(origin: .zero, size: rect.size))
    c.restoreGState()
}
private func loadImage(_ data: Data, orient: Bool) throws -> CGImage {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
        throw RenderError.invalid("image_source_unavailable")
    }
    if orient {
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let w = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let h = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        try require(w > 0 && h > 0 && w <= 100000 && h <= 100000, "invalid_image_size")
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(w, h), kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw RenderError.invalid("oriented_decode_failed")
        }
        return image
    }
    guard let image = CGImageSourceCreateImageAtIndex(source, 0,
        [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
        throw RenderError.invalid("image_decode_failed")
    }
    return image
}
private func drawCover(_ image: CGImage, viewport: CGRect, center: [Double], on c: CGContext) throws -> [String: Any] {
    try require(center.count == 2 && center.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 }, "invalid_crop_center")
    let iw = CGFloat(image.width), ih = CGFloat(image.height)
    let scale = max(viewport.width / iw, viewport.height / ih)
    let sw = viewport.width / scale, sh = viewport.height / scale
    let cx = min(max(CGFloat(center[0]) * iw, sw / 2), iw - sw / 2)
    let cy = min(max(CGFloat(center[1]) * ih, sh / 2), ih - sh / 2)
    let rect = CGRect(x: viewport.midX - cx * scale, y: viewport.midY - cy * scale,
                      width: iw * scale, height: ih * scale)
    draw(image, rect: rect, on: c)
    return ["source_oriented_size": [image.width, image.height],
            "crop_rect_source_pixels": [Double(cx-sw/2), Double(cy-sh/2), Double(sw), Double(sh)],
            "requested_center": center, "actual_center": [Double(cx/iw), Double(cy/ih)],
            "scale": Double(scale)]
}

// The current Figma masks use M/L/C/Z only. Any other command fails explicitly.
private func svgPath(_ source: String) throws -> CGPath {
    let regex = try NSRegularExpression(pattern: "[A-Za-z]|[-+]?(?:[0-9]*\\.[0-9]+|[0-9]+\\.?[0-9]*)(?:[eE][-+]?[0-9]+)?")
    let ns = source as NSString
    let matches = regex.matches(in: source, range: NSRange(location: 0, length: ns.length))
    let tokens = matches.map { ns.substring(with: $0.range) }
    let residue = regex.stringByReplacingMatches(in: source, range: NSRange(location: 0, length: ns.length), withTemplate: "")
    try require(residue.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ","))).isEmpty, "invalid_svg_path")
    let path = CGMutablePath(); var index = 0
    func number() throws -> CGFloat {
        guard index < tokens.count, let v = Double(tokens[index]), v.isFinite else { throw RenderError.invalid("invalid_path_number") }
        index += 1; return CGFloat(v)
    }
    while index < tokens.count {
        let command = tokens[index]; index += 1
        switch command {
        case "M": path.move(to: CGPoint(x: try number(), y: try number()))
        case "L": path.addLine(to: CGPoint(x: try number(), y: try number()))
        case "C":
            let c1 = CGPoint(x: try number(), y: try number()), c2 = CGPoint(x: try number(), y: try number())
            path.addCurve(to: CGPoint(x: try number(), y: try number()), control1: c1, control2: c2)
        case "Z", "z": path.closeSubpath()
        default: throw RenderError.invalid("unsupported_svg_command:" + command)
        }
    }
    return path
}
private func boundingBox(_ node: [String: Any]) throws -> CGRect {
    guard let b = node["absoluteBoundingBox"] as? [String: Double],
          let x = b["x"], let y = b["y"], let w = b["width"], let h = b["height"],
          [x,y,w,h].allSatisfy({ $0.isFinite }), w > 0, h > 0 else { throw RenderError.invalid("missing_node_bbox") }
    return CGRect(x: x, y: y, width: w, height: h)
}

private func encodedPNG(_ image: CGImage) throws -> Data {
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
        throw RenderError.invalid("png_destination_failed")
    }
    CGImageDestinationAddImage(destination, image, nil)
    try require(CGImageDestinationFinalize(destination), "png_write_failed")
    return output as Data
}

// Separable CPU Gaussian on the composite group Alpha. This avoids CLI GPU dependencies.
// Source and output CGImage buffers are top-row first, matching PNG/ImageIO pixel rows.
private func groupShadow(_ image: CGImage, groupBounds: CGRect) throws -> CGImage {
    guard let data = image.dataProvider?.data, let source = CFDataGetBytePtr(data) else {
        throw RenderError.invalid("group_alpha_unavailable")
    }
    let sigma = 4.699999809265137, radius = Int(ceil(3 * sigma)), dx = 5, dy = 4
    let padding = radius + max(abs(dx),abs(dy)) + 2
    let x0 = max(0, Int(floor(groupBounds.minX)) - padding)
    let y0 = max(0, Int(floor(groupBounds.minY)) - padding)
    let x1 = min(width, Int(ceil(groupBounds.maxX)) + padding)
    let y1 = min(height, Int(ceil(groupBounds.maxY)) + padding)
    let rw = x1-x0, rh = y1-y0
    var alpha = [Float](repeating:0,count:rw*rh)
    try Task.checkCancellation()
    for y in 0..<rh { for x in 0..<rw {
        alpha[y*rw+x] = Float(source[(y+y0)*image.bytesPerRow+(x+x0)*4+3]) / 255
    }}
    try require(alpha.contains(where: { $0 > 0 }), "group_alpha_coordinate_check_failed")
    var kernel = (-radius...radius).map { Float(exp(-Double($0*$0)/(2*sigma*sigma))) }
    let sum = kernel.reduce(0,+); for i in kernel.indices { kernel[i] /= sum }
    var horizontal = [Float](repeating:0,count:rw*rh)
    var blurred = [Float](repeating:0,count:rw*rh)
    try Task.checkCancellation()
    for y in 0..<rh { for x in 0..<rw {
        var value: Float = 0
        for k in -radius...radius { let xx=x+k; if xx>=0 && xx<rw { value += alpha[y*rw+xx]*kernel[k+radius] } }
        horizontal[y*rw+x]=value
    }}
    try Task.checkCancellation()
    for y in 0..<rh { for x in 0..<rw {
        var value: Float = 0
        for k in -radius...radius { let yy=y+k; if yy>=0 && yy<rh { value += horizontal[yy*rw+x]*kernel[k+radius] } }
        blurred[y*rw+x]=value
    }}
    var pixels = [UInt8](repeating:0,count:width*height*4)
    try Task.checkCancellation()
    for y in 0..<rh { for x in 0..<rw {
        let sx=x-dx, sy=y-dy
        if sx<0 || sx>=rw || sy<0 || sy>=rh { continue }
        // showShadowBehindNode=false: remove the original group's Alpha footprint.
        let value = blurred[sy*rw+sx] * (1-alpha[y*rw+x]) * 0.14
        pixels[((y+y0)*width+x+x0)*4+3] = UInt8(min(255,max(0,Int((value*255).rounded()))))
    }}
    guard let provider = CGDataProvider(data: Data(pixels) as CFData),
          let output = CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,
        bytesPerRow:width*4,space:colorSpace,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
        provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent) else {
        throw RenderError.invalid("group_shadow_image_failed")
    }
    return output
}


extension DailyLifeTemplate {
    static func render(photos: [DailyAlbumPhoto], assets resources: [String: Data], plan: Data) throws -> Data {
        try Task.checkCancellation()
        func resource(_ name: String) throws -> Data {
            guard let data = resources[name], lifeResourceHashes[name] != nil else {
                throw RenderError.invalid("missing_daily_resource")
            }
            return data
        }
        for (name, hash) in lifeResourceHashes {
            let data = try resource(name)
            try require(lifeHash(data) == hash, "daily_resource_mismatch")
        }
        let decoder = JSONDecoder()
        let config = try decoder.decode(Config.self, from: plan)
        try require(config.schema == nil || config.schema == "echoo-daily-render-plan-v1", "unsupported_plan_schema")
        try require(["empty", "ready", "provisional"].contains(config.input_status), "explicit_input_status_required")
        try require(config.input_status != "empty" || config.show_slots.isEmpty, "empty_status_slot_count_mismatch")
        let facts = try decoder.decode(Facts.self, from: resource("facts.json"))
        guard let raw = try JSONSerialization.jsonObject(with: resource("nodes.json")) as? [String: Any] else {
            throw RenderError.invalid("invalid_daily_nodes")
        }
        guard let document = ((raw["nodes"] as? [String: Any])?["1:85"] as? [String: Any])?["document"] as? [String: Any] else {
            throw RenderError.invalid("target_frame_unavailable")
        }
        try require(raw["version"] as? String == facts.evidence.version, "design_version_mismatch")
        let fills = document["fills"] as? [[String: Any]] ?? []
        let visibleImages = fills.filter { ($0["visible"] as? Bool ?? true) && $0["type"] as? String == "IMAGE" }
        try require(visibleImages.count == 1 && visibleImages[0]["imageRef"] as? String == "546e070a56f206da645ca9f93b84124b0a95b6c5", "background_image_ref_mismatch")
        var nodes: [String: [String: Any]] = [:]
        func collect(_ node: [String: Any]) {
            if let id = node["id"] as? String { nodes[id] = node }
            for child in node["children"] as? [[String: Any]] ?? [] { collect(child) }
        }
        collect(document)
        let assets = try decoder.decode([Asset].self, from: resource("static_manifest.json"))
        let assetMap = Dictionary(uniqueKeysWithValues: assets.map { ($0.node_id, $0.path) })
        let slots = Dictionary(uniqueKeysWithValues: facts.candidate_slots_in_report_order.map { ($0.report_alias_only_not_figma_name, $0) })
        let visible = Set(config.show_slots)
        try require(visible.count == config.show_slots.count && visible.isSubset(of: Set(slots.keys)), "invalid_show_slots")
        try require(visible == Set(config.slots.keys), "shown_slots_must_exactly_match_photos")
        let ids = Set(config.slots.values.map(\.path))
        try require(ids.count == visible.count, "duplicate_original_photos")
        var sources = [String: URL]()
        for photo in photos where ids.contains(photo.id) {
            try require(sources.updateValue(photo.url, forKey: photo.id) == nil, "duplicate_source_id")
        }
        let canvas = try context()
        canvas.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); canvas.fill(canvasRect)
        try autoreleasepool {
            let background = try loadImage(resource("background-original.png"), orient: true)
            _ = try drawCover(background, viewport: canvasRect, center: [0.5, 0.5], on: canvas)
        }
        func staticLayer(_ id: String, on c: CGContext) throws {
            guard let path = assetMap[id], let node = nodes[id] else { throw RenderError.invalid("missing_static_asset") }
            try autoreleasepool {
                let image = try loadImage(resource(path), orient: false)
                // Static outputs include parent rotation. AABB placement is intentional.
                draw(image, rect: try boundingBox(node), on: c)
            }
        }
        var drawn = Set<String>()
        func photoLayer(_ alias: String, on c: CGContext) throws {
            guard visible.contains(alias) else { return }
            try Task.checkCancellation()
            guard let slot = slots[alias], let assignment = config.slots[alias],
                  let url = sources[assignment.path], url.isFileURL,
                  !lifeResourceHashes.values.contains(assignment.path),
                  assignment.source_sha256 == nil || assignment.source_sha256 == assignment.path,
                  assignment.fit_mode == nil || assignment.fit_mode == "cover" else {
                throw RenderError.invalid("invalid_daily_photo_assignment")
            }
            let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            try require(attributes.isRegularFile == true && attributes.isSymbolicLink != true, "invalid_daily_source")
            let m = slot.canvas_transform_derived, size = slot.local_size_from_api
            try require(m.count == 2 && m.allSatisfy { $0.count == 3 }, "invalid_slot_matrix")
            c.saveGState(); defer { c.restoreGState() }
            c.concatenate(CGAffineTransform(a: m[0][0], b: m[1][0], c: m[0][1], d: m[1][1], tx: m[0][2], ty: m[1][2]))
            try require(slot.fill_geometry_from_api.count == 1, "unsupported_multiple_slot_paths")
            let geometry = slot.fill_geometry_from_api[0]
            c.addPath(try svgPath(geometry.path))
            c.clip(using: geometry.windingRule == "EVENODD" ? .evenOdd : .winding)
            try autoreleasepool {
                let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
                try require(lifeHash(bytes) == assignment.path, "caller_source_sha_mismatch")
                let image = try loadImage(bytes, orient: true)
                let metrics = try drawCover(image, viewport: CGRect(x: 0, y: 0, width: size.x, height: size.y),
                                            center: assignment.crop_center ?? [0.5, 0.5], on: c)
                let expected = assignment.crop_rect_source_pixels
                guard let actual = metrics["crop_rect_source_pixels"] as? [Double],
                      actual.count == 4, expected.count == 4,
                      zip(expected, actual).allSatisfy({ abs($0 - $1) <= 0.1 }) else {
                    throw RenderError.invalid("actual_crop_does_not_match_safe_selection_plan")
                }
                let after = try Data(contentsOf: url, options: .mappedIfSafe)
                try require(lifeHash(after) == assignment.path, "source_changed_during_render")
                drawn.insert(alias)
            }
        }
        func myPhotoGroup() throws {
            if !visible.contains("photo3") { return }
            let group = try context()
            try staticLayer("1:106", on: group); try photoLayer("photo3", on: group)
            guard let image = group.makeImage() else { throw RenderError.invalid("group_image_failed") }
            guard let groupNode = nodes["1:105"] else { throw RenderError.invalid("group_missing") }
            let shadowImage = try groupShadow(image, groupBounds: try boundingBox(groupNode))
            draw(shadowImage, rect: canvasRect, on: canvas); draw(image, rect: canvasRect, on: canvas)
        }
        for node in document["children"] as? [[String: Any]] ?? [] {
            if node["visible"] as? Bool == false { continue }
            try Task.checkCancellation()
            guard let id = node["id"] as? String else { throw RenderError.invalid("node_id_missing") }
            switch id {
            case "1:93":
                if visible.contains("photo1") { try staticLayer("1:95", on: canvas) }
                try photoLayer("photo1", on: canvas)
            case "1:97":
                try photoLayer("photo2", on: canvas)
                if visible.contains("photo2") { try staticLayer("1:100", on: canvas) }
                try staticLayer("1:101", on: canvas) // independent stool remains in fallback
            case "1:105": try myPhotoGroup()
            case "1:114":
                if visible.contains("photo4") { try staticLayer("1:115", on: canvas) }
                try photoLayer("photo4", on: canvas)
            default: try staticLayer(id, on: canvas)
            }
        }
        try require(drawn == visible, "missing_daily_photo_layer")
        guard let result = canvas.makeImage() else { throw RenderError.invalid("final_image_failed") }
        return try encodedPNG(result)
    }
}
