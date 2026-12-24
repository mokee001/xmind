import Foundation
import CryptoKit
import ImageIO
import Photos
import CoreLocation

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

// The server supplies the reviewed candidate list, never PhotoKit identifiers or paths.
// The coordinate and source bytes of a local original stay in this process.
@available(iOS 17, *)
enum DailyAlbumRunner {
  static let templates = ["traveljournal_model_1", "calendar_model_1", "dailylife_model_1", "go_model_1", "petplanet_model_1"]
  typealias Fetch = (String, Data?, String) async throws -> Data

  private struct Source: Decodable {
    struct Reference: Decodable { let key: String; let version: Double }
    let id: String
    let keys: [Reference]
    let taken: Double?
  }
  private struct Inputs: Decodable {
    let date: Double
    let seed: UInt64
    let sources: [Source]
    let assets: [String: String]
  }
  private struct LocalPhoto {
    let data: Data
    let date: Date?
    let latitude: Double?
    let longitude: Double?
    let screenshot: Bool
  }
  private struct Invalid: LocalizedError {
    var errorDescription: String? { "照片分析结果无法核对，请重试" }
  }
  private static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
  private static func resources(_ template: String, _ files: [String: String]) throws -> [String: Data] {
    let owners = [Bundle.main, Bundle(for: ResourceToken.self)]
    let bundles = owners + owners.compactMap {
      $0.url(forResource: "PhotoReview", withExtension: "bundle").flatMap(Bundle.init(url:))
    }
    var result = [String: Data]()
    for (name, expected) in files {
      // The original PNG byte digests are part of the design contract. Keep
      // those bytes out of the Xcode PNG optimizer on every build configuration.
      let filename = template + "--" + name + (name.hasSuffix(".png") ? ".bin" : "")
      guard !name.contains("/"), !name.contains(".."),
            let url = bundles.compactMap({ $0.url(forResource: filename, withExtension: nil) }).first,
            let data = try? Data(contentsOf: url, options: .mappedIfSafe),
            digest(data) == expected else { throw Invalid() }
      result[name] = data
    }
    return result
  }
  private final class ResourceToken: NSObject {}

  private static func localIDs(_ sources: [Source]) throws -> [String: String] {
    let wanted = Set(sources.flatMap { $0.keys.map(\.key) })
    guard !wanted.isEmpty else { return [:] }
    let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    guard status == .authorized || status == .limited else { return [:] }
    let options = PHFetchOptions()
    options.includeHiddenAssets = false
    let photos = PHAsset.fetchAssets(with: .image, options: options)
    var found = [String: String]()
    for n in 0..<photos.count {
      try Task.checkCancellation()
      autoreleasepool {
        let identifier = photos.object(at: n).localIdentifier
        let key = MomentVision.sourceKey(identifier)
        if wanted.contains(key) { found[key] = identifier }
      }
      if found.count == wanted.count { break }
    }
    return found
  }

  // PhotoKit is intentionally called away from MainActor. A new edit must not replace
  // a previously admitted photo. Use the admitted export if that revision is unavailable.
  private static func localPhoto(_ source: Source, _ lookup: [String: String], travel: Bool, go: Bool) throws -> LocalPhoto? {
    for ref in source.keys {
      guard let id = lookup[ref.key], let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
            asset.mediaType == .image, !asset.isHidden, !asset.mediaSubtypes.contains(.photoScreenshot),
            abs(((asset.modificationDate ?? asset.creationDate)?.timeIntervalSince1970 ?? 0) * 1000 - ref.version) < 1
      else { continue }
      let options = PHImageRequestOptions()
      options.version = .current
      options.isSynchronous = true
      options.isNetworkAccessAllowed = true
      options.deliveryMode = .highQualityFormat
      var bytes: Data?
      PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
        if info?[PHImageErrorKey] == nil && info?[PHImageCancelledKey] as? Bool != true &&
          info?[PHImageResultIsDegradedKey] as? Bool != true { bytes = data }
      }
      try Task.checkCancellation()
      guard let bytes else { continue }
      let coordinate = travel ? asset.location?.coordinate : nil
      let screenshot = (travel || go) && PHAssetResource.assetResources(for: asset).contains { resource in
        let name = resource.originalFilename.lowercased()
        let markers = go ? ["screenshot", "screen shot", "截图", "屏幕快照", "截屏"] : ["screenshot", "屏幕快照", "截屏"]
        return markers.contains(where: name.contains)
      }
      return LocalPhoto(data: bytes, date: asset.creationDate, latitude: coordinate?.latitude,
                        longitude: coordinate?.longitude, screenshot: screenshot)
    }
    return nil
  }

  static func generate(template: String, inputs: Data, progress: AsyncStream<String>.Continuation,
                       fetch: Fetch) async throws -> Data {
    let trace = StageTrace()
    do {
      return try await process(template: template, inputs: inputs, progress: progress, fetch: fetch, trace: trace)
    } catch {
      trace.failed(error)
      throw error
    }
  }

  private static func process(template: String, inputs: Data, progress: AsyncStream<String>.Continuation,
                              fetch: Fetch, trace: StageTrace) async throws -> Data {
    trace.mark("manifest")
    let info = try JSONDecoder().decode(Inputs.self, from: inputs)
    trace.mark("assets")
    let assets = try resources(template, info.assets)
    trace.mark("temporary")
    let date = Date(timeIntervalSince1970: info.date)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                            attributes: [.protectionKey: FileProtectionType.complete])
    defer { try? FileManager.default.removeItem(at: root) }
    trace.mark("index")
    let lookup = try localIDs(info.sources)
    var mapping = [String: String]()
    var seen = Set<String>()
    var photos = [DailyAlbumPhoto]()
    var originals = 0
    for (n, source) in info.sources.enumerated() {
      try Task.checkCancellation()
      guard source.id.count == 64, source.id.allSatisfy(\.isHexDigit), mapping[source.id] == nil else { throw Invalid() }
      progress.yield(template == "petplanet_model_1" ? "正在读取照片（\(n + 1)/\(info.sources.count)）…" : "正在读取日常照片（\(n + 1)/\(info.sources.count)）…")
      trace.mark("read", n + 1)
      let local = try autoreleasepool {
        try localPhoto(source, lookup, travel: template == "traveljournal_model_1", go: template == "go_model_1" || template == "petplanet_model_1")
      }
      let bytes: Data
      if let local { bytes = local.data; originals += 1 }
      else {
        trace.mark("export", n + 1)
        bytes = try await fetch("album-source/" + source.id, nil, "application/octet-stream")
      }
      trace.mark("digest", n + 1)
      let id = digest(bytes)
      guard local != nil || id == source.id else { throw Invalid() }
      mapping[source.id] = id
      guard seen.insert(id).inserted else { continue }
      let name = (local?.screenshot == true ? "screenshot_" : "") + id
      let url = root.appendingPathComponent(name)
      trace.mark("store", n + 1)
      try bytes.write(to: url, options: [.atomic, .completeFileProtection])
      let taken = local?.date ?? source.taken.map { Date(timeIntervalSince1970: $0 / 1000) }
      photos.append(DailyAlbumPhoto(id: id, url: url, taken: taken, latitude: local?.latitude, longitude: local?.longitude))
    }
    try Task.checkCancellation()
    trace.mark("native")
    let report: @Sendable (String) -> Void = {
      trace.step()
      progress.yield($0)
    }
    var payload: [String: Any] = ["mapping": mapping, "originals": originals]
    let artwork: Data
    if template == "dailylife_model_1" {
      let data = try await DailyLifeTemplate.analyze(photos: photos, progress: report)
      payload["analysis"] = try JSONSerialization.jsonObject(with: data)
      progress.yield("正在为我的日常选片…")
      let body = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)
      trace.mark("plan")
      let response = try await fetch("album-plan", body, "application/json")
      try Task.checkCancellation()
      progress.yield("正在合成我的日常…")
      trace.mark("compose")
      artwork = try DailyLifeTemplate.render(photos: photos, assets: assets, plan: response)
    } else {
      let result: DailyAlbumResult
      if template == "petplanet_model_1" {
        guard let layout = assets["layout.json"] else { throw Invalid() }
        let config = root.appendingPathComponent("layout.json")
        try layout.write(to: config, options: [.atomic, .completeFileProtection])
        let work = root.appendingPathComponent("planet", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        let rendered: (png: Data, state: String, used: [String])
        do {
          rendered = try PetPlanetTemplate.render(photos: photos.map { (id: $0.id, url: $0.url) },
                                                 work: work, configURL: config) { index, count in
            if index < count { report("正在识别猫狗照片（\(index)/\(count)）…") }
            else { report("正在合成宠物星球画面…") }
          }
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          throw Invalid()
        }
        try Task.checkCancellation()
        let ids = rendered.used
        guard ["C01", "C02", "C03", "C04", "C05"].contains(rendered.state),
              Set(ids).count == ids.count, Set(ids).isSubset(of: seen) else { throw Invalid() }
        let summary: [String: Any] = [
          "status": rendered.state, "candidateCount": photos.count, "selectedCount": ids.count,
          "slots": ids.indices.map { $0 + 1 }, "pending": 0
        ]
        result = DailyAlbumResult(png: rendered.png, ids: ids, report: try JSONSerialization.data(withJSONObject: summary))
      } else if template == "go_model_1" {
        do {
          result = try GoTemplate.render(photos: photos, assets: assets, progress: report)
        } catch is GoError {
          throw Invalid()
        }
      } else if template == "traveljournal_model_1" {
        #if ECHOO_TRAVEL_APPLE_LOOKUP
        let allowLookup = true
        #else
        let allowLookup = false
        #endif
        result = try await TravelJournalTemplate.render(photos: photos, assets: assets, date: date, seed: info.seed,
                                                       progress: report, allowAppleLookup: allowLookup)
      } else {
        guard template == "calendar_model_1" else { throw Invalid() }
        result = try await AlmanacTemplate.render(photos: photos, assets: assets, date: date, seed: info.seed, progress: report)
      }
      payload["report"] = try JSONSerialization.jsonObject(with: result.report)
      payload["ids"] = result.ids
      let body = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)
      trace.mark("plan")
      _ = try await fetch("album-plan", body, "application/json")
      artwork = result.png
    }
    try Task.checkCancellation()
    trace.mark("artwork")
    let response = try await fetch("artwork", artwork, "image/png")
    trace.mark("completed")
    return response
  }

  // One bounded, local test-build checkpoint. Never store photo identifiers, error
  // text, paths, coordinates, user data or request/response bodies.
  private final class StageTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var phase = "start"
    private var index = 0
    func mark(_ name: String, _ n: Int = 0) {
      lock.lock(); defer { lock.unlock() }
      phase = name
      index = n
      if n == 0 || name == "read" && (n == 1 || n % 10 == 0) { write("") }
    }
    func step() {
      lock.lock(); defer { lock.unlock() }
      index += 1
      if index == 1 || index % 5 == 0 { write("") }
    }
    func failed(_ error: Error) {
      lock.lock(); defer { lock.unlock() }
      var tag = "other"
      if let travel = error as? TravelJournalTemplate.RunFailure {
        tag = travel.code
        if travel.code == "E_VISION" { tag += "-" + travel.detail }
      } else if error is DecodingError { tag = "decode" }
      else if error is Invalid { tag = "invalid" }
      else if error is CancellationError { tag = "cancelled" }
      else if error is URLError { tag = "url" }
      else if error is CocoaError { tag = "cocoa" }
      write(tag + "-" + String((error as NSError).code))
    }
    private func write(_ result: String) {
      #if ECHOO_ALBUM_ACCEPTANCE
      guard let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
      let line = [String(Int(Date().timeIntervalSince1970)), phase, String(index), result].joined(separator: " ")
      try? Data(line.utf8).write(to: cache.appendingPathComponent("daily-stage.txt"), options: [.atomic, .completeFileProtection])
      #endif
    }
  }
}
