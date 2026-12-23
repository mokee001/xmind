// Run on macOS 14+ from the repository root. No user photo or network access.
import Foundation
import CryptoKit
import ImageIO

struct DailyAlbumPhoto: Sendable {
  let id: String
  let url: URL
  let taken: Date?
  let latitude: Double?
  let longitude: Double?
}

struct DailyAlbumResult: Sendable {
  let png: Data
  let ids: [String]
  let report: Data
}

@available(macOS 14, *)
func verifyGo() throws {
  let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
  let resources = root.appendingPathComponent("photo-wall-app/modules/local-photo-curation/ios/Resources")
  let manifest = root.appendingPathComponent("assets/templates/go_model_1/package/manifest.json")
  let files = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: manifest))
  precondition(files.count == 8)
  var assets = [String: Data]()
  for (key, expected) in files {
    let name = "go_model_1--" + key + (key.hasSuffix(".png") ? ".bin" : "")
    let data = try Data(contentsOf: resources.appendingPathComponent(name))
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    precondition(digest == expected)
    assets[key] = data
  }
  let empty = try GoTemplate.render(photos: [], assets: assets, progress: { _ in })
  let report = try JSONSerialization.jsonObject(with: empty.report) as! [String: Any]
  precondition(report["status"] as? String == "decoration_only" && empty.ids.isEmpty)
  let source = CGImageSourceCreateWithData(empty.png as CFData, nil)!
  let poster = CGImageSourceCreateImageAtIndex(source, 0, nil)!
  precondition(poster.width == 1800 && poster.height == 2400)
  let missing = DailyAlbumPhoto(id: String(repeating: "a", count: 64),
    url: root.appendingPathComponent(UUID().uuidString), taken: nil, latitude: nil, longitude: nil)
  do {
    _ = try GoTemplate.render(photos: [missing], assets: assets, progress: { _ in })
    fatalError("Missing originals must not generate an empty poster")
  } catch GoError.pending {}
  let layout = try GoLayout(assets: assets)
  assets["sticker_go.png"] = Data([0])
  do {
    _ = try GoLayout(assets: assets)
    fatalError("Changed design layer was accepted")
  } catch GoError.invalid {}

  // A synthetic, isolated matte checks the entire non-Vision path including
  // contour tracing, skin correction, foreground stars and print transparency.
  var bytes = [UInt8](repeating: 0, count: 800 * 900 * 4)
  for j in 0..<900 {
    for i in 0..<800 {
      let x = Double(i - 400) / 300, y = Double(j - 380) / 300
      let hair = pow(x / 0.68, 2) + pow((y + 0.123) / 0.83, 2) < 1
                 || (abs(x) < 0.665 && y > -0.1 && y < 0.81)
      let face = pow(x / 0.5, 2) + pow((y - 0.05) / 0.66, 2) < 1
      let neck = abs(x) < 0.24 && y > 0.27
      let shirt = pow(x / 1.2, 2) + pow((y - 1.4) / 0.53, 2) < 1
      let v = UInt8(48 + sin(Double(i)/2.55 + cos(Double(j)/56))*21 + sin(Double(i)/1.15)*13)
      var pixel: [UInt8] = hair ? [v+5,v+1,v,255] : [225,240,219,0]
      if face || neck { pixel = [206,149,130,255] }
      if shirt { pixel = [40,64,136,255] }
      let p = 4 * (j * 800 + i)
      for k in 0..<4 { bytes[p+k] = pixel[k] }
    }
  }
  func point(_ x: Double, _ y: Double) -> [Double] { [(400+x*300)/800, (380+y*300)/900] }
  let contour = (0...18).map { i in
    let t = Double.pi * Double(18-i) / 18
    return point(0.5*cos(t), 0.65*sin(t)+0.03)
  }
  let lm = ["leftEye": [point(-0.2,0.01), point(-0.22,-0.01)],
            "rightEye": [point(0.2,-0.01), point(0.22,0.01)], "faceContour": contour,
            "outerLips": [point(-0.10,0.38),point(0.10,0.38)], "nose": [point(0,0.2)]]
  let raster = GoRaster(width: 800, height: 900, rgba: bytes)
  func candidate(_ others: [[Double]]) -> GoCandidate {
    GoCandidate(id: "fixture", url: root, index: 0, face: [], otherFaces: others, lm: lm, clarity: 80, score: 80)
  }
  for compact in [false, true] {
    let head = try GoHead.isolate(raster, candidate([]), compact: compact)
    precondition(head.cut.width * head.cut.height == head.skin.count)
    do {
      _ = try GoHead.isolate(raster, candidate([[0.5,0.5,0.10,0.12]]), compact: compact)
      fatalError("Included another face")
    } catch GoError.reject {}
  }
  let rendered = try layout.render(raster, candidate([]))
  precondition(rendered.png != empty.png && rendered.overlap <= 0.18 && (13...20).contains(rendered.pitch))
  let repeated = try layout.render(raster, candidate([]))
  precondition(rendered.png == repeated.png)
  print("GO native checks passed")
}

if #available(macOS 14, *) {
  do { try verifyGo() }
  catch { print("GO native checks failed:", error); exit(1) }
} else { exit(77) }
