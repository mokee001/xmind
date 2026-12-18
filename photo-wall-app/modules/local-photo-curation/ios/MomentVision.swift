import Foundation
import CryptoKit
import ImageIO
import Vision
import CoreML

/// Vision locates faces. The local SFace model compares aligned crops only.
/// Neither model output nor any face crop belongs in a sync payload.
enum MomentVision {
  private static let hex = Array("0123456789abcdef".utf8)
  static func sourceKey(_ id: String) -> String {
    let digest = SHA256.hash(data: Data(id.utf8))
    var bytes = [UInt8]()
    bytes.reserveCapacity(64)
    for byte in digest {
      bytes.append(hex[Int(byte >> 4)])
      bytes.append(hex[Int(byte & 15)])
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  static func coarse(_ coordinate: Double) -> Double { (coordinate * 10).rounded() / 10 }

  // Portrait boxes already use top-left origin, just like CGImage.cropping.
  // Shift the full square inwards at an edge instead of clipping it into a strip.
  static func portraitRect(_ size: CGSize, box: [Double]) -> CGRect? {
    guard box.count == 4, box.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
          box[0] < box[2], box[1] < box[3], size.width > 0, size.height > 0 else { return nil }
    let w = (box[2] - box[0]) * size.width, h = (box[3] - box[1]) * size.height
    let side = min(size.width, size.height, (max(w, h) * 1.9).rounded())
    guard side >= 1 else { return nil }
    let x = ((box[0] + box[2]) * size.width - side) / 2
    let y = ((box[1] + box[3]) * size.height - side) / 2
    return CGRect(x: max(0, min(x.rounded(), size.width - side)),
                  y: max(0, min(y.rounded(), size.height - side)), width: side, height: side)
  }

  static func portraitJPEG(_ image: CGImage, box: [Double]) -> Data? {
    let size = CGSize(width: image.width, height: image.height)
    guard let area = portraitRect(size, box: box), let crop = image.cropping(to: area),
          let buffer = CGContext(data: nil, width: 400, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    buffer.interpolationQuality = .high
    buffer.draw(crop, in: CGRect(x: 0, y: 0, width: 400, height: 400))
    let output = NSMutableData()
    guard let scaled = buffer.makeImage(),
          let writer = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(writer, scaled, [kCGImageDestinationLossyCompressionQuality: 0.87] as CFDictionary)
    return CGImageDestinationFinalize(writer) ? output as Data : nil
  }

  // Exact identifiers supported by VNClassifyImageRequest revision 1. A cake,
  // guitar, crowd or a generic landscape by itself is not an event or trip.
  static func flags(_ labels: [(String, Float)]) -> [String] {
    let strong = Set(labels.filter { $0.1 >= 0.45 }.map { $0.0.lowercased() })
    var flags = [String]()
    if !strong.isDisjoint(with: ["celebration", "birthday_cake", "christmas_tree", "christmas_decoration",
                                 "fireworks", "dragon_parade", "graduation", "wedding", "wedding_cake"]) ||
       (strong.contains("balloon") && !strong.isDisjoint(with: ["gift", "cake", "decoration"])) {
      flags.append("celebrations")
    }
    if !strong.isDisjoint(with: ["concert", "performance", "airshow"]) ||
       (!strong.isDisjoint(with: ["theater", "crowd", "stadium"]) &&
        !strong.isDisjoint(with: ["microphone", "music", "dancing", "ballet_dancer"])) {
      flags.append("shows")
    }
    if !strong.isDisjoint(with: ["airport", "cruise_ship"]) ||
       (!strong.isDisjoint(with: ["train_station", "airplane", "train_real"]) &&
        !strong.isDisjoint(with: ["suitcase", "luggage"])) {
      flags.append("travel")
    }
    // Weak domestic-scene cue only. It does not establish residence or kinship.
    if !strong.isDisjoint(with: ["living_room", "dining_room", "kitchen_room", "kitchen", "bedroom"]) {
      flags.append("home")
    }
    return flags
  }

  static func validFace(_ box: CGRect, in size: CGSize, confidence: Float, pets: [CGRect]) -> Bool {
    // A rectangle is only a proposal. Revision 3 often scores usable faces below
    // 0.8. Keep the size and animal vetoes, then verify quality and anatomy below.
    guard confidence >= 0.60, box.width * size.width >= 64, box.height * size.height >= 64,
          box.width * box.height >= 0.0035,
          CGRect(x: 0, y: 0, width: 1, height: 1).contains(box) else { return false }
    return !pets.contains { pet in
      let overlap = pet.intersection(box)
      return !overlap.isNull && overlap.width * overlap.height > 0.5 * box.width * box.height
    }
  }

  static func analyze(_ image: CGImage) throws -> (flags: [String], faces: [[String: Any]]) {
    let scene = VNClassifyImageRequest()
    scene.revision = VNClassifyImageRequestRevision1
    let detector = VNDetectFaceRectanglesRequest()
    detector.revision = VNDetectFaceRectanglesRequestRevision3
    let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
    try handler.perform([scene, detector])
    guard let labels = scene.results, let detected = detector.results else { throw Failure.unavailable }
    let tags = flags(labels.map { ($0.identifier, $0.confidence) })
    guard !detected.isEmpty else { return (tags, []) }
    let animals = VNRecognizeAnimalsRequest()
    try handler.perform([animals])
    guard let observations = animals.results else { throw Failure.unavailable }
    let pets = observations.filter { animal in
      animal.labels.contains { ["cat", "dog"].contains($0.identifier.lowercased()) && $0.confidence >= 0.5 }
    }.map(\.boundingBox)
    let size = CGSize(width: image.width, height: image.height)
    let candidates = detected.filter { validFace($0.boundingBox, in: size, confidence: $0.confidence, pets: pets) }
      .sorted { $0.boundingBox.width > $1.boundingBox.width }.prefix(8)
    guard !candidates.isEmpty else { return (tags, []) }

    let quality = VNDetectFaceCaptureQualityRequest()
    quality.inputFaceObservations = Array(candidates)
    try handler.perform([quality])
    guard let scored = quality.results else { throw Failure.unavailable }
    let sharp = scored.filter { ($0.faceCaptureQuality ?? 0) >= 0.25 }
    guard !sharp.isEmpty else { return (tags, []) }
    let finder = VNDetectFaceLandmarksRequest()
    finder.inputFaceObservations = sharp
    try handler.perform([finder])
    guard let faces = finder.results else { throw Failure.unavailable }
    var output = [[String: Any]]()
    for face in faces {
      let rect = face.boundingBox
      // Match by region, never assume the two Vision result arrays have the same order.
      guard let score = sharp.first(where: { $0.boundingBox == rect })?.faceCaptureQuality,
            let landmarks = face.landmarks,
            let left = center(landmarks.leftEye, size), let right = center(landmarks.rightEye, size),
            let mouth = center(landmarks.outerLips, size),
            alignment(eye1: left, eye2: right, mouth: mouth) != nil else { continue }
      let vector: [Float], model: String
      if let identity = faceDescriptor(image, landmarks: landmarks, size: size,
                                       eyes: (left, right), mouth: mouth) {
        vector = identity
        model = "sface-v1"
      } else {
        // A failed landmark or unavailable model cannot produce a comparable identity vector.
        guard let crop = aligned(image, eye1: left, eye2: right, mouth: mouth) else { continue }
        vector = try feature(crop)
        model = "vision"
      }
      output.append(["print": vector, "model": model, "quality": score,
                     "box": [rect.minX, 1 - rect.maxY, rect.maxX, 1 - rect.minY]])
    }
    return (tags, output)
  }

  private static func center(_ region: VNFaceLandmarkRegion2D?, _ size: CGSize) -> CGPoint? {
    guard let points = region?.pointsInImage(imageSize: size), !points.isEmpty else { return nil }
    let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
    return CGPoint(x: sum.x / CGFloat(points.count), y: sum.y / CGFloat(points.count))
  }

  // Vision and this Core Graphics context both have their origin at bottom left.
  // Keep the eye line level at a common scale, reject implausible geometry,
  // and mask corners so the background cannot dominate a similarity match.
  private static func alignment(eye1: CGPoint, eye2: CGPoint, mouth: CGPoint) -> CGAffineTransform? {
    let (left, right) = eye1.x < eye2.x ? (eye1, eye2) : (eye2, eye1)
    let dx = right.x - left.x, dy = right.y - left.y
    let distance = hypot(dx, dy)
    guard distance >= 22, abs(dy) <= dx else { return nil }
    let center = CGPoint(x: (left.x + right.x) / 2, y: (left.y + right.y) / 2)
    let scale = 0.39 * 224 / distance
    let transform = CGAffineTransform(translationX: 112, y: 224 * 0.61)
      .rotated(by: -atan2(dy, dx)).scaledBy(x: scale, y: scale)
      .translatedBy(x: -center.x, y: -center.y)
    let lips = mouth.applying(transform)
    // Allow an off-centre mouth in three-quarter views, still below both eyes
    // in the aligned image. The crop transform stays compatible with old prints.
    guard (62...162).contains(lips.x), (15...97).contains(lips.y) else { return nil }
    return transform
  }

  static func aligned(_ image: CGImage, eye1: CGPoint, eye2: CGPoint, mouth: CGPoint) -> CGImage? {
    guard let transform = alignment(eye1: eye1, eye2: eye2, mouth: mouth),
          let context = CGContext(data: nil, width: 224, height: 224, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    let bounds = CGRect(x: 0, y: 0, width: 224, height: 224)
    context.setFillColor(gray: 0.5, alpha: 1)
    context.fill(bounds)
    context.addEllipse(in: bounds)
    context.clip()
    context.interpolationQuality = .high
    context.concatenate(transform)
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return context.makeImage()
  }

  // OpenCV FaceRecognizerSF reference points converted to Vision's bottom-left coordinates.
  private static let target = [
    CGPoint(x: 38.2946, y: 60.3037), CGPoint(x: 73.5318, y: 60.4986),
    CGPoint(x: 56.0252, y: 40.2634), CGPoint(x: 41.5493, y: 19.6345), CGPoint(x: 70.7299, y: 19.7959)
  ]

  // Least-squares rotation, uniform scale and translation. Never shear or reflect a face.
  static func similarityTransform(_ source: [CGPoint]) -> CGAffineTransform? {
    guard source.count == target.count, source.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
    func mean(_ points: [CGPoint]) -> CGPoint {
      let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
      return CGPoint(x: sum.x / CGFloat(points.count), y: sum.y / CGFloat(points.count))
    }
    let p = mean(source), q = mean(target)
    var dot: CGFloat = 0, cross: CGFloat = 0, norm: CGFloat = 0
    for (s, t) in zip(source, target) {
      let x = s.x - p.x, y = s.y - p.y
      let u = t.x - q.x, v = t.y - q.y
      dot += x * u + y * v
      cross += x * v - y * u
      norm += x * x + y * y
    }
    guard norm > 1e-8, norm.isFinite else { return nil }
    let a = dot / norm, b = cross / norm
    guard a.isFinite, b.isFinite, hypot(a, b) > 0 else { return nil }
    return CGAffineTransform(a: a, b: b, c: -b, d: a, tx: q.x - a * p.x + b * p.y,
                             ty: q.y - b * p.x - a * p.y)
  }

  private static func faceDescriptor(_ image: CGImage, landmarks: VNFaceLandmarks2D, size: CGSize,
                                     eyes: (CGPoint, CGPoint), mouth: CGPoint) -> [Float]? {
    let (l, r) = eyes.0.x < eyes.1.x ? eyes : (eyes.1, eyes.0)
    func along(_ p: CGPoint) -> CGFloat { p.x * (r.x - l.x) + p.y * (r.y - l.y) }
    func toMouth(_ p: CGPoint) -> CGFloat { hypot(p.x - mouth.x, p.y - mouth.y) }
    guard let lips = landmarks.outerLips?.pointsInImage(imageSize: size),
          let left = lips.min(by: { along($0) < along($1) }),
          let right = lips.max(by: { along($0) < along($1) }), left != right,
          let nose = landmarks.noseCrest?.pointsInImage(imageSize: size).min(by: { toMouth($0) < toMouth($1) })
                     ?? center(landmarks.nose, size),
          let transform = similarityTransform([l, r, nose, left, right]),
          let context = CGContext(data: nil, width: 112, height: 112, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    context.interpolationQuality = .high
    context.saveGState()
    context.concatenate(transform)
    context.draw(image, in: CGRect(origin: .zero, size: size))
    context.restoreGState()
    guard let crop = context.makeImage(), let primary = try? FaceModel.predict(crop) else { return nil }
    // Average two unit vectors so that a mirrored selfie has the same descriptor.
    context.translateBy(x: 112, y: 0)
    context.scaleBy(x: -1, y: 1)
    context.draw(crop, in: CGRect(x: 0, y: 0, width: 112, height: 112))
    guard let flip = context.makeImage(), let alternate = try? FaceModel.predict(flip) else { return primary }
    return normalized(zip(primary, alternate).map { $0 + $1 })
  }

  private final class FaceModel {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: MLModel?

    static func predict(_ face: CGImage) throws -> [Float]? {
      lock.lock(); defer { lock.unlock() }
      if cached == nil {
        let owners = [Bundle.main, Bundle(for: FaceModel.self)]
        let bundles = owners + owners.compactMap {
          $0.url(forResource: "PhotoReview", withExtension: "bundle").flatMap(Bundle.init(url:))
        }
        guard let url = bundles.compactMap({ $0.url(forResource: "SFace", withExtension: "mlmodelc") }).first
        else { throw Failure.unavailable }
        cached = try MLModel(contentsOf: url, configuration: MLModelConfiguration())
      }
      guard let model = cached, let constraint = model.modelDescription.inputDescriptionsByName["image"]?.imageConstraint
      else { throw Failure.unavailable }
      let value = try MLFeatureValue(cgImage: face, constraint: constraint, options: nil)
      let input = try MLDictionaryFeatureProvider(dictionary: ["image": value])
      guard let vector = try model.prediction(from: input).featureValue(for: "embedding")?.multiArrayValue,
            vector.count == 128 else { throw Failure.unavailable }
      return normalized((0..<vector.count).map { vector[$0].floatValue })
    }
  }

  static func normalized(_ vector: [Float]) -> [Float]? {
    let norm = sqrt(vector.reduce(Float.zero) { $0 + $1 * $1 })
    guard norm.isFinite, norm > 0 else { return nil }
    return vector.map { $0 / norm }
  }

  private static func feature(_ crop: CGImage) throws -> [Float] {
    let request = VNGenerateImageFeaturePrintRequest()
    if #available(iOS 17.0, macOS 14.0, *) {
      request.revision = VNGenerateImageFeaturePrintRequestRevision2
    } else {
      request.revision = VNGenerateImageFeaturePrintRequestRevision1
    }
    request.imageCropAndScaleOption = .scaleFill
    try VNImageRequestHandler(cgImage: crop, orientation: .up).perform([request])
    guard let observation = request.results?.first, observation.elementType == .float,
          observation.data.count == observation.elementCount * MemoryLayout<Float>.size else {
      throw Failure.unavailable
    }
    var raw = [Float](repeating: 0, count: observation.elementCount)
    _ = raw.withUnsafeMutableBytes { observation.data.copyBytes(to: $0) }
    guard let vector = normalized(raw) else { throw Failure.unavailable }
    return vector
  }

  private enum Failure: Error { case unavailable }
}
