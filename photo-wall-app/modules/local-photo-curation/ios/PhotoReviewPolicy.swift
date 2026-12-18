import Foundation

/// No image data, OCR strings, sensitive scores or face descriptors leave this layer.
enum PhotoReviewPolicy {
  static let version = "apple-photo-review-v1"
  static let categories = ["people", "pets", "food", "nature", "city", "plants", "daily"]

  static func privateText(_ lines: [String]) -> Bool {
    let text = lines.joined(separator: "\n")
    let patterns = [
      #"中华人民共和国居民身份证|公民身份号码|居民身份证|护照|護照|passport|居民户口簿|驾驶证|駕駛執照"#,
      #"(?:密码|密碼|口令|password|passcode|验证码|驗證碼)\s*[:：=]\s*\S{3,}"#,
      #"(?:银行卡号|银行账号|銀行帳號|bank account|credit card)\s*[:：]?\s*[0-9\s-]{10,}"#,
      #"(?:家庭住址|居住地址|收货地址|收貨地址)\s*[:：]\s*\S{5,}"#,
      #"(?<![0-9])[1-9][0-9]{5}(?:18|19|20)[0-9]{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12][0-9]|3[01])[0-9]{3}[0-9Xx](?![0-9])"#,
      #"(?:病历|病歷|诊断报告|診斷報告|检验报告|檢驗報告|medical record|patient name)"#
    ]
    let compact = text.filter { !$0.isWhitespace }
    return patterns.contains { text.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil
      || compact.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
  }

  enum SensitiveDecision: String { case passed, rejected, deferred }
  static func sensitivity(_ probabilities: [String: Double]) -> SensitiveDecision {
    let labels = ["drawings", "hentai", "neutral", "porn", "sexy"]
    guard labels.allSatisfy({ probabilities[$0].map { $0.isFinite && (0...1).contains($0) } == true }),
          abs(labels.reduce(0) { $0 + probabilities[$1]! } - 1) < 0.02 else { return .deferred }
    let risk = probabilities["hentai"]! + probabilities["porn"]! + probabilities["sexy"]!
    if risk >= 0.20 { return .rejected }
    return risk <= 0.05 ? .passed : .deferred
  }

  static func classify(labels: [(String, Float)], faces: Int, animals: [(String, Float)]) -> [String] {
    let strong = labels.filter { $0.1 >= 0.35 }.map { $0.0.lowercased() }
    var result: Set<String> = []
    if faces > 0 { result.insert("people") }
    if animals.contains(where: { ["cat", "dog"].contains($0.0.lowercased()) && $0.1 >= 0.6 }) { result.insert("pets") }
    let groups: [(String, [String])] = [
      ("people", ["person", "people", "portrait", "selfie"]),
      ("pets", ["cat", "dog", "pet"]),
      ("food", ["food", "meal", "dessert", "fruit", "beverage", "drink"]),
      ("nature", ["landscape", "mountain", "beach", "forest", "sunset", "waterfall", "lake", "ocean", "sky"]),
      ("city", ["architecture", "building", "street", "city", "skyscraper"]),
      ("plants", ["flower", "plant", "garden", "tree"])
    ]
    // Match taxonomy tokens, not substrings (e.g. hotdog is food, not a pet).
    for (category, names) in groups where strong.contains(where: { label in
      let tokens = Set(label.split(whereSeparator: { !$0.isLetter }).map(String.init))
      return names.contains(label) || (category != "pets" && names.contains(where: tokens.contains))
    }) { result.insert(category) }
    if result.isEmpty { result.insert("daily") }
    return categories.filter(result.contains)
  }
}
