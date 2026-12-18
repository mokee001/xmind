// From modules/local-photo-curation, compile with Swift 6 together with ios/MomentVision.swift.
// For the optional lifestyle-200 run, compile ios/Resources/SFace.mlmodel with
// xcrun coremlcompiler compile into the directory containing the test executable.
import Foundation
import ImageIO
import Vision

@main struct MomentVisionChecks {
  static func main() throws {
    precondition(MomentVision.sourceKey("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    precondition(MomentVision.coarse(-12.384) == -12.4)
    precondition(MomentVision.normalized([0, 0]) == nil)
    precondition(MomentVision.normalized([1, .infinity]) == nil)
    precondition(MomentVision.normalized([3, 4]) == [0.6, 0.8])
    checkAlignment()
    precondition(MomentVision.flags([("birthday_cake", 0.7), ("concert", 0.8), ("airport", 0.8)]) ==
      ["celebrations", "shows", "travel"])
    precondition(MomentVision.flags([("cake", 0.8), ("crowd", 0.9), ("airplane", 0.9), ("concert", 0.1)]).isEmpty)
    precondition(MomentVision.flags([("living_room", 0.8)]) == ["home"])
    precondition(MomentVision.flags([("classroom", 0.8), ("mushroom", 0.8), ("sofa", 0.9)]).isEmpty)
    let size = CGSize(width: 1024, height: 1024)
    let box = CGRect(x: 0.1, y: 0.2, width: 0.15, height: 0.2)
    precondition(MomentVision.validFace(box, in: size, confidence: 0.9, pets: []))
    precondition(!MomentVision.validFace(box, in: size, confidence: 0.4, pets: []))
    precondition(!MomentVision.validFace(box, in: size, confidence: 0.9, pets: [box]))
    precondition(!MomentVision.validFace(box, in: CGSize(width: 120, height: 120), confidence: 0.9, pets: []))
    let canvas = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let blank = canvas.makeImage()!
    let a = CGPoint(x: 80, y: 160), b = CGPoint(x: 160, y: 140), mouth = CGPoint(x: 105, y: 80)
    precondition(MomentVision.aligned(blank, eye1: b, eye2: a, mouth: mouth)?.width == 224)
    precondition(MomentVision.aligned(blank, eye1: a, eye2: a, mouth: mouth) == nil)
    precondition(MomentVision.aligned(blank, eye1: a, eye2: b, mouth: CGPoint(x: 120, y: 192)) == nil)
    let landscape = CGSize(width: 1600, height: 900)
    precondition(MomentVision.portraitRect(landscape, box: [0, 0, 0.1, 0.1]) ==
      CGRect(x: 0, y: 0, width: 304, height: 304))
    precondition(MomentVision.portraitRect(landscape, box: [0.9, 0.9, 1, 1]) ==
      CGRect(x: 1296, y: 596, width: 304, height: 304))
    precondition(MomentVision.portraitRect(landscape, box: [0.9, 0.1, 0.1, 0.2]) == nil)
    precondition(MomentVision.portraitRect(landscape, box: [0, 0.1, 1, .nan]) == nil)
    precondition(MomentVision.portraitRect(landscape, box: []) == nil)
    let jpeg = MomentVision.portraitJPEG(blank, box: [0.15, 0.35, 0.4, 0.8])!
    let source = CGImageSourceCreateWithData(jpeg as CFData, nil)!
    let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    precondition(decoded.width == 400 && decoded.height == 400)
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    precondition(properties?[kCGImagePropertyGPSDictionary] == nil)
    print("PASS key, location, normalization, label evidence, pet and face gates, in-memory portraits")
    guard CommandLine.arguments.count > 1 else { return }
    try calibrate(URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
  }

  static func checkAlignment() {
    // OpenCV's FaceRecognizerSF template uses top-left coordinates. Our CG
    // context is y-up. Use an independent reference to catch flips and offsets.
    let target = [
      CGPoint(x: 38.2946, y: 112 - 51.6963), CGPoint(x: 73.5318, y: 112 - 51.5014),
      CGPoint(x: 56.0252, y: 112 - 71.7366),
      CGPoint(x: 41.5493, y: 112 - 92.3655), CGPoint(x: 70.7299, y: 112 - 92.2041),
    ]
    for angle: CGFloat in [0, .pi / 6, -.pi / 5] {
      let forward = angle == 0 ? CGAffineTransform.identity : CGAffineTransform(translationX: 137, y: 195)
        .rotated(by: angle).scaledBy(x: 2.4, y: 2.4)
      let source = target.map { $0.applying(forward) }
      guard let fit = MomentVision.similarityTransform(source) else { preconditionFailure("missing face transform") }
      precondition(fit.a * fit.d - fit.b * fit.c > 0, "face transform must not mirror")
      for (p, expected) in zip(source, target) {
        let mapped = p.applying(fit)
        precondition(hypot(mapped.x - expected.x, mapped.y - expected.y) < 0.001)
      }
    }
    precondition(MomentVision.similarityTransform([]) == nil)
    precondition(MomentVision.similarityTransform(Array(target.prefix(4))) == nil)
    precondition(MomentVision.similarityTransform(Array(repeating: target[0], count: 5)) == nil)
    var invalid = target
    invalid[2].x = .nan
    precondition(MomentVision.similarityTransform(invalid) == nil)
    invalid[2].y = .infinity
    invalid[2].x = target[2].x
    precondition(MomentVision.similarityTransform(invalid) == nil)
    print("PASS five-point alignment, rotation, scale and degenerate inputs")
  }

  static func calibrate(_ root: URL) throws {
    typealias Face = (vector: [Float], rect: CGRect)
    func thumbnail(_ source: CGImageSource, _ size: Int) -> CGImage {
      CGImageSourceCreateThumbnailAtIndex(source, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: size
      ] as CFDictionary)!
    }
    func darkened(_ image: CGImage) -> CGImage {
      let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
      let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
      ctx.draw(image, in: bounds)
      ctx.setFillColor(gray: 0, alpha: 0.22)
      ctx.fill(bounds)
      return ctx.makeImage()!
    }
    func analyze(_ cg: CGImage) throws -> [Face] {
      let hints = try MomentVision.analyze(cg)
      return hints.faces.map { face in
        guard let print = face["print"] as? [Float], let box = face["box"] as? [CGFloat] else {
          preconditionFailure("invalid face result")
        }
        precondition(box.count == 4 && box.allSatisfy { (0...1).contains($0) })
        precondition(box[2] > box[0] && box[3] > box[1])
        precondition(face["model"] as? String == "sface-v1", "SFace unavailable or unexpected fallback")
        precondition(print.count == 128 && print.allSatisfy { $0.isFinite })
        precondition(abs(print.reduce(0) { $0 + $1 * $1 } - 1) < 0.0001)
        return (print, CGRect(x: box[0], y: box[1], width: box[2] - box[0], height: box[3] - box[1]))
      }
    }
    func cosine(_ a: Face, _ b: Face) -> Float {
      zip(a.vector, b.vector).reduce(Float.zero) { $0 + $1.0 * $1.1 }
    }
    func sameRegion(_ a: Face, _ candidates: [Face]) -> Float? {
      // A single detection after an edit can still be a different face.
      guard candidates.count == 1, let b = candidates.first else { return nil }
      let common = a.rect.intersection(b.rect)
      let area = common.width * common.height
      let union = a.rect.width * a.rect.height + b.rect.width * b.rect.height - area
      return area >= 0.6 * union ? cosine(a, b) : nil
    }
    var singles = [Face](), same = [Float](), dim = [Float](), other = [Float](), group = [Float]()
    for name in ["01_单人", "02_双人", "03_多人", "08_宠物"] {
      let urls = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent(name),
        includingPropertiesForKeys: nil, options: .skipsHiddenFiles).sorted { $0.path < $1.path }
      var total = 0, count = 0
      for url in urls {
        try autoreleasepool {
          guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return }
          let image = thumbnail(source, 1280)
          let faces = try analyze(image)
          total += 1
          count += faces.count
          if name == "01_单人", faces.count == 1 {
            let smaller = thumbnail(source, min(1120, max(image.width, image.height) * 7 / 8))
            if let c = sameRegion(faces[0], try analyze(smaller)) { same.append(c) }
            if let c = sameRegion(faces[0], try analyze(darkened(image))) { dim.append(c) }
            for previous in singles { other.append(cosine(previous, faces[0])) }
            singles.append(faces[0])
          }
          for (i, a) in faces.enumerated() {
            for b in faces.dropFirst(i + 1) { group.append(cosine(a, b)) }
          }
        }
      }
      print(name, "sources", total, "face hints", count)
    }
    precondition(!same.isEmpty && !dim.isEmpty && !other.isEmpty && !group.isEmpty)
    print("dimensions", singles.first?.vector.count ?? 0, "single-photo trials", singles.count)
    for (label, similarities) in [("resized", same), ("darkened", dim), ("different files", other),
                                  ("different regions in one file", group)] {
      let sorted = similarities.sorted()
      let cuts: [Float] = [0.35, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9]
      print(label, "n", sorted.count, "cosine min/median/max", sorted[0], sorted[sorted.count / 2], sorted.last!,
            "at or above", cuts, cuts.map { cutoff in sorted.filter { $0 >= cutoff }.count },
            "L2 <= 0.35", sorted.filter { sqrt(max(0, 2 - 2 * $0)) <= 0.35 }.count)
    }
    // Aggregate checks tolerate an occasional missed detection or unusual crop.
    for scores in [same, dim] {
      precondition(scores.count * 2 >= singles.count, "too few matching regions")
      let median = scores.sorted()[scores.count / 2]
      precondition(median >= 0.7 && median > group.sorted()[group.count / 2] + 0.35,
                   "insufficient stability or separation")
    }
  }
}
