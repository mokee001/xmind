// GO 1.0.2. Work in the cutout's final pixel grid, with straight sRGB values.
// Keep the original alpha, even on the finest hair at the edge of the mask.
import Foundation

struct GoPrint {
  let name: String
  let periodsAcrossEyes: Double
  let pitchLimits: [Double]
  let faceMidtone: Double
  let warmth: Double
  let hairInk: Double
  let strength: Double
  let maxScale: Double

  static func read(_ data: Data) throws -> GoPrint {
    let p = try JSONDecoder().decode(GoPrint.self, from: data)
    guard p.name == "warm-print", p.pitchLimits.count == 2, p.pitchLimits[0] >= 8,
          p.pitchLimits[0] <= p.pitchLimits[1], p.pitchLimits[1] <= 32,
          (0.05...0.65).contains(p.strength), (5...25).contains(p.periodsAcrossEyes),
          (1...3).contains(p.maxScale), p.hairInk > 0, p.hairInk <= 1,
          p.warmth > 0, p.warmth < 0.5, p.faceMidtone > 0.1, p.faceMidtone < 0.9
    else { throw GoError.invalid }
    return p
  }

  // Three separable extended box filters, including fractional weights at both ends.
  static func blur(_ source: [UInt8], _ w: Int, _ h: Int, _ radius: Double) -> [UInt8] {
    guard radius > 0, w > 0, h > 0 else { return source }
    let variance = radius * radius / 3
    let r = floor((sqrt(12 * variance + 1) - 1) * 0.5)
    let fraction = (2*r + 1) * (r*(r+1) - 3*variance) / (6*(variance - (r+1)*(r+1)))
    let reach = Int(r), scale = 1 << 24
    let inner = Int(Double(scale) / (2*(r+fraction)+1))
    let outer = (scale - (2*reach+1)*inner) / 2
    var a = source, b = [UInt8](repeating: 0, count: source.count)
    for vertical in [false, true] {
      let lines = vertical ? w : h, length = vertical ? h : w
      let stride = vertical ? w : 1, step = vertical ? 1 : w
      for _ in 0..<3 {
        for line in 0..<lines {
          let start = line * step
          var sum = Int(a[start]) * (reach + 1)
          if reach > 0 {
            for k in 1...reach { sum += Int(a[start + min(k, length - 1) * stride]) }
          }
          for x in 0..<length {
            let left = Int(a[start + max(0, x - reach - 1) * stride])
            let right = Int(a[start + min(length - 1, x + reach + 1) * stride])
            let value = inner * sum + outer * (left + right)
            b[start + x * stride] = UInt8((value + scale/2) >> 24)
            sum += right - Int(a[start + max(0, x - reach) * stride])
          }
        }
        swap(&a, &b)
      }
    }
    return a
  }

  private typealias Color = SIMD3<Double>
  private func luminance(_ c: Color) -> Double { 0.299*c.x + 0.587*c.y + 0.114*c.z }
  private func bound(_ t: Double) -> Double { max(0, min(1, t)) }
  private func clipped(_ c: Color) -> Color { Color(bound(c.x), bound(c.y), bound(c.z)) }
  private func smooth(_ t: Double) -> Double { let a = bound(t); return a*a*(3-2*a) }
  private func square(_ t: Double) -> Double { t*t }
  private func median(_ values: inout [Double]) -> Double {
    values.sort()
    let half = values.count / 2
    return (values[half] + values[(values.count - 1) / 2]) * 0.5
  }
  private func sourceColor(_ raster: GoRaster, _ pixel: Int) -> Color {
    let p = pixel * 4
    return Color(Double(raster.rgba[p]), Double(raster.rgba[p+1]), Double(raster.rgba[p+2])) / 255
  }

  private func edges(_ im: GoRaster) -> [UInt8] {
    let w = im.width, h = im.height
    var rows = [UInt8](repeating: 255, count: w*h), result = rows
    for y in 0..<h {
      for x in 0..<w {
        var value: UInt8 = 255
        for i in max(0, x-4)...min(w-1, x+4) { value = min(value, im.rgba[4*(y*w+i)+3]) }
        rows[y*w+x] = value
      }
    }
    for y in 0..<h {
      for x in 0..<w {
        var value: UInt8 = 255
        for j in max(0, y-4)...min(h-1, y+4) { value = min(value, rows[j*w+x]) }
        result[y*w+x] = value
      }
    }
    return Self.blur(result, w, h, 2)
  }

  private struct Geometry {
    let x: Double, y: Double, dx: Double, dy: Double, span: Double
    init(_ left: CGPoint, _ right: CGPoint) throws {
      x = (left.x+right.x)*0.5
      y = (left.y+right.y)*0.5
      span = hypot(right.x-left.x, right.y-left.y)
      guard span.isFinite, span >= 1 else { throw GoError.invalid }
      dx = (right.x-left.x)/(span*span)
      dy = (right.y-left.y)/(span*span)
    }
    func coordinates(_ px: Double, _ py: Double) -> (Double, Double, Double) {
      let sx = px-x, sy = py-y, sy0 = sy - 0.28*span
      return (sx*dx + sy*dy, sy*dx - sx*dy, exp(-0.57 * (sx*sx + sy0*sy0)/(span*span)))
    }
  }
  private struct Correction {
    let cool: Double, bright: Double, deep: Double, boost: Double
  }

  private func measure(_ im: GoRaster, _ mix: [UInt8], _ g: Geometry) throws -> Correction {
    var face = [Double](), warm = [Double](), hair = [Double](), shadow = [Double]()
    for y in 0..<im.height {
      for x in 0..<im.width {
        let p = y*im.width+x
        let (u,v,local) = g.coordinates(Double(x),Double(y))
        let original = sourceColor(im,p), lum = luminance(original)
        if local > 0.71 { shadow.append(lum) }
        if im.rgba[4*p+3] < 245 { continue }
        let skin = Double(mix[p])/255
        if abs(u) < 0.67, v > 0.25, v < 0.88, skin > 0.62 {
          face.append(lum)
          warm.append(original.x - original.y)
        }
        if v < -0.45, v > -1.64, skin < 0.15, lum > 0.012 { hair.append(lum) }
      }
    }
    guard face.count >= 100, !shadow.isEmpty else { throw GoError.invalid }
    let hairMedian = hair.isEmpty ? 0.5 : median(&hair)
    return Correction(cool: bound((warmth-median(&warm))/0.071),
                      bright: bound((median(&face)-faceMidtone)/0.09),
                      deep: smooth((0.46-hairMedian)/0.32),
                      boost: min(0.119,max(0,(0.54-median(&shadow))*0.78)))
  }

  // Lift local facial shadows without losing dark hair or tinting the pupils.
  private func adjust(_ original: Color, _ skin: Double, _ u: Double, _ v: Double,
                      _ local: Double, _ c: Correction) -> Color {
    let lum = luminance(original)
    let ink = skin*smooth((lum-0.19)/0.32)*(1-smooth((lum-0.85)/0.15))
    let shade = 1.36 - 1.88 * exp(-square(u/0.455)-square((v-0.49)/0.7))
    let transfer = Color(0.036,-0.032,-0.046)*c.cool
    let warmSkin = (transfer - 0.046*c.bright*shade)*ink
    let dark = (1-skin)*c.deep*(1-smooth((lum-0.24)/0.48))
    let corrected = clipped(original + warmSkin + Color(0.086,0.057,0.054)*dark)
    return clipped(corrected + c.boost*local*sin(.pi*sqrt(luminance(corrected))))
  }

  private struct Feature {
    let center: CGPoint
    let rx: Double, ry: Double, weight: Double
    func protection(_ x: Double, _ y: Double) -> Double {
      let a = (x-center.x)/rx, b = (y-center.y)/ry, d = a*a+b*b
      return d >= 12 ? 0 : weight*exp(-pow(d,1.45))
    }
  }

  // Four subpixel samples of a 45° halftone cell. Dense ink switches to
  // circular paper holes instead of enlarging circles beyond the cell.
  private func threshold(_ x: Double, _ y: Double, _ inv: Double) -> Double {
    let u = (x+y)*inv, v = (y-x)*inv, d = 0.48*inv
    func cell(_ u: Double, _ v: Double) -> Double {
      let a = abs(u-u.rounded()), b = abs(v-v.rounded())
      let radius2 = a*a+b*b
      if radius2 <= 0.25 { return .pi*radius2 }
      return 1 - .pi*(square(0.5-a)+square(0.5-b))
    }
    return (cell(u-d,v) + cell(u+d,v) + cell(u,v-d) + cell(u,v+d))*0.25
  }

  // Deterministic local paper grain. The generator is independent of system RNGs.
  private struct Grain {
    var state: UInt64 = 85
    var spare: Double?
    mutating func uniform() -> Double {
      state = state &* 6364136223846793005 &+ 1442695040888963407
      return (Double(state >> 11)+0.5) / 9007199254740992.0
    }
    mutating func next() -> Double {
      if let value = spare { spare = nil; return value }
      let r = 0.010*sqrt(-2*log(uniform())), a = 2*Double.pi*uniform()
      spare = r*sin(a)
      return r*cos(a)
    }
  }

  func apply(_ im: GoRaster, skin: [UInt8], features: [[CGPoint]], period: Double) throws -> GoRaster {
    let w = im.width, h = im.height, n = w*h
    guard features.count == 4, skin.count == n, im.rgba.count == 4*n else { throw GoError.invalid }
    var regions = [Feature]()
    for (points,weight) in zip(features,[0.83,0.83,0.52,0.20]) {
      guard !points.isEmpty else { throw GoError.invalid }
      let xs = points.map { $0.x }, ys = points.map { $0.y }
      let center = CGPoint(x: xs.reduce(0,+)/Double(xs.count), y: ys.reduce(0,+)/Double(ys.count))
      let rx = max(32, (xs.max()!-xs.min()!)*0.69)
      let ry = max(29, (ys.max()!-ys.min()!)*0.75)
      regions.append(Feature(center: center,rx: rx,ry: ry,weight: weight))
    }
    let g = try Geometry(regions[0].center, regions[1].center)
    let mix = Self.blur(skin,w,h,22)
    let c = try measure(im,mix,g)
    try Task.checkCancellation()
    var original = [SIMD3<Float>](repeating: .zero, count: n)
    var tones = [UInt8](repeating: 0, count: n)
    for y in 0..<h {
      for x in 0..<w {
        let p = y*w+x, m = Double(mix[p])/255
        let (u,v,local) = g.coordinates(Double(x),Double(y))
        let rgb = adjust(sourceColor(im,p),m,u,v,local,c)
        original[p] = SIMD3<Float>(rgb)
        tones[p] = UInt8(clamping: Int(luminance(rgb)*255))
      }
    }
    let base = Self.blur(tones,w,h,period*0.19), detail = Self.blur(tones,w,h,2.2)
    let edge = edges(im)
    let inv = 1/(period*sqrt(2.0))
    var dots = [[UInt8]](repeating: [UInt8](repeating: 0, count: n), count: 3)
    var coverage = [Float](repeating: 0, count: n), amplitude = coverage
    let hair = 0.29+(hairInk-0.29)*c.deep
    for y in 0..<h {
      if y % 64 == 0 { try Task.checkCancellation() }
      for x in 0..<w {
        let p = y*w+x, m = Double(mix[p])/255
        let px = Double(x), py = Double(y), local = g.coordinates(px,py).2
        let mid = smooth((luminance(Color(original[p]))-0.024)/0.30)
        var protection = 0.0
        for region in regions { protection = max(protection,region.protection(px,py)) }
        var amount = strength*(1-protection)*(0.22+0.78*mid)*(0.61+0.39*local)
        amount *= hair+(1-hair)*m
        amount *= 1+0.85*c.deep*(1-m)*(1-mid)+0.07*c.bright*m
        amplitude[p] = Float(amount*Double(edge[p])/255)
        let cover = bound(1-Double(base[p])/255+0.046*c.bright*m*(1-protection))
        coverage[p] = Float(cover)
        let ink = cover + 0.017 - threshold(px,py,inv)
        dots[0][p] = UInt8(smooth((ink-0.021)/0.17+0.5)*255)
        dots[1][p] = UInt8(smooth(ink/0.17+0.5)*255)
        dots[2][p] = UInt8(smooth((ink+0.018)/0.17+0.5)*255)
      }
    }
    for k in 0..<3 { dots[k] = Self.blur(dots[k],w,h,0.85) }
    var result = im, grain = Grain()
    let shadow = Color(0.76,1.08,1.11), light = Color(1.12,1.02,0.90)
    for p in 0..<n {
      let noise = grain.next()
      if im.rgba[p*4+3] == 0 { continue }
      let rgb = Color(original[p]), m = Double(mix[p])/255
      let lum = luminance(rgb), e = Double(edge[p])/255
      var tone = clipped((rgb-0.46)*1.092+0.46)*Color(1,0.968,0.93)
      tone += Color(0.065,0.018,0.010)*sin(.pi*lum)
      tone += Color(0.19,0.115,0.065)*max(0,0.105-lum)
      tone += (0.45-0.65*c.deep)*(lum-Double(detail[p])/255)*(1-m)
      tone = rgb+(tone-rgb)*(0.55+0.45*m)
      let sat = 1-0.18*smooth((rgb.max()-rgb.min()-0.34)/0.30)
      let neutral = luminance(tone)
      tone = neutral+(tone-neutral)*sat
      for k in 0..<3 {
        let diff = (Double(coverage[p])-Double(dots[k][p])/255)*Double(amplitude[p])
        let printed = tone[k]+diff*(diff < 0 ? shadow[k] : light[k])
        let value = rgb[k]*(1-e)+printed*e+noise
        result.rgba[p*4+k] = UInt8(clamping: Int(value*255+0.5))
      }
    }
    return result
  }
}
extension GoPrint: Decodable {}
