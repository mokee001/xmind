// GO 1.0.2, frozen design 85:2047. Coordinates are top-left design pixels.
// Composition order and overlap tests share the exact same painted star layers.
import Foundation
import CoreGraphics
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

struct GoLayout {
  private struct Board: Decodable {
    struct Layer: Decodable {
      let name: String
      let frame: [Double]
      let path: String?
      let sha256: String?
    }
    let node: String
    let canvas: [Int]
    let layers: [Layer]
  }
  private struct Layer {
    let x: Int, y: Int, width: Int, height: Int
    let bytes: [UInt8]  // Premultiplied sRGB, including the orthogonal fill transforms.
    func alpha(_ px: Int, _ py: Int) -> Int {
      guard px >= x, py >= y, px < x+width, py < y+height else { return 0 }
      return Int(bytes[4*((py-y)*width+px-x)+3])
    }
  }
  private let assets: [String: Data]
  private let profile: GoPrint
  private let stars: Layer
  private let foreground: Layer
  private static let w = 1800, h = 2400
  // Expand the portrait slot by 20% around its original centre, keeping the
  // same horizontal and vertical padding (16 and 15 px).
  private static let slot = (x: 278, y: 841, w: 1244, h: 1199)

  init(assets: [String: Data]) throws {
    guard let data = assets["board.json"], let settings = assets["warm-print.json"] else { throw GoError.invalid }
    let board = try JSONDecoder().decode(Board.self, from: data)
    guard board.node == "85:2047", board.canvas == [Self.w,Self.h],
          board.layers.map({ $0.name }) == ["sticker_go","sticker_star3","photo_1","sticker_star2","Mind in Motion","sticker_star1"],
          board.layers[2].frame == [380,940,1040,1001] else { throw GoError.invalid }
    for (index,layer) in board.layers.enumerated() where index != 2 {
      let name = layer.name.replacingOccurrences(of: " ", with: "-")+".png"
      guard layer.path == "assets/"+name, let bytes = assets[name],
            SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == layer.sha256
      else { throw GoError.invalid }
    }
    self.assets = assets
    profile = try GoPrint.read(settings)
    foreground = try Self.rotated(Self.decode(assets["sticker_star2.png"],736,736),
                                  origin: (1190.5081787109375,1563), size: (560.2852783203125,560.2852783203125),
                                  cs: (0.9642324447631836,0.26505807042121887))
    stars = try Self.halfScale(Self.decode(assets["sticker_star1.png"],2295,1645))
  }

  private static func decode(_ data: Data?, _ w: Int, _ h: Int) throws -> Layer {
    guard let data, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let source = CGImageSourceCreateWithData(data as CFData,nil),
          let image = CGImageSourceCreateImageAtIndex(source,0,nil),
          image.width == w, image.height == h else { throw GoError.invalid }
    var rgba = [UInt8](repeating: 0,count: w*h*4)
    try rgba.withUnsafeMutableBytes { bytes in
      guard let context = CGContext(data: bytes.baseAddress,width: w,height: h,bitsPerComponent: 8,
              bytesPerRow: w*4,space: space,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                  CGBitmapInfo.byteOrder32Big.rawValue) else { throw GoError.invalid }
      context.setBlendMode(.copy)
      context.draw(image,in: CGRect(x: 0,y: 0,width: w,height: h))
    }
    return Layer(x: 0,y: 0,width: w,height: h,bytes: rgba)
  }

  // 2295×1645 art on a 2296×1646 transparent surface. The right and bottom
  // fractional pixels must not be stretched across the full 1148×823 area.
  private static func halfScale(_ src: Layer) -> Layer {
    let w = 1148, h = 823
    var bytes = [UInt8](repeating: 0,count: w*h*4)
    for y in 0..<h {
      for x in 0..<w {
        let p = 4*(y*2*src.width+x*2), q = p + 4*src.width
        let right = 2*x+1 < src.width, bottom = 2*y+1 < src.height
        for k in 0..<4 {
          let a = (Int(src.bytes[p+k]) + (right ? Int(src.bytes[p+k+4]) : 0) + 1)/2
          let b = bottom ? (Int(src.bytes[q+k]) + (right ? Int(src.bytes[q+k+4]) : 0) + 1)/2 : 0
          bytes[4*(y*w+x)+k] = UInt8((a+b+1)/2)
        }
      }
    }
    return Layer(x: 402,y: 594,width: w,height: h,bytes: bytes)
  }

  // Centred FILL mapping with the exact rotation from the original board.
  private static func rotated(_ src: Layer, origin: (Double,Double), size: (Double,Double),
                              cs: (Double,Double)) -> Layer {
    let (c,s) = cs, (w,h) = size
    let scale = max(w/Double(src.width), h/Double(src.height))
    let cx = origin.0+(c*w-s*h)/2, cy = origin.1+(s*w+c*h)/2
    let a = c/scale, b = s/scale
    let ex = 0.5*scale*(abs(c)*Double(src.width)+abs(s)*Double(src.height))
    let ey = 0.5*scale*(abs(s)*Double(src.width)+abs(c)*Double(src.height))
    let x0 = max(0,Int(floor(cx-ex))-1), x1 = min(Self.w,Int(ceil(cx+ex))+1)
    let y0 = max(0,Int(floor(cy-ey))-1), y1 = min(Self.h,Int(ceil(cy+ey))+1)
    var bytes = [UInt8](repeating: 0,count: (x1-x0)*(y1-y0)*4)
    for y in y0..<y1 {
      let dy = Double(y)+0.5-cy
      for x in x0..<x1 {
        let dx = Double(x)+0.5-cx
        let u = a*dx+b*dy+Double(src.width)/2, v = -b*dx+a*dy+Double(src.height)/2
        guard u >= 0, v >= 0, u < Double(src.width), v < Double(src.height) else { continue }
        let ix = Int(floor(u-0.5)), iy = Int(floor(v-0.5))
        let fx = u-0.5-Double(ix), fy = v-0.5-Double(iy)
        let l = max(0,ix), r = min(src.width-1,ix+1), t = max(0,iy), d = min(src.height-1,iy+1)
        let tl = 4*(t*src.width+l), tr = 4*(t*src.width+r)
        let bl = 4*(d*src.width+l), br = 4*(d*src.width+r)
        for k in 0..<4 {
          let top = Double(src.bytes[tl+k])*(1-fx)+Double(src.bytes[tr+k])*fx
          let bottom = Double(src.bytes[bl+k])*(1-fx)+Double(src.bytes[br+k])*fx
          bytes[4*((y-y0)*(x1-x0)+x-x0)+k] = UInt8(top+(bottom-top)*fy)
        }
      }
    }
    return Layer(x: x0,y: y0,width: x1-x0,height: y1-y0,bytes: bytes)
  }

  private func place(_ width: Int, _ height: Int, _ centers: [CGPoint], _ span: Double) throws -> (Int,Int,Double) {
    let slot = Self.slot, left = slot.x, top = slot.y
    let right = left+slot.w-width, bottom = top+slot.h-height
    let cx = left+Int((Double(slot.w-width)/2).rounded(.toNearestOrEven))
    let cy = top+Int((Double(slot.h-height)/2).rounded(.toNearestOrEven))
    let r = max(6,Int((0.104*span).rounded(.toNearestOrEven)))
    var best: (Double,Int,Int,Double)?
    let xs = Set([cx,left+5,right-5,max(left+5,cx-30),min(right-5,cx+30)])
    let ys = Set([cy,bottom-5,min(bottom-5,cy+30)])
    for x in xs where x >= left && x <= right {
      for y in ys where y >= top && y <= bottom {
        var worst = 0.0
        for center in centers {
          let px = Int((Double(x)+center.x).rounded(.toNearestOrEven))
          let py = Int((Double(y)+center.y).rounded(.toNearestOrEven))
          var sum = 0
          for row in (py-r)..<(py+r) {
            for col in (px-r)..<(px+r) {
              let a = foreground.alpha(col,row), b = stars.alpha(col,row)
              sum += b + ((255-b)*a+127)/255
            }
          }
          worst = max(worst,Double(sum)/Double(4*r*r*255))
        }
        let cost = max(0,worst-0.035)*3500 + Double(abs(x-cx)+abs(y-cy))
        let option = (cost,x,y,worst)
        if best.map({ option < $0 }) ?? true { best = option }
      }
    }
    guard let (_,x,y,cover) = best, cover <= 0.18 else { throw GoError.reject("star_overlap") }
    return (x,y,(cover*10000).rounded(.toNearestOrEven)/10000)
  }

  // Separable Lanczos-3 resampling in premultiplied space. Use the same
  // filter on the independently supplied skin mask.
  private struct Weights {
    let start: Int
    let taps: [Double]
    static func axis(_ src: Int, _ dst: Int) -> [Weights] {
      let scale = Double(src)/Double(dst), filter = max(1,scale)
      return (0..<dst).map { i in
        let center = (Double(i)+0.5)*scale
        let lo = max(0,Int(center-3*filter+0.5)), hi = min(src,Int(center+3*filter+0.5))
        let taps = (lo..<hi).map { j -> Double in
          let a = (Double(j)+0.5-center)*Double.pi/filter
          if a == 0 { return 1 }
          return sin(a)*sin(a/3)*3/(a*a)
        }
        let sum = taps.reduce(0,+)
        return Weights(start: lo,taps: taps.map { $0/sum })
      }
    }
  }
  private func scale(_ input: GoHeadResult, _ width: Int, _ height: Int) throws -> (GoRaster,[UInt8]) {
    let cut = input.cut, sw = cut.width, sh = cut.height
    guard input.skin.count == sw*sh, cut.rgba.count == sw*sh*4 else { throw GoError.invalid }
    let xs = Weights.axis(sw,width), ys = Weights.axis(sh,height)
    var rows = [UInt8](repeating: 0,count: width*sh*5)
    for j in 0..<sh {
      for i in 0..<width {
        let table = xs[i]
        var channels = SIMD4<Double>.zero, region = 0.0
        for (index,weight) in table.taps.enumerated() {
          let p = j*sw+table.start+index, a = Int(cut.rgba[4*p+3])
          let r = (Int(cut.rgba[4*p])*a+127)/255
          let g = (Int(cut.rgba[4*p+1])*a+127)/255
          let b = (Int(cut.rgba[4*p+2])*a+127)/255
          channels += SIMD4<Double>(Double(r),Double(g),Double(b),Double(a))*weight
          region += Double(input.skin[p])*weight
        }
        let dst = 5*(j*width+i)
        for k in 0..<4 { rows[dst+k] = UInt8(clamping: Int(channels[k]+0.5)) }
        rows[dst+4] = UInt8(clamping: Int(region+0.5))
      }
    }
    var output = [UInt8](repeating: 0,count: width*height*4)
    var skin = [UInt8](repeating: 0,count: width*height)
    for j in 0..<height {
      let table = ys[j]
      for i in 0..<width {
        var channels = SIMD4<Double>.zero, region = 0.0
        for (index,weight) in table.taps.enumerated() {
          let p = 5*((table.start+index)*width+i)
          channels += SIMD4<Double>(Double(rows[p]),Double(rows[p+1]),Double(rows[p+2]),Double(rows[p+3]))*weight
          region += Double(rows[p+4])*weight
        }
        let p = j*width+i
        let a = UInt8(clamping: Int(channels[3]+0.5))
        for k in 0..<3 {
          let value = Int(UInt8(clamping: Int(channels[k]+0.5)))
          output[4*p+k] = UInt8(clamping: a == 0 ? value : value*255/Int(a))
        }
        output[4*p+3] = a
        skin[p] = UInt8(clamping: Int(region+0.5))
      }
    }
    return (GoRaster(width: width,height: height,rgba: output),skin)
  }

  private func prepare(_ image: GoRaster, _ candidate: GoCandidate, _ compact: Bool) throws
    -> (GoRaster,Int,Int,Double,Double) {
    let result = try GoHead.isolate(image,candidate,compact: compact)
    let cut = result.cut
    guard cut.width > 0, cut.height > 0, result.box.count == 4 else { throw GoError.invalid }
    let zoom = min(Double(Self.slot.w-16)/Double(cut.width),Double(Self.slot.h-15)/Double(cut.height))
    guard zoom <= profile.maxScale*1.20 else { throw GoError.reject("head_scale") }
    let w = Int((Double(cut.width)*zoom).rounded(.toNearestOrEven))
    let h = Int((Double(cut.height)*zoom).rounded(.toNearestOrEven))
    guard w > 0, h > 0 else { throw GoError.reject("head_size") }
    var features = [[CGPoint]](), centers = [CGPoint]()
    for key in ["leftEye","rightEye","outerLips","nose"] {
      guard let lm = candidate.lm[key], !lm.isEmpty else { throw GoError.reject("landmarks") }
      let points = try lm.map { p -> CGPoint in
        guard p.count == 2, p[0].isFinite, p[1].isFinite else { throw GoError.invalid }
        let x = (p[0]*Double(image.width)-Double(result.box[0]))*(Double(w)/Double(cut.width))
        let y = (p[1]*Double(image.height)-Double(result.box[1]))*(Double(h)/Double(cut.height))
        guard x > -1, x < Double(w), y > -1, y < Double(h) else { throw GoError.reject("feature_bounds") }
        return CGPoint(x: x,y: y)
      }
      features.append(points)
      centers.append(CGPoint(x: points.reduce(0) { $0+$1.x }/Double(points.count),
                             y: points.reduce(0) { $0+$1.y }/Double(points.count)))
    }
    let span = hypot(centers[0].x-centers[1].x,centers[0].y-centers[1].y)
    guard span >= 122 else { throw GoError.reject("eye_span") }
    let (x,y,overlap) = try place(w,h,Array(centers.prefix(3)),span)
    let (head,skin) = try scale(result,w,h)
    for points in features {
      for p in points {
        let i = Int(p.x.rounded(.toNearestOrEven)), j = Int(p.y.rounded(.toNearestOrEven))
        guard i >= 0, j >= 0, i < w, j < h, head.rgba[4*(j*w+i)+3] >= 216
        else { throw GoError.reject("feature_gap") }
      }
    }
    let pitch = min(profile.pitchLimits[1],max(profile.pitchLimits[0],span/profile.periodsAcrossEyes))
    var period = (pitch*10).rounded(.toNearestOrEven)/10
    if abs(period-16) < 0.2 { period = 16 }
    let printed = try profile.apply(head,skin: skin,features: features,period: period)
    for p in 0..<(w*h) where head.rgba[4*p+3] != printed.rgba[4*p+3] { throw GoError.invalid }
    return (printed,x,y,period,overlap)
  }

  func render(_ image: GoRaster, _ candidate: GoCandidate) throws
    -> (png: Data, compact: Bool, pitch: Double, overlap: Double) {
    for compact in [false,true] {
      try Task.checkCancellation()
      do {
        let (head,x,y,period,cover) = try prepare(image,candidate,compact)
        return (try compose(head,x,y),compact,period,cover)
      } catch GoError.reject(let reason) {
        if compact { throw GoError.reject(reason) }
      }
    }
    throw GoError.invalid
  }

  func decoration() throws -> Data { try compose(nil,0,0) }

  private func compose(_ head: GoRaster?, _ x: Int, _ y: Int) throws -> Data {
    let w = Self.w, h = Self.h
    var canvas = [UInt8](repeating: 255,count: w*h*4)
    func paint(_ layer: Layer, at dx: Int = 0, _ dy: Int = 0, straight: Bool = false) {
      for j in 0..<layer.height {
        var p = j*layer.width*4
        var q = ((j+dy+layer.y)*w+dx+layer.x)*4
        for _ in 0..<layer.width {
          let a = Int(layer.bytes[p+3])
          if a != 0 {
            for k in 0..<3 {
              let fg = Int(layer.bytes[p+k])*(straight ? a : 255)
              canvas[q+k] = UInt8(clamping: (fg + Int(canvas[q+k])*(255-a)+127)/255)
            }
          }
          p += 4
          q += 4
        }
      }
    }
    try paint(Self.decode(assets["sticker_go.png"],1800,1554),at: 0,101)
    try paint(Self.rotated(Self.decode(assets["sticker_star3.png"],358,424),
                           origin: (471.72332763671875,608),size: (634.20458984375,751.1249389648438),
                           cs: (0.8310950994491577,0.5561302900314331)))
    if let head {
      guard x >= 0, y >= 0, x+head.width <= w, y+head.height <= h else { throw GoError.invalid }
      paint(Layer(x: x,y: y,width: head.width,height: head.height,bytes: head.rgba),straight: true)
    }
    paint(foreground)
    // The exported wordmark is already black on white. Invert to an ink
    // mask, retaining its subpixel offset rather than stretching to the frame.
    let text = try Self.decode(assets["Mind-in-Motion.png"],448,42)
    func ink(_ x: Int, _ y: Int) -> Double {
      let p = 4*(min(41,max(0,y))*448+min(447,max(0,x)))
      let gray = (19595*Int(text.bytes[p])+38470*Int(text.bytes[p+1])+7471*Int(text.bytes[p+2])+32768)>>16
      return Double(255-gray)
    }
    for j in 0..<42 {
      for i in 0..<448 {
        let a = ink(i-1,j-1)*0.453674 + ink(i,j-1)*0.546326
        let b = ink(i-1,j)*0.453674 + ink(i,j)*0.546326
        let value = Int(a*0.446045+b*0.553955)
        let p = 4*((2151+j)*w+675+i)
        for k in 0..<3 { canvas[p+k] = UInt8((Int(canvas[p+k])*(255-value)+127)/255) }
      }
    }
    paint(stars)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let provider = CGDataProvider(data: Data(canvas) as CFData),
          let image = CGImage(width: w,height: h,bitsPerComponent: 8,bitsPerPixel: 32,bytesPerRow: 4*w,space: space,
              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue |
                                      CGBitmapInfo.byteOrder32Big.rawValue),provider: provider,decode: nil,
              shouldInterpolate: false,intent: .defaultIntent) else { throw GoError.invalid }
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output,UTType.png.identifier as CFString,1,nil)
    else { throw GoError.invalid }
    CGImageDestinationAddImage(destination,image,nil)
    guard CGImageDestinationFinalize(destination) else { throw GoError.invalid }
    return output as Data
  }
}
