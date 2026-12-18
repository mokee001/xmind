import XCTest
@testable import EchooCore
final class PreparationCacheTests: XCTestCase {
    func testScopeContentVersionAndExpiry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = PreparationCache(root: root, scope: "account-a|policy-v1")
        a.write(["recognized"], key: "photo-content-v1")
        XCTAssertEqual(a.read([String].self, key: "photo-content-v1"), ["recognized"])
        XCTAssertNil(a.read([String].self, key: "edited-photo-v2"))
        XCTAssertNil(PreparationCache(root: root, scope: "account-b|policy-v1").read([String].self, key: "photo-content-v1"))
        XCTAssertNil(PreparationCache(root: root, scope: "account-a|policy-v2").read([String].self, key: "photo-content-v1"))
        XCTAssertNil(PreparationCache(root: root, scope: "account-a|policy-v1", ttl: -1).read([String].self, key: "photo-content-v1"))
    }
    func testCorruptCacheIsMiss() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = PreparationCache(root: root, scope: "a")
        cache.write([1], key: "b")
        let path = root.appendingPathComponent(PreparationCache.digest(Data("a".utf8))).appendingPathComponent(PreparationCache.digest(Data("b".utf8))+".json")
        try Data("broken".utf8).write(to: path)
        XCTAssertNil(cache.read([Int].self, key: "b"))
    }
}
