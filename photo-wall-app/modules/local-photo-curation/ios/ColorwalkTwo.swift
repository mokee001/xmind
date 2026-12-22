import CoreGraphics
import CoreImage
import CoreText
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// iPhone implementation of colorwalk_model_2 0.4.0. Only the selected slots
/// are processed. No original filenames, OCR strings or API keys are transferred.
@available(iOS 17.0, macOS 14.0, *)
enum ColorwalkTwo {
  enum Failure: Error {
    case image, bitmap, plan, vision, invalidVector, font
  }

  private static func context(_ width: Int, _ height: Int) throws -> CGContext {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.bitmap }
    return c
  }

  private static func load(_ data: Data, maxSize: Int) throws -> CGImage {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let raw = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize] as CFDictionary)
    else { throw Failure.image }
    let c = try context(raw.width, raw.height)
    let frame = CGRect(x: 0, y: 0, width: raw.width, height: raw.height)
    c.setFillColor(CGColor(gray: 1, alpha: 1))
    c.fill(frame)
    c.draw(raw, in: frame)
    guard let result = c.makeImage() else { throw Failure.bitmap }
    return result
  }

  private static func encode(_ image: CGImage, jpeg: Bool) throws -> Data {
    let data = NSMutableData()
    let type = jpeg ? UTType.jpeg : UTType.png
    guard let output = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
    else { throw Failure.image }
    CGImageDestinationAddImage(output, image, jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary : nil)
    guard CGImageDestinationFinalize(output) else { throw Failure.image }
    return data as Data
  }

  private static func resized(_ image: CGImage, _ width: Int, _ height: Int) throws -> CGImage {
    let c = try context(width, height)
    c.interpolationQuality = .high
    c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let result = c.makeImage() else { throw Failure.bitmap }
    return result
  }

  private static func normalized(_ rect: CGRect) -> [Double] {
    [rect.minX, 1 - rect.maxY, rect.maxX, 1 - rect.minY].map { min(1, max(0, $0)) }
  }

  /// Match the delivered package's orientation, white alpha matte, JPEG quality and 64x64 RGB evidence.
  static func analyze(_ data: Data) throws -> [String: Any] {
    try autoreleasepool {
      let image = try load(data, maxSize: 4096)
      let small = try resized(image, 64, 64)
      let pixels = try context(64, 64)
      pixels.draw(small, in: CGRect(x: 0, y: 0, width: 64, height: 64))
      guard let buffer = pixels.data else { throw Failure.bitmap }
      let rgba = Data(bytes: buffer, count: 64 * 64 * 4)
      guard stride(from: 0, to: rgba.count, by: 4).contains(where: {
        rgba[$0] != 0 || rgba[$0 + 1] != 0 || rgba[$0 + 2] != 0
      }) else { throw Failure.image }
      let source = try encode(image, jpeg: true)
      let preview = try load(source, maxSize: 512)
      let ocrImage = try load(source, maxSize: 1600)
      let classify = VNClassifyImageRequest()
      let faces = VNDetectFaceRectanglesRequest()
      let ocr = VNRecognizeTextRequest()
      ocr.recognitionLevel = .accurate
      ocr.recognitionLanguages = ["zh-Hans", "en-US"]
      try VNImageRequestHandler(cgImage: preview).perform([classify, faces])
      try Task.checkCancellation()
      try VNImageRequestHandler(cgImage: ocrImage).perform([ocr])
      guard let labels = classify.results, let faceResults = faces.results, let lines = ocr.results
      else { throw Failure.vision }
      let recognized = try lines.map { line in
        guard let text = line.topCandidates(1).first?.string else { throw Failure.vision }
        return text.precomposedStringWithCompatibilityMapping
      }.joined(separator: "\n")
      let patterns = [
        "credential": #"(?:api.?key|secret.?key|access.?key|password|密码|验证码|私钥)"#,
        "contact": #"(?:\b1[3-9][0-9]{9}\b|[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,})"#,
        "document": "(?:身份证|银行卡|诊断报告|检验报告|病历|身份证号码|银行账号)",
        "numeric_identifier": #"(?:\b[0-9]{15,19}\b)"#
      ]
      var risks = patterns.compactMap { key, pattern in
        recognized.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil ? key : nil
      }.sorted()
      // Apply the app's existing privacy screen as well as this package's local gate.
      if ColorwalkPrivacy.patterns.contains(where: {
        recognized.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil
      }) { risks.append("private_text") }
      let restricted = ["document", "screenshot", "identity_document", "passport", "medical_document",
                        "receipt", "credit_card", "nude", "nudity", "blood", "gore"]
      if labels.prefix(20).contains(where: { label in
        label.confidence >= 0.55 && restricted.contains(where: {
          label.identifier == $0 || label.identifier.hasPrefix($0 + "_")
        })
      }) { risks.append("private_content") }
      let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
      guard risks.isEmpty else { return ["local_gate": "held", "risk_categories": risks, "sha256": digest] }
      let classification: [[String: Any]] = labels.prefix(8).map {
        ["label": $0.identifier, "confidence": $0.confidence]
      }
      return ["width": image.width, "height": image.height, "local_gate": "clear",
              "sha256": digest, "risk_categories": risks, "classification": classification,
              "faces": faceResults.map { normalized($0.boundingBox) },
              "text_bounds": lines.map { normalized($0.boundingBox) },
              "pixels_rgba64": rgba.base64EncodedString(),
              "preview_jpeg": try modelPreview(preview).base64EncodedString(),
              "vision_requests": ["VNClassifyImageRequest", "VNDetectFaceRectanglesRequest", "VNRecognizeTextRequest"]]
    }
  }

  private struct Photo: Decodable {
    let id: String
    let slot: String
    let box: [Double]
    let size: [Int]
    let decorate: Bool
    let text_bounds: [[Double]]
  }

  private struct Design: Decodable {
    struct Icon: Decodable {
      struct Vector: Decodable {
        let tokens: [String]
        let fill: String
        let fill_rule: String
      }
      let paths: [Vector]
    }
    struct Star: Decodable {
      let x, y, width, height: Double
      let color: [Double]
    }
    let icons: [Icon]
    let stars: [Star]
  }

  private struct Plan: Decodable {
    let mode: String
    let color_name, card_color: String?
    let background_gradient: [String]?
    let tile_fills: [String: String]
    let photos: [Photo]
    let design: Design
  }

  private static func crop(_ data: Data, photo: Photo) throws -> CGImage {
    // Selection is computed from the same normalized image used here.
    let source = try encode(load(data, maxSize: 4096), jpeg: true)
    let image = try load(source, maxSize: 4096)
    let box = photo.box
    guard box.count == 4, box.allSatisfy({ $0.isFinite && $0 >= -1e-7 && $0 <= 1.0000001 }),
          box[2] > box[0], box[3] > box[1],
          photo.size == (photo.slot == "photo_bg" ? [1800, 2400] : [940, 940]),
          photo.text_bounds.allSatisfy({ $0.count == 4 && $0.allSatisfy(\.isFinite) })
    else { throw Failure.plan }
    let w = Double(image.width), h = Double(image.height)
    let rect = CGRect(x: box[0] * w, y: box[1] * h, width: (box[2] - box[0]) * w,
                      height: (box[3] - box[1]) * h).integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
    guard !rect.isNull, !rect.isEmpty, let cut = image.cropping(to: rect) else { throw Failure.image }
    let output = try resized(cut, photo.size[0], photo.size[1])
    let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
    try VNImageRequestHandler(cgImage: output).perform([saliency])
    guard saliency.results != nil else { throw Failure.vision }
    return output
  }

  private struct ContourStar {
    let x, y, size: Double
  }

  /// An unsuitable contour omits the optional decoration. A Vision error aborts processing.
  private static func contourStars(_ output: CGImage, text: [[Double]]) throws -> [ContourStar] {
    let request = VNGenerateForegroundInstanceMaskRequest()
    let handler = VNImageRequestHandler(cgImage: output)
    try handler.perform([request])
    guard let observation = request.results?.first, !observation.allInstances.isEmpty else { return [] }
    let mask = try observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler)
    let maskImage = CIImage(cvPixelBuffer: mask)
    let ci = CIContext()
    guard let maskCG = ci.createCGImage(maskImage, from: maskImage.extent) else { throw Failure.bitmap }
    let contours = VNDetectContoursRequest()
    contours.detectsDarkOnLight = false
    contours.maximumImageDimension = 512
    try VNImageRequestHandler(cgImage: maskCG).perform([contours])
    guard let contour = contours.results?.first?.topLevelContours.max(by: { $0.pointCount < $1.pointCount }),
          contour.pointCount >= 12 else { return [] }
    let points = contour.normalizedPoints.map { CGPoint(x: Double($0.x), y: 1 - Double($0.y)) }
    var lengths: [Double] = [0]
    for i in points.indices {
      let next = points[(i + 1) % points.count]
      lengths.append(lengths[i] + hypot(next.x - points[i].x, next.y - points[i].y))
    }
    let total = lengths[points.count]
    guard total > 0.3 else { return [] }
    let cx = points.map(\.x).reduce(0, +) / Double(points.count)
    let cy = points.map(\.y).reduce(0, +) / Double(points.count)
    let maskContext = try context(128, 128)
    maskContext.draw(maskCG, in: CGRect(x: 0, y: 0, width: 128, height: 128))
    guard let buffer = maskContext.data else { throw Failure.bitmap }
    let pixels = Data(bytes: buffer, count: 128 * 128 * 4)
    var stars: [ContourStar] = []
    for index in 0..<20 {
      let target = (Double(index) + 0.5) / 20 * total
      let j = min(points.count - 1, max(0, (lengths.firstIndex(where: { $0 > target }) ?? points.count) - 1))
      let fraction = (target - lengths[j]) / max(1e-8, lengths[j + 1] - lengths[j])
      let a = points[j], b = points[(j + 1) % points.count]
      var x = a.x + (b.x - a.x) * fraction, y = a.y + (b.y - a.y) * fraction
      let norm = max(0.001, hypot(x - cx, y - cy))
      x += (x - cx) / norm * 0.045
      y += (y - cy) / norm * 0.045
      let radius = index % 3 == 0 ? 0.022 : 0.016
      guard x > radius + 0.03, y > radius + 0.03, x < 0.97 - radius, y < 0.97 - radius else { continue }
      let onText = text.contains { x > $0[0] - radius && x < $0[2] + radius && y > $0[1] - radius && y < $0[3] + radius }
      let px = min(127, Int(x * 128)), py = min(127, Int(y * 128))
      if !onText && pixels[(py * 128 + px) * 4] < 64 {
        stars.append(ContourStar(x: x, y: y, size: radius * 2))
      }
    }
    return stars.count >= 8 ? stars : []
  }

  private static func color(_ value: String) throws -> CGColor {
    guard value.count == 7, value.first == "#", let n = UInt32(value.dropFirst(), radix: 16)
    else { throw Failure.plan }
    return CGColor(srgbRed: Double((n >> 16) & 255) / 255, green: Double((n >> 8) & 255) / 255,
                   blue: Double(n & 255) / 255, alpha: 1)
  }

  private static func star(_ c: CGContext, _ x: Double, _ y: Double, _ width: Double, _ height: Double, _ fill: CGColor) {
    let path = CGMutablePath()
    for index in 0..<8 {
      let angle = -Double.pi / 2 + Double(index) * Double.pi / 4
      let radius = index % 2 == 0 ? 1.0 : 0.3819660246372223
      let point = CGPoint(x: x + width / 2 + cos(angle) * width / 2 * radius,
                          y: y + height / 2 + sin(angle) * height / 2 * radius)
      if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
    }
    path.closeSubpath()
    c.addPath(path)
    c.setFillColor(fill)
    c.fillPath()
  }

  private static func svgPath(_ tokens: [String]) throws -> CGPath {
    let path = CGMutablePath()
    var i = 0, command = "", current = CGPoint.zero
    func number() throws -> Double {
      guard i < tokens.count, let n = Double(tokens[i]), n.isFinite, abs(n) < 10000
      else { throw Failure.invalidVector }
      i += 1
      return n
    }
    guard !tokens.isEmpty, tokens.count < 50000 else { throw Failure.invalidVector }
    while i < tokens.count {
      if tokens[i].count == 1, tokens[i].first?.isLetter == true { command = tokens[i]; i += 1 }
      switch command {
      case "M", "L":
        current = CGPoint(x: try number(), y: try number())
        if command == "M" { path.move(to: current); command = "L" } else { path.addLine(to: current) }
      case "H": current.x = try number(); path.addLine(to: current)
      case "V": current.y = try number(); path.addLine(to: current)
      case "C":
        let a = CGPoint(x: try number(), y: try number()), b = CGPoint(x: try number(), y: try number())
        current = CGPoint(x: try number(), y: try number())
        path.addCurve(to: current, control1: a, control2: b)
      case "Z", "z": path.closeSubpath(); command = ""
      default: throw Failure.invalidVector
      }
    }
    return path
  }

  private static func line(_ value: String, _ size: Double, _ name: String, _ fill: CGColor) throws -> CTLine {
    let font = CTFontCreateWithName(name as CFString, size, nil)
    guard (CTFontCopyFamilyName(font) as String).contains("PingFang") else { throw Failure.font }
    return CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: [
      NSAttributedString.Key(kCTFontAttributeName as String): font,
      NSAttributedString.Key(kCTForegroundColorAttributeName as String): fill
    ]))
  }

  static func render(plan: [String: Any], sources: [String: Data]) throws -> (png: Data, preview: Data) {
    let spec = try JSONDecoder().decode(Plan.self, from: JSONSerialization.data(withJSONObject: plan))
    // These names follow the left-to-right visual order in config.json, not numeric order.
    let tiles = ["photo03", "photo02", "photo01", "photo06", "photo05", "photo04", "photo09", "photo08", "photo07"]
    let permitted = ["RED", "ORANGE", "YELLOW", "GREEN", "BLUE", "PURPLE"]
    let slots = Set(spec.photos.map(\.slot))
    guard slots.count == spec.photos.count,
          Set(spec.photos.map(\.id)) == Set(sources.keys),
          slots.isSubset(of: Set(tiles + ["photo_bg"])),
          slots.contains("photo_bg") == (spec.background_gradient == nil),
          spec.photos.filter(\.decorate).count <= 1,
          !spec.photos.contains(where: { $0.slot == "photo_bg" && $0.decorate }),
          spec.design.icons.count == 3, spec.design.stars.count == 37 else { throw Failure.plan }
    let c = try context(1800, 2400)
    c.translateBy(x: 0, y: 2400)
    c.scaleBy(x: 1, y: -1)
    let white = CGColor(gray: 1, alpha: 1), blue = try color("#3C87FF")
    func text(_ value: CTLine, _ x: Double, _ y: Double) {
      c.saveGState()
      c.translateBy(x: x, y: y)
      c.scaleBy(x: 1, y: -1)
      c.textMatrix = .identity
      c.textPosition = .zero
      CTLineDraw(value, c)
      c.restoreGState()
    }
    func draw(_ slot: String, in frame: CGRect) throws {
      try Task.checkCancellation()
      try autoreleasepool {
        guard let photo = spec.photos.first(where: { $0.slot == slot }),
              let data = sources[photo.id] else { throw Failure.plan }
        let image = try crop(data, photo: photo)
        c.saveGState()
        if slot != "photo_bg" {
          c.addPath(CGPath(roundedRect: frame, cornerWidth: 12, cornerHeight: 12, transform: nil))
          c.clip()
        }
        c.translateBy(x: frame.minX, y: frame.maxY)
        c.scaleBy(x: 1, y: -1)
        c.draw(image, in: CGRect(origin: .zero, size: frame.size))
        c.restoreGState()
        if photo.decorate {
          for point in try contourStars(image, text: photo.text_bounds) {
            let size = point.size * frame.width
            star(c, frame.minX + point.x * frame.width - size / 2,
                 frame.minY + point.y * frame.height - size / 2, size, size, white)
          }
        }
      }
    }
    func finish() throws -> (png: Data, preview: Data) {
      for item in spec.design.stars {
        let rgb = item.color
        guard rgb.count == 3, rgb.allSatisfy({ (0...1).contains($0) }) else { throw Failure.invalidVector }
        star(c, item.x, item.y, item.width, item.height, CGColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1))
      }
      guard let image = c.makeImage() else { throw Failure.bitmap }
      return (try encode(image, jpeg: false), try encode(resized(image, 750, 1000), jpeg: true))
    }
    if let stops = spec.background_gradient {
      guard stops.count == 3, let space = CGColorSpace(name: CGColorSpace.sRGB),
            let gradient = CGGradient(colorsSpace: space, colors: try stops.map(color) as CFArray,
                                      locations: [0, 0.55, 1]) else { throw Failure.plan }
      c.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: 2400), options: [])
    } else {
      try draw("photo_bg", in: CGRect(x: 0, y: 0, width: 1800, height: 2400))
    }
    if spec.mode == "empty" {
      guard slots.isEmpty, spec.tile_fills.isEmpty, spec.color_name == nil, spec.card_color == nil
      else { throw Failure.plan }
      return try finish()
    }
    let count = slots.subtracting(["photo_bg"]).count
    guard let nameString = spec.color_name, permitted.contains(nameString), let cardColor = spec.card_color,
          count > 0, spec.mode == (count == tiles.count ? "standard" : "partial"),
          slots.subtracting(["photo_bg"]) == Set(tiles.prefix(count)),
          Set(spec.tile_fills.keys) == Set(tiles.dropFirst(count)) else { throw Failure.plan }
    let card = CGPath(roundedRect: CGRect(x: 166, y: 195, width: 1490, height: 2063),
                      cornerWidth: 32, cornerHeight: 32, transform: nil)
    let header = CGPath(roundedRect: CGRect(x: 194, y: 223, width: 1434, height: 391),
                        cornerWidth: 32, cornerHeight: 32, transform: nil)
    c.setFillColor(white)
    c.addPath(card)
    c.fillPath()
    c.setFillColor(try color(cardColor))
    c.addPath(header)
    c.fillPath()
    c.saveGState()
    c.addPath(header)
    c.clip()
    guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                    colors: [CGColor(gray: 0, alpha: 0.23), CGColor(gray: 0, alpha: 0)] as CFArray,
                                    locations: [0, 1]) else { throw Failure.bitmap }
    c.drawLinearGradient(gradient, start: CGPoint(x: 194, y: 223), end: CGPoint(x: 194, y: 231), options: [])
    c.restoreGState()
    text(try line("Select all images with", 60, "PingFangSC-Thin", white), 258, 337)
    var fontSize = 200.0
    var name = try line(nameString, fontSize, "PingFangSC-Regular", white)
    while fontSize > 80 && CTLineGetTypographicBounds(name, nil, nil, nil) > 900 {
      fontSize -= 2
      name = try line(nameString, fontSize, "PingFangSC-Regular", white)
    }
    text(name, 247, 537)
    for (index, tile) in tiles.enumerated() {
      let frame = CGRect(x: 194 + 482 * (index % 3), y: 642 + 482 * (index / 3), width: 470, height: 470)
      if let fill = spec.tile_fills[tile] {
        c.setFillColor(try color(fill))
        c.addPath(CGPath(roundedRect: frame, cornerWidth: 12, cornerHeight: 12, transform: nil))
        c.fillPath()
      } else {
        try draw(tile, in: frame)
      }
    }
    for (index, icon) in spec.design.icons.enumerated() {
      guard !icon.paths.isEmpty else { throw Failure.invalidVector }
      c.saveGState()
      c.translateBy(x: Double(194 + 138 * index), y: 2125)
      for item in icon.paths {
        c.addPath(try svgPath(item.tokens))
        c.setFillColor(try color(item.fill))
        c.drawPath(using: item.fill_rule == "evenodd" ? .eoFill : .fill)
      }
      c.restoreGState()
    }
    c.addPath(CGPath(roundedRect: CGRect(x: 1326, y: 2110, width: 302, height: 120),
                     cornerWidth: 32, cornerHeight: 32, transform: nil))
    c.setStrokeColor(blue)
    c.setLineWidth(4)
    c.strokePath()
    text(try line("Verity", 60, "PingFangSC-Medium", blue), 1394, 2195)
    return try finish()
  }

  /// ImageIO can add EXIF and Photoshop records to a fresh JPEG even when the
  /// source is an anonymous bitmap. Keep only the encoding and color records.
  private static func modelPreview(_ image: CGImage) throws -> Data {
    let jpeg = try encode(image, jpeg: true)
    guard jpeg.starts(with: [0xff, 0xd8]) else { throw Failure.image }
    var result = Data(jpeg.prefix(2))
    var offset = 2
    while offset + 4 <= jpeg.count {
      guard jpeg[offset] == 0xff else { throw Failure.image }
      let marker = jpeg[offset + 1]
      let length = Int(jpeg[offset + 2]) * 256 + Int(jpeg[offset + 3])
      let end = offset + 2 + length
      guard length >= 2, end <= jpeg.count else { throw Failure.image }
      if marker == 0xda {
        result.append(jpeg[offset...])
        return result
      }
      let payload = jpeg[(offset + 4)..<end]
      if (!(0xe0...0xef).contains(marker) && marker != 0xfe)
        || (marker == 0xe0 && length == 16 && payload.starts(with: "JFIF\0".utf8))
        || (marker == 0xe2 && payload.starts(with: "ICC_PROFILE\0".utf8))
        || (marker == 0xee && length == 14 && payload.starts(with: "Adobe".utf8)) {
        result.append(jpeg[offset..<end])
      }
      offset = end
    }
    throw Failure.image
  }
}
