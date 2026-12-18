import CoreGraphics
import CoreImage
import EchooCore
import Foundation
import Vision

/// Native rendering for the frozen Five Pet Collage design.
public struct FivePetRenderer {
  public static let templateVersion = "0.3.0"
  public enum Failure: Error { case missingDesign, invalidPlan, graphics }

  public enum Slot: String, CaseIterable {
    case topLeft = "photo_1"
    case topRight = "photo_2"
    case bottomLeft = "photo_3"
    case center = "photo_4"
    case bottomRight = "photo_5"
  }

  public struct ReviewedPhoto {
    public let id: String
    public let sourceCutoutPNG: Data
    public let bounds: [Int]

    public init(id: String, sourceCutoutPNG: Data, bounds: [Int]) {
      self.id = id
      self.sourceCutoutPNG = sourceCutoutPNG
      self.bounds = bounds
    }
  }

  private let ciContext = CIContext(options: [.cacheIntermediates: false])
  private let space = CGColorSpace(name: CGColorSpace.sRGB)!
  private let width = 1800
  private let height = 2400
  private let padding = 512
  private let designDirectory: URL

  public init() throws {
    #if SWIFT_PACKAGE
      let bundle = Bundle.module
    #else
      let bundle = Bundle.main
    #endif
    guard let directory = bundle.url(forResource: "FivePet", withExtension: nil) else {
      throw Failure.missingDesign
    }
    self.designDirectory = directory
  }

  /// The caller must resolve selection and review before rendering. An empty plan is
  /// valid only when the caller has established that zero photos can be used.
  public func renderReviewed(_ photos: [Slot: ReviewedPhoto]) throws -> RenderedArtwork {
    guard photos.values.allSatisfy({ !$0.id.isEmpty }),
      Set(photos.values.map(\.id)).count == photos.count
    else { throw Failure.invalidPlan }
    let config =
      try JSONSerialization.jsonObject(
        with: Data(
          contentsOf:
            designDirectory.appendingPathComponent("layout.json"))) as? [String: Any]
    guard config?["version"] as? String == Self.templateVersion,
      config?["canvas"] as? [Int] == [width, height],
      let layers = config?["layers"] as? [[String: Any]]
    else { throw Failure.missingDesign }
    let canvas = try bitmap(width, height)
    topLeft(canvas, height)
    let canvasRect = CGRect(x: 0, y: 0, width: width, height: height)
    var photoIDs: [String] = []
    for layer in layers {
      guard let name = layer["name"] as? String,
        let kind = layer["kind"] as? String,
        let matrix = layer["transform"] as? [String: Double],
        ["m00", "m10", "m01", "m11", "m02", "m12"].allSatisfy({ matrix[$0]?.isFinite == true })
      else { throw Failure.missingDesign }
      let placement = transform(matrix)
      if kind == "static" {
        guard let asset = layer["asset"] as? String,
          let size = layer["size"] as? [String: Double],
          let w = size["x"], let h = size["y"]
        else { throw Failure.missingDesign }
        let image = try RasterImage.decode(
          Data(contentsOf: designDirectory.appendingPathComponent(asset)))
        canvas.saveGState()
        canvas.concatenate(placement)
        draw(canvas, image, CGRect(x: 0, y: 0, width: w, height: h))
        canvas.restoreGState()
        continue
      }
      guard kind == "photo", let slot = Slot(rawValue: name) else { throw Failure.missingDesign }
      guard let photo = photos[slot] else { continue }
      guard let target = layer["subject_target_local_rect"] as? [Double], target.count == 4,
        let stroke = layer["stroke"] as? [String: Any]
      else { throw Failure.missingDesign }
      let source = try RasterImage.decode(photo.sourceCutoutPNG)
      let b = photo.bounds
      guard b.count == 4, b[0] >= 0, b[1] >= 0,
        b[0] < b[2], b[1] < b[3], b[2] <= source.width, b[3] <= source.height,
        let crop = source.cropping(
          to: CGRect(x: b[0], y: b[1], width: b[2] - b[0], height: b[3] - b[1]))
      else { throw Failure.invalidPlan }
      let scale = min(target[2] / Double(crop.width), target[3] / Double(crop.height))
      let w = Double(crop.width) * scale
      let h = Double(crop.height) * scale
      let rect = CGRect(
        x: target[0] + (target[2] - w) / 2, y: target[1] + (target[3] - h) / 2,
        width: w, height: h)
      let layerCanvas = try bitmap(width + 2 * padding, height + 2 * padding)
      topLeft(layerCanvas, height + 2 * padding)
      layerCanvas.translateBy(x: CGFloat(padding), y: CGFloat(padding))
      layerCanvas.concatenate(placement)
      draw(layerCanvas, crop, rect)
      guard let raw = layerCanvas.makeImage(),
        let final = try outlined(raw, stroke).cropping(
          to: canvasRect.offsetBy(dx: CGFloat(padding), dy: CGFloat(padding)))
      else { throw Failure.graphics }
      draw(canvas, final, canvasRect)
      photoIDs.append(photo.id)
    }
    guard let image = canvas.makeImage(), photoIDs.count == photos.count else {
      throw Failure.invalidPlan
    }
    return RenderedArtwork(
      imageData: try RasterImage.png(image), pixelWidth: width, pixelHeight: height,
      selectedPhotoIDs: photoIDs, templateID: "pets.five_pet_collage")
  }

  private func bitmap(_ width: Int, _ height: Int) throws -> CGContext {
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw Failure.graphics }
    return context
  }
  private func topLeft(_ ctx: CGContext, _ h: Int) {
    ctx.translateBy(x: 0, y: CGFloat(h))
    ctx.scaleBy(x: 1, y: -1)
  }
  private func draw(_ ctx: CGContext, _ im: CGImage, _ r: CGRect) {
    ctx.saveGState()
    ctx.translateBy(x: r.minX, y: r.maxY)
    ctx.scaleBy(x: 1, y: -1)
    ctx.interpolationQuality = .high
    ctx.draw(im, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
    ctx.restoreGState()
  }
  private func transform(_ d: [String: Double]) -> CGAffineTransform {
    CGAffineTransform(
      a: d["m00"]!, b: d["m10"]!, c: d["m01"]!, d: d["m11"]!, tx: d["m02"]!, ty: d["m12"]!)
  }
  // Exact squared Euclidean distance to the thresholded silhouette. The separable
  // transform produces circular offsets without carrying soft mask alpha outward.
  private func distanceTransform1D(
    _ f: [Float], _ n: Int, _ output: inout [Float], _ v: inout [Int], _ z: inout [Double]
  ) {
    var k = 0
    v[0] = 0
    z[0] = -.infinity
    z[1] = .infinity
    if n > 1 {
      for q in 1..<n {
        var p = v[k]
        var s = (Double(f[q]) - Double(f[p]) + Double(q * q - p * p)) / Double(2 * (q - p))
        while s <= z[k] {
          k -= 1
          p = v[k]
          s = (Double(f[q]) - Double(f[p]) + Double(q * q - p * p)) / Double(2 * (q - p))
        }
        k += 1
        v[k] = q
        z[k] = s
        z[k + 1] = .infinity
      }
    }
    k = 0
    for q in 0..<n {
      while z[k + 1] < Double(q) { k += 1 }
      let d = q - v[k]
      output[q] = Float(d * d) + f[v[k]]
    }
  }
  private func rgb(_ hex: String) -> [Double] {
    precondition(hex.count == 7 && hex.first == "#")
    let value = UInt32(hex.dropFirst(), radix: 16)!
    return [
      Double((value >> 16) & 255) / 255, Double((value >> 8) & 255) / 255,
      Double(value & 255) / 255,
    ]
  }
  private func crispOutline(_ im: CGImage, _ spec: [String: Any]) throws -> CGImage {
    let w = im.width
    let h = im.height
    let n = w * h
    let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    var bytes = [UInt8](repeating: 0, count: n * 4)
    try bytes.withUnsafeMutableBytes { raw in
      guard
        let ctx = CGContext(
          data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
          space: space, bitmapInfo: info)
      else { throw Failure.graphics }
      ctx.draw(im, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    let threshold = Double(spec["alpha_threshold"] as! Double) * 255
    var field = [Float](repeating: 1e12, count: n)
    for p in 0..<n where Double(bytes[p * 4 + 3]) >= threshold { field[p] = 0 }
    let maxN = max(w, h)
    var f = [Float](repeating: 0, count: maxN)
    var result = f
    var v = [Int](repeating: 0, count: maxN)
    var z = [Double](repeating: 0, count: maxN + 1)
    for y in 0..<h {
      for x in 0..<w { f[x] = field[y * w + x] }
      distanceTransform1D(f, w, &result, &v, &z)
      for x in 0..<w { field[y * w + x] = result[x] }
    }
    for x in 0..<w {
      for y in 0..<h { f[y] = field[y * w + x] }
      distanceTransform1D(f, h, &result, &v, &z)
      for y in 0..<h { field[y * w + x] = result[y] }
    }
    let placement = spec["placement"] as! String
    let whiteWidth = (spec["white_width"] as? Double) ?? 0
    let blackWidth = (spec["black_width"] as? Double) ?? 0
    let offset = (spec["offset"] as? Double) ?? 0
    let width = (spec["width"] as? Double) ?? 0
    let front = rgb((spec["white_color"] ?? spec["color"]) as! String)
    let back = rgb((spec["black_color"] as? String) ?? "#000000")
    precondition((spec["feather"] as! Double) == 0 && (spec["edge_antialias_px"] as! Double) == 1)
    precondition(placement == "outer" || (placement == "offset" && offset >= width / 2))
    func coverage(_ r: Double, _ d: Double) -> Double { max(0, min(1, r + 0.5 - d)) }
    for p in 0..<n {
      let d = max(0, sqrt(Double(field[p])) - 0.5)
      let white: Double
      let black: Double
      if placement == "outer" {
        white = coverage(whiteWidth, d)
        black = coverage(whiteWidth + blackWidth, d) * (1 - white)
      } else {
        white = max(0, coverage(offset + width / 2, d) - coverage(offset - width / 2, d))
        black = 0
      }
      for c in 0..<3 {
        bytes[p * 4 + c] = UInt8((255 * (front[c] * white + back[c] * black)).rounded())
      }
      bytes[p * 4 + 3] = UInt8((255 * (white + black)).rounded())
    }
    guard let provider = CGDataProvider(data: Data(bytes) as CFData),
      let image = CGImage(
        width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
        space: space,
        bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent)
    else { throw Failure.graphics }
    return image
  }
  private func outlined(_ im: CGImage, _ spec: [String: Any]) throws -> CGImage {
    let kind = spec["type"] as! String
    if kind == "none" { return im }
    let ci = CIImage(cgImage: im)
    let ctx = try bitmap(im.width, im.height)
    if kind == "solid" {
      ctx.draw(try crispOutline(im, spec), in: ci.extent)
    } else if kind == "dash" {
      let offset = spec["offset"] as! Double
      let dilated = ci.applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": offset])
      let alphaRGB = dilated.applyingFilter(
        "CIColorMatrix",
        parameters: [
          "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 1),
          "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 1),
          "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 1),
          "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
          "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])
      guard let gray = ciContext.createCGImage(alphaRGB, from: ci.extent) else {
        throw Failure.graphics
      }
      let req = VNDetectContoursRequest()
      req.detectsDarkOnLight = false
      req.maximumImageDimension = 2048
      req.contrastAdjustment = 1
      try VNImageRequestHandler(cgImage: gray).perform([req])
      guard let obs = req.results?.first else { throw Failure.graphics }
      ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
      ctx.setLineWidth(spec["width"] as! Double)
      ctx.setLineCap(.round)
      ctx.setLineJoin(.round)
      ctx.setLineDash(phase: 0, lengths: [spec["dash"] as! Double, spec["gap"] as! Double])
      var tr = CGAffineTransform(scaleX: CGFloat(im.width), y: CGFloat(im.height))
      for contour in obs.topLevelContours {
        let b = contour.normalizedPath.boundingBox
        if b.width * b.height < 0.0001 { continue }
        guard let path = contour.normalizedPath.copy(using: &tr) else { throw Failure.graphics }
        ctx.addPath(path)
        ctx.strokePath()
      }
    }
    ctx.draw(im, in: CGRect(x: 0, y: 0, width: im.width, height: im.height))
    guard let image = ctx.makeImage() else { throw Failure.graphics }
    return image
  }
}
