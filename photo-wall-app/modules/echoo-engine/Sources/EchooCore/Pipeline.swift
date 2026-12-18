import Foundation

public struct AnalysisPreview: Codable, Sendable {
    public let jpeg: Data
    public let width: Int
    public let height: Int

    public init(jpeg: Data, width: Int, height: Int) {
        self.jpeg = jpeg
        self.width = width
        self.height = height
    }
}

public enum PreviewResult: Sendable {
    case ready(AnalysisPreview)
    case cloudPending
    case unavailable
}

/// The caller owns permission, library fetch size, and all iCloud download decisions.
public protocol PhotoPreviewProviding: Sendable {
    func preview(maxPixel: Int) async throws -> PreviewResult
}
