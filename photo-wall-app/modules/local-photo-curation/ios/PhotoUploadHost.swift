import Foundation
import Photos

// Only the containing app enables the extension. A missing entitlement, custom
// gateway, partial grant or old OS must leave normal album sync operational.
enum PhotoUploadHost {
  static let queue = DispatchQueue(label: "echo.photo-upload.host", qos: .utility)

  // Local development check only. No account, asset identifiers, file paths,
  // server responses or photos are written to diagnostics.
  private static func record(_ state: String, error: Error? = nil) {
    guard Bundle.main.bundleIdentifier?.hasSuffix(".dev") == true,
          let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
    let url = root.appendingPathComponent("echo-photo-upload-status.json")
    var details: [String: Any] = ["state": state]
    if let error {
      let ns = error as NSError
      details["domain"] = ns.domain
      details["code"] = ns.code
    }
    guard let data = try? JSONSerialization.data(withJSONObject: details, options: .sortedKeys),
          (try? Data(contentsOf: url)) != data else { return }
    try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  static func stop() {
    guard #available(iOS 26.1, *) else { return }
    PhotoUploadShared.clear()
    record("inactive")
    let library = PHPhotoLibrary.shared()
    guard library.uploadJobExtensionEnabled else { return }
    if #available(iOS 27, *) {
      try? library.disableUploadJobExtension()
    } else {
      try? library.setUploadJobExtensionEnabled(false)
    }
  }
  static func prune() {
    guard #available(iOS 26.1, *) else { return }
    if PHPhotoLibrary.authorizationStatus(for: .readWrite) != .authorized { stop() }
    else if !PHPhotoLibrary.shared().uploadJobExtensionEnabled { record("awaiting-sync") }
  }
  static func exchange(_ base: String, _ token: String, _ client: String, _ expires: Double,
                       _ candidates: String, _ reserve: Int) throws -> String {
    guard #available(iOS 26.1, *) else { return "[]" }
    let access = PhotoUploadShared.Access(token: token, client: client, policy: PhotoReviewPolicy.version, expires: expires)
    guard base == PhotoUploadShared.base, access.valid else { stop(); return "[]" }
    do {
      let response = try prepare(access, candidates, reserve)
      guard PHPhotoLibrary.shared().uploadJobExtensionEnabled else { throw URLError(.resourceUnavailable) }
      record("enabled")
      return response
    } catch {
      record("unavailable", error: error)
      throw error
    }
  }
  @available(iOS 26.1, *)
  private static func prepare(_ access: PhotoUploadShared.Access, _ candidates: String, _ reserve: Int) throws -> String {
    let pending = try JSONDecoder().decode([PhotoUploadShared.Candidate].self, from: Data(candidates.utf8))
    let result = try PhotoUploadShared.locked { ledger in
      if ledger.owner != access.owner { ledger = PhotoUploadShared.Ledger(owner: access.owner) }
      try PhotoUploadShared.store(access)
      return ledger.exchange(Array(pending.prefix(PhotoUploadShared.offeredLimit)), reserve: max(0, reserve), at: Date().timeIntervalSince1970)
    }
    let library = PHPhotoLibrary.shared()
    if !library.uploadJobExtensionEnabled {
      if #available(iOS 27, *) {
        let options = PHAssetResourceUploadJobOptions()
        options.preventsExpensiveNetworkAccess = true
        try library.enableUploadJobExtension(with: options)
      } else {
        try library.setUploadJobExtensionEnabled(true)
      }
    }
    return String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
  }
}
