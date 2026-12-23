// GO 1.0.2. Model the open tips in the local hair direction, separately
// for a hanging lock and for the short sweep from the temple to the ear.
import Foundation

extension GoHead {
  struct Locks {
    struct Anchor {
      let x, depth, taper: Float
      let fine: Bool
    }
    let trace: Trace
    let flow, pivot, level, extend, weight, gain: Float
    let anchors: [Anchor]
    let peaks: [Float]
    let region: (x0: Int, x1: Int, y0: Int, y1: Int)

    private struct Sample {
      let z, t, detail, diff, xy: Float
    }
    private static func grain(_ samples: [Sample], _ bins: Int, _ radius: Int,
                              _ sigma: Float, _ index: (Sample) -> Float?) -> [Float] {
      var counts = [Float](repeating: 0, count: bins), detail = counts, avg = counts
      for sample in samples {
        guard let x = index(sample) else { continue }
        let k = min(bins - 1, max(0, roundInt(x * 1000 + Float(bins) / 2)))
        counts[k] += 1
        detail[k] += sample.detail
      }
      let kernel = (-radius...radius).map { exp(-0.5 * sq(Float($0) / sigma)) }
      for k in avg.indices {
        var sum: Float = 0, n: Float = 0
        for j in max(0, k - radius)...min(bins - 1, k + radius) {
          let w = kernel[j - k + radius]
          n += w * counts[j]
          sum += w * detail[j]
        }
        avg[k] = sum / max(bins == 1200 ? 0.1 : 0.01, n)
      }
      return avg
    }
    private static func seams(_ samples: [Sample], _ t: Trace, _ flow: Float, _ width: Float,
                              _ gain: Float, _ weight: Float, _ extend: Float) -> [Anchor] {
      let density = grain(samples, 1100, 30, max(3.8, 2200 / width)) { point in
        let arc = point.z - t.mid
        let base = fallingBase(arc, t.length - point.t, flow, extend, weight)
        return base < 0.14 && base > -0.01 ? arc + flow * base * (2.36 - 7.2 * base) : nil
      }
      var result = [Anchor]()
      for j in -2..<2 {
        let n = Float(j)
        let peak = roundInt(550 + 1000 * (0.124 * n - 0.003 + 0.012 * sin(n * 2.25)))
        var best = Float.infinity, anchor: Float = 0
        for k in -21...21 {
          let score = density[peak + k] + 0.068 * sq(Float(k) / 21)
          if score < best { best = score; anchor = Float(peak + k - 550) / 1000 }
        }
        let depth = (0.064 + 0.017 * cos(1.49 * n + 0.16) + 0.023 * clip(-best, -0.1, 0.4)) * gain
        let taper = 0.52 + 0.09 * sin(2.12 * n + 0.8) - 0.094 * step((width - 440) / 240)
        result.append(Anchor(x: anchor, depth: depth, taper: taper, fine: j % 2 == 0))
      }
      return result
    }
    private static func ridges(_ samples: [Sample], _ pivot: Float, _ level: Float,
                               _ flow: Float, _ width: Float) -> [Float] {
      func project(_ point: Sample) -> Float? {
        let dz = point.z - pivot
        return point.t - level - flow * dz - 0.42 * dz * dz
      }
      let a = grain(samples, 1200, 70, max(3.2, 1400 / width), project)
      let b = grain(samples, 1200, 70, 14, project)
      var profile = zip(a, b).map { $0 - $1 }
      let mean = profile.reduce(0, +) / 1200
      let scale = sqrt(profile.reduce(0) { $0 + sq($1 - mean) } / 1200) + 0.04
      profile = profile.map { clip($0 / scale, -2, 2) }
      var values = [Float](repeating: 0, count: 1200)
      let spacing: Float = 0.058
      for j in -6...6 {
        let n = Float(j)
        let base = spacing * (n + 0.14 + 0.075 * sin(n * 3.63 + 0.66))
        var best = -Float.infinity, pos = 0
        for k in profile.indices {
          let delta = Float(k - 600) / 1000 - base
          guard abs(delta) < spacing * 0.22 else { continue }
          let score = -profile[k] - 1.8 * sq(delta / (0.23 * spacing))
          if score > best { best = score; pos = k }
        }
        guard best.isFinite else { continue }
        let strength = 0.98 + 0.15 * sin(n * 2.39 + 0.65) - 0.1 * profile[pos]
        for k in values.indices {
          let offset = Float(k - pos) / (1000 * spacing)
          let gap = exp(-5.7 * pow(abs(offset), 1.06))
          values[k] += strength * gap + 0.37 * exp(-12 * abs(offset - 0.19))
        }
      }
      return values.map { 0.053 * (0.16 - $0) }
    }

    init(_ g: Geometry, _ p: Planes, _ t: Trace) {
      let vertical = t.hanging > 0.45
      let top = vertical ? t.length - 0.54 : -0.61
      let bottom = vertical ? t.length + 0.16 : t.length + 0.31
      var samples = [Sample]()
      var x0 = g.w, x1 = -1, y0 = g.h, y1 = -1
      for row in 0..<g.h where g.y(row) > top && g.y(row) < bottom {
        let y = g.y(row)
        for col in 0..<g.w {
          let z = t.side * (g.x(col) - t.baseline[row])
          guard z > -0.08, z < 1.18 else { continue }
          x0 = min(x0, col); x1 = max(x1, col); y0 = min(y0, row); y1 = max(y1, row)
          let i = row * g.w + col
          guard p.alpha[i] > 147, g.skin[i] < 115, z > 0.12, z < t.radius[row] + 0.03,
                p.field[i] > 73 else { continue }
          let include = vertical ? (y > t.length - 0.17 && y < t.length - 0.026 && abs(z - t.mid) < 0.15)
                                 : (y < 0.105 && y > -0.13 && z > 0.54 && z < 0.99)
          if include {
            let diff = (unit(p.xx[i]) - unit(p.yy[i])) * 36
            samples.append(Sample(z: z, t: y, detail: p.detail[i], diff: diff, xy: unit(p.xy[i]) * 72 - 36.28))
          }
        }
      }
      self.region = (x0, x1, y0, y1)
      self.trace = t
      var slope: Float = vertical ? 0.28 : 0.62
      if samples.count >= 20 {
        var dx = samples.map { $0.diff }, xy = samples.map { $0.xy }
        let a = percentile(&dx) * (vertical ? 1 : -1), b = percentile(&xy) * t.side
        slope = clip(-2 * b / max(0.01, a + hypot(a, 2 * b)), -1.2, 1.2)
      }
      if vertical {
        let flow = clip(0.26 + 1.18 * slope, -0.92, 1.12)
        let extend = step((t.lean + 0.02) / 0.28) * step((0.53 - t.mid) / 0.13)
        let weight = step((flow + 0.15) / 0.78) * (0.57 + 0.43 * extend)
        let gain = clip(580 / g.width, 0.86, 1.43)
        self.flow = flow; self.extend = extend; self.weight = weight; self.gain = gain
        self.anchors = Self.seams(samples, t, flow, g.width, gain, weight, extend)
        self.pivot = 0; self.level = 0; self.peaks = []
      } else {
        var z = samples.map { $0.z }
        let edge = percentile(&z, 0.95)
        var heights = samples.filter { $0.z > edge - 0.055 }.map { $0.t }
        let level = clip(percentile(&heights), -0.09, 0.04)
        let flow = clip(0.20 + 0.38 * slope, 0.40, 0.89)
        let pivot = clip(edge, 0.64, 0.91) - 0.036
        self.flow = flow; self.pivot = pivot; self.level = level
        self.extend = 0; self.weight = 0; self.gain = 0; self.anchors = []
        self.peaks = Float(samples.count) >= g.width * 0.25 && edge >= 0.62
          ? Self.ridges(samples, pivot, level, flow, g.width) : []
      }
    }

    private static func fallingBase(_ arc: Float, _ delta: Float, _ flow: Float,
                                    _ extend: Float, _ weight: Float) -> Float {
      let fall = 0.236 * arc - 0.42 * sq(arc) + 0.009 * extend
      let rounded = 0.36 * flow * arc - 1.88 * sq(arc)
      return delta - 0.015 + weight * fall + (1 - weight) * rounded
    }
    func apply(_ col: Int, _ row: Int, _ z: Float, _ y: Float,
               _ inner: inout Float, _ distance: inout Float, _ tip: inout Float) {
      guard col >= region.x0, col <= region.x1, row >= region.y0, row <= region.y1 else { return }
      if !anchors.isEmpty {
        let rise = y - trace.length, arc = z - trace.mid
        let base = Self.fallingBase(arc, -rise, flow, extend, weight)
        let coord = arc + flow * base * (2.36 - 7.2 * base)
        let factor = 1 - 0.23 * step((-arc - 0.10) / 0.11)
        var limit = base
        for seam in anchors {
          let cross = coord - seam.x
          limit = min(limit, max(-cross * 0.93, cross * 1.73) - (seam.depth * factor - base) * seam.taper)
          if seam.fine { limit = min(limit, abs(cross + 0.029) - (0.032 * gain - base) * 0.34) }
        }
        var cap = 0.155 - arc + 0.061 * step((-rise - 0.07) / 0.235)
        cap += -0.047 * step((rise + 0.127) / 0.099) + 0.027 * step((rise + 0.049) / 0.062)
        let straight = step((0.8 - abs(flow)) / 0.64)
        cap -= (0.05 + 0.025 * straight) * step((rise + 0.10) / 0.11) * (1 - extend)
        let outside = arc - 0.124 - 0.54 * rise - 2.3 * sq(rise)
        let spur = min(0.007 - rise, 0.012 * step((0.024 - rise) / 0.076) - abs(outside))
        let a = step((rise + 0.37) / 0.115)
        tip += a * (min(limit, max(cap, spur)) - tip)
        var inside = trace.mid - (0.226 + 0.126 * extend) + 1.35 * sq(rise + 0.205)
        inside += 8.2 * sq(max(rise + 0.20, 0))
        inner += step((rise + 0.515) / 0.208) * (max(inside, 0.022) - inner)
        distance += a * 0.067
      } else if !peaks.isEmpty {
        let down = y - level
        let bundle = down - flow * (z - pivot) - 0.42 * sq(z - pivot)
        let k = clip(1000 * bundle + 600, 0, 1199), i = Int(k)
        let offset = peaks[i] + (k - Float(i)) * (peaks[min(1199, i + 1)] - peaks[i])
        let bend = 0.040 * step((down + 0.19) / 0.15) + 0.018 * step((down + 0.38) / 0.275)
        let radial = pivot - 0.060 + bend + offset * step((down + 0.216) / 0.154) - 0.91 * max(bundle - 0.001, 0)
        let sweep = min(radial - z, 0.109 - bundle)
        let curl = pivot - 0.131 - 0.041 * down - 4.72 * sq(down - 0.151)
        let strand = min(0.016 * step((0.265 - down) / 0.101) - abs(z - curl), 0.247 - down)
        let cheek = pivot - 0.070 - 0.83 * down - z - 0.023 * step((down - 0.091) / 0.093)
        let folded = max(sweep, min(pivot - 0.148 - z, cheek), strand)
        let a = step((down + 0.495) / 0.16) * step((0.49 - down) / 0.068) * step((z - 0.32) / 0.07)
        distance += a * (min(distance + 0.05, folded) - distance)
      }
    }
  }
}
