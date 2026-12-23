import Foundation
import CoreGraphics
import CoreImage
import CryptoKit
import ImageIO
import Vision

// GO ranks faces, not files. All observations and OCR strings remain local to this run.
@available(iOS 17, macOS 14, *)
enum GoSelection {
  static func select(_ photos: [DailyAlbumPhoto], config: Data, progress: ((Int, Int) -> Void)? = nil) throws -> [GoCandidate] {
    let policy = try GoRanking.Policy.read(config)
    var eligible = [GoRanking.Member]()
    let context = CIContext(options: [.cacheIntermediates: false])
    var pending = false
    for (n, photo) in photos.enumerated() {
      try Task.checkCancellation()
      progress?(n + 1, photos.count)
      do {
        eligible += try autoreleasepool { try analyze(photo, policy, context) }
      } catch GoError.reject {
        continue
      } catch GoError.pending {
        pending = true
      }
    }
    try Task.checkCancellation()
    guard !pending else { throw GoError.pending }
    return eligible.sorted(by: GoRanking.precedes).map(\.candidate)
  }

  private struct Source {
    let source: CGImageSource
    let orientation: Int32
    let width, height: Int

    init(_ url: URL, id: String) throws {
      guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw GoError.pending }
      guard SHA256.hash(data: data).map({String(format: "%02x", $0)}).joined() == id else { throw GoError.invalid }
      guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let type = CGImageSourceGetType(source) as String?,
            ["public.heic", "public.heif", "public.jpeg", "public.png", "public.tiff", "org.webmproject.webp", "public.avif", "public.mpo-image"].contains(type),
            CGImageSourceGetCount(source) == 1 else { throw GoError.reject("static") }
      guard let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString:Any],
            let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
            min(w,h) > 0, max(w,h) <= 100_000, w*h <= 178_956_970 else { throw GoError.reject("dimensions") }
      let orientation = (info[kCGImagePropertyOrientation] as? NSNumber)?.int32Value ?? 1
      guard (1...8).contains(orientation) else { throw GoError.reject("orientation") }
      self.source = source
      self.orientation = orientation
      width = orientation >= 5 ? h : w
      height = orientation >= 5 ? w : h
    }

    func preview(_ limit: Int) throws -> CGImage {
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: min(limit, max(width,height)), kCGImageSourceShouldCacheImmediately: true,
      ]
      guard let raw = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw GoError.pending }
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(data: nil, width: raw.width, height: raw.height, bitsPerComponent: 8, bytesPerRow: 4*raw.width,
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
      else { throw GoError.invalid }
      ctx.draw(raw, in: CGRect(x: 0, y: 0, width: raw.width, height: raw.height))
      guard let result = ctx.makeImage() else { throw GoError.invalid }
      return result
    }

    func original() throws -> CIImage {
      guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache:false] as CFDictionary)
      else { throw GoError.pending }
      return CIImage(cgImage: image).oriented(forExifOrientation: orientation)
    }
  }

  static func rgba(_ image: CGImage) throws -> [UInt8] {
    let w = image.width, h = image.height
    var pixels = [UInt8](repeating: 0, count: w*h*4)
    try pixels.withUnsafeMutableBytes { bytes in
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4*w,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
      else { throw GoError.invalid }
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    return pixels
  }

  // Run each request with its own handler, using the device-supported compute path.
  // A successful request with no observations is distinct from missing results.
  @discardableResult
  private static func perform(_ request: VNImageBasedRequest, on image: CGImage) throws -> VNImageRequestHandler {
    try Task.checkCancellation()
    let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
    try handler.perform([request])
    guard request.results != nil else { throw GoError.invalid }
    try Task.checkCancellation()
    return handler
  }

  private static let risks: Set<String> = [
    "screenshot","screen_shot","document","receipt","passport","identity_document","credit_card",
    "nudity","violence","medical_imaging","surveillance","bank_statement","chat_screenshot",
  ]
  private static func unsafe(_ image: CGImage) throws -> Bool {
    let classify = VNClassifyImageRequest()
    let read = VNRecognizeTextRequest()
    read.recognitionLevel = .fast
    let codes = VNDetectBarcodesRequest()
    try perform(classify, on: image)
    try perform(read, on: image)
    try perform(codes, on: image)
    guard let tags = classify.results, let text = read.results, let barcodes = codes.results else { throw GoError.invalid }
    if !barcodes.isEmpty || tags.contains(where: { $0.confidence > 0.1 && risks.contains($0.identifier) }) { return true }
    if text.count > 15 || text.reduce(0.0, { $0 + $1.boundingBox.width * $1.boundingBox.height }) > 0.10 { return true }
    let pattern = #"\b\d{13,19}\b|\b1[3-9]\d{9}\b|\b[\w.+-]+@[\w.-]+\.\w+|银行卡|身份证|密码|病历|password|passcode"#
    return text.contains { item in
      guard let string = item.topCandidates(1).first?.string.replacingOccurrences(of: " ", with: "") else { return false }
      return string.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
  }

  private static func box(_ face: VNFaceObservation) -> [Double] {
    let b = face.boundingBox
    return [b.midX, 1-b.midY, b.width, b.height]
  }

  private static func points(_ face: VNFaceObservation) -> [String:[[Double]]]? {
    guard let lm = face.landmarks else { return nil }
    let b = box(face)
    let regions: [(String, VNFaceLandmarkRegion2D?, Int)] = [
      ("faceContour",lm.faceContour,12), ("leftEye",lm.leftEye,3), ("rightEye",lm.rightEye,3),
      ("outerLips",lm.outerLips,4), ("innerLips",lm.innerLips,0), ("nose",lm.nose,3),
      ("leftEyebrow",lm.leftEyebrow,0), ("rightEyebrow",lm.rightEyebrow,0),
    ]
    var result = [String:[[Double]]]()
    for (key, region, count) in regions {
      guard (region?.pointCount ?? 0) >= count else { return nil }
      guard let region else { continue }
      result[key] = tryPoints(region.normalizedPoints, b)
      if result[key] == nil { return nil }
    }
    return result
  }

  private static func tryPoints(_ points: [CGPoint], _ b: [Double]) -> [[Double]]? {
    var result = [[Double]]()
    for p in points {
      let x = GoRanking.rounded(b[0] + b[2] * (p.x - 0.5), 1e7)
      let y = GoRanking.rounded(b[1] + b[3] * (0.5 - p.y), 1e7)
      guard x > 0, x < 1, y > 0, y < 1 else { return nil }
      result.append([x, y])
    }
    return result
  }

  private static func analyze(_ photo: DailyAlbumPhoto, _ policy: GoRanking.Policy, _ context: CIContext) throws -> [GoRanking.Member] {
    let name = photo.url.lastPathComponent.lowercased()
    if ["截图","截屏","screenshot","screen shot"].contains(where: name.contains) { return [] }
    let source = try Source(photo.url, id: photo.id)
    guard min(source.width, source.height) >= 360 else { return [] }
    let image = try source.preview(768)
    let w = Double(image.width), h = Double(image.height)
    let quality = VNDetectFaceCaptureQualityRequest()
    try perform(quality, on: image)
    guard let faces = quality.results else { throw GoError.invalid }
    let people = faces.sorted {
      let a = box($0), b = box($1)
      return (-a[2], a[0], a[1]) < (-b[2], b[0], b[1])
    }
    let boxes = people.map(box)
    guard let first = boxes.first, first[2] * w >= 65 else { return [] }
    let request = VNDetectFaceLandmarksRequest()
    try perform(request, on: image)
    guard let landmarks = request.results else { throw GoError.invalid }
    if try unsafe(image) { return [] }
    let preview = GoRaster(width: image.width, height: image.height, rgba: try rgba(image))
    var blurred: [UInt8]?, original: CIImage?
    var accepted = [GoRanking.Member]()
    var pending = false
    for (i, person) in people.enumerated() {
      try Task.checkCancellation()
      let b = boxes[i]
      let x = b[0], y = b[1], fw = b[2], fh = b[3]
      let edge = min(x, 1-x)
      let maxSide = Double(max(source.width, source.height))
      guard fw > 0, fh > 0, edge >= 0.74*fw, y >= 0.94*fh, y + 0.57*fh <= 0.99,
            fw*w*maxSide/max(w,h) >= 205 else { continue }
      let others = boxes.indices.filter { $0 != i }.map { boxes[$0] }
      if others.contains(where: { abs(x-$0[0]) < 0.70*fw + 0.55*$0[2] && abs(y-$0[1]) < 0.78*fh + 0.45*$0[3] }) { continue }
      func distance(_ other: VNFaceObservation) -> Double {
        let z = box(other)
        return sqrt((0..<4).reduce(0.0) { sum, j in sum + (b[j]-z[j])*(b[j]-z[j]) })
      }
      guard let match = landmarks.min(by: { distance($0) < distance($1) }),
            distance(match) <= min(0.14, 0.42*max(fw,fh)), let lm = points(match),
            let patch = GoRanking.patch(preview, b) else { continue }
      let yaw = person.yaw?.doubleValue
      if let yaw, abs(yaw) > 1.04 { continue }
      guard let q = person.faceCaptureQuality else { pending = true; continue }
      if original == nil { original = try source.original() }
      if blurred == nil { blurred = GoRanking.blur(preview.rgba, preview.width, preview.height, 4, 1.4) }
      guard let original, let blurred else { throw GoError.invalid }
      if let member = try GoRanking.evaluate(
        photo: photo, index: i, face: b, others: others, lm: lm, yaw: yaw.map { GoRanking.rounded($0, 1000) },
        quality: Double(q), patch: patch, blurred: blurred, preview: preview, image: original, context: context, config: policy
      ) { accepted.append(member) }
    }
    if pending && accepted.isEmpty { throw GoError.pending }
    return accepted
  }

  static func segment(_ c: GoCandidate) throws -> GoRaster {
    try autoreleasepool {
      let image = try Source(c.url, id: c.id).preview(2400)
      let request = VNGenerateForegroundInstanceMaskRequest()
      let handler = try perform(request, on: image)
      guard let results = request.results else { throw GoError.invalid }
      guard let mask = results.first, !mask.allInstances.isEmpty else { throw GoError.reject("no-instance") }
      let w = image.width, h = image.height
      let face = c.face
      guard face.count == 4, face.allSatisfy({ $0.isFinite && $0 > 0 && $0 <= 1 }) else { throw GoError.invalid }
      func coordinate(_ x: Double, _ side: Int) -> Int { min(side, max(0, Int((x*Double(side)).rounded(.toNearestOrEven)))) }
      let x0 = coordinate(face[0] - 0.34*face[2], w), x1 = coordinate(face[0] + 0.34*face[2], w)
      let y0 = coordinate(face[1] - 0.35*face[3], h), y1 = coordinate(face[1] + 0.35*face[3], h)
      guard x1 > x0, y1 > y0 else { throw GoError.invalid }
      let context = CIContext(options: [.cacheIntermediates:false])
      var best = -1.0, alpha = [UInt8]()
      for index in mask.allInstances {
        try Task.checkCancellation()
        try autoreleasepool {
          let buffer = try mask.generateMaskedImage(ofInstances: IndexSet(integer:index), from: handler, croppedToInstancesExtent:false)
          let ci = CIImage(cvPixelBuffer: buffer)
          guard let cg = context.createCGImage(ci, from:ci.extent), cg.width == w, cg.height == h,
                [.premultipliedLast, .premultipliedFirst, .last, .first].contains(cg.alphaInfo)
          else { throw GoError.invalid }
          let bytes = try rgba(cg)
          var total = 0
          for y in y0..<y1 { for x in x0..<x1 { total += Int(bytes[4*(w*y+x)+3]) } }
          let coverage = Double(total) / Double((x1-x0)*(y1-y0)*255)
          if coverage > best {
            best = coverage
            alpha = (0..<(w*h)).map { bytes[4*$0+3] }
          }
        }
        if best > 0.93 { break }
      }
      guard best >= 0.80 else { throw GoError.reject("face-coverage") }
      var pixels = try rgba(image)
      for i in alpha.indices { pixels[4*i+3] = alpha[i] }
      return GoRaster(width: w, height: h, rgba: pixels)
    }
  }
}
