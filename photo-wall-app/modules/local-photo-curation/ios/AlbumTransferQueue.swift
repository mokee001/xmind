import Foundation
import CryptoKit
import Photos
import UIKit

/// The system owns file transfers while JS is suspended. Only the existing
/// privacy-reviewed JPEG and the normal selection endpoint are accepted.
public final class AlbumTransferQueue: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  public static let shared = AlbumTransferQueue()
  public static let identifier = (Bundle.main.bundleIdentifier ?? "echo") + ".reviewed-album-v1"
  private static let base = "https://api.mokeedesign.cn"
  private static let capacity = 24
  private let serial = DispatchQueue(label: "echo.reviewed-album")
  private let files = FileManager.default
  private var owner: String?
  private var replies = [String: Data]()
  @MainActor private var completion: (() -> Void)?
  @MainActor private var allowance = UIBackgroundTaskIdentifier.invalid

  private struct Entry: Codable {
    let id, owner, asset: String
    let version, created: Double
    var status: String
    var missingSince: Double?
  }
  private struct Snapshot: Encodable {
    let entries: [Entry]
    let capacity: Int
  }
  private lazy var session: URLSession = {
    let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
    config.sessionSendsLaunchEvents = true
    config.isDiscretionary = false
    config.allowsConstrainedNetworkAccess = false
    config.httpMaximumConnectionsPerHost = 2
    config.timeoutIntervalForResource = 3600
    config.httpShouldSetCookies = false
    config.urlCache = nil
    return URLSession(configuration: config, delegate: self, delegateQueue: nil)
  }()
  private override init() { super.init() }

  @MainActor public func handleEvents(completion: @escaping () -> Void) {
    self.completion = completion
    serial.async { _ = self.session }
  }
  public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    DispatchQueue.main.async {
      let done = self.completion
      self.completion = nil
      done?()
    }
  }
  // Finish the in-progress review slice only. The system can expire this early.
  @MainActor func beginSlice() {
    guard allowance == .invalid, UIApplication.shared.applicationState == .active else { return }
    allowance = UIApplication.shared.beginBackgroundTask(withName: "Finish reviewed photo batch") { [weak self] in
      self?.endSlice()
    }
  }
  @MainActor func endSlice() {
    let task = allowance
    allowance = .invalid
    if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
  }

  private func directory() throws -> URL {
    var url = try files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      .appendingPathComponent("ReviewedAlbumTransfers", isDirectory: true)
    if !files.fileExists(atPath: url.path) {
      try files.createDirectory(at: url, withIntermediateDirectories: true,
                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    }
    var flags = URLResourceValues()
    flags.isExcludedFromBackup = true
    try url.setResourceValues(flags)
    return url
  }
  private func entries(in dir: URL) throws -> [Entry] {
    try files.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "json" }.map { try JSONDecoder().decode(Entry.self, from: Data(contentsOf: $0)) }
  }
  private func save(_ entry: Entry, in dir: URL) throws {
    try JSONEncoder().encode(entry).write(to: dir.appendingPathComponent(entry.id + ".json"),
                                         options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
  private func discard(_ id: String, in dir: URL) {
    guard UUID(uuidString: id) != nil else { return }
    replies[id] = nil
    for ext in [".body", ".json"] { try? files.removeItem(at: dir.appendingPathComponent(id + ext)) }
  }
  private static func marker(_ base: String, _ token: String, _ client: String) throws -> String {
    guard base == Self.base, !client.isEmpty, !token.isEmpty else { throw URLError(.userAuthenticationRequired) }
    // No token or source URL in the transfer journal.
    return Data(SHA256.hash(data: try JSONEncoder().encode([base, token, client, PhotoReviewPolicy.version]))).base64EncodedString()
  }
  private static func accessible(_ entries: [Entry]) -> Set<String> {
    let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    guard !entries.isEmpty, status == .limited || status == .authorized else { return [] }
    let ids = entries.map { $0.asset.replacingOccurrences(of: "ph://", with: "") }
    let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
    var valid = Set<String>()
    for i in 0..<fetched.count {
      let photo = fetched.object(at: i)
      guard photo.mediaType == .image, !photo.isHidden, !photo.mediaSubtypes.contains(.photoScreenshot) else { continue }
      let version = (photo.modificationDate ?? photo.creationDate)?.timeIntervalSince1970 ?? 0
      for (id, entry) in zip(ids, entries) where id == photo.localIdentifier && abs(version * 1000 - entry.version) < 1 {
        valid.insert(entry.id)
      }
    }
    return valid
  }

  /// Prune before inventory reconciliation, including when the network is down.
  func prune() async throws {
    let stale = try serial.sync {
      let dir = try directory()
      let rows = try entries(in: dir)
      let valid = Self.accessible(rows)
      return Set(rows.map(\.id)).subtracting(valid)
    }
    try await cancel(stale)
  }
  func snapshot(_ base: String, _ token: String, _ client: String) async throws -> String {
    let marker = try Self.marker(base, token, client)
    let background = serial.sync { session }
    let tasks = await background.allTasks
    return try serial.sync {
      let dir = try directory()
      let rows = try entries(in: dir)
      let now = Date().timeIntervalSince1970
      let valid = Self.accessible(rows)
      let active = Set(tasks.compactMap(\.taskDescription))
      let waiting = Set(tasks.filter { $0.countOfBytesSent == 0 }.compactMap(\.taskDescription))
      let ids = Set(rows.map(\.id))
      for task in tasks where !ids.contains(task.taskDescription ?? "") { task.cancel() }
      for file in try files.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        where file.pathExtension == "body" && !ids.contains(file.deletingPathExtension().lastPathComponent) {
        try? files.removeItem(at: file)
      }
      var visible = [Entry]()
      for var row in rows {
        guard row.owner == marker, valid.contains(row.id) else {
          tasks.filter { $0.taskDescription == row.id }.forEach { $0.cancel() }
          discard(row.id, in: dir)
          continue
        }
        // A force-quit may lose the task. Allow pending delegate callbacks
        // time to persist a receipt before treating a missing task as failed.
        if row.status == "queued" {
          if active.contains(row.id) {
            if row.missingSince != nil { row.missingSince = nil; try save(row, in: dir) }
          } else if let since = row.missingSince {
            if now - since > 60 { row.status = "failed" }
          } else {
            row.missingSince = now
            try save(row, in: dir)
          }
        }
        // Only an explicit foreground request can reclaim a stalled, unsent
        // transfer. Never take over a file that's already being sent.
        if row.status == "queued", waiting.contains(row.id), now - row.created > 10 { row.status = "waiting" }
        visible.append(row)
      }
      owner = marker
      return String(decoding: try JSONEncoder().encode(Snapshot(entries: visible, capacity: Self.capacity)), as: UTF8.self)
    }
  }
  // Do not race an outstanding POST with source removal. If cancellation
  // hasn't completed, retain its checkpoint and retry reconciliation later.
  private func stop(_ tasks: [URLSessionTask]) async throws {
    tasks.forEach { $0.cancel() }
    for _ in 0..<40 {
      if tasks.allSatisfy({ $0.state == .completed }) { return }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    throw URLError(.timedOut)
  }
  private func cancel(_ ids: Set<String>) async throws {
    guard !ids.isEmpty else { return }
    let background = serial.sync { session }
    let tasks = await background.allTasks
    try await stop(tasks.filter { ids.contains($0.taskDescription ?? "") })
    try serial.sync {
      let dir = try directory()
      for id in ids { discard(id, in: dir) }
    }
  }
  func finish(_ ids: [String]) async throws { try await cancel(Set(ids)) }
  func cancelAll() async throws {
    let background = serial.sync { owner = nil; return session }
    try await stop(await background.allTasks)
    try serial.sync {
      let dir = try directory()
      for url in try files.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) { try? files.removeItem(at: url) }
      replies.removeAll()
    }
  }

  func enqueue(_ base: String, _ token: String, _ client: String, _ uri: String, _ metadata: String) throws -> String {
    let marker = try Self.marker(base, token, client)
    return try serial.sync {
      guard owner == marker, let file = URL(string: uri), file.isFileURL,
            file.resolvingSymlinksInPath().deletingLastPathComponent().path == files.temporaryDirectory.resolvingSymlinksInPath().path,
            file.lastPathComponent.range(of: #"^echo-reviewed-[0-9a-fA-F-]{36}\.jpg$"#, options: .regularExpression) != nil,
            let rows = try JSONSerialization.jsonObject(with: Data(metadata.utf8)) as? [[String: Any]],
            rows.count == 1, let meta = rows.first, meta["sourceClientId"] as? String == client,
            let asset = meta["sourceAssetId"] as? String, let version = meta["sourceVersion"] as? Double,
            let review = meta["uploadReview"] as? [String: Any], review["policy"] as? String == PhotoReviewPolicy.version,
            review["state"] as? String == "passed", let categories = review["categories"] as? [String],
            !categories.isEmpty, categories.allSatisfy(PhotoReviewPolicy.categories.contains) else { return "deferred" }
      let dir = try directory()
      let existing = try entries(in: dir)
      if existing.contains(where: { $0.owner == marker && $0.asset == asset && $0.version == version }) { return "queued" }
      guard existing.count < Self.capacity else { return "full" }
      let id = UUID().uuidString
      let entry = Entry(id: id, owner: marker, asset: asset, version: version, created: Date().timeIntervalSince1970, status: "queued")
      guard Self.accessible([entry]).contains(id) else { return "deferred" }
      let boundary = "Echo-" + id
      let bodyURL = dir.appendingPathComponent(id + ".body")
      var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"files\"; filename=\"reviewed.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
      body.append(try Data(contentsOf: file))
      for (key, value) in [("metadata", metadata), ("sources", "[\"all\"]")] {
        body.append(Data("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)".utf8))
      }
      body.append(Data("\r\n--\(boundary)--\r\n".utf8))
      var request = URLRequest(url: URL(string: Self.base + "/api/selection/upload")!)
      request.httpMethod = "POST"
      request.setValue(token, forHTTPHeaderField: "X-Account-Token")
      request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
      do {
        try body.write(to: bodyURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try save(entry, in: dir)
        let task = session.uploadTask(with: request, fromFile: bodyURL)
        task.taskDescription = id
        task.resume()
        // URLSession now owns this version even if the app is suspended.
        PhotoUploadShared.handedOff(token: token, client: client, asset: asset, version: version)
        return "queued"
      } catch {
        discard(id, in: dir)
        throw error
      }
    }
  }

  public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    guard let id = dataTask.taskDescription else { return }
    serial.sync {
      if (replies[id]?.count ?? 0) + data.count > 65536 { dataTask.cancel(); return }
      replies[id, default: Data()].append(data)
    }
  }
  public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard let id = task.taskDescription, UUID(uuidString: id) != nil else { return }
    serial.sync {
      let payload = replies.removeValue(forKey: id) ?? Data()
      guard let dir = try? directory() else { return }
      defer { try? files.removeItem(at: dir.appendingPathComponent(id + ".body")) }
      guard let data = try? Data(contentsOf: dir.appendingPathComponent(id + ".json")),
            var row = try? JSONDecoder().decode(Entry.self, from: data), row.status == "queued" else { return }
      row.status = "failed"
      if error == nil, let response = task.response as? HTTPURLResponse {
        if (200..<300).contains(response.statusCode),
           let result = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
           result["contract"] as? String == "unified-recollections-v1", result["saved"] as? Int == 1 {
          row.status = "uploaded"
        } else if response.statusCode == 422,
                  ["unsupported_photo_format", "unreadable_photo"].contains(response.value(forHTTPHeaderField: "X-Photo-Error-Code") ?? "") {
          row.status = "excluded"
        }
      }
      try? save(row, in: dir)
    }
  }
}
