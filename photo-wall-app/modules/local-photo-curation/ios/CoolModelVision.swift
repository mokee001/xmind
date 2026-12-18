import Foundation
import CoreImage
import CoreGraphics
import ImageIO
import Vision
import UniformTypeIdentifiers

@available(iOS 17.0, *)
public enum CoolModelVision {
    public enum Failure: Error { case invalidRegion, invalidPhoto, noSubject, encoding }

    /// Region is the padded processing rectangle in the EXIF-upright original, normalized
    /// to 0...1 with a top-left origin. The output PNG retains that rectangle's frame
    /// for alignment with the server's contour. Run off the main thread.
    public static func foregroundPNG(original: Data, region: CGRect) throws -> Data {
        guard [region.origin.x, region.origin.y, region.width, region.height].allSatisfy({ $0.isFinite }),
              region.width > 0, region.height > 0, region.minX >= 0, region.minY >= 0,
              region.maxX <= 1, region.maxY <= 1 else { throw Failure.invalidRegion }
        guard let source = CIImage(data: original, options: [.applyOrientationProperty: true]) else {
            throw Failure.invalidPhoto
        }
        let extent = source.extent
        let rect = CGRect(x: extent.minX + region.minX * extent.width,
                          y: extent.maxY - region.maxY * extent.height,
                          width: region.width * extent.width, height: region.height * extent.height)
            .integral.intersection(extent)
        guard let image = CIContext().createCGImage(source, from: rect) else { throw Failure.invalidPhoto }
        let handler = VNImageRequestHandler(cgImage: image)
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let result = request.results?.first, !result.allInstances.isEmpty else { throw Failure.noSubject }
        let pixels = try result.generateMaskedImage(ofInstances: result.allInstances, from: handler,
                                                      croppedToInstancesExtent: false)
        let masked = CIImage(cvPixelBuffer: pixels)
        guard let cg = CIContext().createCGImage(masked, from: masked.extent) else { throw Failure.encoding }
        let bytes = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
        else { throw Failure.encoding }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { throw Failure.encoding }
        return bytes as Data
    }
}
