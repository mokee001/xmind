import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers

/// One instance per serial extension pass. A local URL is private review input
/// only. The caller must delete it immediately after the on-device review.
@available(iOS 26.1, *)
final class PhotoResourceLoader {
  enum Result { case local(URL), deferred, excluded }
  private static let maxBytes = 64 * 1024 * 1024
  private static let batch = 12
  private static let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("review-inputs", isDirectory: true)
  private static let journal = URL.applicationSupportDirectory.appendingPathComponent("photo-downloads-v1.json")
  private struct Download: Codable, Equatable {
    let version: Double
    let attempts: Int
    var pending: Bool
    var until: TimeInterval
  }
  private var downloads = [String: Download]()
  private var requests = [(id: String, version: Double)]()
  private var slots = 0

  private static func version(_ asset: PHAsset) -> Double {
    ((asset.modificationDate ?? asset.creationDate)?.timeIntervalSince1970 ?? 0) * 1000
  }
  private static func visible(_ asset: PHAsset) -> Bool {
    asset.mediaType == .image && !asset.isHidden && !asset.mediaSubtypes.contains(.photoScreenshot)
  }
  private static func current(_ id: String, version: Double) -> PHAsset? {
    guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized,
          let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
          visible(asset), abs(Self.version(asset) - version) < 1 else { return nil }
    return asset
  }

  private static func gif(_ resource: PHAssetResource) -> Bool {
    if resource.contentType.conforms(to: .gif) { return true }
    if #available(iOS 27, *) { return resource.filename?.lowercased().hasSuffix(".gif") == true }
    else { return resource.originalFilename.lowercased().hasSuffix(".gif") }
  }
  private static func still(_ asset: PHAsset, resources: [PHAssetResource]) -> PHAssetResource? {
    // A missing edited rendition must never expose a pre-edit (possibly
    // unredacted) original. Live Photos only contribute their static image.
    let edited = asset.hasAdjustments || resources.contains {
      $0.type == .fullSizePhoto || $0.type == .adjustmentData || $0.type == .adjustmentBasePhoto
    }
    let kind: PHAssetResourceType = edited ? .fullSizePhoto : .photo
    guard let resource = resources.first(where: { $0.type == kind }),
          resource.contentType.conforms(to: .image) else { return nil }
    if #available(iOS 27, *), let bytes = resource.dataSize, bytes > maxBytes { return nil }
    return resource
  }

  private static func persist(_ records: [String: Download]) throws {
    let file = Self.journal
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(records).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    var url = file, flags = URLResourceValues()
    flags.isExcludedFromBackup = true
    try url.setResourceValues(flags)
  }

  @available(iOS 26.4, *)
  private static func identifier(_ job: PHAssetResourceUploadJob) -> String? {
    if #available(iOS 27, *) { return PHAssetResource.assetResource(forUploadJob: job)?.assetLocalIdentifier }
    else { return job.resource.assetLocalIdentifier }
  }

  /// Only manage download-only jobs. No asset or album is edited. iOS 26.4 can
  /// acknowledge completed jobs but cannot enumerate pending jobs until 26.5.
  func reconcileDownloads(_ needed: @Sendable (String, Double) -> Bool) async throws -> [String] {
    try Task.checkCancellation()
    slots = 0
    requests.removeAll()
    // A killed extension may not have run its caller's temporary-file cleanup.
    let files = FileManager.default
    let leftovers = try? files.contentsOfDirectory(at: Self.scratch, includingPropertiesForKeys: [.creationDateKey])
    for file in leftovers ?? [] where UUID(uuidString: file.lastPathComponent) != nil {
      if let date = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate, date.timeIntervalSinceNow < -300 {
        try? files.removeItem(at: file)
      }
    }
    guard #available(iOS 26.4, *), PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return [] }
    if files.fileExists(atPath: Self.journal.path) {
      downloads = try JSONDecoder().decode([String: Download].self, from: Data(contentsOf: Self.journal))
    }
    let before = downloads
    let now = Date().timeIntervalSince1970
    var active = Set<String>(), ready = Set<String>()
    var ack = [PHAssetResourceUploadJob](), cancel = [PHAssetResourceUploadJob]()
    var occupied = 0
    if #available(iOS 26.5, *) {
      let jobs = PHAssetResourceUploadJob.fetchJobs(action: .process, options: nil)
      for index in 0..<jobs.count {
        try Task.checkCancellation()
        let job = jobs.object(at: index)
        guard job.type == .downloadOnly else { occupied += 1; continue }
        guard let id = Self.identifier(job), let record = downloads[id], record.pending,
              record.until > now, needed(id, record.version), Self.current(id, version: record.version) != nil,
              active.insert(id).inserted else { cancel.append(job); continue }
        occupied += 1
      }
    }
    let terminal = PHAssetResourceUploadJob.fetchJobs(action: .acknowledge, options: nil)
    for index in 0..<terminal.count {
      try Task.checkCancellation()
      let job = terminal.object(at: index)
      guard job.type == .downloadOnly else { occupied += 1; continue }
      ack.append(job)
      guard let id = Self.identifier(job), !active.contains(id), var record = downloads[id], record.pending else { continue }
      record.pending = false
      if job.state == .succeeded {
        // A successful download can be evicted again before the next read.
        record.until = now + 3600
        if needed(id, record.version), Self.current(id, version: record.version) != nil { ready.insert(id) }
      } else {
        record.until = now + (record.attempts == 1 ? 1800 : 21600)
      }
      downloads[id] = record
    }
    if !ack.isEmpty || !cancel.isEmpty {
      try Task.checkCancellation()
      try await PHPhotoLibrary.shared().performChanges { [ack, cancel] in
        for job in ack { PHAssetResourceUploadJobChangeRequest(for: job)?.acknowledge() }
        for job in cancel { PHAssetResourceUploadJobChangeRequest(for: job)?.cancel() }
      }
    }
    for (id, record) in downloads {
      if record.pending {
        if #available(iOS 26.5, *) {
          if active.contains(id) { continue }
        } else if record.until > now {
          // No .process on 26.4. Reserve the slot until completion or expiry.
          occupied += 1
          continue
        }
        downloads[id]?.pending = false
        downloads[id]?.until = now + 1800
      }
      if !needed(id, record.version) || Self.current(id, version: record.version) == nil { downloads[id] = nil }
    }
    if downloads != before { try Self.persist(downloads) }
    slots = min(Self.batch, max(0, min(24, PHAssetResourceUploadJob.jobLimit) - occupied))
    return ready.sorted()
  }

  func submitDownloads() async throws -> Int {
    try Task.checkCancellation()
    guard #available(iOS 26.4, *), !requests.isEmpty,
          PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return 0 }
    var resources = [PHAssetResource]()
    var next = downloads
    for (id, version) in requests.prefix(slots) {
      guard let asset = Self.current(id, version: version) else { continue }
      let parts = PHAssetResource.assetResources(for: asset)
      guard !parts.contains(where: Self.gif), let resource = Self.still(asset, resources: parts) else { continue }
      let attempts = next[id]?.version == version ? next[id]?.attempts ?? 0 : 0
      next[id] = Download(version: version, attempts: attempts + 1, pending: true, until: Date().timeIntervalSince1970 + 172800)
      resources.append(resource)
    }
    requests.removeAll()
    guard !resources.isEmpty else { return 0 }
    // Reserve before commit so a terminated 26.4 extension won't reissue jobs.
    try Self.persist(next)
    do {
      try Task.checkCancellation()
      try await PHPhotoLibrary.shared().performChanges { [resources] in
        for resource in resources {
          _ = PHAssetResourceUploadJobChangeRequest.creationRequestForDownloadJob(resource: resource)
        }
      }
    } catch {
      // Repeated failures to register a batch (space, limits, service outages)
      // must not spin on the same identifiers at each extension invocation.
      if !(error is CancellationError) {
        for resource in resources {
          let id = resource.assetLocalIdentifier
          if let row = next[id] {
            downloads[id] = Download(version: row.version, attempts: row.attempts, pending: false,
                                     until: Date().timeIntervalSince1970 + 1800)
          }
        }
      }
      try Self.persist(downloads)
      throw error
    }
    downloads = next
    slots -= resources.count
    return resources.count
  }

  func load(_ asset: PHAsset) async throws -> Result {
    try Task.checkCancellation()
    guard Self.visible(asset) else { return .excluded }
    let id = asset.localIdentifier, version = Self.version(asset)
    guard let current = Self.current(id, version: version) else { return .deferred }
    let resources = PHAssetResource.assetResources(for: current)
    if resources.contains(where: Self.gif) { return .excluded }
    guard let resource = Self.still(current, resources: resources) else { return .deferred }
    let file = Self.scratch.appendingPathComponent(UUID().uuidString)
    var delivered = false
    defer { if !delivered { try? FileManager.default.removeItem(at: file) } }
    do {
      try FileManager.default.createDirectory(at: Self.scratch, withIntermediateDirectories: true,
                                              attributes: [.posixPermissions: 0o700])
      try Data().write(to: file, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
      let copy = try LocalCopy(file: file)
      try await copy.read(resource)
      try Task.checkCancellation()
      guard let image = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            let uti = CGImageSourceGetType(image) as String?, let type = UTType(uti), type.conforms(to: .image),
            Self.current(id, version: version) != nil else { return .deferred }
      if type.conforms(to: .gif) { return .excluded }
      delivered = true
      return .local(file)
    } catch {
      try Task.checkCancellation()
      let failure = error as NSError
      if #available(iOS 26.4, *), failure.domain == PHPhotosErrorDomain,
         failure.code == PHPhotosError.Code.networkAccessRequired.rawValue,
         requests.count < slots, !requests.contains(where: { $0.id == id }) {
        // After three unsuccessful acquisitions, leave that version to the host.
        if let old = downloads[id], old.pending || (old.version == version && (old.attempts >= 3 || old.until > Date().timeIntervalSince1970)) {
          return .deferred
        }
        requests.append((id, version))
      }
      return .deferred
    }
  }

  // PhotoKit's writeData has no request ID. Stream instead so timeout, size
  // limits and cancellation can stop the request and close the file exactly once.
  private final class LocalCopy: @unchecked Sendable {
    private let lock = NSLock()
    private let output: FileHandle
    private var remaining = PhotoResourceLoader.maxBytes
    private var closed = false
    private var request: PHAssetResourceDataRequestID?
    private var continuation: CheckedContinuation<Void, Error>?
    init(file: URL) throws { output = try FileHandle(forWritingTo: file) }

    func read(_ resource: PHAssetResource) async throws {
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
          lock.lock()
          if closed { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
          self.continuation = continuation
          lock.unlock()
          let options = PHAssetResourceRequestOptions()
          options.isNetworkAccessAllowed = false
          DispatchQueue.global().asyncAfter(deadline: .now() + 4) { [weak self] in
            self?.finish(URLError(.timedOut), cancel: true)
          }
          let id = PHAssetResourceManager.default().requestData(for: resource, options: options) { data in
            self.append(data)
          } completionHandler: { error in
            self.finish(error, cancel: false)
          }
          lock.lock()
          request = id
          let cancel = closed
          lock.unlock()
          if cancel { PHAssetResourceManager.default().cancelDataRequest(id) }
        }
      } onCancel: { self.finish(CancellationError(), cancel: true) }
    }

    private func append(_ data: Data) {
      lock.lock()
      guard !closed else { lock.unlock(); return }
      do {
        guard data.count <= remaining else { throw URLError(.dataLengthExceedsMaximum) }
        try output.write(contentsOf: data)
        remaining -= data.count
        lock.unlock()
      } catch {
        lock.unlock()
        finish(error, cancel: true)
      }
    }

    private func finish(_ error: Error?, cancel: Bool) {
      lock.lock()
      guard !closed else { lock.unlock(); return }
      closed = true
      let id = request, done = continuation
      continuation = nil
      lock.unlock()
      if cancel, let id { PHAssetResourceManager.default().cancelDataRequest(id) }
      do {
        try output.close()
        if let error { throw error }
        done?.resume()
      } catch { done?.resume(throwing: error) }
    }
  }
}
