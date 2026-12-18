import Foundation
import CryptoKit
import Security
import Photos
import Darwin

// Both processes use the same small, protected work list. No image, URL,
// token, EXIF or classification results are stored in it.
enum PhotoUploadShared {
  static let base = "https://api.mokeedesign.cn"
  static let limit = 1200
  // Personal profiles may grant a shared keychain group but no file container.
  // Keep that mailbox small. The full inventory always stays with the host.
  static var usesMailbox: Bool { Bundle.main.object(forInfoDictionaryKey: "EchoAlbumGroup") == nil }
  static var offeredLimit: Int { usesMailbox ? 48 : limit }
  static var discoveryLimit: Int { usesMailbox ? 64 : limit + 256 }
  struct Access: Codable, Sendable, Equatable {
    let token, client, policy: String
    let expires: Double
    var owner: String {
      Data(SHA256.hash(data: Data((client + "\n" + token + "\n" + policy).utf8))).base64EncodedString()
    }
    var valid: Bool {
      policy == PhotoReviewPolicy.version && token.count >= 24 && !client.isEmpty &&
        expires > Date().timeIntervalSince1970 * 1000 && PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized
    }
  }
  struct Item: Codable, Sendable, Equatable {
    let asset: String
    let version: Double
    var status = "pending"
    var until = 0.0
    var terminal: Bool { status == "uploaded" || status == "excluded" }
    func matches(_ other: Item) -> Bool { other.asset == asset && version == other.version }
    func currentPhoto() -> PHAsset? {
      guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized,
            let photo = PHAsset.fetchAssets(withLocalIdentifiers: [asset], options: nil).firstObject,
            photo.mediaType == .image, !photo.isHidden, !photo.mediaSubtypes.contains(.photoScreenshot),
            abs(Self.versionOf(photo) - version) < 1 else { return nil }
      return photo
    }
    static func versionOf(_ photo: PHAsset) -> Double {
      ((photo.modificationDate ?? photo.creationDate)?.timeIntervalSince1970 ?? 0) * 1000
    }
  }
  struct Candidate: Decodable { let asset: String; let version: Double }
  struct Ledger: Codable, Equatable {
    var owner = ""
    var updated = 0.0
    var items = [Item]()
    // Host owns its next slice. Release its reservation automatically if iOS
    // suspends it. A receipt survives until the host no longer reports it pending.
    mutating func exchange(_ pending: [Candidate], reserve: Int, at now: Double) -> [Item] {
      let old = Dictionary(items.map { ($0.asset, $0) }, uniquingKeysWith: { a, _ in a })
      var remaining = reserve
      var seen = Set<String>()
      items = pending.prefix(PhotoUploadShared.limit).compactMap { row in
        guard seen.insert(row.asset).inserted else { return nil }
        var item = Item(asset: row.asset, version: row.version)
        if let existing = old[row.asset], existing.matches(item) { item = existing }
        if item.terminal || (item.status == "busy" && item.until > now) { return item }
        if remaining > 0 {
          item.status = "host"; item.until = now + 32; remaining -= 1
        } else if item.status == "host" || item.until <= now {
          item.status = "pending"; item.until = 0
        }
        return item
      }
      updated = now
      return items.filter { $0.terminal || $0.status == "busy" }
    }
    mutating func claim(_ item: Item, now: Double) -> Item? {
      guard let i = items.firstIndex(where: { $0.matches(item) }), !items[i].terminal,
            items[i].until <= now else { return nil }
      items[i].status = "busy"; items[i].until = now + 90
      return items[i]
    }
    func owns(_ item: Item) -> Bool {
      items.contains { $0.matches(item) && $0.status == "busy" && $0.until == item.until }
    }
    mutating func handedOff(_ item: Item) {
      items.removeAll { $0.matches(item) && $0.status == "host" }
    }
    mutating func finish(_ item: Item, status: String, until: Double = 0) {
      guard let i = items.firstIndex(where: { $0.matches(item) && $0.status == "busy" && $0.until == item.until }) else { return }
      items[i].status = status; items[i].until = until
    }
  }
  static func group() throws -> String {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "EchoAlbumGroup") as? String,
          group.hasPrefix("group."), group == Bundle.main.object(forInfoDictionaryKey: "EchoUploadKeychainGroup") as? String
    else { throw URLError(.noPermissionsToReadFile) }
    return group
  }
  private static func key(_ account: String = "active") throws -> [String: Any] {
    guard let shared = Bundle.main.object(forInfoDictionaryKey: "EchoUploadKeychainGroup") as? String,
          !shared.contains("$("), shared.hasSuffix(".albumSync") else { throw URLError(.noPermissionsToReadFile) }
    return [kSecClass as String: kSecClassGenericPassword, kSecAttrAccessGroup as String: shared,
     kSecAttrService as String: "echo.photo-upload.v1", kSecAttrAccount as String: account]
  }
  static func readAccess() throws -> Access {
    var request = try key()
    request[kSecReturnData as String] = true
    var value: CFTypeRef?
    guard SecItemCopyMatching(request as CFDictionary, &value) == errSecSuccess, let data = value as? Data else {
      throw URLError(.userAuthenticationRequired)
    }
    let access = try JSONDecoder().decode(Access.self, from: data)
    guard access.valid else { throw URLError(.userAuthenticationRequired) }
    return access
  }
  static func store(_ access: Access) throws {
    guard access.valid else { throw URLError(.userAuthenticationRequired) }
    if (try? readAccess()) == access { return }
    let query = try key()
    let attributes = [kSecValueData as String: try JSONEncoder().encode(access) as Any,
                      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as Any]
    var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw URLError(.userAuthenticationRequired) }
  }
  static func clear() {
    if let query = try? key() { SecItemDelete(query as CFDictionary) }
    if usesMailbox {
      if let query = try? key("mailbox") { SecItemDelete(query as CFDictionary) }
    } else { try? locked { $0 = Ledger() } }
  }
  static func handedOff(token: String, client: String, asset: String, version: Double) {
    guard let access = try? readAccess(), access.token == token, access.client == client else { return }
    try? transaction(access) { $0.handedOff(Item(asset: asset, version: version)) }
  }
  static func transaction<T>(_ access: Access, _ body: (inout Ledger) throws -> T) throws -> T {
    try locked { ledger in
      guard try readAccess().owner == access.owner, access.valid, ledger.owner == access.owner else {
        throw URLError(.userAuthenticationRequired)
      }
      return try body(&ledger)
    }
  }
  // Never hold this cross-process lock during a PhotoKit request, Vision or I/O
  // to the server. An interrupted write leaves the previous checkpoint intact.
  static func locked<T>(_ body: (inout Ledger) throws -> T) throws -> T {
    if usesMailbox { return try mailbox(body) }
    guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: try group()) else {
      throw URLError(.noPermissionsToReadFile)
    }
    var dir = container.appendingPathComponent("PhotoUpload", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
      attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    var flags = URLResourceValues(); flags.isExcludedFromBackup = true; try dir.setResourceValues(flags)
    let fd = open(dir.appendingPathComponent("lock").path, O_CREAT | O_RDWR, 0o600)
    guard fd >= 0 else { throw URLError(.cannotCreateFile) }
    defer { close(fd) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw URLError(.resourceUnavailable) }
    defer { flock(fd, LOCK_UN) }
    let url = dir.appendingPathComponent("pending.json")
    var ledger = Ledger()
    if FileManager.default.fileExists(atPath: url.path) {
      ledger = try JSONDecoder().decode(Ledger.self, from: Data(contentsOf: url))
    }
    let result = try body(&ledger)
    try JSONEncoder().encode(ledger).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    return result
  }

  // A single, device-only, versioned keychain item. Match the old revision in
  // the update so a late worker can't overwrite a newer receipt or a sign-out.
  static func encodeMailbox(_ ledger: Ledger) throws -> Data {
    let bytes = try JSONEncoder().encode(ledger)
    let compressed = try (bytes as NSData).compressed(using: .zlib) as Data
    guard compressed.count <= 4000 else { throw URLError(.dataLengthExceedsMaximum) }
    return compressed
  }
  static func decodeMailbox(_ data: Data) throws -> Ledger {
    try JSONDecoder().decode(Ledger.self, from: (data as NSData).decompressed(using: .zlib) as Data)
  }
  private static func mailbox<T>(_ body: (inout Ledger) throws -> T) throws -> T {
    let query = try key("mailbox")
    var read = query
    read[kSecReturnAttributes as String] = true
    read[kSecReturnData as String] = true
    var raw: CFTypeRef?
    let status = SecItemCopyMatching(read as CFDictionary, &raw)
    var revision: Data?
    var ledger = Ledger()
    if status == errSecSuccess {
      guard let fields = raw as? [String: Any], let data = fields[kSecValueData as String] as? Data,
            let previous = fields[kSecAttrGeneric as String] as? Data else { throw URLError(.cannotDecodeContentData) }
      ledger = try decodeMailbox(data)
      revision = previous
    } else if status != errSecItemNotFound { throw URLError(.noPermissionsToReadFile) }
    let before = ledger
    let result = try body(&ledger)
    guard before != ledger else { return result }
    let update = [kSecValueData as String: try encodeMailbox(ledger) as Any,
                  kSecAttrGeneric as String: Data(UUID().uuidString.utf8) as Any]
    let saved: OSStatus
    if let revision {
      var match = query
      match[kSecAttrGeneric as String] = revision
      saved = SecItemUpdate(match as CFDictionary, update as CFDictionary)
    } else {
      var add = query.merging(update) { _, new in new }
      add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      saved = SecItemAdd(add as CFDictionary, nil)
    }
    guard saved == errSecSuccess else { throw URLError(.resourceUnavailable) }
    return result
  }
}
