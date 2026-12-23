// GO 1.0.2. Trace the selected Vision instance against the jaw and the
// observed grain of the hair. Coordinates in this file are upright, y-down.
import Foundation

enum GoHead {
  typealias Point = SIMD2<Float>
  @inline(__always) static func clip(_ x: Float, _ a: Float = 0, _ b: Float = 1) -> Float {
    min(b, max(a, x))
  }
  @inline(__always) static func step(_ x: Float) -> Float {
    let t = clip(x)
    return t * t * (3 - 2 * t)
  }
  @inline(__always) static func sq(_ x: Float) -> Float { x * x }
  @inline(__always) static func byte(_ x: Float) -> UInt8 { UInt8(clip(x + 0.5, 0, 255)) }
  @inline(__always) static func gray(_ x: Float) -> UInt8 { byte(x * 255) }
  @inline(__always) static func unit(_ x: UInt8) -> Float { Float(x) / 255 }
  @inline(__always) static func roundInt(_ x: Float) -> Int { Int(x.rounded(.toNearestOrEven)) }
  @inline(__always) static func dot(_ a: Point, _ b: Point) -> Float { a.x * b.x + a.y * b.y }
  static func percentile(_ items: inout [Float], _ p: Double = 0.5) -> Float {
    guard !items.isEmpty else { return 0 }
    items.sort()
    let index = p * Double(items.count - 1)
    let i = Int(index)
    return items[i] + Float(index - Double(i)) * (items[min(items.count - 1, i + 1)] - items[i])
  }

  // Pillow's GaussianBlur uses three extended boxes on each axis. Keep
  // intermediate values at 8 bits just like the input matte and the original
  // structure tensor, without expanding all image planes to floating point.
  struct Grid {
    let w, h: Int
    var n: Int { w * h }
    func blurred(_ source: [UInt8], _ sigma: Float) -> [UInt8] {
      GoPrint.blur(source, w, h, Double(sigma))
    }

    // Rasterize the Catmull–Rom jaw and the projected forehead in the same
    // integer grid. The face stencil is independent of complexion or exposure.
    func stencil(_ line: [Point], _ eye: Point, _ axis: Point, _ normal: Point,
                 _ width: Float) -> [UInt8] {
      let p = [line[0]] + line + [line[line.count - 1]]
      var points = [Point]()
      for j in 0..<(line.count - 1) {
        let a = p[j], b = p[j + 1], c = p[j + 2], d = p[j + 3]
        let quadratic = 2 * a - 5 * b + 4 * c - d
        let cubic = 3 * (b - c) + d - a
        for k in 0..<16 {
          let t = Float(k) / 16
          let offset = (c - a) * t + quadratic * (t * t) + cubic * (t * t * t)
          points.append(b + 0.5 * offset)
        }
      }
      points.append(line[line.count - 1])
      let edges = line.map { dot($0 - eye, axis) / width }
      let lo = edges.min()!, hi = edges.max()!
      for j in 0..<64 {
        let angle = Float(j) * .pi / 63
        let x = (cos(angle) * (hi - lo) + hi + lo) / 2
        let y = -0.51 * sin(angle) - 0.018
        points.append(eye + (x * axis + y * normal) * width)
      }
      var image = [UInt8](repeating: 0, count: n)
      var rows = [[Float]](repeating: [], count: h)
      var last = points[points.count - 1].rounded(.toNearestOrEven)
      for q in points {
        let pt = q.rounded(.toNearestOrEven)
        let a = pt.y <= last.y ? pt : last, b = pt.y <= last.y ? last : pt
        let y0 = max(0, Int(a.y)), y1 = min(h, Int(b.y))
        if y1 > y0 {
          for y in y0..<y1 { rows[y].append(a.x + (Float(y) - a.y) * (b.x - a.x) / (b.y - a.y)) }
        } else if a.y == b.y, Int(a.y) >= 0, Int(a.y) < h {
          let start = max(0, Int(min(a.x, b.x))), end = min(w, Int(max(a.x, b.x)) + 1)
          if start < end { for x in start..<end { image[Int(a.y) * w + x] = 255 } }
        }
        last = pt
      }
      for y in 0..<h {
        rows[y].sort()
        for i in stride(from: 1, to: rows[y].count, by: 2) {
          let start = max(0, Int(floor(rows[y][i - 1] + 0.5)))
          let end = min(w, Int(ceil(rows[y][i] - 0.5)) + 1)
          if start < end { for x in start..<end { image[y * w + x] = 255 } }
        }
      }
      return blurred(image, max(0.85, width * 0.0024))
    }
  }

  struct Geometry {
    let grid: Grid
    let ox, oy: Int
    let eye, axis, normal: Point
    let width, shift, down, span: Float
    let skin: [UInt8]
    var w: Int { grid.w }
    var h: Int { grid.h }
    var n: Int { grid.n }
    var roll: Float { axis.y }
    @inline(__always) func x(_ col: Int) -> Float { (Float(col) - eye.x) / width }
    @inline(__always) func y(_ row: Int) -> Float { (Float(row) - eye.y) / width }
    @inline(__always) func local(_ col: Int, _ row: Int) -> Point {
      let p = Point(x(col), y(row))
      return Point(dot(p, axis), dot(p, normal))
    }

    init(_ image: GoRaster, _ c: GoCandidate) throws {
      let ow = image.width, oh = image.height
      guard (1...2400).contains(ow), (1...2400).contains(oh),
            image.rgba.count == 4 * ow * oh else { throw GoError.invalid }
      func landmarks(_ name: String) throws -> [Point] {
        guard let points = c.lm[name], !points.isEmpty else { throw GoError.reject("landmark_missing") }
        return try points.map { pair in
          guard pair.count == 2, pair.allSatisfy({ $0.isFinite && (-1...2).contains($0) }) else {
            throw GoError.invalid
          }
          return Point(Float(pair[0]) * Float(ow), Float(pair[1]) * Float(oh))
        }
      }
      func mean(_ p: [Point]) -> Point { p.reduce(.zero, +) / Float(p.count) }
      let left = try mean(landmarks("leftEye")), right = try mean(landmarks("rightEye"))
      var line = try landmarks("faceContour")
      let center = (left + right) * 0.5
      let span = hypot(right.x - left.x, right.y - left.y)
      let axis = (right - left) / max(1, span)
      let normal = Point(-axis.y, axis.x)
      let edges = line.map { dot($0, axis) }
      let width = edges.max()! - edges.min()!
      guard width >= 135, axis.x >= 0.77, span / width > 0.28,
            span / width < 0.61, line.count >= 9 else { throw GoError.reject("eye_geometry") }
      if line[0].x > line[line.count - 1].x { line.reverse() }
      let ox = max(0, roundInt(center.x - 1.38 * width)), oy = max(0, roundInt(center.y - 1.62 * width))
      let x1 = min(ow, roundInt(center.x + 1.38 * width)), y1 = min(oh, roundInt(center.y + 1.33 * width))
      guard x1 > ox, y1 > oy else { throw GoError.reject("face_outside_image") }
      let origin = Point(Float(ox), Float(oy)), eye = center - origin
      line = line.map { $0 - origin }
      let shift = clip(((line[0].x + line[line.count - 1].x) * 0.5 - eye.x) / width, -0.16, 0.16)
      let down = line.map { dot($0 - eye, normal) }.max()! / width
      guard down > 0.47, down < 1.12 else { throw GoError.reject("chin_position") }
      let grid = Grid(w: x1 - ox, h: y1 - oy)
      self.grid = grid
      self.ox = ox
      self.oy = oy
      self.eye = eye
      self.axis = axis
      self.normal = normal
      self.width = width
      self.shift = shift
      self.down = down
      self.span = span
      self.skin = grid.stencil(line, eye, axis, normal, width)
    }
  }
}

extension GoHead {
  struct Planes {
    let rgb: [[UInt8]]
    let alpha: [UInt8]
    let color: [[UInt8]]
    let lum, detail: [Float]
    let low, wave, field, xx, yy, xy: [UInt8]
    let skinLight: Float

    @inline(__always) func isHair(_ i: Int, _ skin: UInt8) -> Bool {
      guard field[i] > 80, skin < 21, alpha[i] > 173, Float(low[i]) < 0.79 * skinLight else { return false }
      let r = Int(color[0][i]), g = Int(color[1][i]), b = Int(color[2][i])
      return b - r < 8 && max(r, g, b) - min(r, g, b) < 47
    }

    init(_ image: GoRaster, _ g: Geometry) throws {
      let grid = g.grid, width = g.width
      var rgb = [[UInt8]](repeating: [UInt8](repeating: 0, count: g.n), count: 3)
      var alpha = [UInt8](repeating: 0, count: g.n)
      var lum = [Float](repeating: 0, count: g.n)
      for y in 0..<g.h {
        let row = 4 * ((y + g.oy) * image.width + g.ox)
        for x in 0..<g.w {
          let src = row + 4 * x, i = y * g.w + x
          let r = image.rgba[src], green = image.rgba[src + 1], b = image.rgba[src + 2]
          rgb[0][i] = r
          rgb[1][i] = green
          rgb[2][i] = b
          alpha[i] = image.rgba[src + 3]
          lum[i] = 0.299 * Float(r) + 0.587 * Float(green) + 0.114 * Float(b)
        }
      }
      let rounded = lum.map { byte($0) }
      let low = grid.blurred(rounded, max(1, width * 0.004))
      var samples = [Float](), crown = [Float]()
      let edge = min(0.42, 0.7 * g.span / width)
      var detail = [Float](repeating: 0, count: g.n)
      for row in 0..<g.h {
        for col in 0..<g.w {
          let i = row * g.w + col, uv = g.local(col, row)
          detail[i] = clip((lum[i] - Float(low[i])) / 25, -1, 1)
          if uv.y > 0 && uv.y < 0.43 && abs(uv.x) < 0.30 && g.skin[i] > 242 {
            samples.append(Float(low[i]))
          }
          if abs(uv.x - g.shift) < edge && uv.y < -0.15 && alpha[i] > 127 { crown.append(uv.y) }
        }
      }
      guard !samples.isEmpty, !crown.isEmpty else { throw GoError.reject("missing_skin_or_crown") }
      let high = -percentile(&crown, 0.01)
      guard (0.47...1.47).contains(high) else { throw GoError.reject("crown_height") }
      self.skinLight = percentile(&samples)
      try Task.checkCancellation()
      self.rgb = rgb
      self.lum = lum
      self.alpha = alpha
      self.low = low
      self.detail = detail
      self.color = rgb.map { grid.blurred($0, max(1, width * 0.007)) }
      self.wave = grid.blurred(rounded, max(1, width * 0.012))
      let grad = grid.blurred(rounded, max(0.65, width * 0.001))
      var xx = [UInt8](repeating: 0, count: g.n), yy = xx, xy = xx
      for row in 0..<g.h {
        let top = max(0, row - 1), bottom = min(g.h - 1, row + 1)
        for col in 0..<g.w {
          let left = max(0, col - 1), right = min(g.w - 1, col + 1)
          let i = row * g.w + col
          let dx = (Float(grad[row * g.w + right]) - Float(grad[row * g.w + left])) / Float(max(1, right - left))
          let dy = (Float(grad[bottom * g.w + col]) - Float(grad[top * g.w + col])) / Float(max(1, bottom - top))
          xx[i] = gray(dx * dx / 36)
          yy[i] = gray(dy * dy / 36)
          xy[i] = gray(dx * dy / 72 + 0.5)
        }
      }
      xx = grid.blurred(xx, width * 0.026)
      yy = grid.blurred(yy, width * 0.026)
      xy = grid.blurred(xy, width * 0.026)
      self.xx = xx
      self.yy = yy
      self.xy = xy
      var coherence = [UInt8](repeating: 0, count: g.n)
      for i in 0..<g.n {
        let a = unit(xx[i]) * 36, b = unit(yy[i]) * 36, c = unit(xy[i]) * 72 - 36.28
        coherence[i] = gray(hypot(a - b, 2 * c) / (a + b + 1.1))
      }
      self.field = grid.blurred(coherence, width * 0.018)
    }
  }

  struct Trace {
    let side: Float
    let radius, baseline: [Float]
    let length, hanging, mid, lean: Float

    // Dynamic programming on a 260 x 195 grid. Track a continuous boundary,
    // favoring instance transitions over local fabric or shoulder edges.
    static func path(_ g: Geometry, _ p: Planes, _ side: Float, _ compact: Bool) -> ([Float], [Float]) {
      let rows = 260, cols = 195
      var previous = [Float](repeating: 0, count: cols), current = previous
      var back = [Int](repeating: 0, count: rows * cols)
      var centers = [Float](repeating: 0, count: rows)
      let lean = side * g.roll
      for row in 0..<rows {
        let t = -0.66 + 1.82 * Float(row) / 259
        let center = g.shift - g.roll * clip(t, -0.70, 0.30) * 0.60
        centers[row] = center
        let y = min(g.h - 1, max(0, roundInt(g.eye.y + g.width * t)))
        var prior = 0.761 + 0.03 * lean - 0.13 * sq(max(-t - 0.25, 0))
        prior -= min(0.30, (0.20 - lean * 0.44 + (compact ? 0.08 : 0)) * max(t - 0.11, 0))
        prior -= 0.13 * step((t - 0.64) / 0.46)
        for j in 0..<cols {
          let rad = 0.18 + 0.005 * Float(j)
          func index(_ delta: Float) -> Int {
            let px = roundInt(g.eye.x + g.width * (center + side * (rad + delta)))
            return y * g.w + max(0, min(g.w - 1, px))
          }
          let inner = unit(p.alpha[index(-0.025)]), outer = unit(p.alpha[index(0.025)])
          let l = index(-0.023), r = index(0.023)
          let red = Float(p.color[0][l]), green = Float(p.color[1][l]), blue = Float(p.color[2][l])
          let edgeR = sq(red - Float(p.color[0][r])), edgeG = sq(green - Float(p.color[1][r]))
          let edgeB = sq(blue - Float(p.color[2][r]))
          let edge = clip(sqrt(edgeR + edgeG + edgeB) / 90)
          var cost = sq((rad - prior) / 0.19) + 2.4 * (1 - inner) - 4.5 * max(inner - outer, 0) - 0.80 * edge
          let sat = max(red, green, blue) - min(red, green, blue)
          let fabric = 1.4 * step((sat - 38) / 27) + 1.45 * step((blue - red - 6) / 23)
          cost += step((t - 0.11) / 0.29) * fabric
          cost += 4.4 * step((0.58 - rad) / 0.125) * (1 - step((t - 0.15) / 0.39))
          if row > 0 {
            var best = Float.infinity
            for k in max(0, j - 3)...min(cols - 1, j + 3) {
              let v = previous[k] + 0.23 * sq(Float(k - j))
              if v < best { best = v; back[row * cols + j] = k }
            }
            cost += best
          }
          current[j] = cost
        }
        swap(&current, &previous)
      }
      var trace = [Float](repeating: 0, count: rows)
      var j = previous.firstIndex(of: previous.min()!)!
      for i in (0..<rows).reversed() {
        trace[i] = 0.18 + 0.005 * Float(j)
        j = back[i * cols + j]
      }
      let kernel = (-15...15).map { exp(-0.5 * sq(Float($0) / 5)) }
      let total = kernel.reduce(0, +)
      var radii = [Float](repeating: 0, count: rows)
      for i in 0..<rows {
        for k in -15...15 { radii[i] += kernel[k + 15] * trace[max(0, min(rows - 1, i + k))] / total }
      }
      func interpolate(_ values: [Float]) -> [Float] {
        (0..<g.h).map { row in
          let z = clip((g.y(row) + 0.66) * 259 / 1.82, 0, 259)
          let k = Int(z)
          return values[k] + (values[min(259, k + 1)] - values[k]) * (z - Float(k))
        }
      }
      return (interpolate(radii), interpolate(centers))
    }

    init(_ g: Geometry, _ p: Planes, _ side: Float, _ compact: Bool) {
      self.side = side
      let (radius, baseline) = Trace.path(g, p, side, compact)
      self.radius = radius
      self.baseline = baseline
      let lean = clip(g.roll * side, -0.43, 0.43)
      self.lean = lean
      func supported(_ col: Int, _ row: Int, _ z: Float) -> Bool {
        let i = row * g.w + col
        return z > 0.235 && z < radius[row] && g.local(col, row).y > 0.03 && p.isHair(i, g.skin[i])
      }
      func support(_ row: Int) -> Float {
        var count = 0
        for col in 0..<g.w {
          let z = side * (g.x(col) - baseline[row])
          if supported(col, row, z) { count += 1 }
        }
        return Float(count) / g.width
      }
      var samples = [Float](repeating: 0, count: 46)
      for k in samples.indices {
        let point = max(0, g.eye.y + (0.015 + Float(k) * 0.026) * g.width)
        if point > Float(g.h - 1) { continue }
        let row = Int(point), a = support(row), b = support(min(g.h - 1, row + 1))
        samples[k] = a + (b - a) * (point - Float(row))
      }
      let start = max(0.09, 0.27 + 0.4 * lean)
      let filter: [Float] = [0.15, 0.25, 0.30, 0.2, 0.1]
      var end: Float = 0.015 + 45 * 0.026
      for k in samples.indices {
        let t = 0.015 + 0.026 * Float(k)
        if t < start { continue }
        var avg: Float = 0
        for j in -2...2 where samples.indices.contains(k - j) { avg += samples[k - j] * filter[j + 2] }
        if avg < 0.082 { end = t; break }
      }
      let natural = min(g.down + 0.19 + 0.185 * lean, end + 0.007)
      let length = max(natural - (compact ? 0.092 : 0), start)
      self.length = length
      self.hanging = step((length - 0.31) / 0.39)
      var supportX = [Float]()
      for row in 0..<g.h where g.y(row) > length - 0.16 && g.y(row) < length - 0.025 {
        for col in 0..<g.w {
          let z = side * (g.x(col) - baseline[row])
          if supported(col, row, z) { supportX.append(z) }
        }
      }
      mid = supportX.count > 16 ? clip(percentile(&supportX), 0.36, 0.72) : 0.56
    }
  }
}

extension GoHead {
  static func sideMask(_ g: Geometry, _ p: Planes, _ t: Trace, _ locks: Locks,
                       _ silhouette: inout [Float], _ fringe: inout [Float]) {
    let side = t.side, lean = t.lean, long = t.hanging
    for row in 0..<g.h {
      let y = g.y(row), delta = t.length - y
      let rad = t.radius[row] + 0.006 + 0.10 * step((-y - 0.33) / 0.29) - 0.038 * step((y - 0.14) / 0.23)
      var center = t.mid + 0.055 * long - 0.088 * long * step((delta + 0.01) / 0.13)
      center += 0.07 * long * step((delta - 0.11) / 0.32)
      let gate = 0.255 + 0.066 * step((y - 0.29) / 0.54) - 0.19 * lean
      let edge = gate + 0.033 * sin(6.2 * y + lean) + 0.032 * y * y - 0.055 * step((y - 0.66) / 0.26)
      let reach = max(0, delta)
      let taper = sqrt(reach + 0.001) * (0.23 * long + 0.19) + 0.35 * reach
      for col in 0..<g.w {
        let i = row * g.w + col, uv = g.local(col, row), v = uv.y
        let z = side * (g.x(col) - t.baseline[row])
        // A lock on the other half cannot influence this pixel beyond its feather.
        if z < -0.12 { continue }
        let detail = p.detail[i], field = unit(p.field[i])
        var distance = rad - z, inner = edge
        let travel = z - center
        var tip = min(delta - 0.28 * sq(travel - 0.02), taper - abs(travel))
        if long < 0.45 {
          tip = delta + 0.080 - 0.74 * max(z - 0.54, 0) - 0.43 * sq(z - 0.5)
          let turn = step((0.92 - z) / 0.44)
          let sweep = 0.252 + 0.185 * turn + 0.085 * turn * turn * turn + 0.12 * long
          tip = min(tip + 0.12, sweep - v, 0.27 - v + clip(-lean, 0, 0.35) * 1.18 + 0.24 * long)
          tip += step((0.12 - abs(tip)) / 0.1) * 0.025 * detail
          tip += 0.040 * (field - 0.32) + 0.014 * detail
        }
        locks.apply(col, row, z, y, &inner, &distance, &tip)
        if long < 0.45 { tip = max(tip, min(delta - 0.046, z - 0.56)) }
        let outer = side * (uv.x - g.shift * 0.55)
        let lock = min(z - inner, tip, distance, outer - 0.20 + 0.11 * lean)
        var fine = long > 0.45 ? step((0.31 - delta) / 0.17) : step((z - 0.335) / 0.14) * step((y + 0.44) / 0.16)
        fine *= step((0.12 - abs(lock)) / 0.095)
        fringe[i] = max(fringe[i], fine)
        if z < 0 { continue }
        var mask = max(lock, min(0.105 - v, distance))
        let stroke = clip((p.lum[i] - Float(p.wave[i]) + detail * 4) / 17, -1, 1)
        let focus = step((0.075 - abs(mask)) / 0.06) * step((v - 0.15) / 0.20)
        mask += focus * (0.018 * stroke + 0.045 * (field - 0.34)) * (1 - 0.92 * fine)
        mask += fine * 0.0021 * stroke
        silhouette[i] = step(0.5 + mask / (0.022 - 0.012 * fine) + detail * (0.21 - 0.12 * fine))
      }
    }
  }

  static func removeFabric(_ g: Geometry, _ p: Planes, _ matte: inout [Float], _ fringe: [Float]) {
    let weave = g.grid.blurred(p.detail.map { gray(abs($0)) }, g.width * 0.024)
    for row in 0..<g.h {
      let y = g.y(row)
      for col in 0..<g.w {
        let i = row * g.w + col, uv = g.local(col, row), u = abs(uv.x), v = uv.y
        let r = Float(p.color[0][i]), green = Float(p.color[1][i]), b = Float(p.color[2][i])
        let chroma = max(r, green, b) - min(r, green, b)
        let band = step((max(v, y) - 0.015) / 0.19) * step((u - 0.18) / 0.15)
        let cloth = max(step((b - r - 1) / 12), step((chroma - 40) / 28))
        let warm = step((r - b - 11) / 20)
        let low = Float(p.low[i]) / max(p.skinLight, 60)
        let light = step((low - 0.57) / 0.21)
        let throat = step((v - 0.32) / 0.20) * step((0.63 - u) / 0.18)
        matte[i] *= 1 - band * cloth
        matte[i] *= 1 - step((v - 0.29) / 0.15) * throat * max(light, warm * step((low - 0.31) / 0.28))
        var fabric = step((0.33 - unit(p.field[i])) / 0.20) * step((v - 0.28) / 0.145)
        fabric *= step((unit(weave[i]) - 0.105) / 0.13)
        matte[i] *= 1 - 0.98 * fabric * step((u - 0.36) / 0.135)
        let diff = Float(p.rgb[1][i]) - Float(p.rgb[0][i])
        let spill = max(step((diff - 4) / 14), step((-diff - 24) / 30))
        matte[i] *= 1 - spill * step((v - 0.38) / 0.16) * (1 - unit(g.skin[i]))
      }
    }
    let norm = g.grid.blurred(matte.map(gray), max(0.8, g.width * 0.0075))
    for row in 0..<g.h {
      for col in 0..<g.w {
        let i = row * g.w + col, uv = g.local(col, row), u = abs(uv.x - g.shift), v = uv.y
        let limit = step((unit(norm[i]) - 0.30) / 0.40 + p.detail[i] * 0.17)
        let silhouette = limit + (0.23 + 0.61 * fringe[i]) * (matte[i] - limit)
        var ear = step((0.35 - v) / 0.08) * step((0.65 - u) / 0.070) * step((0.43 - abs(v)) / 0.10)
        ear *= step((u - 0.35) / 0.08) * step((v + 0.08) / 0.16)
        let raw = unit(p.alpha[i]) * max(unit(g.skin[i]), silhouette, ear * step((0.32 - v) / 0.10) * (1 - fringe[i]))
        matte[i] = raw * step((raw - 0.012) / 0.11)
      }
    }
    let body = g.grid.blurred(matte.map(gray), g.width * 0.025)
    for row in 0..<g.h {
      for col in 0..<g.w {
        let i = row * g.w + col, below = step((g.local(col, row).y - 0.33) / 0.11)
        let gap = (1 - step((unit(body[i]) - 0.13) / 0.29)) * (1 - 0.946 * fringe[i])
        matte[i] *= 1 - below * (1 - unit(g.skin[i])) * gap
      }
    }
  }

  // Flood-fill on the reduced matte starting just below the eyes. Retain a
  // two-pixel halo on that grid and interpolate it back onto the true alpha.
  static func connected(_ g: Geometry, _ raw: inout [Float]) throws {
    let w = max(1, g.w / 4), h = max(1, g.h / 4)
    let rx = Float(g.w) / Float(w), ry = Float(g.h) / Float(h)
    var small = [UInt8](repeating: 0, count: w * h)
    for row in 0..<h {
      let top = Int(Float(row) * ry + 0.5), bottom = min(g.h, Int(Float(row + 1) * ry + 0.5))
      for col in 0..<w {
        let left = Int(Float(col) * rx + 0.5), right = min(g.w, Int(Float(col + 1) * rx + 0.5))
        var sum = 0
        for y in top..<bottom {
          var line = 0
          for x in left..<right { line += Int(gray(raw[y * g.w + x])) }
          sum += (line + (right - left) / 2) / (right - left)
        }
        if (sum + (bottom - top) / 2) / (bottom - top) > 92 { small[row * w + col] = 1 }
      }
    }
    let seed = g.eye + g.normal * (0.22 * g.width)
    let x = Int(seed.x / rx), y = Int(seed.y / ry)
    guard (0..<w).contains(x), (0..<h).contains(y), small[y * w + x] == 1 else {
      throw GoError.reject("face_disconnected")
    }
    var stack = [y * w + x]
    small[stack[0]] = 2
    var keep = [UInt8](repeating: 0, count: w * h)
    while let i = stack.popLast() {
      let x = i % w, y = i / w
      func visit(_ j: Int) {
        if small[j] == 1 { small[j] = 2; stack.append(j) }
      }
      if x > 0 { visit(i - 1) }
      if x + 1 < w { visit(i + 1) }
      if y > 0 { visit(i - w) }
      if y + 1 < h { visit(i + w) }
      for b in max(0, y - 2)...min(h - 1, y + 2) {
        for a in max(0, x - 2)...min(w - 1, x + 2) { keep[b * w + a] = 255 }
      }
    }
    for row in 0..<g.h {
      let sy = clip((Float(row) + 0.5) / ry - 0.5, 0, Float(h - 1)), y0 = Int(sy), y1 = min(h - 1, y0 + 1)
      let fy = sy - Float(y0)
      for col in 0..<g.w {
        let sx = clip((Float(col) + 0.5) / rx - 0.5, 0, Float(w - 1)), x0 = Int(sx), x1 = min(w - 1, x0 + 1)
        let fx = sx - Float(x0)
        let a = Float(keep[y0 * w + x0]) * (1 - fx) + Float(keep[y0 * w + x1]) * fx
        let b = Float(keep[y1 * w + x0]) * (1 - fx) + Float(keep[y1 * w + x1]) * fx
        raw[row * g.w + col] *= unit(byte(a * (1 - fy) + b * fy))
      }
    }
  }
}

extension GoHead {
  // Preserve soft hair while suppressing low-resolution segmentation teeth.
  // Only decontaminate bright sky pixels near the crown, never the face.
  static func refine(_ g: Geometry, _ p: Planes, _ alpha: inout [Float], _ fringe: [Float]) -> [Float] {
    let first = g.grid.blurred(alpha.map(gray), 0.67)
    let near = g.grid.blurred(first, max(1, g.width * 0.0045))
    for i in alpha.indices { alpha[i] = unit(first[i]) * step((unit(near[i]) - 0.065) / 0.21) }
    let ring = g.grid.blurred(alpha.map(gray), max(1, g.width * 0.006))
    for i in alpha.indices {
      let r = unit(ring[i])
      let target = step((r - 0.19) / 0.62 + 0.16 * p.detail[i])
      alpha[i] += 0.46 * (target - alpha[i]) * step((0.46 - abs(r - 0.5)) / 0.31)
    }
    let fibre = g.grid.blurred(alpha.map(gray), max(1, g.width * 0.020))
    for i in alpha.indices {
      let rim = step((0.93 - unit(fibre[i])) / 0.66) * fringe[i] * (1 - unit(g.skin[i]))
      let reduction = 0.084 + 0.095 * step((28 - p.lum[i]) / 18) - 0.35 * p.detail[i]
      alpha[i] = clip(alpha[i] * clip(1 - rim * reduction, 0.54, 1.28))
    }
    let soft = g.grid.blurred(alpha.map(gray), 0.93)
    var samples = [Float]()
    for row in 0..<g.h {
      for col in 0..<g.w {
        let i = row * g.w + col, uv = g.local(col, row)
        alpha[i] = 0.57 * alpha[i] + 0.43 * unit(soft[i])
        if uv.y < -0.31 && p.alpha[i] > 247 && abs(uv.x) < 0.39 { samples.append(p.lum[i]) }
      }
    }
    var color = [Float](repeating: 1, count: g.n)
    if !samples.isEmpty {
      let dark = step((125 - percentile(&samples)) / 88)
      let support = g.grid.blurred(alpha.map(gray), g.width * 0.048)
      for row in 0..<g.h {
        for col in 0..<g.w {
          let i = row * g.w + col, v = g.local(col, row).y
          let sky = step((-v - 0.37) / 0.22) * step((0.96 - unit(support[i])) / 0.36) * dark
          let correction = sky * step((p.lum[i] - 93) / 140)
          alpha[i] *= 1 - correction
          color[i] = 1 - 0.77 * correction
        }
      }
    }
    return color
  }

  static func validate(_ g: Geometry, _ alpha: [Float], _ image: GoRaster,
                       _ candidate: GoCandidate) throws -> (Int, Int, Int, Int) {
    var face = 0, covered = 0, neck = 0, leak = 0
    var left = 0, top = 0, right = 0, bottom = 0
    var x0 = g.w, y0 = g.h, x1 = 0, y1 = 0
    for row in 0..<g.h {
      for col in 0..<g.w {
        let i = row * g.w + col, uv = g.local(col, row), opaque = alpha[i] > 0.55
        if g.skin[i] > 247 { face += 1; if opaque { covered += 1 } }
        if abs(uv.x) < 0.085 && uv.y > g.down + 0.025 { neck += 1; if opaque { leak += 1 } }
        if opaque {
          if col == 0 { left += 1 }
          if row == 0 { top += 1 }
          if col == g.w - 1 { right += 1 }
          if row == g.h - 1 { bottom += 1 }
        }
        if gray(alpha[i]) > 10 {
          x0 = min(x0, col); y0 = min(y0, row); x1 = max(x1, col + 1); y1 = max(y1, row + 1)
        }
      }
    }
    guard face > 0, Float(covered) / Float(face) >= 0.96 else { throw GoError.reject("face_coverage") }
    guard neck == 0 || Float(leak) / Float(neck) <= 0.006 else { throw GoError.reject("neck_bridge") }
    for other in candidate.otherFaces {
      guard other.count == 4, other.allSatisfy({ $0.isFinite && (-1...2).contains($0) }) else { throw GoError.invalid }
      let ow = Double(image.width), oh = Double(image.height)
      let lx = max(0, Int(((other[0] - 0.44 * other[2]) * ow).rounded(.toNearestOrEven)) - g.ox)
      let ly = max(0, Int(((other[1] - 0.43 * other[3]) * oh).rounded(.toNearestOrEven)) - g.oy)
      let rx = min(g.w, Int(((other[0] + 0.44 * other[2]) * ow).rounded(.toNearestOrEven)) - g.ox)
      let ry = min(g.h, Int(((other[1] + 0.45 * other[3]) * oh).rounded(.toNearestOrEven)) - g.oy)
      if lx >= rx || ly >= ry { continue }
      var overlap = 0
      for row in ly..<ry { for col in lx..<rx where alpha[row * g.w + col] > 0.55 { overlap += 1 } }
      if Float(overlap) > 0.002 * sq(g.width) { throw GoError.reject("other_face") }
    }
    guard Float(max(left, top, right, bottom)) / g.width <= 0.048 else { throw GoError.reject("clipped_border") }
    guard x1 > x0, y1 > y0 else { throw GoError.reject("empty_head") }
    let aspect = Float(x1 - x0) / Float(y1 - y0)
    guard aspect > 0.52, aspect < 1.52 else { throw GoError.reject("head_aspect") }
    return (x0, y0, x1, y1)
  }

  static func isolate(_ image: GoRaster, _ candidate: GoCandidate, compact: Bool) throws -> GoHeadResult {
    try Task.checkCancellation()
    let g = try Geometry(image, candidate)
    let p = try Planes(image, g)
    var alpha = [Float](repeating: 0, count: g.n), fringe = alpha
    for side: Float in [-1, 1] {
      try Task.checkCancellation()
      let trace = Trace(g, p, side, compact)
      sideMask(g, p, trace, Locks(g, p, trace), &alpha, &fringe)
    }
    try Task.checkCancellation()
    removeFabric(g, p, &alpha, fringe)
    try connected(g, &alpha)
    let color = refine(g, p, &alpha, fringe)
    let (x0, y0, x1, y1) = try validate(g, alpha, image, candidate)
    let w = x1 - x0, h = y1 - y0
    var rgba = [UInt8](repeating: 0, count: 4 * w * h), skin = [UInt8](repeating: 0, count: w * h)
    let inner = g.grid.blurred(alpha.map(gray), g.width * 0.009)
    for channel in 0..<3 {
      try Task.checkCancellation()
      var plane = [UInt8](repeating: 0, count: g.n)
      for i in plane.indices { plane[i] = byte(Float(p.rgb[channel][i]) * color[i] * alpha[i]) }
      let average = g.grid.blurred(plane, g.width * 0.009)
      for y in 0..<h {
        for x in 0..<w {
          let i = (y0 + y) * g.w + x0 + x, j = y * w + x
          if channel == 0 {
            rgba[4 * j + 3] = gray(alpha[i])
            skin[j] = g.skin[i]
          }
          guard alpha[i] >= 0.002 else { continue }
          let value = Float(p.rgb[channel][i]) * color[i]
          let avg = Float(average[i]) / max(0.04, unit(inner[i]))
          let near = 1 - step((alpha[i] - 0.1) / 0.85)
          rgba[4 * j + channel] = byte(value + near * 0.68 * (avg - value))
        }
      }
    }
    return GoHeadResult(cut: GoRaster(width: w, height: h, rgba: rgba), skin: skin,
                        box: [g.ox + x0, g.oy + y0, g.ox + x1, g.oy + y1])
  }
}
