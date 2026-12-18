import XCTest
import EchooCore
import EchooGateway
final class PreviewDigestTests: XCTestCase {
    func testDifferentPreviewBytesCannotReuseContentKey() {
        XCTAssertNotEqual(PreparationCache.digest(Data([1,2])), PreparationCache.digest(Data([1,3])))
    }
}
