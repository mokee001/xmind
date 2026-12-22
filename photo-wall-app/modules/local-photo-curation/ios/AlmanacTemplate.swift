import CoreGraphics
import CoreText
import CryptoKit
// 那年今日老黄历 1.0.0. The iOS path uses the frozen geometry, fonts and selection rules.
import Foundation
import ImageIO
import Vision

enum AlmanacTemplate {
  static func render(
    photos: [DailyAlbumPhoto], assets: [String: Data], date: Date, seed: UInt64,
    progress: @escaping @Sendable (String) -> Void
  ) async throws -> DailyAlbumResult {
    guard #available(iOS 17, macOS 14, *) else { throw Failure("unsupported_vision") }
    try Task.checkCancellation()
    return try Job(assets: assets).run(photos, date: date, seed: seed, progress: progress)
  }

  private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ reason: String) { description = reason }
  }

  // Every Drop owns its search budget, decoded materials and Vision evidence.
  @available(iOS 17, macOS 14, *)
  private final class Job {
    private let cfg: Config
    private let rules: PrototypeRules
    private let standard: [Slot]
    private let red: CGColor
    private let latinFace: CTFontDescriptor
    private let chineseFace: CTFontDescriptor
    private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    private var selectionWork = 0
    private let calendar = Calendar(identifier: .gregorian)

    init(assets: [String: Data]) throws {
      func verified(_ name: String, _ sha: String) throws -> Data {
        guard let data = assets[name], Job.digest(data) == sha else {
          throw Failure("unverified_almanac_asset")
        }
        return data
      }
      let decoder = JSONDecoder()
      cfg = try decoder.decode(
        Config.self,
        from: verified("config.json", "16fe4c75db2e6e815f5e9b192e88d009c63575434eb28394472d4d669ad2510e"))
      rules = try decoder.decode(
        PrototypeRules.self,
        from: verified("rules.json", "13b18e6cba0e8c6036046f1bd9c117b944413e704587d4091cfcad6a2be386c9"))
      let design = try decoder.decode(
        Design.self,
        from: verified("design.json", "01f76796f30248206fab7db419e8fce212c627bcb9073c55a8e11cc07cb51105"))
      guard cfg.version == "1.0.0", cfg.theme == "daily", cfg.recognitionEngine == "apple-vision",
        cfg.processingEngine == "coregraphics-paper-tone", cfg.datePolicy == "past-year-same-month-day",
        design.canvas == [1800, 2400], design.slots.count == 6,
        Set(design.slots.map { $0.id }) == Set(1...6), design.redRGB.count == 3,
        design.slots.allSatisfy({ $0.width > 0 && $0.height > 0 })
      else { throw Failure("invalid_almanac_design") }
      standard = design.slots.sorted { $0.id < $1.id }.map {
        Slot(x: $0.x, y: $0.y, w: $0.width, h: $0.height, angle: $0.clockwiseDegrees, id: $0.id)
      }
      red = CGColor(red: design.redRGB[0], green: design.redRGB[1], blue: design.redRGB[2], alpha: 1)

      // Private descriptors avoid global font registration and collisions across Drops.
      let latinBytes = try verified(
        "AbrilFatface-Regular.ttf", "5971d4a3758a922a9fedc7f6fb825a96341a2e718c45a4b2c9a6b417c8c4dbe9")
      let chineseBytes = try verified(
        "NotoSerifSC.ttf", "050080d9255a86808f2945bffac582b31ef32bc36411ce29563b4961670c66f9")
      guard let latin = CTFontManagerCreateFontDescriptorFromData(latinBytes as CFData),
        let chinese = CTFontManagerCreateFontDescriptorFromData(chineseBytes as CFData)
      else { throw Failure("almanac_fonts_unreadable") }
      latinFace = latin
      chineseFace = CTFontDescriptorCreateCopyWithVariation(chinese, NSNumber(value: 0x7767_6874), 700)
      guard (CTFontCopyPostScriptName(self.latin(20)) as String).contains("Abril"),
        (CTFontCopyPostScriptName(self.chinese(20)) as String).contains("NotoSerifSC")
      else {
        throw Failure("almanac_font_substitution")
      }
    }

    static func digest(_ data: Data) -> String {
      SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    struct Config: Decodable {
      let version, theme, recognitionEngine, processingEngine: String
      let previewMaxDimension, processingMaxDimension, searchWorkLimit: Int
      let caption, auspicious, inauspicious, datePolicy: String
      let minimumQualityMean, maximumQualityMean, maximumOCRCoverage: Double
    }
    struct Design: Decodable {
      struct S: Decodable {
        let id: Int
        let x, y, width, height, clockwiseDegrees: Double
      }
      let canvas: [Int]
      let redRGB: [Double]
      let slots: [S]
    }

    struct PrototypeRules: Codable {
      var maxPeoplePerGroup = 2
      var maxScreenScenePerGroup = 1
      var nearFeatureDistance = 0.48
      var portraitFeatureDistance = 0.60
      var portraitRGBDistance = 0.10
      var electronicsFeatureDistance = 0.56
      var gamma = 0.86
      var contrast = 1.08
      var saturation = 1.10
      var detailAmount = 0.28
    }

    struct Input {
      let id: String
      let url: URL
      let date: String?
      let width, height: Double
    }
    struct Photo {
      let id, date: String
      let width, height, quality: Double
    }
    struct Plan {
      let photos: [Photo]
      let slots: [Slot]
      let fit, quality: Double
    }

    struct Slot {
      var x: Double
      var y: Double
      var w: Double
      var h: Double
      var angle: Double
      var id: Int
    }
    struct RNG {
      var state: UInt64
      mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 32) / 4_294_967_296
      }
    }

    func layout(_ n: Int, _ seed: UInt64) -> [Slot] {
      if n == 6 { return standard }
      if n == 0 { return [] }
      // Layout families reserve right-hand almanac columns and footer. Each tuple is a center.
      let families: [Int: [[(Double, Double, Double, Double)]]] = [
        1: [[(380, 850, 520, 650)], [(410, 1690, 560, 650)]],
        2: [[(330, 850, 480, 600), (1330, 1660, 520, 640)], [(350, 790, 500, 560), (1280, 1680, 560, 580)]],
        3: [
          [(340, 740, 430, 540), (440, 1690, 510, 610), (1320, 1660, 510, 620)],
          [(740, 620, 530, 350), (340, 1540, 500, 650), (1310, 1640, 530, 650)],
        ],
        4: [[(330, 750, 420, 530), (430, 1670, 490, 590), (1310, 1660, 500, 610), (910, 620, 480, 330)]],
        5: [
          [
            (280, 740, 380, 500), (330, 1210, 460, 330), (390, 1730, 440, 560), (1390, 1750, 420, 590),
            (870, 620, 490, 330),
          ]
        ],
      ]
      var rng = RNG(state: seed)
      let fs = families[n]!
      let chosen = fs[min(Int(rng.next() * Double(fs.count)), fs.count - 1)]
      return chosen.enumerated().map { i, t in
        let scale = 0.97 + rng.next() * 0.06
        let angle = (rng.next() * 12 - 6)
        let cx = t.0 + (rng.next() - 0.5) * 24
        let cy = t.1 + (rng.next() - 0.5) * 24
        let w = t.2 * scale
        let h = t.3 * scale
        let r = angle * .pi / 180
        return Slot(
          x: cx - cos(r) * w / 2 + sin(r) * h / 2, y: cy - sin(r) * w / 2 - cos(r) * h / 2, w: w, h: h,
          angle: angle, id: i + 1)
      }
    }
    func fit(_ p: Photo, _ s: Slot) -> Double {
      min((p.width / p.height) / (s.w / s.h), (s.w / s.h) / (p.width / p.height))
    }
    func better(_ a: Plan, _ b: Plan?) -> Bool {
      guard let b = b else { return true }
      if abs(a.fit - b.fit) > 1e-8 { return a.fit > b.fit }
      if abs(a.quality - b.quality) > 1e-8 { return a.quality > b.quality }
      return a.photos.map { $0.id }.joined(separator: ",") < b.photos.map { $0.id }.joined(separator: ",")
    }

    // ImageIO returns the calendar day written by the camera. PhotoKit is the
    // second source when the export has no embedded date. Never use a file timestamp.
    func localDay(_ date: Date) throws -> String {
      let parts = calendar.dateComponents([.year, .month, .day], from: date)
      guard let year = parts.year, let month = parts.month, let day = parts.day, (1...9999).contains(year)
      else { throw Failure("invalid_calendar_day") }
      return String(format: "%04d-%02d-%02d", year, month, day)
    }
    func original(_ photo: DailyAlbumPhoto) throws -> Data {
      let bytes = try Data(contentsOf: photo.url, options: .mappedIfSafe)
      guard Self.digest(bytes) == photo.id else { throw Failure("almanac_original_changed") }
      return bytes
    }
    func metadata(_ photo: DailyAlbumPhoto) throws -> Input {
      let data = try original(photo)
      guard let src = CGImageSourceCreateWithData(data as CFData, nil),
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
        let w = props[kCGImagePropertyPixelWidth as String] as? NSNumber,
        let h = props[kCGImagePropertyPixelHeight as String] as? NSNumber,
        w.intValue > 0, h.intValue > 0
      else { throw Failure("invalid_image_metadata") }
      let swap = ((props[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1) >= 5
      let local = try embeddedDate(props) ?? photo.taken.map(localDay)
      return Input(
        id: photo.id, url: photo.url, date: local, width: swap ? h.doubleValue : w.doubleValue,
        height: swap ? w.doubleValue : h.doubleValue)
    }
    func decode(_ data: Data, _ maxSize: Int) throws -> CGImage {
      guard let src = CGImageSourceCreateWithData(data as CFData, nil),
        let img = CGImageSourceCreateThumbnailAtIndex(
          src, 0,
          [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxSize,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
          ] as CFDictionary)
      else { throw Failure("image_decode_failed") }
      return img
    }
    func png(_ img: CGImage) throws -> Data {
      let buffer = NSMutableData()
      guard let dest = CGImageDestinationCreateWithData(buffer, "public.png" as CFString, 1, nil) else {
        throw Failure("png_destination_failed")
      }
      CGImageDestinationAddImage(dest, img, nil)
      guard CGImageDestinationFinalize(dest) else { throw Failure("png_encode_failed") }
      return buffer as Data
    }

    func embeddedDate(_ props: [String: Any]) -> String? {
      let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
      let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
      for v in [
        exif[kCGImagePropertyExifDateTimeOriginal as String],
        exif[kCGImagePropertyExifDateTimeDigitized as String], tiff[kCGImagePropertyTIFFDateTime as String],
      ] {
        if let s = v as? String, s.count >= 10 {
          let d = String(s.prefix(10)).replacingOccurrences(of: ":", with: "-")
          if validDate(d) { return d }
        }
      }
      return nil
    }
    func validDate(_ s: String) -> Bool {
      let f = DateFormatter()
      f.calendar = Calendar(identifier: .gregorian)
      f.locale = Locale(identifier: "en_US_POSIX")
      f.timeZone = TimeZone(secondsFromGMT: 0)
      f.dateFormat = "yyyy-MM-dd"
      f.isLenient = false
      return f.date(from: s).map { f.string(from: $0) == s } ?? false
    }

    func bitmap(_ w: Int, _ h: Int) throws -> CGContext {
      guard w > 0, h > 0, w <= 3000, h <= 3000,
        let ctx = CGContext(
          data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: rgb,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), ctx.data != nil
      else { throw Failure("almanac_bitmap_allocation_failed") }
      return ctx
    }
    func latin(_ size: Double) -> CTFont { CTFontCreateWithFontDescriptor(latinFace, size, nil) }
    func chinese(_ size: Double) -> CTFont { CTFontCreateWithFontDescriptor(chineseFace, size, nil) }

    func line(_ text: String, _ size: Double, _ zh: Bool) -> CTLine {
      CTLineCreateWithAttributedString(
        NSAttributedString(
          string: text,
          attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): zh ? chinese(size) : latin(size),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): red,
          ]))
    }
    @discardableResult func text(
      _ c: CGContext, _ str: String, _ box: CGRect, _ size: Double, _ zh: Bool = true
    ) -> Double {
      var actual = size
      var l = line(str, size, zh)
      var width = CTLineGetTypographicBounds(l, nil, nil, nil)
      while width > box.width && actual > 40 {
        actual -= 1
        l = line(str, actual, zh)
        width = CTLineGetTypographicBounds(l, nil, nil, nil)
      }
      var asc: CGFloat = 0
      var desc: CGFloat = 0
      _ = CTLineGetTypographicBounds(l, &asc, &desc, nil)
      c.saveGState()
      c.translateBy(x: box.midX - CGFloat(width) / 2, y: box.midY + (asc - desc) / 2)
      c.scaleBy(x: 1, y: -1)
      c.textPosition = .zero
      CTLineDraw(l, c)
      c.restoreGState()
      return actual
    }
    func caption(_ input: String) -> String {
      let cleaned = input.components(separatedBy: .newlines).joined()
      if cleaned.count <= 24 { return cleaned }
      let sentence = cleaned.components(separatedBy: CharacterSet(charactersIn: "。！？；")).first ?? cleaned
      if sentence.count <= 24 { return sentence }
      return String(sentence.prefix(22)) + "…"
    }

    func metrics(_ img: CGImage) throws -> (Double, Double) {
      let c = try bitmap(64, 64)
      c.draw(img, in: CGRect(x: 0, y: 0, width: 64, height: 64))
      let p = c.data!.assumingMemoryBound(to: UInt8.self)
      var sum = 0.0
      var edge = 0.0
      for y in 0..<64 {
        for x in 0..<64 {
          let i = (y * 64 + x) * 4
          let l = 0.2126 * Double(p[i]) + 0.7152 * Double(p[i + 1]) + 0.0722 * Double(p[i + 2])
          sum += l
          if x > 0 {
            edge += abs(l - (0.2126 * Double(p[i - 4]) + 0.7152 * Double(p[i - 3]) + 0.0722 * Double(p[i - 2])))
          }
        }
      }
      return (sum / 4096 / 255, edge / 4096 / 255)
    }

    func drawPhoto(_ c: CGContext, _ img: CGImage, _ s: Slot) {
      c.saveGState()
      c.translateBy(x: s.x, y: s.y)
      c.rotate(by: s.angle * .pi / 180)
      let rect = CGRect(x: 0, y: 0, width: s.w, height: s.h)
      c.setFillColor(CGColor(gray: 1, alpha: 1))
      c.fill(rect.insetBy(dx: -12, dy: -12))
      c.saveGState()
      c.clip(to: rect)
      let scale = max(s.w / Double(img.width), s.h / Double(img.height))
      let w = Double(img.width) * scale
      let h = Double(img.height) * scale
      c.translateBy(x: (s.w - w) / 2, y: (s.h - h) / 2 + h)
      c.scaleBy(x: 1, y: -1)
      c.interpolationQuality = .high
      c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
      c.restoreGState()
      c.restoreGState()
    }
    func render(
      _ date: String, _ plan: Plan, _ images: [String: CGImage], _ cap: String, _ good: String, _ bad: String
    ) throws -> CGImage {
      let c = try bitmap(1800, 2400)
      c.translateBy(x: 0, y: 2400)
      c.scaleBy(x: 1, y: -1)
      c.setFillColor(CGColor(gray: 1, alpha: 1))
      c.fill(CGRect(x: 0, y: 0, width: 1800, height: 2400))
      c.setFillColor(red)
      c.fill(CGRect(x: 0, y: 0, width: 1800, height: 120))
      let nums = date.split(separator: "-").compactMap { Int($0) }
      guard nums.count == 3, validDate(date) else { throw Failure("invalid_almanac_date") }
      let month = nums[1]
      let day = nums[2]
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = TimeZone(secondsFromGMT: 0)!
      guard let dt = calendar.date(from: DateComponents(year: nums[0], month: month, day: day)) else {
        throw Failure("invalid_almanac_day")
      }
      let weekday = calendar.component(.weekday, from: dt)
      let months = [
        "JANUARY", "FEBRUARY", "MARCH", "APRIL", "MAY", "JUNE", "JULY", "AUGUST", "SEPTEMBER", "OCTOBER",
        "NOVEMBER", "DECEMBER",
      ]
      let cnMonths = ["一月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "十一月", "十二月"]
      let weeks = ["SUNDAY", "MONDAY", "TUESDAY", "WEDNESDAY", "THURSDAY", "FRIDAY", "SATURDAY"]
      let cnWeeks = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"]
      text(c, String(nums[0]), CGRect(x: 68, y: 160, width: 330, height: 210), 130, false)
      text(c, months[month - 1], CGRect(x: 488, y: 160, width: 824, height: 210), 140, false)
      text(c, cnMonths[month - 1], CGRect(x: 1402, y: 160, width: 330, height: 210), 100)
      text(c, String(day), CGRect(x: 320, y: 390, width: 1160, height: 1100), 990, false)
      text(c, weeks[weekday - 1], CGRect(x: 410, y: 1540, width: 960, height: 230), 220, false)
      text(c, cnWeeks[weekday - 1], CGRect(x: 410, y: 1782, width: 960, height: 198), 180)
      for (column, chars) in [Array("宜" + good), Array("忌" + bad)].enumerated() {
        for (i, ch) in chars.enumerated() {
          text(c, String(ch), CGRect(x: 1430 + 170 * column, y: 555 + i * 123, width: 140, height: 123), 112)
        }
      }
      text(c, caption(cap), CGRect(x: 110, y: 2180, width: 1580, height: 120), 68)
      let order = plan.slots.count == 6 ? [4, 3, 1, 2, 5, 6] : plan.slots.map { $0.id }
      for id in order {
        if let j = plan.slots.firstIndex(where: { $0.id == id }), let img = images[plan.photos[j].id] {
          drawPhoto(c, img, plan.slots[j])
        }
      }
      c.setStrokeColor(red)
      c.setLineWidth(4)
      c.addPath(
        CGPath(
          roundedRect: CGRect(x: 70, y: 2132, width: 1660, height: 206), cornerWidth: 16, cornerHeight: 16,
          transform: nil))
      c.strokePath()
      guard let image = c.makeImage() else { throw Failure("almanac_composition_failed") }
      return image
    }

    struct Evidence {
      let id: String
      var person: Bool? = nil
      var category: String? = nil
      var labels: [[String: Any]] = []
      var feature: VNFeaturePrintObservation? = nil
      var hash: UInt64 = 0
      var meanRGB: [Double] = []
      var faces: [CGRect] = []
      var holdReasons: [String] = []
      var televisionConfidence: Double = 0
      var border: [Double] = []
    }
    func grayHash(_ img: CGImage) throws -> UInt64 {
      let c = try bitmap(9, 8)
      c.draw(img, in: CGRect(x: 0, y: 0, width: 9, height: 8))
      let p = c.data!.assumingMemoryBound(to: UInt8.self)
      var hash: UInt64 = 0
      func lum(_ i: Int) -> Double {
        0.2126 * Double(p[i * 4]) + 0.7152 * Double(p[i * 4 + 1]) + 0.0722 * Double(p[i * 4 + 2])
      }
      for y in 0..<8 { for x in 0..<8 { if lum(y * 9 + x) > lum(y * 9 + x + 1) { hash |= 1 << (y * 8 + x) } } }
      return hash
    }
    func analyze(_ id: String, _ img: CGImage) throws -> Evidence {
      var e = Evidence(id: id)
      e.hash = try grayHash(img)

      let c = try bitmap(32, 32)
      c.draw(img, in: CGRect(x: 0, y: 0, width: 32, height: 32))
      let px = c.data!.assumingMemoryBound(to: UInt8.self)
      e.meanRGB = (0..<3).map { k in (0..<1024).reduce(0.0) { $0 + Double(px[$1 * 4 + k]) } / 1024 / 255 }
      for y in 0..<32 {
        for x in 0..<32 where x < 6 || x >= 26 || y < 6 || y >= 26 {
          for k in 0..<3 { e.border.append(Double(px[(y * 32 + x) * 4 + k]) / 255) }
        }
      }
      let face = VNDetectFaceRectanglesRequest()
      let human = VNDetectHumanRectanglesRequest()
      let classify = VNClassifyImageRequest()
      let feature = VNGenerateImageFeaturePrintRequest()
      guard
        VNGenerateImageFeaturePrintRequest.supportedRevisions.contains(
          VNGenerateImageFeaturePrintRequestRevision2)
      else { throw Failure("vision_revision_unavailable") }
      feature.revision = VNGenerateImageFeaturePrintRequestRevision2
      for request: VNRequest in [face, human, classify, feature] {
        try Task.checkCancellation()
        try VNImageRequestHandler(cgImage: img, options: [:]).perform([request])
      }
      guard let faces = face.results, human.results != nil, let classes = classify.results, !classes.isEmpty,
        let featurePrint = feature.results?.first
      else { throw Failure("vision_results_missing") }
      e.faces = faces.map { $0.boundingBox }
      e.feature = featurePrint
      let labels = classes
      e.labels = labels.prefix(8).map { ["label": $0.identifier, "confidence": Double($0.confidence)] }
      func confidence(_ name: String) -> Float { labels.first { $0.identifier == name }?.confidence ?? 0 }
      e.televisionConfidence = Double(confidence("television"))
      if confidence("document") > 0.4 && confidence("printed_page") > 0.25 {
        e.holdReasons.append("possible-information-document-review")
      }
      if confidence("document") > 0.6 && confidence("screenshot") > 0.6 {
        e.holdReasons.append("possible-screenshot-review")
      }
      let personRects = (human.results ?? []).filter {
        Double($0.boundingBox.width * $0.boundingBox.height) > 0.08 && $0.confidence > 0.4
      }
      if !faces.isEmpty || !personRects.isEmpty || confidence("people") > 0.35 {
        e.person = true
        e.category = "people"
      } else {
        let groups: [(String, [String])] = [
          (
            "food",
            [
              "food", "dessert", "cake", "drink", "beverage", "meal", "bread", "cuisine", "fruit", "coffee",
              "vegetable",
            ]
          ), ("animals", ["cat", "dog", "animal", "bird", "pet", "fish", "insect"]),
          (
            "nature",
            [
              "flower", "plant", "tree", "landscape", "sky", "mountain", "forest", "water", "sunset", "nature",
              "garden",
            ]
          ),
          (
            "objects",
            [
              "furniture", "table", "toy", "clothing", "shoe", "bag", "building", "interior", "vehicle", "car",
              "architecture", "book", "product", "electronic", "decoration", "art", "game", "recreation",
            ]
          ),
        ]
        for (cat, words) in groups {
          if labels.prefix(12).contains(where: { l in
            l.confidence > 0.2 && words.contains(where: { l.identifier.lowercased().contains($0) })
          }) {
            e.person = false
            e.category = cat
            break
          }
        }
      }
      return e
    }
    struct PairEvidence {
      let a: String
      let b: String
      let distance: Float?
      let hamming: Int
      let rgbDistance: Double
      let exact: Bool
      let near: Bool
      var borderDistance: Double = 1
      var repeatedScreen: Bool = false
    }
    func compare(_ a: Evidence, _ b: Evidence) -> PairEvidence {
      var distance: Float? = nil
      if let af = a.feature, let bf = b.feature {
        var d: Float = 0
        if (try? af.computeDistance(&d, to: bf)) != nil { distance = d }
      }
      let h = (a.hash ^ b.hash).nonzeroBitCount
      let delta = zip(a.meanRGB, b.meanRGB).map { abs($0 - $1) }.reduce(0, +) / 3
      let exact = a.id == b.id
      // Revision-2 feature distance is an experimental threshold, logged for visual calibration.
      let repeatedPortrait =
        a.person == true && b.person == true
        && (distance.map { Double($0) < rules.portraitFeatureDistance } ?? false)
        && delta < rules.portraitRGBDistance
      let repeatedElectronics =
        a.labels.contains { ($0["label"] as? String) == "computer" }
        && b.labels.contains { ($0["label"] as? String) == "computer" }
        && (distance.map { Double($0) < rules.electronicsFeatureDistance } ?? false) && delta < 0.10
      let border =
        a.border.count == b.border.count && !a.border.isEmpty
        ? zip(a.border, b.border).map { abs($0 - $1) }.reduce(0, +) / Double(a.border.count) : 1
      let screen =
        a.televisionConfidence > 0.04 && b.televisionConfidence > 0.04 && border < 0.17
        && (distance.map { $0 < 0.9 } ?? false)
      let near =
        exact || (distance.map { Double($0) < rules.nearFeatureDistance } ?? false) || repeatedPortrait
        || repeatedElectronics || screen
      return PairEvidence(
        a: a.id, b: b.id, distance: distance, hamming: h, rgbDistance: delta, exact: exact, near: near,
        borderDistance: border, repeatedScreen: screen)
    }

    func recognize(_ input: Input, _ img: CGImage, _ cfg: Config) throws -> Evidence {
      var e = try analyze(input.id, img)
      try Task.checkCancellation()
      let ocr = VNRecognizeTextRequest()
      ocr.recognitionLevel = .accurate
      ocr.usesLanguageCorrection = false
      try VNImageRequestHandler(cgImage: img, options: [:]).perform([ocr])
      guard let observations = ocr.results else { throw Failure("ocr_results_missing") }
      let coverage = observations.reduce(0.0) { $0 + Double($1.boundingBox.width * $1.boundingBox.height) }
      let sensitive = observations.compactMap { $0.topCandidates(1).first?.string }.contains { s in
        s.range(of: "身份证|银行卡|护照|病历|诊断|余额|身份证号|\\b[0-9]{17}[0-9Xx]\\b", options: .regularExpression) != nil
      }
      if sensitive || coverage > cfg.maximumOCRCoverage {
        e.holdReasons.append("possible-sensitive-or-text-dominant-image")
      }
      if e.person == nil || e.category == nil { e.holdReasons.append("unknown-content-evidence") }
      return e
    }

    func tick() throws {
      selectionWork += 1
      if selectionWork & 255 == 1 { try Task.checkCancellation() }
      guard selectionWork <= cfg.searchWorkLimit else { throw Failure("almanac_selection_budget_exceeded") }
    }

    struct DiversePlan {
      let plan: Plan
      let categories: Int
    }
    func safeCrop(_ p: Photo, _ s: Slot, _ e: Evidence) -> Bool {
      let source = p.width / p.height
      let target = s.w / s.h
      let crop: CGRect
      if source > target {
        let w = target / source
        crop = CGRect(x: (1 - w) / 2, y: 0, width: w, height: 1)
      } else {
        let h = source / target
        crop = CGRect(x: 0, y: (1 - h) / 2, width: 1, height: h)
      }
      return e.faces.allSatisfy { face in crop.insetBy(dx: -0.005, dy: -0.005).contains(face) }
    }
    func safeAssignment(_ selected: [Photo], _ slots: [Slot], _ evidence: [String: Evidence]) throws -> Plan? {
      var best: Plan? = nil
      func visit(_ mapped: [Photo], _ used: Set<String>, _ fitSum: Double) throws {
        try tick()
        let j = mapped.count
        if j == slots.count {
          let p = Plan(
            photos: mapped, slots: slots, fit: fitSum, quality: mapped.map { $0.quality }.reduce(0, +))
          if better(p, best) { best = p }
          return
        }
        for p in selected where !used.contains(p.id) && safeCrop(p, slots[j], evidence[p.id]!) {
          var next = used
          next.insert(p.id)
          try visit(mapped + [p], next, fitSum + fit(p, slots[j]))
        }
      }
      try visit([], [], 0)
      return best
    }
    func diversePlan(
      _ pool: [Photo], _ evidence: [String: Evidence], _ pairs: [PairEvidence], cap: Int = 6, seed: UInt64 = 17
    ) throws -> DiversePlan? {
      let conflicts = Set(pairs.filter { $0.near }.map { [$0.a, $0.b].sorted().joined(separator: "|") })
      let sorted = pool.sorted { $0.id < $1.id }
      for n in stride(from: min(cap, pool.count), through: 1, by: -1) {
        let slots = layout(n, seed)
        var best: DiversePlan? = nil
        func visit(_ start: Int, _ chosen: [Photo]) throws {
          try tick()
          if chosen.count == n {
            let es = chosen.map { evidence[$0.id]! }
            let people = es.filter { $0.person == true }.count
            let nonPeople = es.filter { $0.person == false }.count
            // Product direction: avoid portrait concentration, rather than fill six with similar people.
            if n > 1 && (people > min(rules.maxPeoplePerGroup, (n + 1) / 2) || nonPeople == 0) { return }
            if es.filter({ $0.televisionConfidence > 0.10 }).count > rules.maxScreenScenePerGroup { return }
            guard let p = try safeAssignment(chosen, slots, evidence) else { return }
            let cat = Set(es.compactMap { $0.category }).count
            let candidate = DiversePlan(plan: p, categories: cat)
            if best == nil || cat > best!.categories || (cat == best!.categories && better(p, best!.plan)) {
              best = candidate
            }
            return
          }
          guard start < sorted.count, sorted.count - start >= n - chosen.count else { return }
          for i in start..<sorted.count {
            let next = sorted[i]
            if chosen.contains(where: { conflicts.contains([$0.id, next.id].sorted().joined(separator: "|")) })
            {
              continue
            }
            try visit(i + 1, chosen + [next])
          }
        }
        try visit(0, [])
        if let b = best { return b }
      }
      return nil
    }

    func selectYear(_ photos: [Photo], _ evidence: [String: Evidence], _ pairs: [PairEvidence], _ seed: UInt64)
      throws -> (String, Plan)?
    {
      let groups = Dictionary(grouping: photos, by: { $0.date })
      var best: (String, Plan)?
      for day in groups.keys.sorted() {
        guard let candidate = try diversePlan(groups[day]!, evidence, pairs, seed: seed) else { continue }
        let p = candidate.plan
        guard let b = best else {
          best = (day, p)
          continue
        }
        let full = p.photos.count == 6
        let bfull = b.1.photos.count == 6
        let f = p.fit / Double(p.photos.count)
        let bf = b.1.fit / Double(b.1.photos.count)
        let q = p.quality / Double(p.photos.count)
        let bq = b.1.quality / Double(b.1.photos.count)
        if (full && !bfull) || (full == bfull && (f > bf + 1e-8 || (abs(f - bf) < 1e-8 && q > bq + 1e-8))) {
          best = (day, p)
        }
      }
      return best
    }

    func paperTone(_ img: CGImage) throws -> CGImage {
      let c = try bitmap(img.width, img.height)
      c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
      let bytes = c.data!.assumingMemoryBound(to: UInt8.self)
      let n = img.width * img.height
      var hist = [Int](repeating: 0, count: 256)
      var luminance = [Float](repeating: 0, count: n)
      for i in 0..<n {
        let y =
          0.2126 * Float(bytes[i * 4]) + 0.7152 * Float(bytes[i * 4 + 1]) + 0.0722 * Float(bytes[i * 4 + 2])
        luminance[i] = y / 255
        hist[min(255, Int(y))] += 1
      }
      func percentile(_ fraction: Double) -> Double {
        var sum = 0
        for i in 0..<256 {
          sum += hist[i]
          if Double(sum) >= Double(n) * fraction { return Double(i) / 255 }
        }
        return 1
      }
      // Conservative preconditioning for an unknown reflective panel: no palette mapping/dithering.
      let black = min(0.055, percentile(0.01))
      let white = max(0.90, percentile(0.99))
      for y in 0..<img.height {
        if y & 31 == 0 { try Task.checkCancellation() }
        for x in 0..<img.width {
          let i = y * img.width + x
          let old = Double(luminance[i])
          var neighbor = old
          if x > 0 && x < img.width - 1 && y > 0 && y < img.height - 1 {
            neighbor =
              Double(luminance[i - 1] + luminance[i + 1] + luminance[i - img.width] + luminance[i + img.width])
              / 4
          }
          let detail = max(-0.025, min(0.025, (old - neighbor) * rules.detailAmount))
          let normalized = max(0, min(1, (old - black) / max(white - black, 0.75)))
          let mapped = max(0, min(1, (pow(normalized, rules.gamma) - 0.5) * rules.contrast + 0.5 + detail))
          let saturation = rules.saturation
          for k in 0..<3 {
            let chroma = Double(bytes[i * 4 + k]) / 255 - old
            // Scale chroma softly near white/black to avoid clipped bright colors.
            let headroom = min(1, min(mapped, 1 - mapped) / max(0.02, min(old, 1 - old)))
            let v = max(0, min(1, mapped + chroma * saturation * headroom))
            bytes[i * 4 + k] = UInt8((v * 255).rounded())
          }
        }
      }
      guard let output = c.makeImage() else { throw Failure("paper_tone_failed") }
      return output
    }

    // Keep both PNG readbacks from the delivery, but hold the intermediate
    // image only for the duration of a single photo. No files are written.
    func layer(_ photo: DailyAlbumPhoto, slot: Slot) throws -> CGImage {
      let encoded = try autoreleasepool {
        let original = try decode(original(photo), cfg.processingMaxDimension)
        return try png(paperTone(original))
      }
      try Task.checkCancellation()
      let readTone = try decode(encoded, cfg.processingMaxDimension)
      let w = Int(slot.w.rounded())
      let h = Int(slot.h.rounded())
      let c = try bitmap(w, h)
      let scale = max(Double(w) / Double(readTone.width), Double(h) / Double(readTone.height))
      let cw = Double(readTone.width) * scale
      let ch = Double(readTone.height) * scale
      c.interpolationQuality = .high
      c.draw(readTone, in: CGRect(x: (Double(w) - cw) / 2, y: (Double(h) - ch) / 2, width: cw, height: ch))
      guard let slotImage = c.makeImage() else { throw Failure("almanac_layer_failed") }
      return try decode(png(slotImage), cfg.processingMaxDimension)
    }

    func run(
      _ photos: [DailyAlbumPhoto], date: Date, seed: UInt64,
      progress: @escaping @Sendable (String) -> Void
    ) throws -> DailyAlbumResult {
      let reference = try localDay(date)
      let year = reference.prefix(4)
      let md = reference.suffix(5)
      var inputs = [String: DailyAlbumPhoto]()
      var matching = [Input]()
      var known = 0
      progress("正在查找往年同日的照片…")
      for photo in photos {
        try Task.checkCancellation()
        if inputs[photo.id] != nil { continue }
        inputs[photo.id] = photo
        let input = try autoreleasepool { try metadata(photo) }
        guard let day = input.date else { continue }
        known += 1
        if day.prefix(4) < year && day.hasSuffix(md) { matching.append(input) }
      }

      var evidence = [String: Evidence]()
      var pool = [Photo]()
      for (index, input) in matching.enumerated() {
        try Task.checkCancellation()
        progress("正在分析往年照片（\(index+1)/\(matching.count)）…")
        try autoreleasepool {
          guard let source = inputs[input.id], let day = input.date else {
            throw Failure("almanac_source_missing")
          }
          let image = try decode(original(source), cfg.previewMaxDimension)
          let stats = try metrics(image)
          var e = try recognize(input, image, cfg)
          if stats.0 < cfg.minimumQualityMean || stats.0 > cfg.maximumQualityMean {
            e.holdReasons.append("exposure-outside-admission-range")
          }
          guard e.holdReasons.isEmpty else { return }
          let quality = stats.1 * 0.7 + (1 - abs(stats.0 - 0.55)) * 0.3
          evidence[input.id] = e
          pool.append(
            Photo(id: input.id, date: day, width: input.width, height: input.height, quality: quality))
        }
      }

      var pairs = [PairEvidence]()
      for i in pool.indices {
        try Task.checkCancellation()
        for j in pool.indices where j > i && pool[i].date == pool[j].date {
          let pair = compare(evidence[pool[i].id]!, evidence[pool[j].id]!)
          guard let distance = pair.distance, distance.isFinite else {
            throw Failure("vision_feature_distance_failed")
          }
          if pair.near { pairs.append(pair) }
        }
      }
      let chosen = try selectYear(pool, evidence, pairs, seed)
      if !matching.isEmpty && chosen == nil { throw Failure("no_confirmed_same_day_photos") }
      let plan = chosen?.1 ?? Plan(photos: [], slots: [], fit: 0, quality: 0)
      progress("正在合成那年今日老黄历…")
      var images = [String: CGImage]()
      for (index, photo) in plan.photos.enumerated() {
        try Task.checkCancellation()
        guard let input = inputs[photo.id] else { throw Failure("almanac_selected_input_missing") }
        images[photo.id] = try autoreleasepool { try layer(input, slot: plan.slots[index]) }
      }
      try Task.checkCancellation()
      guard images.count == plan.photos.count else { throw Failure("almanac_missing_slot") }
      let cap = plan.photos.isEmpty ? "今天还没有找到往年同日的照片。" : cfg.caption
      let bytes = try autoreleasepool {
        try png(render(chosen?.0 ?? reference, plan, images, cap, cfg.auspicious, cfg.inauspicious))
      }
      let count = plan.photos.count
      let report: [String: Any] = [
        "status": count == 6 ? "standard" : count == 0 ? "empty" : "partial",
        "candidateCount": inputs.count, "knownDateCount": known, "unknownDateCount": inputs.count - known,
        "sameDayPastYearCount": matching.count, "admittedCount": pool.count, "selectedCount": count,
        "visionRequestCount": matching.count * 5, "slots": plan.slots.map { $0.id },
      ]
      try Task.checkCancellation()
      return DailyAlbumResult(
        png: bytes, ids: plan.photos.map { $0.id },
        report: try JSONSerialization.data(withJSONObject: report, options: .sortedKeys))
    }
  }
}
