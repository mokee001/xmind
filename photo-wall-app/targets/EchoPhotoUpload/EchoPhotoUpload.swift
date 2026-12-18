import ExtensionFoundation
import Foundation
@preconcurrency import Photos

// One embedded extension, with Apple's two different lifecycle protocols.
// Keep cancellation visible even while the legacy synchronous callback waits.
@main enum PhotoUploadEntry {
  @MainActor static func main() throws {
    if #available(iOS 27, *) { try ModernUpload.main() }
    else { try LegacyUpload.main() }
  }
}

private final class Pass: @unchecked Sendable {
  private let lock = NSLock()
  private var worker: Task<Int, Never>?
  func start() -> Task<Int, Never> {
    lock.withLock {
      if let worker { return worker }
      let task = Task.detached(priority: .utility) { await UploadWorker.run().rawValue }
      worker = task
      return task
    }
  }
  func reset() { lock.withLock { worker = nil } }
  func cancel() { lock.withLock { worker?.cancel() } }
}

@available(iOS, introduced: 26.1, deprecated: 27.0)
private struct LegacyUpload: PHBackgroundResourceUploadExtension {
  private let pass = Pass()
  private final class Completion: @unchecked Sendable {
    let done = DispatchSemaphore(value: 0)
    var value = PHBackgroundResourceUploadProcessingResult.failure.rawValue
  }
  func process() -> PHBackgroundResourceUploadProcessingResult {
    let task = pass.start(), completion = Completion()
    Task.detached {
      completion.value = await task.value
      completion.done.signal()
    }
    completion.done.wait()
    pass.reset()
    return PHBackgroundResourceUploadProcessingResult(rawValue: completion.value) ?? .failure
  }
  func notifyTermination() { pass.cancel() }
}

@available(iOS 27, *)
private struct ModernUpload: PHBackgroundResourceUploadJobExtension {
  private let pass = Pass()
  func processJobs() async -> PHBackgroundResourceUploadProcessingResult {
    let task = pass.start()
    defer { pass.reset() }
    let value = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    return PHBackgroundResourceUploadProcessingResult(rawValue: value) ?? .failure
  }
  func willTerminate() async { pass.cancel() }
}

private typealias Shared = PhotoUploadShared
private enum UploadWorker {
  // Only approved, re-encoded JPEGs may leave the extension. PhotoKit's direct
  // creationRequestForJob would send the underlying resource, including EXIF.
  static func run() async -> PHBackgroundResourceUploadProcessingResult {
    let loader = PhotoResourceLoader()
    guard let access = try? Shared.readAccess() else { return .completed }
    let deadline = ProcessInfo.processInfo.systemUptime + 21
    var progress = false
    do {
      let lastHost = try Shared.transaction(access) { $0.updated }
      guard lastHost > 0 else { return .completed }
      // Include photos taken after the app was suspended. The app supplies older
      // pending items; never rediscover its entire approved library every wake.
      let options = PHFetchOptions()
      options.predicate = NSPredicate(format: "creationDate > %@", Date(timeIntervalSince1970: lastHost) as NSDate)
      options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
      options.fetchLimit = 256
      let fetch = PHAsset.fetchAssets(with: .image, options: options)
      let recent = (0..<fetch.count).compactMap { index -> Shared.Item? in
        let photo = fetch.object(at: index)
        guard !photo.isHidden, !photo.mediaSubtypes.contains(.photoScreenshot) else { return nil }
        return Shared.Item(asset: photo.localIdentifier, version: Shared.Item.versionOf(photo))
      }
      let items = try Shared.transaction(access) { ledger in
        if ledger.updated == lastHost {
          let known = Set(ledger.items.map(\.asset))
          ledger.items.insert(contentsOf: recent.filter { !known.contains($0.asset) }
            .prefix(max(0, Shared.discoveryLimit - ledger.items.count)), at: 0)
        }
        return ledger.items.filter { !$0.terminal }
      }
      let versions = Dictionary(uniqueKeysWithValues: items.map { ($0.asset, $0.version) })
      let ready = Set(try await loader.reconcileDownloads { id, version in
        guard let wanted = versions[id] else { return false }
        return abs(wanted - version) < 1
      })
      let now = Date().timeIntervalSince1970
      let candidates = try Shared.transaction(access) { ledger in
        for i in ledger.items.indices where ready.contains(ledger.items[i].asset) && ledger.items[i].status == "deferred" {
          ledger.items[i].until = 0
        }
        let available = ledger.items.filter { !$0.terminal && $0.until <= now }
        return available.filter { ready.contains($0.asset) } + available.filter { !ready.contains($0.asset) }
      }
      guard !candidates.isEmpty else { return .completed }
      let transport = ReviewedTransport()
      defer { transport.close() }
      try await transport.check(access)
      for candidate in candidates.prefix(24) {
        try Task.checkCancellation()
        if ProcessInfo.processInfo.systemUptime >= deadline { break }
        guard let item = try Shared.transaction(access, { $0.claim(candidate, now: Date().timeIntervalSince1970) }) else { continue }
        do {
          let status = try await process(item, access, loader, transport)
          try Shared.transaction(access) { $0.finish(item, status: status, until: Date().timeIntervalSince1970 + 300) }
          if status == "uploaded" || status == "excluded" { progress = true }
        } catch {
          try? Shared.transaction(access) { $0.finish(item, status: "deferred", until: Date().timeIntervalSince1970 + 60) }
          if error is CancellationError || error is URLError { throw error }
        }
      }
      try Task.checkCancellation()
      guard try Shared.readAccess().owner == access.owner else { return .completed }
      let downloads = try await loader.submitDownloads()
      let more = try Shared.transaction(access) { ledger in
        ledger.items.contains { !$0.terminal && $0.until <= Date().timeIntervalSince1970 }
      }
      return downloads > 0 || (progress && more) ? .processing : .completed
    } catch is CancellationError { return progress ? .processing : .completed }
    catch { return .failure }
  }

  private static func process(_ item: Shared.Item, _ access: Shared.Access, _ loader: PhotoResourceLoader,
                              _ transport: ReviewedTransport) async throws -> String {
    guard let asset = item.currentPhoto() else { return "deferred" }
    switch try await loader.load(asset) {
    case .excluded: return "excluded"
    case .deferred: return "deferred"
    case .local(let file):
      defer { try? FileManager.default.removeItem(at: file) }
      try Task.checkCancellation()
      let result = try autoreleasepool { try PhotoUploadReview.review(uri: file.absoluteString) }
      if result["state"] as? String == "rejected" { return "excluded" }
      guard let raw = result["uri"] as? String, let jpeg = URL(string: raw), jpeg.isFileURL,
            jpeg.lastPathComponent.hasPrefix("echo-reviewed-"), jpeg.pathExtension == "jpg", jpeg != file else { return "deferred" }
      defer { try? FileManager.default.removeItem(at: jpeg) }
      guard result["state"] as? String == "passed", result["policy"] as? String == PhotoReviewPolicy.version,
            let categories = result["categories"] as? [String], !categories.isEmpty,
            categories.allSatisfy(PhotoReviewPolicy.categories.contains) else { return "deferred" }
      try Task.checkCancellation()
      guard item.currentPhoto() != nil, try Shared.transaction(access, { ledger in
        ledger.owns(item)
      }) else { return "deferred" }
      return try await transport.send(jpeg, item: item, created: asset.creationDate, categories: categories, access: access)
    }
  }
}

private final class ReviewedTransport: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  private lazy var session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.httpShouldSetCookies = false
    config.urlCache = nil
    config.allowsConstrainedNetworkAccess = false
    config.allowsExpensiveNetworkAccess = false
    config.timeoutIntervalForRequest = 10
    config.timeoutIntervalForResource = 15
    return URLSession(configuration: config, delegate: self, delegateQueue: nil)
  }()
  func close() { session.invalidateAndCancel() }
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
    completionHandler(nil)
  }
  private func request(_ action: String, _ access: Shared.Access, type: String) throws -> URLRequest {
    guard try Shared.readAccess().owner == access.owner, access.valid else { throw URLError(.userAuthenticationRequired) }
    var request = URLRequest(url: URL(string: Shared.base + "/api/selection/" + action)!)
    request.httpMethod = "POST"
    request.setValue(type, forHTTPHeaderField: "Content-Type")
    request.setValue(access.token, forHTTPHeaderField: "X-Account-Token")
    return request
  }
  private func confirmed(_ data: Data, _ response: URLResponse) throws -> [String: Any] {
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), data.count <= 65536,
          let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          result["contract"] as? String == "unified-recollections-v1" else { throw URLError(.badServerResponse) }
    return result
  }
  func check(_ access: Shared.Access) async throws {
    let check: [String: Any] = ["sources": ["all"], "photoReviewPolicy": access.policy]
    let (data, response) = try await session.upload(for: request("session", access, type: "application/json"),
                                                    from: JSONSerialization.data(withJSONObject: check))
    let result = try confirmed(data, response)
    guard result["photoReviewPolicy"] as? String == access.policy,
          result["uploadAnalysis"] as? String == "cloud-tagger-v1", result["sourceSync"] as? String == "per-install-v1"
    else { throw URLError(.badServerResponse) }
  }
  func send(_ jpeg: URL, item: Shared.Item, created: Date?, categories: [String], access: Shared.Access) async throws -> String {
    let review: [String: Any] = ["policy": access.policy, "state": "passed", "categories": categories]
    let meta: [String: Any] = ["sourceClientId": access.client, "sourceAssetId": item.asset, "sourceVersion": item.version,
      "creationTime": (created?.timeIntervalSince1970 ?? 0) * 1000, "uploadReview": review,
      "analysis": "cloud-tagger-v1", "local_engine": "media-types-only-v1"]
    let boundary = "Echo-" + UUID().uuidString
    var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"files\"; filename=\"reviewed.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
    body.append(try Data(contentsOf: jpeg))
    for (key, value) in [("metadata", try JSONSerialization.data(withJSONObject: [meta])), ("sources", Data("[\"all\"]".utf8))] {
      body.append(Data("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n".utf8))
      body.append(value)
    }
    body.append(Data("\r\n--\(boundary)--\r\n".utf8))
    let (data, response) = try await session.upload(for: request("upload", access, type: "multipart/form-data; boundary=" + boundary), from: body)
    if let http = response as? HTTPURLResponse, http.statusCode == 422,
       ["unreadable_photo", "unsupported_photo_format"].contains(http.value(forHTTPHeaderField: "X-Photo-Error-Code") ?? "") {
      return "excluded"
    }
    guard try confirmed(data, response)["saved"] as? Int == 1 else { throw URLError(.badServerResponse) }
    return "uploaded"
  }
}
