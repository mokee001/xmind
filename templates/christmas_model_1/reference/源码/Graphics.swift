import Foundation
import AppKit
import CoreGraphics
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

struct PipelineFailure: Error {
    let code: String
}

func fail(_ code: String) throws -> Never {
    throw PipelineFailure(code: code)
}

func makeContext(width: Int, height: Int) throws -> CGContext {
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        try fail("bitmap_context_failed")
    }
    return context
}

func loadImage(path: String, maxSize: Int) throws -> CGImage {
    let url = URL(fileURLWithPath: path) as CFURL
    guard let source = CGImageSourceCreateWithURL(url, nil) else {
        try fail("image_source_failed")
    }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxSize,
        kCGImageSourceShouldCacheImmediately: true
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        try fail("image_decode_failed")
    }
    return image
}

func saveImage(_ image: CGImage, path: String, jpeg: Bool = false) throws {
    let url = URL(fileURLWithPath: path) as CFURL
    let type = jpeg ? UTType.jpeg.identifier : UTType.png.identifier
    guard let destination = CGImageDestinationCreateWithURL(url, type as CFString, 1, nil) else {
        try fail("image_destination_failed")
    }
    let properties = jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary : nil
    CGImageDestinationAddImage(destination, image, properties)
    guard CGImageDestinationFinalize(destination) else {
        try fail("image_write_failed")
    }
}

func resized(_ image: CGImage, width: Int, height: Int) throws -> CGImage {
    let context = try makeContext(width: width, height: height)
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let output = context.makeImage() else {
        try fail("resize_failed")
    }
    return output
}

func fileSHA256(_ path: String) throws -> String {
    let data = try Data(contentsOf: URL(fileURLWithPath: path), options: [.mappedIfSafe])
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

struct PixelMetrics: Codable {
    let meanLuminance: Double
    let luminanceDeviation: Double
    let highlightFraction: Double
    let shadowFraction: Double
    let sharpness: Double
    let meanSaturation: Double
}

func metrics(_ image: CGImage) throws -> PixelMetrics {
    let sampleSize = 128
    let context = try makeContext(width: sampleSize, height: sampleSize)
    context.interpolationQuality = .medium
    context.draw(image, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))
    guard let raw = context.data else {
        try fail("pixel_read_failed")
    }
    let bytes = raw.assumingMemoryBound(to: UInt8.self)
    let count = sampleSize * sampleSize
    var luminance = [Double](repeating: 0, count: count)
    var sum = 0.0
    var saturationSum = 0.0
    var highlights = 0
    var shadows = 0
    for index in 0..<count {
        let offset = index * 4
        let r = Double(bytes[offset]) / 255.0
        let g = Double(bytes[offset + 1]) / 255.0
        let b = Double(bytes[offset + 2]) / 255.0
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        luminance[index] = y
        sum += y
        let maximum = max(r, g, b)
        let minimum = min(r, g, b)
        saturationSum += maximum == 0 ? 0 : (maximum - minimum) / maximum
        if y >= 0.97 { highlights += 1 }
        if y <= 0.03 { shadows += 1 }
    }
    let mean = sum / Double(count)
    var variance = 0.0
    var gradient = 0.0
    for y in 0..<sampleSize {
        for x in 0..<sampleSize {
            let index = y * sampleSize + x
            let delta = luminance[index] - mean
            variance += delta * delta
            if x + 1 < sampleSize {
                gradient += abs(luminance[index] - luminance[index + 1])
            }
            if y + 1 < sampleSize {
                gradient += abs(luminance[index] - luminance[index + sampleSize])
            }
        }
    }
    return PixelMetrics(
        meanLuminance: mean,
        luminanceDeviation: sqrt(variance / Double(count)),
        highlightFraction: Double(highlights) / Double(count),
        shadowFraction: Double(shadows) / Double(count),
        sharpness: gradient / Double(count * 2),
        meanSaturation: saturationSum / Double(count)
    )
}

func timestamp() -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: Date())
}

func writeJSON<T: Encodable>(_ value: T, path: String) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try encoder.encode(value).write(to: URL(fileURLWithPath: path), options: .atomic)
}

func qualityScore(image: CGImage, values: PixelMetrics) -> (Double, [String]) {
    var reasons: [String] = []
    let minimumDimension = min(image.width, image.height)
    if minimumDimension < 600 { reasons.append("insufficient_resolution") }
    if values.highlightFraction > 0.32 || (values.meanLuminance > 0.91 && values.luminanceDeviation < 0.09) {
        reasons.append("extreme_overexposure")
    }
    if values.meanLuminance < 0.08 && values.luminanceDeviation < 0.07 {
        reasons.append("extreme_underexposure")
    }
    if values.sharpness < 0.012 {
        reasons.append("extreme_blur")
    }
    let resolution = min(1.0, Double(minimumDimension) / 1600.0)
    let exposure = max(0, 1.0 - abs(values.meanLuminance - 0.52) / 0.52)
    let contrast = min(1.0, values.luminanceDeviation / 0.24)
    let sharpness = min(1.0, values.sharpness / 0.075)
    let score = 0.30 * resolution + 0.28 * sharpness + 0.22 * exposure + 0.20 * contrast
    return (score, reasons)
}

func drawImageTopLeft(_ context: CGContext, image: CGImage, rect: CGRect) {
    context.saveGState()
    context.translateBy(x: rect.minX, y: rect.maxY)
    context.scaleBy(x: 1, y: -1)
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(origin: .zero, size: rect.size))
    context.restoreGState()
}

struct RectangleSpec: Codable {
    let width: Double
    let height: Double
    let radius: Double
    let a: Double
    let b: Double
    let c: Double
    let d: Double
    let tx: Double
    let ty: Double
    let r: Double?
    let g: Double?
    let blue: Double?

    var transform: CGAffineTransform {
        CGAffineTransform(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
    }

    var path: CGPath {
        CGPath(roundedRect: CGRect(x: 0, y: 0, width: width, height: height),
               cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
}

struct ShadowSpec: Codable {
    let x, y, blur, alpha: Double
}

struct SlotSpec: Codable {
    let name: String
    let window: RectangleSpec
    let paper: RectangleSpec?
    let mat: RectangleSpec?
    let shadow: ShadowSpec?
    let inner: [ShadowSpec]?
}


struct TemplateConfig: Codable {
    let templateID, version: String
    let canvasWidth, canvasHeight: Int
    let foregroundAsset, yearAsset, calendarAsset: String
    let slots: [SlotSpec]
    let policy: Policy
}
struct Policy: Codable {
    let maxGain, minLight, maxLight, foodConfidence, personConfidence: Double
    let roles: [String:String]
}

func exposureAdjusted(_ image: CGImage, ev: Double) throws -> CGImage {
    let width = image.width
    let height = image.height
    let context = try makeContext(width: width, height: height)

    let rect = CGRect(x: 0, y: 0, width: width, height: height)
    context.draw(image, in: rect)

    let gain = pow(2.0, ev)
    if abs(gain - 1.0) > 0.0001, let rawData = context.data {
        // Smoothly roll off the brightest channel. Use one gain per pixel so the
        // hue stays stable, including in bright highlights.
        let gains = (0...255).map { value -> Double in
            let peak = Double(value) / 255
            if gain <= 1 || peak * gain <= 0.62 { return gain }
            let knee = 0.62 / gain
            let t = (peak - knee) / (1 - knee)
            let k = gain * (1 - knee) / 0.38
            return (0.62 + 0.38 * k * t / (1 + (k - 1) * t)) / peak
        }
        let bytesPerRow = context.bytesPerRow
        let pixels = rawData.bindMemory(to: UInt8.self, capacity: bytesPerRow * height)
        for y in 0..<height {
            let row = pixels.advanced(by: y * bytesPerRow)
            for x in 0..<width {
                let pixel = row.advanced(by: x * 4)
                let gain = gains[Int(max(pixel[0], pixel[1], pixel[2]))]
                pixel[0] = UInt8(min(255, max(0, (Double(pixel[0]) * gain).rounded())))
                pixel[1] = UInt8(min(255, max(0, (Double(pixel[1]) * gain).rounded())))
                pixel[2] = UInt8(min(255, max(0, (Double(pixel[2]) * gain).rounded())))
            }
        }
    }

    guard let output = context.makeImage() else { try fail("exposure_render_failed") }
    return output
}

func cropForFill(_ image: CGImage, targetWidth: Int, targetHeight: Int, focusX: Double, focusY: Double) throws -> CGImage {
    let sourceWidth = Double(image.width)
    let sourceHeight = Double(image.height)
    let sourceAspect = sourceWidth / sourceHeight
    let targetAspect = Double(targetWidth) / Double(targetHeight)
    var cropWidth = sourceWidth
    var cropHeight = sourceHeight
    if sourceAspect > targetAspect {
        cropWidth = sourceHeight * targetAspect
    } else {
        cropHeight = sourceWidth / targetAspect
    }
    let centerX = min(1, max(0, focusX)) * sourceWidth
    let centerY = min(1, max(0, focusY)) * sourceHeight
    let x = min(sourceWidth - cropWidth, max(0, centerX - cropWidth / 2))
    let yTop = min(sourceHeight - cropHeight, max(0, centerY - cropHeight / 2))
    let cropRect = CGRect(x: floor(x), y: floor(yTop), width: floor(cropWidth), height: floor(cropHeight))
    guard let cropped = image.cropping(to: cropRect) else { try fail("crop_failed") }
    return try resized(cropped, width: targetWidth, height: targetHeight)
}

func drawPaper(_ context: CGContext, rect: RectangleSpec, shadow: ShadowSpec? = nil) throws {
    guard let r = rect.r, let g = rect.g, let blue = rect.blue else { try fail("paper_color_missing") }
    context.saveGState()
    context.concatenate(rect.transform)
    if let shadow {
        // Bitmap contexts use device-space offsets even after the top-left flip.
        context.setShadow(offset: CGSize(width: shadow.x, height: -shadow.y), blur: shadow.blur,
                          color: CGColor(gray: 0, alpha: shadow.alpha))
    }
    context.setFillColor(CGColor(srgbRed: r, green: g, blue: blue, alpha: 1))
    context.addPath(rect.path)
    context.fillPath()
    context.restoreGState()
}

func drawSlot(_ context: CGContext, image: CGImage, slot: SlotSpec) throws {
    // The visible window in each Figma group covers the matching image_NN.
    // Paint each paper, mat and replacement photo together, back to front.
    if slot.name != "image_bg" {
        guard let paper = slot.paper, let mat = slot.mat, let shadow = slot.shadow,
              slot.inner?.count == 2 else { try fail("incomplete_frame") }
        try drawPaper(context, rect: paper, shadow: shadow)
        try drawPaper(context, rect: mat)
    }
    let window = slot.window
    let bounds = CGRect(x: 0, y: 0, width: window.width, height: window.height)
    context.saveGState()
    context.concatenate(window.transform)
    context.addPath(window.path)
    context.clip()
    context.interpolationQuality = .high
    drawImageTopLeft(context, image: image, rect: bounds)
    for shadow in slot.inner ?? [] {
        let t = window.transform
        let dx = t.a * shadow.x + t.c * shadow.y
        let dy = t.b * shadow.x + t.d * shadow.y
        context.saveGState()
        context.setShadow(offset: CGSize(width: dx, height: -dy), blur: shadow.blur,
                          color: CGColor(gray: 0, alpha: shadow.alpha))
        let margin = shadow.blur * 3
        context.addRect(bounds.insetBy(dx: -margin, dy: -margin))
        context.addPath(window.path)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fillPath(using: .evenOdd)
        context.restoreGState()
    }
    context.restoreGState()
}
