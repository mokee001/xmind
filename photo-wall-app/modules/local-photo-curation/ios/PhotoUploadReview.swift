import Foundation
import CryptoKit
import CoreML
import Vision
import ImageIO

final class PhotoUploadReview {
  private static let labels = ["drawings", "hentai", "neutral", "porn", "sexy"]
  private static let modelLock = NSLock()
  // Access is serialized by modelLock, including initialization.
  nonisolated(unsafe) private static var cachedModel: VNCoreMLModel?

  private static func model() throws -> VNCoreMLModel {
    modelLock.lock(); defer { modelLock.unlock() }
    if let cachedModel { return cachedModel }
    let owners = [Bundle.main, Bundle(for: PhotoUploadReview.self)]
    let bundles = owners + owners.compactMap { owner in
      owner.url(forResource: "PhotoReview", withExtension: "bundle").flatMap(Bundle.init(url:))
    }
    guard let url = bundles.compactMap({ $0.url(forResource: "PhotoReview", withExtension: "mlmodelc") }).first else {
      throw ReviewError.modelUnavailable
    }
    let config = MLModelConfiguration(); config.computeUnits = .all
    let result = try VNCoreMLModel(for: MLModel(contentsOf: url, configuration: config))
    cachedModel = result; return result
  }

  static func review(uri: String) throws -> [String: Any] {
    guard let url = URL(string: uri), url.isFileURL else { return result("deferred", "unreadable") }
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    guard let size = attributes[.size] as? NSNumber, size.intValue <= 64 * 1024 * 1024 else {
      return result("deferred", "unreadable")
    }
    let data = try Data(contentsOf: url)
    guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
      return result("deferred", "unreadable")
    }
    let type = CGImageSourceGetType(source) as String?
    if type == "com.compuserve.gif" { return result("rejected", "gif") }
    // Camera EXIF is positive evidence, not a universal download-origin API.
    // Unknown origin is held locally; it never falls through to upload.
    let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
    guard let make = tiff[kCGImagePropertyTIFFMake] as? String, !make.trimmingCharacters(in: .whitespaces).isEmpty,
          let camera = tiff[kCGImagePropertyTIFFModel] as? String, !camera.trimmingCharacters(in: .whitespaces).isEmpty else {
      return result("deferred", "origin_unknown")
    }
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    let directory = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      .appendingPathComponent("photo-upload-review-v1", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let cache = directory.appendingPathComponent(digest + ".json")
    if let bytes = try? Data(contentsOf: cache),
       let saved = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
       saved["policy"] as? String == PhotoReviewPolicy.version { return try prepared(saved, source: source, tiff: tiff) }
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 2048
    ] as CFDictionary) else { return result("deferred", "unreadable") }
    let text = VNRecognizeTextRequest()
    text.recognitionLevel = .accurate; text.usesLanguageCorrection = false
    let supported = try text.supportedRecognitionLanguages()
    text.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"].filter(supported.contains)
    let classification = VNClassifyImageRequest()
    let faces = VNDetectFaceRectanglesRequest()
    let animals = VNRecognizeAnimalsRequest()
    let barcodes = VNDetectBarcodesRequest()
    // Errors propagate; a missing OCR/classifier response never means "passed".
    try VNImageRequestHandler(cgImage: image).perform([text, classification, faces, animals, barcodes])
    let words = (text.results ?? []).compactMap { $0.topCandidates(1).first }
      .filter { $0.confidence >= 0.5 }.map(\.string)
    let textCoverage = (text.results ?? []).reduce(CGFloat(0)) { $0 + $1.boundingBox.width * $1.boundingBox.height }
    let labels = (classification.results ?? []).map { ($0.identifier, $0.confidence) }
    var output: [String: Any]
    let isDocument = labels.contains { label, confidence in
      ["document", "receipt", "passport", "identity_document", "credit_card"].contains(label) && confidence >= 0.35
    }
    if PhotoReviewPolicy.privateText(words) || isDocument || (words.count >= 5 && textCoverage >= 0.12)
        || (barcodes.results ?? []).contains(where: { [.qr, .aztec, .pdf417].contains($0.symbology) }) {
      output = result("rejected", "private_document")
    } else {
      let sensitive = VNCoreMLRequest(model: try model())
      sensitive.imageCropAndScaleOption = .scaleFill
      try VNImageRequestHandler(cgImage: image).perform([sensitive])
      let probabilities = Dictionary(uniqueKeysWithValues: (sensitive.results as? [VNClassificationObservation] ?? [])
        .map { ($0.identifier, Double($0.confidence)) })
      let decision = PhotoReviewPolicy.sensitivity(probabilities)
      let animalLabels = (animals.results ?? []).flatMap { $0.labels.map { ($0.identifier, $0.confidence) } }
      output = result(decision.rawValue, decision == .passed ? "checked" : "sensitive_or_uncertain",
                      categories: decision == .passed ? PhotoReviewPolicy.classify(labels: labels, faces: faces.results?.count ?? 0, animals: animalLabels) : [])
    }
    // Persist decisions only; OCR, scores, EXIF and face observations stay in memory.
    try JSONSerialization.data(withJSONObject: output).write(to: cache, options: .atomic)
    return try prepared(output, source: source, tiff: tiff)
  }

  private static func prepared(_ decision: [String: Any], source: CGImageSource, tiff: [CFString: Any]) throws -> [String: Any] {
    guard decision["state"] as? String == "passed" else { return decision }
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 1600
    ] as CFDictionary) else { return result("deferred", "unreadable") }
    let uri = FileManager.default.temporaryDirectory.appendingPathComponent("echo-reviewed-" + UUID().uuidString + ".jpg")
    guard let destination = CGImageDestinationCreateWithURL(uri as CFURL, "public.jpeg" as CFString, 1, nil) else {
      return result("deferred", "unreadable")
    }
    // Derived from the exact immutable bytes inspected above. No GPS, OCR or face data.
    let camera = tiff.filter { [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel].contains($0.key) && $0.value is String }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82,
      kCGImagePropertyTIFFDictionary: camera] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { try? FileManager.default.removeItem(at: uri); return result("deferred", "unreadable") }
    var value = decision; value["uri"] = uri.absoluteString; return value
  }

  private static func result(_ state: String, _ reason: String, categories: [String] = []) -> [String: Any] {
    ["policy": PhotoReviewPolicy.version, "state": state, "reason": reason, "categories": categories]
  }
  enum ReviewError: Error { case modelUnavailable }
}
