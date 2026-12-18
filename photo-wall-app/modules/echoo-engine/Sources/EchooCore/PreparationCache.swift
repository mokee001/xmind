import Foundation
import CryptoKit

/// Disposable, content/version/account-scoped preparation. Never caches final selection plans.
public struct PreparationCache: Sendable {
    private let directory: URL
    private let ttl: TimeInterval
    public static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    public init(root: URL, scope: String, ttl: TimeInterval = 86400) {
        directory = root.appendingPathComponent(Self.digest(Data(scope.utf8)))
        self.ttl = ttl
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Cache failures must never interrupt generation. Bound disk use to 128 MB per account.
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
        var total = 0
        for file in files.sorted(by: { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }) {
            let info = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            total += info?.fileSize ?? 0
            if total > 128 * 1024 * 1024 || Date().timeIntervalSince(info?.contentModificationDate ?? .distantPast) > ttl { try? FileManager.default.removeItem(at: file) }
        }
    }
    private func path(_ key: String) -> URL { directory.appendingPathComponent(Self.digest(Data(key.utf8)) + ".json") }
    public func read<T: Decodable>(_ type: T.Type, key: String) -> T? {
        let file = path(key)
        guard let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              Date().timeIntervalSince(date) <= ttl, let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
    public func write<T: Encodable>(_ value: T, key: String) {
        guard let data = try? JSONEncoder().encode(value), data.count < 24 * 1024 * 1024 else { return }
        try? data.write(to: path(key), options: .atomic)
    }
}
