import Foundation

public struct RenderedArtwork: Sendable {
    public let imageData: Data
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let selectedPhotoIDs: [String]
    public let templateID: String

    public init(
        imageData: Data, pixelWidth: Int, pixelHeight: Int,
        selectedPhotoIDs: [String], templateID: String
    ) {
        self.imageData = imageData
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.selectedPhotoIDs = selectedPhotoIDs
        self.templateID = templateID
    }
}
