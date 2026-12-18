import XCTest
import EchooCore
@testable import EchooApple
final class CutoutCacheTests: XCTestCase {
    func testRoundtripPreservesInspectionAndVerificationRequirement() throws {
        let preview = AnalysisPreview(jpeg: Data([1,2,3]), width: 10, height: 20)
        let cutout = PetCutout(png: Data([4,5]), width: 5, height: 8, requiresVerification: true,
            inspection: .init(original: preview, masked: preview, sourceBounds: CGRect(x: 1, y: 2, width: 5, height: 8), edgeContactPixels: ["top": 2]))
        let restored = try JSONDecoder().decode(PetCutout.self, from: JSONEncoder().encode(cutout))
        XCTAssertEqual(restored.png, cutout.png)
        XCTAssertEqual(restored.inspection.original.jpeg, preview.jpeg)
        XCTAssertEqual(restored.inspection.sourceBounds, cutout.inspection.sourceBounds)
        XCTAssertTrue(restored.requiresVerification)
    }
}
