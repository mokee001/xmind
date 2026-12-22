// Travel Diary 1.0.0. Source rules, lens ordering, and layout come from the delivered archive.
// Boundary data: geoBoundaries / William & Mary geoLab, CHN ADM1 (2019).
import CoreGraphics
import CoreLocation
import CoreText
import CryptoKit
import Foundation
import ImageIO
import Vision

enum TravelJournalTemplate {
  struct RunFailure: Error {
    let code: String
    let detail: String
  }

  static func render(
    photos: [DailyAlbumPhoto],
    assets: [String: Data],
    date: Date,
    seed: UInt64,
    progress: @escaping @Sendable (String) -> Void,
    allowAppleLookup: Bool = false
  ) async throws -> DailyAlbumResult {
    guard #available(iOS 18.0, macOS 15.0, *) else {
      try fail("E_OS", "Image aesthetics requires iOS 18")
    }
    try Task.checkCancellation()
    let (config, boundaries) = try readAssets(assets)
    let slots = try makeLayout(config, seed: seed)
    let audit = Audit()
    let day = DateFormatter()
    day.locale = Locale(identifier: "en_US_POSIX")
    day.calendar = Calendar(identifier: .gregorian)
    day.dateFormat = "yyyy-MM-dd"
    day.timeZone = .current

    var pool = [Photo]()
    var seen = Set<String>()
    var exclusions = [String: Int]()
    for (index, photo) in photos.enumerated() {
      try Task.checkCancellation()
      progress("正在分析旅行照片（\(index + 1)/\(photos.count)）…")
      try autoreleasepool {
        let original = try metadata(photo, day: day)
        guard seen.insert(original.id).inserted else {
          exclusions["exact_duplicate_original_sha256", default: 0] += 1
          return
        }
        let result = try analyze(original, config: config, audit: audit)
        if result.state == "eligible" {
          pool.append(result)
        } else {
          exclusions[result.reason, default: 0] += 1
        }
      }
    }

    let eligible = pool.count
    pool.sort { $0.id < $1.id }
    try clusterDuplicates(&pool, distance: config.integer("nearDuplicateHamming"))
    var failures = 0
    while true {
      try Task.checkCancellation()
      progress("正在为旅行日记选片…")
      let (plan, hidden) = try selectAndAssign(pool, slots, config: config)
      if plan.photos.isEmpty && failures > 0 {
        try fail("E_PROCESSING", "All feasible candidates failed processing")
      }
      let products: [Product]
      do {
        if !plan.photos.isEmpty { progress("正在裁切并复核旅行照片…") }
        products = try process(plan, config: config, audit: audit)
      } catch let review as RunFailure where review.code == "E_CROP_REVIEW" {
        guard let index = pool.firstIndex(where: { $0.id == review.detail }) else { throw review }
        pool.remove(at: index)
        failures += 1
        continue
      }
      let (title, tier) = try await resolveTitle(
        plan, boundaries: boundaries, language: config.language,
        allowAppleGeocoding: allowAppleLookup)
      try Task.checkCancellation()
      progress("正在合成旅行日记…")
      let profile = fontProfile(plan, tier: tier, language: config.language)
      let poster = try autoreleasepool {
        try composite(products, title: title, titleTier: tier, profile: profile, config: config)
      }
      try Task.checkCancellation()
      let report: [String: Any] = [
        "status": products.isEmpty ? "background" : products.count == 10 ? "standard" : "fallback",
        "candidateCount": photos.count,
        "eligibleCount": eligible,
        "excludedCount": exclusions.values.reduce(0, +),
        "selectedCount": products.count,
        "slots": products.map { $0.slot.id },
        "hiddenSlots": hidden,
        "processingFailures": failures,
        "visionRequests": audit.calls,
        "titleTier": tier,
      ]
      return DailyAlbumResult(
        png: poster, ids: products.map { $0.photo.id },
        report: try JSONSerialization.data(withJSONObject: report, options: .sortedKeys))
    }
  }

  // Only the three runtime inputs are read; the archived design provenance isn't a dependency.
  private static func readAssets(_ assets: [String: Data]) throws -> (Settings, [String: Any]) {
    func read(_ name: String, _ expected: String) throws -> [String: Any] {
      guard let data = assets[name], sha(data) == expected,
        let value = try JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { try fail("E_CONFIG", "Missing or damaged template asset") }
      return value
    }
    var raw = try read(
      "config.json", "50453f63eaa346b7cded5989cd4c9a4ce71475086d10aed2f874d0050f1311b4")
    raw["fixedDesign"] = try read(
      "fixed-design.json", "bb768b12f7151b406ae4ba3fcd55558f8b38bf4f6e14786d580b715253f6f8b1")
    let boundaries = try read(
      "municipalities.json", "dfd945b49db71789863ba4d444c61b1b0039cf7b2ca04f629a694dcb9a02b173")
    return (try validatedSettings(raw), boundaries)
  }
}

extension TravelJournalTemplate {
  fileprivate static func fail(_ code: String, _ detail: String) throws -> Never {
    throw RunFailure(code: code, detail: detail)
  }
  fileprivate static func sha(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
  fileprivate static var rgb: CGColorSpace { CGColorSpace(name: CGColorSpace.sRGB)! }
  fileprivate static func bitmap(_ w: Int, _ h: Int) throws -> CGContext {
    guard w > 0, h > 0,
      let c = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: rgb,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { try fail("E_IMAGE_BUFFER", "Cannot allocate image buffer") }
    return c
  }
  fileprivate static func loadImage(_ url: URL, max: Int) throws -> CGImage {
    guard let s = CGImageSourceCreateWithURL(url as CFURL, nil),
      let im = CGImageSourceCreateThumbnailAtIndex(
        s, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: max,
        ] as CFDictionary)
    else { try fail("E_DECODE", "Cannot decode input photo") }
    return im
  }

  fileprivate static func png(_ image: CGImage) throws -> Data {
    let bytes = NSMutableData()
    guard
      let d = CGImageDestinationCreateWithData(
        bytes as CFMutableData, "public.png" as CFString, 1, nil)
    else { try fail("E_WRITE", "Cannot create PNG") }
    CGImageDestinationAddImage(d, image, nil)
    guard CGImageDestinationFinalize(d) else { try fail("E_WRITE", "Cannot finish PNG") }
    return bytes as Data
  }
  fileprivate struct Slot {
    var id: Int
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var box: CGRect { CGRect(x: x, y: y - 50, width: w, height: h + 118) }
    var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
  }
  fileprivate struct Settings {
    let raw: [String: Any]
    var language: String { raw["language"] as? String ?? "en" }
    var maxAnalysis: Int { raw["maximumAnalysisDimension"] as! Int }
    var families: [[[Double]]] { raw["families"] as! [[[Double]]] }
    var hideOrder: [Int] { raw["hideOrder"] as! [Int] }
    func number(_ key: String) -> Double { (raw[key] as! NSNumber).doubleValue }
    func integer(_ key: String) -> Int { (raw[key] as! NSNumber).intValue }
  }
  fileprivate static func validatedSettings(_ raw: [String: Any]) throws -> Settings {
    guard raw["format"] as? String == "echoo-travel-portable-v1",
      let families = raw["families"] as? [[[Double]]], families.count == 3,
      families.allSatisfy({
        $0.count == 10
          && $0.allSatisfy {
            $0.count == 4 && $0.allSatisfy { $0.isFinite } && $0[2] > 0 && $0[3] > 0
          }
      }), let order = raw["hideOrder"] as? [Int], order.sorted() == Array(1...10),
      let language = raw["language"] as? String, ["en", "zh"].contains(language),
      let tf = raw["titleFont"] as? String, !tf.isEmpty, let cf = raw["captionFont"] as? String,
      !cf.isEmpty
    else { try fail("E_CONFIG", "Invalid template format, layout, hide order, language or fonts") }
    let limits: [String: ClosedRange<Double>] = [
      "maximumAnalysisDimension": 256...2048, "minimumImageDimension": 1...2048,
      "nearDuplicateHamming": 0...64, "categoryConfidence": 0...1, "cropPreferenceRetention": 0...1,
      "privacyTextAreaLimit": 0...1,
    ]
    for (key, range) in limits {
      guard let number = raw[key] as? NSNumber, number.doubleValue.isFinite,
        range.contains(number.doubleValue)
      else { try fail("E_CONFIG", "Invalid numeric setting: \(key)") }
    }
    guard let design = raw["fixedDesign"] as? [String: Any],
      let color = design["backgroundRGB"] as? [Double], color.count == 3,
      color.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }), design["headerLeft"] is String,
      design["footerEnglish"] is String, design["footerChinese"] is String
    else { try fail("E_CONFIG", "Invalid fixed design material") }
    for key in [
      "headerLeftRect", "headerCountRect", "kickerRect", "titleRect", "dateRect", "footerRect",
    ] {
      guard let r = design[key] as? [Double], r.count == 4, r.allSatisfy({ $0.isFinite }), r[2] > 0,
        r[3] > 0
      else { try fail("E_CONFIG", "Invalid fixed design region: \(key)") }
    }
    guard let profiles = raw["fontProfiles"] as? [String: [String: String]] else {
      try fail("E_CONFIG", "Missing font profiles")
    }
    for language in ["en", "zh"] {
      for kind in ["city", "mountain", "coast", "urban", "nature", "generic"] {
        guard let fonts = profiles[kind + "_" + language], let t = fonts["title"], !t.isEmpty,
          let c = fonts["caption"], !c.isEmpty
        else { try fail("E_CONFIG", "Invalid style font profile") }
      }
    }
    return Settings(raw: raw)
  }
  fileprivate struct Photo {
    let url: URL
    let id: String
    let width: Int
    let height: Int
    var date: String?
    var gps: (Double, Double)?
    var city: String?
    var labels: [String: Double] = [:]
    var faces: [CGRect] = []
    var roi: CGRect?
    var category = "other"
    var duplicate = ""
    var dHash: UInt64 = 0
    var clarity = 0.0
    var exposure = 0.0
    var composition = 0.0
    var state = "pending"
    var reason = ""
    var score: Double { clarity + exposure + composition }
    var event: String { date ?? "unknown-\(id)" }
  }
  fileprivate struct Crop {
    let rect: CGRect
    let retention: Double
    let preferred: Int
  }
  fileprivate static func cropFor(_ photo: Photo, _ slot: Slot, _ config: Settings) -> Crop? {
    let aspect = slot.w / slot.h
    let p = Double(photo.width) / Double(photo.height)
    let w = p > aspect ? aspect / p : 1.0
    let h = p > aspect ? 1.0 : p / aspect
    let required = photo.roi
    if let r = required, r.width > w + 0.0001 || r.height > h + 0.0001 { return nil }
    var x = (1 - w) / 2
    var y = (1 - h) / 2
    if let r = required {
      x = min(max(r.midX - w / 2, max(0, r.maxX - w)), min(r.minX, 1 - w))
      y = min(max(r.midY - h / 2, max(0, r.maxY - h)), min(r.minY, 1 - h))
    }
    let crop = CGRect(x: max(0, min(x, 1 - w)), y: max(0, min(y, 1 - h)), width: w, height: h)
    if let r = required, !crop.insetBy(dx: -0.001, dy: -0.001).contains(r) { return nil }
    let retention = w * h
    return Crop(
      rect: crop, retention: retention,
      preferred: retention >= config.number("cropPreferenceRetention") ? 1 : 0)
  }
  fileprivate struct RandomSeed {
    var state: UInt64
    mutating func next() -> Double {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Double(state >> 32) / 4_294_967_296
    }
    mutating func range(_ lo: Double, _ hi: Double) -> Double { lo + next() * (hi - lo) }
  }
  fileprivate static func makeLayout(_ config: Settings, seed: UInt64) throws -> [Slot] {
    var rng = RandomSeed(state: seed)
    let family = min(Int(rng.next() * 3), 2)
    let hero = CGRect(x: 410, y: 970, width: 980, height: 460)
    for _ in 0..<2000 {
      try Task.checkCancellation()
      var slots = [Slot]()
      for (i, a) in config.families[family].enumerated() {
        slots.append(
          Slot(
            id: i + 1, x: a[0] + rng.range(-32, 32), y: a[1] + rng.range(-35, 35),
            w: a[2] * rng.range(0.94, 1.06), h: a[3] * rng.range(0.94, 1.06)))
      }
      let bounds = CGRect(x: 30, y: 110, width: 1740, height: 2200)
      if slots.allSatisfy({
        bounds.contains($0.box) && !$0.box.insetBy(dx: -16, dy: -16).intersects(hero)
      })
        && slots.indices.allSatisfy({ i in
          slots.indices.filter { $0 > i }.allSatisfy { j in
            !slots[i].box.insetBy(dx: -12, dy: -12).intersects(
              slots[j].box.insetBy(dx: -12, dy: -12))
          }
        })
      {
        return slots
      }
    }
    try fail("E_LAYOUT", "No collision-free random layout after 2000 attempts")
  }

  fileprivate final class Audit {
    private(set) var calls = 0
    func perform(_ request: VNImageBasedRequest, _ image: CGImage, _ stage: String) throws {
      try Task.checkCancellation()
      // Retain the delivered request revisions. Let iOS choose a supported
      // compute device for each Vision stage; the Mac reference uses CPU only.
      #if os(macOS)
      request.usesCPUOnly = true
      #endif
      guard type(of: request).supportedRevisions.contains(request.revision) else {
        try fail("E_VISION_REVISION", stage)
      }
      do {
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        calls += 1
      } catch {
        try fail("E_VISION", stage + "_" + String((error as NSError).code))
      }
      try Task.checkCancellation()
    }
  }

  fileprivate static func metadata(_ input: DailyAlbumPhoto, day: DateFormatter) throws -> Photo {
    let url = input.url
    let id = sha(try Data(contentsOf: url, options: .mappedIfSafe))
    guard id == input.id else { try fail("E_INPUT", "Source digest mismatch") }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
      let width = props[kCGImagePropertyPixelWidth as String] as? Int,
      let height = props[kCGImagePropertyPixelHeight as String] as? Int
    else { try fail("E_INPUT", "Unreadable image metadata") }
    let orientation = props[kCGImagePropertyOrientation as String] as? Int ?? 1
    var p = Photo(
      url: url, id: id, width: orientation >= 5 ? height : width,
      height: orientation >= 5 ? width : height)
    let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
    let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
    if let date =
      (exif[kCGImagePropertyExifDateTimeOriginal as String]
      ?? tiff[kCGImagePropertyTIFFDateTime as String]) as? String, date.count >= 10
    {
      p.date = String(date.prefix(10)).replacingOccurrences(of: ":", with: "-")
    }
    if let gps = props[kCGImagePropertyGPSDictionary as String] as? [String: Any],
      let lat = gps[kCGImagePropertyGPSLatitude as String] as? Double,
      let lon = gps[kCGImagePropertyGPSLongitude as String] as? Double,
      let lr = gps[kCGImagePropertyGPSLatitudeRef as String] as? String,
      let or = gps[kCGImagePropertyGPSLongitudeRef as String] as? String, lat.isFinite,
      lon.isFinite, lat >= 0, lat <= 90, lon >= 0, lon <= 180, ["N", "S"].contains(lr),
      ["E", "W"].contains(or)
    {
      p.gps = (lr == "S" ? -lat : lat, or == "W" ? -lon : lon)
    }
    // PhotoKit retains date and location for edited assets whose export has no EXIF.
    if p.date == nil, let taken = input.taken { p.date = day.string(from: taken) }
    if p.gps == nil, let lat = input.latitude, let lon = input.longitude,
      (-90...90).contains(lat), (-180...180).contains(lon)
    {
      p.gps = (lat, lon)
    }
    let iptc = props[kCGImagePropertyIPTCDictionary as String] as? [String: Any] ?? [:]
    if let city = iptc[kCGImagePropertyIPTCCity as String] as? String,
      !city.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      p.city = String(city.prefix(60))
    }
    return p
  }
  fileprivate static func imageMetrics(_ image: CGImage) throws -> (Double, Double, Double, UInt64)
  {
    let c = try bitmap(96, 96)
    c.draw(image, in: CGRect(x: 0, y: 0, width: 96, height: 96))
    let data = c.data!.assumingMemoryBound(to: UInt8.self)
    var l = [Double](repeating: 0, count: 96 * 96)
    var clipped = 0
    for i in l.indices {
      let j = i * 4
      l[i] =
        (0.2126 * Double(data[j]) + 0.7152 * Double(data[j + 1]) + 0.0722 * Double(data[j + 2]))
        / 255
      if l[i] < 0.02 || l[i] > 0.98 { clipped += 1 }
    }
    var lap = 0.0
    for y in 1..<95 {
      for x in 1..<95 {
        let i = y * 96 + x
        let v = 4 * l[i] - l[i - 1] - l[i + 1] - l[i - 96] - l[i + 96]
        lap += v * v
      }
    }
    lap /= Double(94 * 94)
    let clarity = 5 * min(1, sqrt(lap / 0.015))
    let exposure = 5 * (1 - Double(clipped) / Double(l.count))
    let small = try bitmap(9, 8)
    small.draw(image, in: CGRect(x: 0, y: 0, width: 9, height: 8))
    let a = small.data!.assumingMemoryBound(to: UInt8.self)
    var hash: UInt64 = 0
    for y in 0..<8 {
      for x in 0..<8 {
        let j = (y * 9 + x) * 4
        let k = j + 4
        let left = Int(a[j]) + Int(a[j + 1]) + Int(a[j + 2])
        let right = Int(a[k]) + Int(a[k + 1]) + Int(a[k + 2])
        hash = (hash << 1) | (left > right ? 1 : 0)
      }
    }
    return (clarity, exposure, lap, hash)
  }
  fileprivate static func category(_ labels: [String: Double], faces: Int, threshold: Double)
    -> String
  {
    if faces > 0 { return "people" }
    let categories: [String: [String]] = [
      "people": ["people", "person", "portrait", "selfie"],
      "food": ["food", "meal", "dish", "drink", "beverage", "dessert", "sandwich", "fruit"],
      "animals": ["animal", "dog", "cat", "bird", "horse", "deer"],
      "architecture": ["building", "architecture", "house", "temple", "castle", "tower", "street"],
      "nature": [
        "mountain", "lake", "river", "forest", "tree", "flower", "landscape", "sky", "ocean",
        "beach",
      ], "objects": ["jewelry", "necklace", "camera", "bicycle", "car", "toy", "art", "sculpture"],
    ]
    var best = ("other", threshold)
    for name in categories.keys.sorted() {
      let score =
        labels.filter { key, _ in
          categories[name]!.contains { word in key == word || key.hasPrefix(word + "_") }
        }.map { $0.value }.max() ?? 0
      if score > best.1 { best = (name, score) }
    }
    return best.0
  }
  @available(iOS 18.0, macOS 15.0, *)
  fileprivate static func analyze(_ original: Photo, config: Settings, audit: Audit) throws -> Photo
  {
    var p = original
    if min(p.width, p.height) < config.integer("minimumImageDimension") {
      p.state = "excluded"
      p.reason = "extremely_small_resolution"
      return p
    }
    let image = try loadImage(p.url, max: config.maxAnalysis)
    let ocr = VNRecognizeTextRequest()
    ocr.recognitionLevel = .accurate
    ocr.recognitionLanguages = ["en-US", "zh-Hans"]
    ocr.usesLanguageCorrection = false
    try audit.perform(ocr, image, "local_privacy_admission")
    let texts = ocr.results ?? []
    let text = texts.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    let area = min(1, texts.reduce(0.0) { $0 + $1.boundingBox.width * $1.boundingBox.height })
    let sensitivePatterns = [
      #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, #"\b1[3-9][0-9]{9}\b"#, #"\b[0-9]{16,19}\b"#,
      #"(?i)passport|password|身份证|身份证号|银行卡|病历|诊断证明|密码|聊天记录"#,
    ]
    let sensitive = sensitivePatterns.contains {
      text.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil
    }

    if sensitive {
      p.state = "excluded"
      p.reason = "local_privacy_text"
      return p
    }
    if area > config.number("privacyTextAreaLimit") {
      p.state = "excluded"
      p.reason = "information_text_dominates"
      return p
    }
    let filename = p.url.lastPathComponent.lowercased()
    if ["screenshot", "屏幕快照", "截屏"].contains(where: filename.contains) {
      p.state = "excluded"
      p.reason = "screenshot_filename_evidence"
      return p
    }
    let cls = VNClassifyImageRequest()
    cls.revision = VNClassifyImageRequestRevision2
    try audit.perform(cls, image, "original_classification")
    guard let labels = cls.results, !labels.isEmpty else {
      try fail("E_VISION_RESULT", "Image classifier returned no evidence")
    }
    p.labels = Dictionary(
      uniqueKeysWithValues: labels.filter { $0.confidence >= 0.02 }.map {
        ($0.identifier, Double($0.confidence))
      })
    let risky = ["nudity", "nude", "pornography", "violence", "gore", "blood"]
    if p.labels.contains(where: { key, value in risky.contains(key) && value >= 0.5 }) {
      p.state = "excluded"
      p.reason = "sensitive_classification"
      return p
    }
    let face = VNDetectFaceRectanglesRequest()
    try audit.perform(face, image, "original_faces")
    p.faces = (face.results ?? []).map { r in
      let b = r.boundingBox
      return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
    }
    let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
    try audit.perform(saliency, image, "original_crop_evidence")
    guard let evidence = saliency.results?.first else {
      try fail("E_VISION_RESULT", "Saliency model returned no observation")
    }
    let objects = (evidence.salientObjects ?? []).map { r in
      let b = r.boundingBox
      return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
    }
    let required = p.faces.isEmpty ? objects : p.faces
    if let first = required.first {
      let union = required.dropFirst().reduce(first) { $0.union($1) }
      p.roi = union.insetBy(dx: -0.012, dy: -0.012).intersection(
        CGRect(x: 0, y: 0, width: 1, height: 1))
    } else {
      p.roi = nil
    }
    let aesthetics = VNCalculateImageAestheticsScoresRequest()
    try audit.perform(aesthetics, image, "original_aesthetics")
    guard let beauty = aesthetics.results?.first else {
      try fail("E_VISION_RESULT", "Aesthetics model returned no score")
    }
    let metrics = try imageMetrics(image)
    p.clarity = metrics.0
    p.exposure = metrics.1
    p.composition = max(0, min(5, (Double(beauty.overallScore) + 1) * 2.5))
    p.dHash = metrics.3

    if beauty.isUtility && area > 0.12 {
      p.state = "excluded"
      p.reason = "utility_image_with_text"
      return p
    }
    if p.exposure < 0.02 && metrics.2 < 0.00001 {
      p.state = "excluded"
      p.reason = "extremely_unusable_exposure"
      return p
    }
    p.category = category(
      p.labels, faces: p.faces.count, threshold: config.number("categoryConfidence"))
    p.state = "eligible"
    p.reason = "local_checks_and_Vision_complete"
    return p
  }
  fileprivate static func clusterDuplicates(_ photos: inout [Photo], distance: Int) throws {
    var parent = Array(photos.indices)
    func root(_ i: Int) -> Int {
      var p = i
      while parent[p] != p { p = parent[p] }
      return p
    }
    for i in photos.indices {
      try Task.checkCancellation()
      for j in photos.indices
      where j > i && photos[i].category == photos[j].category
        && (photos[i].dHash ^ photos[j].dHash).nonzeroBitCount <= distance
      {
        let a = root(i)
        let b = root(j)
        parent[max(a, b)] = min(a, b)
      }
    }
    for i in photos.indices { photos[i].duplicate = photos[root(i)].id }
  }

  fileprivate struct FlowEdge {
    var to: Int
    var reverse: Int
    var capacity: Int
    let cost: Int64
  }
  fileprivate final class MinCostFlow {
    var graph = [[FlowEdge]]()
    func node() -> Int {
      graph.append([])
      return graph.count - 1
    }
    @discardableResult func edge(_ from: Int, _ to: Int, _ cap: Int, _ cost: Int64) -> Int {
      let index = graph[from].count
      let reverse = graph[to].count
      graph[from].append(FlowEdge(to: to, reverse: reverse, capacity: cap, cost: cost))
      graph[to].append(FlowEdge(to: from, reverse: index, capacity: 0, cost: -cost))
      return index
    }
    func solve(_ source: Int, _ sink: Int, _ target: Int) throws -> (Int, Int64) {
      var flow = 0
      var total: Int64 = 0
      while flow < target {
        try Task.checkCancellation()
        let inf = Int64.max / 4
        var distance = [Int64](repeating: inf, count: graph.count)
        var previous = [(Int, Int)](repeating: (-1, -1), count: graph.count)
        var queued = [Bool](repeating: false, count: graph.count)
        distance[source] = 0
        var queue = [source]
        var head = 0
        queued[source] = true
        while head < queue.count {
          let u = queue[head]
          head += 1
          queued[u] = false
          for (i, e) in graph[u].enumerated() where e.capacity > 0 {
            let next = distance[u] + e.cost
            if next < distance[e.to] {
              distance[e.to] = next
              previous[e.to] = (u, i)
              if !queued[e.to] {
                queue.append(e.to)
                queued[e.to] = true
              }
            }
          }
        }
        if previous[sink].0 < 0 { break }
        var v = sink
        while v != source {
          let (u, i) = previous[v]
          let reverse = graph[u][i].reverse
          graph[u][i].capacity -= 1
          graph[v][reverse].capacity += 1
          v = u
        }
        total += distance[sink]
        flow += 1
      }
      return (flow, total)
    }
  }
  fileprivate struct Plan {
    let slots: [Slot]
    let photos: [Photo]
    let crops: [Crop]
    let vector: [Int]
    let anchor: String
  }
  fileprivate static func planFor(
    _ pool: [Photo], _ slots: [Slot], _ anchor: String, _ config: Settings
  ) throws -> Plan? {
    if slots.isEmpty {
      return Plan(slots: [], photos: [], crops: [], vector: [0, 0, 0, 0, 0], anchor: anchor)
    }
    let n = slots.count
    let tieBound = Int64(n * max(pool.count, 1) + 1)
    let wQuality = tieBound + 1
    let qualityBound = Int64(n * 1500) * wQuality + tieBound
    let wSlot = qualityBound + 1
    let slotBound = Int64(n) * wSlot + qualityBound
    let wCategory = slotBound + 1
    let categoryBound = 7 * wCategory + slotBound
    let wDuplicate = categoryBound + 1
    let eventWeight = 45 * wDuplicate + categoryBound + 1
    let net = MinCostFlow()
    let source = net.node()
    let sink = net.node()
    let categories = Set(pool.map { $0.category }).sorted()
    let clusters = Set(pool.map { $0.duplicate }).sorted()
    var catNodes = [String: Int]()
    var clusterNodes = [String: Int]()
    var photoNodes = [Int]()
    var slotNodes = [Int]()
    for category in categories {
      let node = net.node()
      catNodes[category] = node
      net.edge(source, node, 1, -wCategory)
      if n > 1 { net.edge(source, node, n - 1, 0) }
    }
    for cluster in clusters {
      let node = net.node()
      clusterNodes[cluster] = node
      let category = pool.first { $0.duplicate == cluster }!.category
      for k in 0..<n { net.edge(catNodes[category]!, node, 1, Int64(k) * wDuplicate) }
    }
    for (rank, p) in pool.enumerated() {
      let node = net.node()
      photoNodes.append(node)
      let penalty = max(0, 1500 - Int((p.score * 100).rounded()))
      net.edge(
        clusterNodes[p.duplicate]!, node, 1,
        (p.event == anchor ? 0 : eventWeight) + Int64(penalty) * wQuality + Int64(rank))
    }
    for _ in slots {
      let node = net.node()
      slotNodes.append(node)
      net.edge(node, sink, 1, 0)
    }
    var matches = [(Int, Int, Int, Crop)]()
    for (i, p) in pool.enumerated() {
      for (j, s) in slots.enumerated() {
        if let crop = cropFor(p, s, config) {
          let edge = net.edge(photoNodes[i], slotNodes[j], 1, crop.preferred == 1 ? 0 : wSlot)
          matches.append((i, j, edge, crop))
        }
      }
    }
    guard try net.solve(source, sink, n).0 == n else { return nil }
    var assignment = [Int: Int]()
    var crops = [Int: Crop]()
    for (i, j, e, crop) in matches where net.graph[photoNodes[i]][e].capacity == 0 {
      assignment[j] = i
      crops[j] = crop
    }
    guard assignment.count == n else { return nil }
    let chosen = slots.indices.map { pool[assignment[$0]!] }
    let groupCounts = Dictionary(grouping: chosen, by: { $0.duplicate }).values.map { $0.count }
    let vector = [
      chosen.filter { $0.event != anchor }.count, groupCounts.reduce(0) { $0 + $1 * ($1 - 1) / 2 },
      Set(chosen.map { $0.category }).count, slots.indices.reduce(0) { $0 + crops[$1]!.preferred },
      chosen.reduce(0) { $0 + Int(($1.score * 100).rounded()) },
    ]
    return Plan(
      slots: slots, photos: chosen, crops: slots.indices.map { crops[$0]! }, vector: vector,
      anchor: anchor)
  }
  fileprivate static func better(_ a: Plan, _ b: Plan?) -> Bool {
    guard let b = b else { return true }
    for i in 0..<a.vector.count where a.vector[i] != b.vector[i] {
      return i < 2 ? a.vector[i] < b.vector[i] : a.vector[i] > b.vector[i]
    }
    return a.photos.map { $0.id }.lexicographicallyPrecedes(b.photos.map { $0.id })
  }
  fileprivate static func selectAndAssign(
    _ pool: [Photo], _ originalSlots: [Slot], config: Settings
  ) throws -> (Plan, [Int]) {
    var active = originalSlots
    var hidden = [Int]()
    let anchors = Set(pool.map { $0.event }).sorted()
    while !active.isEmpty {
      var best: Plan?
      if active.count <= pool.count {
        // Compare all event anchors. A lower-ranked candidate may unlock a full layout.
        for anchor in anchors {
          try Task.checkCancellation()
          if let plan = try planFor(pool, active, anchor, config), better(plan, best) {
            best = plan
          }
        }
      }
      if let best = best { return (best, hidden) }
      guard let id = config.hideOrder.first(where: { id in active.contains { $0.id == id } }) else {
        try fail("E_CONFIG", "Fallback hide order omits slots")
      }
      active.removeAll { $0.id == id }
      hidden.append(id)
    }
    return (Plan(slots: [], photos: [], crops: [], vector: [0, 0, 0, 0, 0], anchor: ""), hidden)
  }

  fileprivate struct Product {
    let slot: Slot
    let photo: Photo
    let bytes: Data
    let caption: String
    let sha256: String
  }
  fileprivate static func captionFor(_ photo: Photo, _ language: String) -> String {
    let zh = language == "zh"
    if photo.faces.count >= 2 { return zh ? "镜头里的双人片刻" : "Two faces in the frame" }
    if photo.faces.count == 1 { return zh ? "旅途中的人像" : "A portrait along the way" }
    switch photo.category {
    case "food": return zh ? "旅途中的一餐" : "A food stop along the way"
    case "animals": return zh ? "路上遇见的小动物" : "An animal along the route"
    case "architecture": return zh ? "沿途的一处建筑" : "A building along the way"
    case "nature":
      if (photo.labels["mountain"] ?? 0) > 0.18 {
        return zh ? "山间的一段风景" : "Mountains along the way"
      }
      if (photo.labels["sky"] ?? 0) > 0.3 { return zh ? "抬头看见的天空" : "A glimpse of the sky" }
      return zh ? "沿途的一段风景" : "A view along the route"
    case "objects": return zh ? "旅途中的小小细节" : "A small detail from the trip"
    default: return zh ? "沿途的小小片刻" : "A travel fragment"
    }
  }
  fileprivate static func process(_ plan: Plan, config: Settings, audit: Audit) throws -> [Product]
  {
    var products = [Product]()
    for (i, p) in plan.photos.enumerated() {
      try Task.checkCancellation()
      try autoreleasepool {
        guard sha(try Data(contentsOf: p.url, options: .mappedIfSafe)) == p.id else {
          try fail("E_INPUT", "Source changed after scan")
        }
        let s = plan.slots[i]
        let preview = try loadImage(p.url, max: config.maxAnalysis)
        let salient = VNGenerateAttentionBasedSaliencyImageRequest()
        try audit.perform(salient, preview, "selected_processing_saliency")
        guard salient.results?.first != nil else {
          try fail("E_VISION_RESULT", "Selected image has no saliency observation")
        }
        let face = VNDetectFaceRectanglesRequest()
        try audit.perform(face, preview, "selected_processing_faces")
        var fresh = p
        let faces = (face.results ?? []).map { r in
          let b = r.boundingBox
          return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
        }
        let objects = (salient.results!.first!.salientObjects ?? []).map { r in
          let b = r.boundingBox
          return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
        }
        let boxes = faces.isEmpty ? objects : faces
        fresh.roi = boxes.first.map { first in
          boxes.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -0.012, dy: -0.012)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        guard let crop = cropFor(fresh, s, config) else { try fail("E_CROP_REVIEW", p.id) }
        let original = try loadImage(p.url, max: max(p.width, p.height))
        let rect = CGRect(
          x: crop.rect.minX * Double(original.width), y: crop.rect.minY * Double(original.height),
          width: crop.rect.width * Double(original.width),
          height: crop.rect.height * Double(original.height)
        ).integral.intersection(CGRect(x: 0, y: 0, width: original.width, height: original.height))
        guard let cropped = original.cropping(to: rect) else { try fail("E_CROP_REVIEW", p.id) }
        let width = max(1, Int((s.w * 2).rounded()))
        let height = max(1, Int((s.h * 2).rounded()))
        let c = try bitmap(width, height)
        c.interpolationQuality = .high
        c.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = c.makeImage() else {
          try fail("E_IMAGE_BUFFER", "Processed image unavailable")
        }
        let bytes = try png(result)
        let review = VNDetectFaceRectanglesRequest()
        try audit.perform(review, result, "processed_result_review")
        if (review.results?.count ?? 0) < faces.count { try fail("E_CROP_REVIEW", p.id) }
        products.append(
          Product(
            slot: s, photo: p, bytes: bytes, caption: captionFor(p, config.language),
            sha256: sha(bytes)))
      }
    }
    return products
  }
  fileprivate static func pointInRing(_ lon: Double, _ lat: Double, _ ring: [[Double]]) -> Bool {
    var inside = false
    for i in ring.indices {
      let a = ring[i]
      let b = ring[(i + 1) % ring.count]
      if (a[1] > lat) != (b[1] > lat), lon < (b[0] - a[0]) * (lat - a[1]) / (b[1] - a[1]) + a[0] {
        inside.toggle()
      }
    }
    return inside
  }
  fileprivate static func offlineCity(
    _ gps: (Double, Double), boundaries d: [String: Any], language: String
  ) -> String? {
    var matches = [String]()
    for f in d["features"] as! [[String: Any]] {
      let g = f["geometry"] as! [String: Any]
      let properties = f["properties"] as! [String: Any]
      let polygons: [[[[Double]]]] =
        g["type"] as! String == "Polygon"
        ? [g["coordinates"] as! [[[Double]]]] : g["coordinates"] as! [[[[Double]]]]
      for rings in polygons where !rings.isEmpty {
        if pointInRing(gps.1, gps.0, rings[0])
          && !rings.dropFirst().contains(where: { pointInRing(gps.1, gps.0, $0) })
        {
          var minimum = Double.infinity
          for ring in rings {
            for i in ring.indices {
              let a = ring[i]
              let b = ring[(i + 1) % ring.count]
              let sx = 111.32 * cos(gps.0 * .pi / 180)
              let ax = (a[0] - gps.1) * sx
              let ay = (a[1] - gps.0) * 111.32
              let bx = (b[0] - gps.1) * sx
              let by = (b[1] - gps.0) * 111.32
              let dx = bx - ax
              let dy = by - ay
              let den = dx * dx + dy * dy
              let t = den == 0 ? 0 : max(0, min(1, -(ax * dx + ay * dy) / den))
              minimum = min(minimum, hypot(ax + t * dx, ay + t * dy))
            }
          }
          if minimum > 5 {
            let cities = properties["cities"] as! [String]
            matches.append(cities[language == "zh" ? 0 : 1])
          }
        }
      }
    }
    return Set(matches).count == 1 ? matches.first : nil
  }
  fileprivate static func resolveTitle(
    _ plan: Plan, boundaries: [String: Any], language: String, allowAppleGeocoding: Bool
  ) async throws -> (String, String) {
    let zh = language == "zh"
    if plan.photos.isEmpty { return (zh ? "旅行日记" : "Travel Diary", "generic_fallback") }
    var cities = Set<String>()
    var cache = [String: String]()
    for p in plan.photos {
      try Task.checkCancellation()
      if let city = p.city {
        cities.insert(city)
        continue
      }
      guard let gps = p.gps else { continue }
      if let city = offlineCity(gps, boundaries: boundaries, language: language) {
        cities.insert(city)
        continue
      }
      let key = "\(gps.0),\(gps.1)"
      if let city = cache[key] {
        if !city.isEmpty { cities.insert(city) }
        continue
      }
      guard allowAppleGeocoding else { continue }
      let result = try await CityLookup().lookup(gps, chinese: zh)
      cache[key] = result ?? ""
      if let city = result, !city.isEmpty { cities.insert(city) }
    }
    if cities.count > 1 {
      try fail(
        "E_LOCATION_CONFLICT",
        "Selected photos have multiple evidenced cities; cannot silently choose one")
    }
    if let city = cities.first { return (city, "verified_city") }
    let photos = plan.photos
    if photos.contains(where: { ($0.labels["mountain"] ?? 0) >= 0.18 }) {
      return (zh ? "山间漫游" : "Mountain Moments", "location_characteristic")
    }
    if photos.contains(where: {
      ($0.labels["ocean"] ?? 0) >= 0.18 || ($0.labels["beach"] ?? 0) >= 0.18
    }) {
      return (zh ? "海边漫游" : "By the Sea", "location_characteristic")
    }
    if photos.filter({ $0.category == "nature" }).count >= 2 {
      return (zh ? "沿途风景" : "Views Along the Way", "location_characteristic")
    }
    if photos.filter({ $0.category == "architecture" }).count >= 2 {
      return (zh ? "街巷漫步" : "Street Wandering", "location_characteristic")
    }
    return (zh ? "旅行日记" : "Travel Diary", "generic_fallback")
  }
  fileprivate static func drawText(
    _ c: CGContext, _ value: String, _ box: CGRect, _ size: Double, _ fontName: String,
    _ center: Bool
  ) throws {
    let available = Set(CTFontManagerCopyAvailablePostScriptNames() as! [String])
    guard available.contains(fontName) else {
      try fail("E_FONT", "Missing required system font: \(fontName)")
    }
    var fs = size
    func line(_ size: Double) -> CTLine {
      CTLineCreateWithAttributedString(
        NSAttributedString(
          string: value,
          attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(
              fontName as CFString, size, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(
              gray: 0.075, alpha: 1),
          ]))
    }
    var l = line(fs)
    var ascent: CGFloat = 0
    var descent: CGFloat = 0
    var width = CTLineGetTypographicBounds(l, &ascent, &descent, nil)
    while (width > box.width || ascent + descent > box.height) && fs > 12 {
      fs -= 1
      l = line(fs)
      width = CTLineGetTypographicBounds(l, &ascent, &descent, nil)
    }
    guard width <= box.width, ascent + descent <= box.height else {
      try fail("E_TEXT_OVERFLOW", "Text cannot fit its design region")
    }
    for run in CTLineGetGlyphRuns(l) as! [CTRun] {
      let attrs = CTRunGetAttributes(run) as NSDictionary
      if let font = attrs[kCTFontAttributeName] {
        let f = font as! CTFont
        var chars = Array(value.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: chars.count)
        if !CTFontGetGlyphsForCharacters(f, &chars, &glyphs, chars.count)
          && !value.unicodeScalars.allSatisfy({ $0.isASCII })
        {
          try fail("E_FONT_GLYPH", "Font does not cover requested text")
        }
      }
    }
    c.saveGState()
    c.translateBy(
      x: box.minX + (center ? (box.width - width) / 2 : 0), y: box.midY + (ascent - descent) / 2)
    c.scaleBy(x: 1, y: -1)
    c.textPosition = .zero
    CTLineDraw(l, c)
    c.restoreGState()
  }
  fileprivate static func fontProfile(_ plan: Plan, tier: String, language: String) -> String {
    let suffix = "_" + language
    if tier == "verified_city" { return "city" + suffix }
    if tier == "generic_fallback" { return "generic" + suffix }
    if plan.photos.contains(where: { ($0.labels["mountain"] ?? 0) >= 0.18 }) {
      return "mountain" + suffix
    }
    if plan.photos.contains(where: {
      ($0.labels["ocean"] ?? 0) >= 0.18 || ($0.labels["beach"] ?? 0) >= 0.18
    }) {
      return "coast" + suffix
    }
    if plan.photos.filter({ $0.category == "nature" }).count >= 2 { return "nature" + suffix }
    return "urban" + suffix
  }
  fileprivate static func composite(
    _ products: [Product], title: String, titleTier: String, profile: String, config: Settings
  ) throws -> Data {
    let design = config.raw["fixedDesign"] as! [String: Any]
    let bg = design["backgroundRGB"] as! [Double]
    func region(_ key: String) -> CGRect {
      let a = design[key] as! [Double]
      return CGRect(x: a[0], y: a[1], width: a[2], height: a[3])
    }
    let c = try bitmap(1800, 2400)
    c.translateBy(x: 0, y: 2400)
    c.scaleBy(x: 1, y: -1)
    c.setFillColor(CGColor(red: bg[0], green: bg[1], blue: bg[2], alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: 1800, height: 2400))
    guard let profiles = config.raw["fontProfiles"] as? [String: [String: String]],
      let fonts = profiles[profile], let titleFont = fonts["title"],
      let captionFont = fonts["caption"]
    else { try fail("E_CONFIG", "Missing location/style font profile: \(profile)") }
    let zh = config.language == "zh"
    try drawText(
      c, design["headerLeft"] as! String, region("headerLeftRect"), 22, "Menlo-Regular", false)
    try drawText(
      c, String(format: "VOL. 01 / %02d FRAGMENTS", products.count), region("headerCountRect"), 22,
      "Menlo-Regular", false)
    try drawText(
      c,
      zh
        ? "沿途的小小片刻" : titleTier == "verified_city" ? "Little moments in" : "Fragments of a journey",
      region("kickerRect"), 32, captionFont, true)
    try drawText(c, title, region("titleRect"), 210, titleFont, true)
    let dates = Set(products.compactMap { $0.photo.date }).sorted()
    if !dates.isEmpty {
      let date = dates.count == 1 ? dates[0] : dates.first! + " – " + dates.last!
      try drawText(
        c, date + (zh ? " · 旅行日记" : " / A TRAVEL DIARY"), region("dateRect"), 27, captionFont, true)
    }
    try drawText(
      c, design[zh ? "footerChinese" : "footerEnglish"] as! String, region("footerRect"), 24,
      captionFont, true)
    for product in products {
      // Only this attempt’s freshly reviewed PNGs may be composited.
      try Task.checkCancellation()
      let bytes = product.bytes
      guard sha(bytes) == product.sha256,
        let source = CGImageSourceCreateWithData(bytes as CFData, nil),
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
      else { try fail("E_PROVENANCE", "Current processed image missing or changed") }
      let r = product.slot.rect
      c.saveGState()
      c.translateBy(x: r.minX, y: r.maxY)
      c.scaleBy(x: 1, y: -1)
      c.interpolationQuality = .high
      c.draw(image, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
      c.restoreGState()
      try drawText(
        c, String(format: "[%02d]", product.slot.id),
        CGRect(x: r.minX, y: r.minY - 50, width: r.width, height: 40), 31, "Baskerville-Italic",
        false)
      try drawText(
        c, product.caption, CGRect(x: r.minX, y: r.maxY + 10, width: r.width, height: 58), 28,
        captionFont, false)
    }
    guard let image = c.makeImage() else { try fail("E_IMAGE_BUFFER", "Cannot finish poster") }
    return try png(image)
  }
  // CoreLocation completion and cancellation share one actor so a timeout,
  // cancellation and a late completion cannot resume the same continuation.
  @MainActor fileprivate final class CityLookup {
    private let coder = CLGeocoder()
    private var continuation: CheckedContinuation<String?, Error>?
    private var timer: Task<Void, Never>?

    func lookup(_ gps: (Double, Double), chinese: Bool) async throws -> String? {
      try Task.checkCancellation()
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          self.continuation = continuation
          timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 12_000_000_000) } catch { return }
            self?.complete(
              .failure(RunFailure(code: "E_LOCATION_TIMEOUT", detail: "Apple geocoding timed out")))
          }
          let location = CLLocation(latitude: gps.0, longitude: gps.1)
          let locale = Locale(identifier: chinese ? "zh_CN" : "en_US")
          coder.reverseGeocodeLocation(location, preferredLocale: locale) {
            [weak self] places, error in
            let city = places?.first?.locality
            let failure = error as NSError?
            Task { @MainActor in
              if let failure,
                !(failure.domain == kCLErrorDomain
                  && failure.code == CLError.geocodeFoundNoResult.rawValue)
              {
                self?.complete(
                  .failure(RunFailure(code: "E_LOCATION_SERVICE", detail: "City lookup failed")))
              } else {
                self?.complete(.success(city))
              }
            }
          }
        }
      } onCancel: {
        Task { @MainActor in self.complete(.failure(CancellationError())) }
      }
    }
    private func complete(_ result: Result<String?, Error>) {
      guard let pending = continuation else { return }
      continuation = nil
      timer?.cancel()
      if coder.isGeocoding { coder.cancelGeocode() }
      pending.resume(with: result)
    }
  }

}
