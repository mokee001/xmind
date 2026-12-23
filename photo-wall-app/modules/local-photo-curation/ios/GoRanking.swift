import Accelerate
import CoreImage
import Foundation

// Port of GO 1.0.2's clarity, edge-separation and single-slot ranking policy.
@available(iOS 17, macOS 14, *)
enum GoRanking {
  struct Policy: Decodable {
    let version: String
    let facePixels, captureQuality, minClarity, clarityBand, headroom, sideRoom: Double
    let maxAbsYawRad, maxRollDeg, minSeparation, minJaw: Double
    let weights: [Double]
    static func read(_ data: Data) throws -> Self {
      let cfg = try JSONDecoder().decode(Self.self, from: data)
      let units = [cfg.captureQuality, cfg.minJaw, cfg.minSeparation]
      let positive = [cfg.facePixels, cfg.minClarity, cfg.clarityBand, cfg.headroom, cfg.sideRoom, cfg.maxAbsYawRad, cfg.maxRollDeg]
      guard cfg.version == "1.0.2", units.allSatisfy({ $0 > 0 && $0 <= 1 }),
            positive.allSatisfy({ $0.isFinite && $0 > 0 }),
            cfg.weights.count == 5, cfg.weights.reduce(0,+) == 100,
            cfg.weights.allSatisfy({ $0 >= 0 }) else { throw GoError.invalid }
      return cfg
    }
  }

  struct Member {
    let candidate: GoCandidate
    let rank: [Double]
  }

  static func precedes(_ a: Member, _ b: Member) -> Bool {
    for (x,y) in zip(a.rank,b.rank) where x != y { return x > y }
    return (a.candidate.url.lastPathComponent, a.candidate.index) < (b.candidate.url.lastPathComponent, b.candidate.index)
  }

  static func rounded(_ x: Double, _ factor: Double = 1) -> Double {
    (x * factor).rounded(.toNearestOrEven) / factor
  }

  private static func median(_ values: [Double]) -> Double {
    let a = values.sorted()
    return (a[(a.count-1)/2] + a[a.count/2]) / 2
  }

  private static func gray(_ pixels: [UInt8], _ p: Int) -> Int {
    let rg = Int(pixels[p])*19595 + Int(pixels[p+1])*38470
    return (rg + Int(pixels[p+2])*7471 + 32768) >> 16
  }

  struct Patch {
    let mean, contrast, clipped: Double
  }

  static func patch(_ im: GoRaster, _ box: [Double]) -> Patch? {
    let w = Double(im.width), h = Double(im.height)
    let x0 = Int(rounded((box[0]-0.39*box[2])*w)), y0 = Int(rounded((box[1]-0.42*box[3])*h))
    let x1 = Int(rounded((box[0]+0.39*box[2])*w)), y1 = Int(rounded((box[1]+0.40*box[3])*h))
    let width = x1-x0, height = y1-y0
    guard min(width,height) >= 12, x0 >= 0, y0 >= 0, x1 <= im.width, y1 <= im.height else { return nil }
    var sum = 0, squares = 0, clipped = 0, dx = 0, dy = 0
    for y in y0..<y1 {
      for x in x0..<x1 {
        let p = (y*im.width+x)*4
        let luma = gray(im.rgba, p)
        sum += luma
        squares += luma*luma
        if max(im.rgba[p], im.rgba[p+1], im.rgba[p+2]) >= 253 { clipped += 1 }
        if x > x0 { dx += abs(luma - gray(im.rgba, p-4)) }
        if y > y0 { dy += abs(luma - gray(im.rgba, p-4*im.width)) }
      }
    }
    let count = Double(width*height), mean = Double(sum)/count
    let contrast = sqrt(max(0, Double(squares)/count - mean*mean))
    let sharp = Double(dx)/Double((width-1)*height) + Double(dy)/Double(width*(height-1))
    guard sharp >= 3, mean >= 35, mean <= 238, contrast >= 12 else { return nil }
    return Patch(mean: rounded(mean,100), contrast: rounded(contrast,100), clipped: rounded(Double(clipped)/count, 1e4))
  }

  // Three extended box-filter passes along each axis, including fractional
  // edge weights and an 8-bit intermediate, as in the delivered Gaussian blur.
  static func blur(_ pixels: [UInt8], _ w: Int, _ h: Int, _ channels: Int, _ sigma: Double) -> [UInt8] {
    let variance = sigma * sigma / 3
    let base = floor((sqrt(12*variance+1)-1)/2)
    let extra = (2*base+1)*(base*(base+1)-3*variance)/(6*(variance-(base+1)*(base+1)))
    let radius = Int(base)
    let unit = 1 << 24
    let coreWeight = Int(Double(unit)/(2*(base+extra)+1))
    let edgeWeight = (unit - (2*radius+1)*coreWeight)/2
    var source = pixels, dest = [UInt8](repeating: 0, count: pixels.count)
    for vertical in [false, true] {
      let step = vertical ? w*channels : channels
      let count = vertical ? h : w
      for _ in 0..<3 {
        for y in 0..<h {
          for x in 0..<w {
            let n = vertical ? y : x
            let i = (y*w+x)*channels
            let low = i - min(n,radius+1)*step
            let high = i + min(count-n-1,radius+1)*step
            for k in 0..<min(3,channels) {
              var sum = Int(source[i+k])
              if radius > 0 {
                for j in 1...radius {
                  sum += Int(source[i+k-min(n,j)*step]) + Int(source[i+k+min(count-n-1,j)*step])
                }
              }
              let edge = Int(source[low+k]) + Int(source[high+k])
              dest[i+k] = UInt8((sum*coreWeight + edge*edgeWeight + unit/2) >> 24)
            }
          }
        }
        swap(&source, &dest)
      }
    }
    return source
  }

  private static func detail(_ image: CIImage, _ ctx: CIContext, _ x: Double, _ y: Double, _ facePixels: Double) throws -> Double {
    let x0 = rounded(x - 0.125*facePixels), y0 = rounded(y - 0.125*facePixels)
    let x1 = rounded(x + 0.125*facePixels), y1 = rounded(y + 0.125*facePixels)
    let rect = CGRect(x: x0, y: image.extent.height - y1, width: x1-x0, height: y1-y0)
    guard !rect.isEmpty, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let patch = ctx.createCGImage(image, from: rect, format: .RGBA8, colorSpace: space) else { throw GoError.invalid }
    let pixels = try GoSelection.rgba(patch)
    var original = (0..<(patch.width*patch.height)).map { UInt8(gray(pixels, 4*$0)) }
    var crop = [UInt8](repeating: 0, count: 128*128)
    let err = original.withUnsafeMutableBytes { src in
      crop.withUnsafeMutableBytes { dst in
        var input = vImage_Buffer(data: src.baseAddress, height: vImagePixelCount(patch.height),
                                  width: vImagePixelCount(patch.width), rowBytes: patch.width)
        var output = vImage_Buffer(data: dst.baseAddress, height: 128, width: 128, rowBytes: 128)
        return vImageScale_Planar8(&input, &output, nil, vImage_Flags(kvImageHighQualityResampling))
      }
    }
    guard err == kvImageNoError else { throw GoError.invalid }
    let soft = blur(crop,128,128,1,1.65)
    var bins = [Int](repeating: 0, count: 256)
    for i in crop.indices { bins[abs(Int(crop[i])-Int(soft[i]))] += 1 }
    let position = 0.95*Double(crop.count-1)
    var count = 0, lower: Double?
    for (value, frequency) in bins.enumerated() {
      count += frequency
      if count > Int(position), lower == nil { lower = Double(value) }
      if count > Int(ceil(position)), let lower {
        return rounded(lower + (position-floor(position))*(Double(value)-lower), 100)
      }
    }
    throw GoError.invalid
  }

  private struct Separation {
    let ease, top, left, right, jaw, gap: Double
  }

  private static func separation(_ pixels: [UInt8], _ im: GoRaster, _ face: [Double], _ contour: [[Double]]) -> Separation {
    let w = Double(im.width), h = Double(im.height)
    let x = face[0]*w, y = face[1]*h, fw = face[2]*w, fh = face[3]*h
    func color(_ u: Double, _ v: Double) -> SIMD3<Double> {
      let i = min(im.width-1,max(0,Int(rounded(u))))
      let j = min(im.height-1,max(0,Int(rounded(v))))
      let p = 4*(j*im.width+i)
      return SIMD3(Double(pixels[p]),Double(pixels[p+1]),Double(pixels[p+2]))
    }
    func distance(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
      let d = a-b
      return sqrt((d*d).sum())
    }
    func boundary(_ axis: Double) -> Double {
      var values = [Double]()
      for row in 0..<16 {
        let t = -0.35 + 0.63*Double(row)/15
        var samples = [SIMD3<Double>?]()
        for j in 0..<28 {
          let k = 0.48 + 0.77*Double(j)/27
          let u = axis == 0 ? x + t*fw : x + axis*k*fw
          let v = axis == 0 ? y - k*fh : y + t*fh
          samples.append(u > 0 && v > 0 && u < w-1 && v < h-1 ? color(u,v) : nil)
        }
        var peak = 0.0, count = 0
        for j in 2..<samples.count {
          guard let a = samples[j-2], let b = samples[j] else { continue }
          let delta = distance(a,b)/1.732
          peak = max(peak,delta)
          if delta > 30 { count += 1 }
        }
        values.append(min(1,peak/60)/(1+Double(max(0,count-3))*0.11))
      }
      return median(values)
    }
    let top = boundary(0), left = boundary(-1), right = boundary(1)
    let jaw = min(1, median(contour[5..<12].map { p -> Double in
      let px = p[0]*w, py = p[1]*h
      return distance(color(px,py-0.042*fh),color(px,py+0.042*fh))
    })/83)
    func region(_ sign: Double, _ dx: Double, _ dy: Double) -> SIMD3<Double> {
      var samples = [SIMD3<Double>]()
      for j in 0..<8 {
        for i in 0..<10 {
          let xx = -0.08 + 0.16*Double(i)/9, yy = -0.07 + 0.14*Double(j)/7
          samples.append(color(x + sign*(dx+xx)*fw, y + (dy+yy)*fh))
        }
      }
      return SIMD3(median(samples.map(\.x)),median(samples.map(\.y)),median(samples.map(\.z)))
    }
    let gap = min(1, [-1.0,1.0].map { distance(region($0,0.51,0.22),region($0,0.75,0.84)) }.min()! / 96)
    let ease = top*0.18 + (left+right)*0.16 + (jaw+gap)*0.25
    return Separation(ease: rounded(ease,1000), top: rounded(top,1000), left: rounded(left,1000),
                      right: rounded(right,1000), jaw: rounded(jaw,1000), gap: rounded(gap,1000))
  }

  static func evaluate(photo: DailyAlbumPhoto, index: Int, face: [Double], others: [[Double]], lm: [String:[[Double]]],
                       yaw: Double?, quality: Double, patch: Patch, blurred: [UInt8], preview: GoRaster, image: CIImage,
                       context: CIContext, config: Policy) throws -> Member? {
    let w = Double(image.extent.width), h = Double(image.extent.height)
    let width = face[2]*w, pixels = rounded(width)
    let headroom = rounded(face[1]/face[3],1000), side = rounded(min(face[0], 1-face[0])/face[2],1000)
    guard quality.isFinite, yaw?.isFinite != false else { throw GoError.invalid }
    guard pixels >= config.facePixels, quality >= config.captureQuality, headroom >= config.headroom,
          side >= config.sideRoom, abs(yaw ?? 0) <= config.maxAbsYawRad else { return nil }
    guard let contour = lm["faceContour"], contour.count >= 12 else { throw GoError.invalid }
    let s = separation(blurred,preview,face,contour)
    guard s.jaw >= config.minJaw, s.ease >= config.minSeparation else { return nil }
    var centers = [SIMD2<Double>](), details = [Double]()
    for name in ["leftEye","rightEye","outerLips"] {
      try Task.checkCancellation()
      guard let points = lm[name], !points.isEmpty else { throw GoError.invalid }
      let x = w*points.reduce(0) { $0+$1[0] } / Double(points.count)
      let y = h*points.reduce(0) { $0+$1[1] } / Double(points.count)
      centers.append(SIMD2(x,y))
      details.append(try detail(image,context,x,y,width))
    }
    let clarityValue = 0.4*min(1,width/800) + 0.35*quality + 0.25*min(1,details.reduce(0,+)/51)
    let clarity = rounded(100*clarityValue,100)
    let delta = centers[1]-centers[0]
    let span = hypot(delta.x,delta.y), roll = abs(atan2(delta.y,delta.x)*180/Double.pi)
    guard clarity >= config.minClarity, span >= 0.23*pixels, roll <= config.maxRollDeg,
          median(details) >= 4, min(details[0],details[1]) >= 2 else { return nil }
    guard let lips = lm["outerLips"], !lips.isEmpty else { throw GoError.invalid }
    func spread(_ dx: Double, _ dy: Double) -> Double {
      let values = lips.map { ($0[0]*w*dx + $0[1]*h*dy)/span }
      return (values.max()! - values.min()!)/span
    }
    let mouthWidth = spread(delta.x,delta.y), mouthHeight = spread(-delta.y,delta.x)
    let expression = min(1, 0.6*mouthWidth/0.96 + 0.4*mouthHeight/0.53)
    let exposure = max(0,1-abs(146-patch.mean)/145)*min(1,patch.contrast/42)
    let color = max(0,1-patch.clipped*3)
    let factors = [clarity/100, s.ease, expression, exposure, color]
    let score = rounded(zip(factors,config.weights).reduce(0.0) { $0+$1.0*$1.1 },1000)
    let hair = min(s.top,s.left,s.right) >= 0.4 && s.ease >= 0.6
    let front = yaw.map { abs($0) <= 0.42 && roll <= 24 } ?? false
    let express = mouthWidth >= 0.78 || mouthHeight >= 0.39
    let distinct = s.gap >= 0.24 && side >= 1
    let rank: [Double] = [floor(clarity/config.clarityBand), (express ? 1 : 0) + (hair ? 1 : 0),
                          (front ? 1 : 0) + (distinct ? 1 : 0), others.isEmpty ? 1 : 0, score]
    return Member(candidate: GoCandidate(id:photo.id,url:photo.url,index:index,face:face,otherFaces:others,
                                          lm:lm,clarity:clarity,score:score),rank:rank)
  }
}
