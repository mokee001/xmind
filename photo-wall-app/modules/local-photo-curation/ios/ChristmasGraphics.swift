import CoreGraphics
import CoreText
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
private typealias CalendarFont = UIFont
#else
import AppKit
private typealias CalendarFont = NSFont
#endif

// Christmas 1.0.0 uses the same sRGB operations for scanning and composition.
// All image bytes come from the current job. No desktop runtime or files are needed.
@available(iOS 17.0, *)
enum ChristmasTemplate {
    struct PipelineFailure: Error {
        let code: String
    }

    static func fail(_ code: String) throws -> Never {
        throw PipelineFailure(code: code)
    }

    static func makeContext(width: Int, height: Int) throws -> CGContext {
        guard (1...8192).contains(width), (1...8192).contains(height),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            try fail("bitmap_context_failed")
        }
        return context
    }

    static func loadImage(data: Data, maxSize: Int) throws -> CGImage {
        guard maxSize > 0, let source = CGImageSourceCreateWithData(data as CFData, nil) else {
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

    static func pngData(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { try fail("image_destination_failed") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { try fail("image_write_failed") }
        return data as Data
    }

    static func resized(_ image: CGImage, width: Int, height: Int) throws -> CGImage {
        let context = try makeContext(width: width, height: height)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let output = context.makeImage() else {
            try fail("resize_failed")
        }
        return output
    }

    struct PixelMetrics: Codable {
        let meanLuminance: Double
        let luminanceDeviation: Double
        let highlightFraction: Double
        let shadowFraction: Double
        let sharpness: Double
        let meanSaturation: Double
    }

    static func metrics(_ image: CGImage) throws -> PixelMetrics {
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

    static func qualityScore(image: CGImage, values: PixelMetrics) -> (Double, [String]) {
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

    static func drawImageTopLeft(_ context: CGContext, image: CGImage, rect: CGRect) {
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

    static func exposureAdjusted(_ image: CGImage, ev: Double) throws -> CGImage {
        let width = image.width
        let height = image.height
        let context = try makeContext(width: width, height: height)

        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(image, in: rect)

        guard ev.isFinite, abs(ev) <= 1.5 else { try fail("invalid_exposure") }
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
                if y.isMultiple(of: 128) { try Task.checkCancellation() }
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

    static func cropForFill(_ image: CGImage, targetWidth: Int, targetHeight: Int, focusX: Double, focusY: Double) throws -> CGImage {
        guard (1...8192).contains(targetWidth), (1...8192).contains(targetHeight),
              focusX.isFinite, focusY.isFinite else { try fail("crop_failed") }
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

    static func drawPaper(_ context: CGContext, rect: RectangleSpec, shadow: ShadowSpec? = nil) throws {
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

    static func drawSlot(_ context: CGContext, image: CGImage, slot: SlotSpec) throws {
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

    // MARK: - December calendar and signature

    // Coordinates inside the exported Figma calendar, measured before scaling.
    private enum DecemberPaper {
        static let frame = CGRect(x: 194.400391, y: 201.601563, width: 1454.791748, height: 1886.400024)
        static let columns: [CGFloat] = [134, 322, 543, 755, 960, 1147, 1329]
        static let paper = CGColor(gray: 252.0 / 255, alpha: 1)
        static let blue = CGColor(srgbRed: 0.61, green: 0.80, blue: 0.97, alpha: 1)
        static let green = CGColor(srgbRed: 0.63, green: 0.83, blue: 0.75, alpha: 1)
        static let lilac = CGColor(srgbRed: 0.78, green: 0.78, blue: 0.92, alpha: 1)
        static let dots: [Int: [CGColor]] = [
            2: [lilac], 3: [lilac], 5: [green], 8: [blue], 9: [blue], 10: [lilac],
            13: [green], 15: [blue], 16: [green], 24: [lilac, blue, green],
            25: [blue, green], 30: [blue], 31: [lilac, blue, green]
        ]

        // A double stroke marks Christmas and New Year's Eve. It follows the date,
        // including when a photograph covers the cell in the finished poster.
        static func ring(_ ctx: CGContext, x: CGFloat, y: CGFloat, scale: CGFloat) {
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.translateBy(x: x, y: y - 6 * scale)
            ctx.scaleBy(x: scale, y: scale)
            ctx.setLineWidth(3.7)
            ctx.setLineCap(.round)
            ctx.setStrokeColor(CGColor(srgbRed: 0.73, green: 0.02, blue: 0.04, alpha: 1))
            ctx.move(to: CGPoint(x: -48, y: 54))
            ctx.addCurve(to: CGPoint(x: 77, y: 9), control1: CGPoint(x: -104, y: 8), control2: CGPoint(x: 46, y: -145))
            ctx.addCurve(to: CGPoint(x: -77, y: 25), control1: CGPoint(x: 71, y: 94), control2: CGPoint(x: -69, y: 83))
            ctx.addCurve(to: CGPoint(x: 37, y: -67), control1: CGPoint(x: -93, y: -42), control2: CGPoint(x: -11, y: -85))
            ctx.addCurve(to: CGPoint(x: 69, y: 33), control1: CGPoint(x: 78, y: -49), control2: CGPoint(x: 92, y: -1))
            ctx.strokePath()
        }
    }

    private static func drawCalendarText(_ ctx: CGContext, _ text: String, font: CalendarFont, color: CGColor,
                                  in box: CGRect, spacing: CGFloat = 0) {
        let label = NSAttributedString(string: text, attributes: [
            .font: font, .kern: spacing, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ])
        let line = CTLineCreateWithAttributedString(label)
        var bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
        if bounds.isEmpty { bounds = CTLineGetBoundsWithOptions(line, []) }
        guard !bounds.isEmpty else { return }
        let scale = min(1, box.width / bounds.width, box.height / bounds.height)
        ctx.saveGState()
        let previous = ctx.textMatrix
        defer { ctx.restoreGState(); ctx.textMatrix = previous }
        ctx.translateBy(x: box.midX, y: box.midY)
        ctx.scaleBy(x: scale, y: -scale)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: -bounds.midX, y: -bounds.midY)
        CTLineDraw(line, ctx)
    }

    static func drawCalendar(_ ctx: CGContext, base: CGImage, yearAsset: CGImage, year: Int) throws {
        var calendar = Calendar(identifier: .gregorian)
        guard let zone = TimeZone(secondsFromGMT: 0) else { try fail("invalid_year") }
        calendar.timeZone = zone
        guard (1...9999).contains(year),
              let first = calendar.date(from: DateComponents(year: year, month: 12, day: 1)) else {
            try fail("invalid_year")
        }
        let offset = calendar.component(.weekday, from: first) - 1 // Sunday = 0
        let rows = (offset + 31 + 6) / 7
        let pitch: CGFloat = 1390 / CGFloat(rows)
        let scale = CGFloat(5) / CGFloat(rows)
        let frame = DecemberPaper.frame
        drawImageTopLeft(ctx, image: base, rect: frame)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setFillColor(CGColor(gray: 253.0 / 255, alpha: 1))
        ctx.fill(CGRect(x: 305, y: 244, width: 222, height: 102))
        let yearBox = CGRect(x: 324.515625, y: 262.023438, width: 179, height: 61)
        if year == 2026 {
            drawImageTopLeft(ctx, image: yearAsset, rect: yearBox)
        } else {
            drawCalendarText(ctx, String(format: "%04d", year), font: .systemFont(ofSize: 80, weight: .medium),
                             color: CGColor(srgbRed: 0.894, green: 0.388, blue: 0.345, alpha: 1), in: yearBox)
        }

        // Keep the header, weekday names and rounded edge. Clear all raster dates
        // and their separators before drawing the requested Gregorian December.
        ctx.translateBy(x: frame.minX, y: frame.minY)
        ctx.scaleBy(x: frame.width / 1455, y: frame.height / 1887)
        ctx.setFillColor(DecemberPaper.paper)
        ctx.fill(CGRect(x: 3, y: 475, width: 1450, height: 1360))
        ctx.setFillColor(CGColor(gray: 0.84, alpha: 1))
        for row in 1..<rows {
            ctx.fill(CGRect(x: 3, y: 472 + CGFloat(row) * pitch, width: 1450, height: 2))
        }
        let font = CalendarFont.systemFont(ofSize: 68 * scale, weight: .regular)
        for day in 1...31 {
            let index = offset + day - 1
            let column = index % 7
            let x = DecemberPaper.columns[column]
            let y = 472 + (CGFloat(index / 7) + 0.445) * pitch
            let weekend = column == 0 || column == 6
            let ink = CGColor(gray: weekend ? 0.66 : 0.035, alpha: 1)
            drawCalendarText(ctx, String(day), font: font, color: ink,
                             in: CGRect(x: x - 70, y: y - 41, width: 140, height: 82))
            if day == 25 || day == 31 { DecemberPaper.ring(ctx, x: x, y: y, scale: scale) }
            let dots = DecemberPaper.dots[day] ?? []
            for (i, color) in dots.enumerated() {
                let dx = (CGFloat(i) - CGFloat(dots.count - 1) * 0.5) * 19
                ctx.setFillColor(color)
                ctx.fillEllipse(in: CGRect(x: x + (dx - 10.5) * scale, y: y + 68 * scale,
                                           width: 21 * scale, height: 21 * scale))
            }
        }
    }

    static func drawSignature(_ ctx: CGContext, nickname: String) throws {
        let clean = nickname.components(separatedBy: .controlCharacters).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = clean.count > 20 ? String(clean.prefix(19)) + "…" : clean
        let font = CalendarFont(name: "BradleyHandITCTT-Bold", size: 63)
            ?? CalendarFont(name: "Noteworthy-Light", size: 57.6) ?? .systemFont(ofSize: 57.6, weight: .medium)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 6, color: CGColor(gray: 0, alpha: 0.60))
        drawCalendarText(ctx, name.isEmpty ? "Plog" : name + "’Plog", font: font,
                         color: CGColor(gray: 1, alpha: 1),
                         in: CGRect(x: 390, y: 2256, width: 1020, height: 80), spacing: 2.3)
    }

    // MARK: - Illustrations for unassigned slots

    private enum FestivePrintError: Error {
        case badSlot(String), invalidSize, bitmap
    }

    // All measurements are relative to the short side. Artwork is generated at
    // the actual size of each window, with no image files or font dependencies.
    static func makeFestiveCard(slot: String, width: Int, height: Int) throws -> CGImage {
        let names = ["image_bg"] + (1...8).map { "image_0\($0)" }
        guard let index = names.firstIndex(of: slot) else { throw FestivePrintError.badSlot(slot) }
        guard (1...8192).contains(width), (1...8192).contains(height) else {
            throw FestivePrintError.invalidSize
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 4 * width, space: space,
                                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue |
                                    CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw FestivePrintError.bitmap }
        var seed = UInt64(211 + index * 319)
        func rand() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(seed >> 40) / 16777216
        }
        let scale = CGFloat(min(width, height)) / 100
        let w = CGFloat(width) / scale, h = CGFloat(height) / scale
        ctx.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        ctx.scaleBy(x: scale, y: -scale)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let claret = 0x942630, cherry = 0xCE3636, vermilion = 0xE65B44
        let bottle = 0x123E35, spruce = 0x24634F, jade = 0x458366, sage = 0x88AB78
        let gold = 0xE4B558, honey = 0xB87C36, cream = 0xFFF1CC, white = 0xFFFBED
        func ink(_ color: Int, _ alpha: CGFloat = 1) -> CGColor {
            CGColor(srgbRed: CGFloat(color >> 16) / 255, green: CGFloat((color >> 8) & 255) / 255,
                    blue: CGFloat(color & 255) / 255, alpha: alpha)
        }
        func at(_ x: CGFloat, _ y: CGFloat, _ angle: CGFloat, _ factor: CGFloat, _ draw: () -> Void) {
            ctx.saveGState()
            ctx.translateBy(x: x, y: y)
            ctx.rotate(by: angle)
            ctx.scaleBy(x: factor, y: factor)
            draw()
            ctx.restoreGState()
        }
        func box(_ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat, _ color: Int) {
            ctx.setFillColor(ink(color))
            ctx.fill(CGRect(x: x, y: y, width: a, height: b))
        }
        func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: Int) {
            ctx.setFillColor(ink(color))
            ctx.fillEllipse(in: CGRect(x: x-r, y: y-r, width: 2*r, height: 2*r))
        }
        func path(_ xy: [CGFloat], _ color: Int, _ width: CGFloat = 0) {
            ctx.beginPath()
            ctx.move(to: CGPoint(x: xy[0], y: xy[1]))
            for i in stride(from: 2, to: xy.count, by: 2) {
                ctx.addLine(to: CGPoint(x: xy[i], y: xy[i+1]))
            }
            if width > 0 {
                ctx.setLineWidth(width)
                ctx.setStrokeColor(ink(color))
                ctx.strokePath()
            } else {
                ctx.setFillColor(ink(color))
                ctx.fillPath()
            }
        }
        func sparkle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: Int) {
            at(x,y,0,r) {
                path([0,-1.3,0.18,-0.21,1,0,0.18,0.21,0,1.3,-0.18,0.21,-1,0,-0.18,-0.21], color)
            }
        }
        func star(_ x: CGFloat, _ y: CGFloat, _ size: CGFloat) {
            at(x,y,0,size) {
                for i in 0..<5 {
                    at(0,0,CGFloat(i) * .pi * 0.4,1) {
                        path([0,0,-0.25,-0.35,0,-1], cream)
                        path([0,0,0.25,-0.35,0,-1], gold)
                    }
                }
            }
        }
        func crystal(_ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: Int) {
            at(x,y,0,size) {
                for i in 0..<6 {
                    at(0,0,CGFloat(i) * .pi / 3,1) {
                        path([0,0,0,-1],color,0.056)
                        path([-0.18,-0.83,0,-0.65,0.18,-0.83],color,0.052)
                        path([-0.16,-0.55,0,-0.4,0.16,-0.55],color,0.05)
                        path([0,-0.32,0.23,-0.4,0.28,-0.16],color,0.04)
                        dot(0,-1,0.055,color)
                    }
                }
            }
        }
        let papers = [0x123F36,claret,spruce,0x103E38,0x842A30,0xE9C985,0xC56B46,0x9E2D32,0xEDDAAD]
        box(-w/2,-h/2,w,h,papers[index])
        if index == 0 || index == 5 || index == 8 {
            ctx.saveGState()
            ctx.rotate(by: .pi / 4)
            let pitch: CGFloat = index == 0 ? 6.8 : 18
            for i in -20...20 {
                let p = CGFloat(i) * pitch
                ctx.setAlpha(index == 0 ? 0.13 : 0.12)
                box(p,-125,pitch/3,250,bottle)
                box(-125,p,250,pitch/3,bottle)
                ctx.setAlpha(index == 0 ? 0.20 : 0.52)
                box(p+pitch*0.7,-125,pitch/43,250,cream)
                box(-125,p+pitch*0.7,250,pitch/43,cream)
            }
            ctx.restoreGState()
        }
        ctx.saveGState()
        for i in 0..<(index == 0 ? 185 : 96) {
            let x = (rand()-0.5)*w, y = (rand()-0.5)*h
            let r: CGFloat = index == 0 ? 0.23 : 0.84
            ctx.setAlpha(0.32 + rand()*0.60)
            if i % 9 == 0 { sparkle(x,y,(1.6+rand()*2.2)*r,i % 2 == 0 ? cream : gold) }
            else { dot(x,y,(0.28+rand()*0.85)*r,white) }
        }
        ctx.restoreGState()
        switch index {
        case 0:
            for i in 0..<15 {
                let x = CGFloat(i)*7-48
                sparkle(x, (i % 2 == 0 ? -1 : 1) * (h/2-2-rand()*7), 0.4+rand()*0.8, gold)
            }
        case 1:
            path([0,-70,0,-24],gold,0.9)
            box(-5,-27,10,9,gold)
            for i in -1...1 { box(CGFloat(i)*3-0.5,-27,1,7,honey) }
            dot(0,7,29,honey)
            dot(0,6,28.5,gold)
            ctx.saveGState()
            ctx.addEllipse(in: CGRect(x:-28.5,y:-22.5,width:57,height:57))
            ctx.clip()
            box(-30,-5,60,22,cream)
            for i in -2...2 {
                let x = CGFloat(i)*14
                path([x-7,6,x,-3,x+7,6,x,15],cherry)
                path([x-3,6,x,2,x+3,6,x,10],cream)
            }
            for i in -3...3 {
                for y: CGFloat in [-10,22] { dot(8*CGFloat(i),y,1.65,cream) }
            }
            ctx.restoreGState()
            sparkle(-15,-12,5,white)
        case 2:
            for sign: CGFloat in [1,-1] {
                at(sign*2,1,-sign*0.48,1) {
                    ctx.saveGState()
                    ctx.scaleBy(x:sign,y:1)
                    let cane = CGMutablePath()
                    cane.move(to: CGPoint(x:0,y:34))
                    cane.addLine(to: CGPoint(x:0,y:-23))
                    cane.addArc(center: CGPoint(x:-10,y:-23),radius:10,startAngle:0,
                                endAngle:-CGFloat.pi,clockwise:true)
                    cane.addLine(to: CGPoint(x:-20,y:-18))
                    ctx.addPath(cane.copy(strokingWithWidth:10,lineCap:.round,lineJoin:.round,miterLimit:1))
                    ctx.clip()
                    box(-32,-42,42,85,cream)
                    for i in -6...6 {
                        let y = CGFloat(i)*9
                        path([-31,y+13,10,y-7],cherry,3.7)
                    }
                    ctx.restoreGState()
                }
            }
            dot(0,1,4,gold)
        case 3:
            box(-4,23,8,14,honey)
            for layer in 0...3 {
                let y = CGFloat(layer)*12 + 29
                let r = CGFloat(layer)*(-6) + 32
                let top = CGFloat(-13-layer*7)
                let base = y-CGFloat(layer)*23
                path([-r,base-3,0,top,r,base-3,0,base+1],[spruce,jade,jade,sage][layer])
                path([0,top,r,base-3,0,base+1],[0x185642,spruce,spruce,jade][layer])
                path([-r,base-3,0,base+1,r,base-3],cream,0.9)
                for j in -3...3 where abs(j) < 4-layer {
                    let x = CGFloat(j)*7
                    dot(x,base-4-abs(x)*0.10,1.8,(j+layer)%2==0 ? gold : vermilion)
                }
            }
            star(0,-33,8)
            sparkle(-25,-19,4,cream)
            sparkle(27,-6,4,cream)
        case 4:
            for i in 0..<24 {
                at(0,0,CGFloat(i) * .pi / 12,1) {
                    path([0,-30,0,-(i%2 == 0 ? 41 : 35)],gold,0.8)
                }
            }
            star(0,3,32)
        case 5:
            box(-25,-10,50,38,claret)
            box(-25,-7,50,35,cherry)
            box(-28,-17,56,11,vermilion)
            for i in -2...2 {
                for j in 0...2 { dot(CGFloat(i)*10,CGFloat(j)*10+1,1.3,cream) }
            }
            box(-4,-17,8,45,cream)
            for sign: CGFloat in [1,-1] {
                path([0,-17,sign*9,-31,sign*17,-33,sign*20,-25,sign*14,-19,0,-17],cream,3.6)
            }
            dot(0,-18,5,gold)
        case 6:
            dot(22,-18,14,cream)
            path([-90,25,-43,-8,-29,4,-4,-20,46,20,90,7,90,60,-90,60],0xD89968)
            path([-90,0,-42,20,10,4,84,23,84,58,-90,58],0xF1D6A4)
            for x: CGFloat in [-55,-40,-27,25,47,56] {
                at(x,27,0,0.45+rand()*0.65) {
                    box(-1,0,2,8,bottle)
                    for y: CGFloat in [-13,-7,0] { path([-9,y,0,y-21,9,y],bottle) }
                }
            }
            box(-19,5,32,22,claret)
            box(-15,-6,5,12,claret)
            path([-24,6,-3,-12,18,6],bottle)
            path([-24,6,-3,-12,18,6],white,3)
            for x: CGFloat in [-12,1] { box(x,11,7,9,cream) }
            path([-80,20,-20,26,24,24,80,19,80,60,-80,60],white)
        case 7:
            crystal(0,0,33,cream)
            crystal(-53,21,14,gold)
            crystal(49,-23,19,gold)
            sparkle(44,26,6,white)
        default:
            at(0,4,0.24,1) {
                path([0,-36,0,-44,6,-48,10,-43,10,-34],bottle,2.4)
                box(-9,-34,31,55,claret)
                path([-9,-13,22,-13,22,18,-37,18,-35,9,-9,0],cherry)
                dot(-27,20,14,cherry)
                box(-27,17,34,17,cherry)
                dot(7,19,15,cherry)
                dot(-28,20,14,cream)
                box(-31,6,10,28,cream)
                box(-14,-39,40,14,spruce)
                box(-14,-37,40,2,gold)
                crystal(6,-6,11,cream)
                path([-9,10,22,10],cream,1.4)
                path([-9,14,22,14],cream,1.4)
            }
        }
        // Neutral, deterministic grain gives the cards a printed finish.
        guard let data = ctx.data else { throw FestivePrintError.bitmap }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        for i in stride(from: 0, to: width*height*4, by: 4) {
            if i.isMultiple(of: 1 << 20) { try Task.checkCancellation() }
            let delta = Int(rand()*21)-10
            for k in 0..<3 { bytes[i+k] = UInt8(clamping: Int(bytes[i+k])+delta) }
        }
        guard let cg = ctx.makeImage() else { throw FestivePrintError.bitmap }
        return cg
    }

    // MARK: - Composition

    private static func checkedAsset(_ name: String, from assets: [String: Data],
                                     width: Int, height: Int, sha256: String) throws -> CGImage {
        guard let bytes = assets[name],
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == sha256
        else { try fail("invalid_asset_hash") }
        let image = try loadImage(data: bytes, maxSize: 4096)
        guard image.width == width, image.height == height else { try fail("invalid_asset_size") }
        return image
    }

    // The caller has already verified the assignment and adjusted each selected photo.
    // A slot without an assignment receives the corresponding original vector drawing.
    static func compose(cfg: TemplateConfig, assets: [String: Data], layers: [String: CGImage],
                        year: Int, nickname: String) throws -> Data {
        try Task.checkCancellation()
        let names = ["image_bg"] + (1...8).map { "image_0\($0)" }
        guard cfg.templateID == "christmas_model_1", cfg.version == "1.0.0",
              cfg.canvasWidth == 1800, cfg.canvasHeight == 2400, (1900...9999).contains(year),
              cfg.slots.map(\.name) == names, Set(layers.keys).isSubset(of: names),
              (layers["image_bg"] != nil) == (layers.count == 9)
        else { try fail("invalid_template_config") }
        let calendar = try checkedAsset(cfg.calendarAsset, from: assets, width: 1455, height: 1887,
            sha256: "9937d7071bb23789b7768a7015a98acdf1ccf4bc859fc8c2e4f7c20a4a921399")
        let yearAsset = try checkedAsset(cfg.yearAsset, from: assets, width: 179, height: 61,
            sha256: "f0ad4845ea460cb1200fc28f5dd99147cfc35a194f34a9b0fee4dc6207712964")
        let foreground = try checkedAsset(cfg.foregroundAsset, from: assets, width: 1800, height: 2400,
            sha256: "dd573dad563f2ebff2b1ae2e949ed8d85cf4da7780a14d0f8b7082168f4afc97")
        let ctx = try makeContext(width: cfg.canvasWidth, height: cfg.canvasHeight)
        ctx.translateBy(x: 0, y: CGFloat(cfg.canvasHeight))
        ctx.scaleBy(x: 1, y: -1)
        for slot in cfg.slots {
            try Task.checkCancellation()
            try autoreleasepool {
                guard (10...2400).contains(slot.window.width), (10...2400).contains(slot.window.height)
                else { try fail("invalid_template_slot") }
                let w = Int(slot.window.width.rounded()), h = Int(slot.window.height.rounded())
                let image = try layers[slot.name] ?? makeFestiveCard(slot: slot.name, width: w, height: h)
                guard image.width == w, image.height == h else { try fail("processed_dimensions") }
                try drawSlot(ctx, image: image, slot: slot)
                if slot.name == "image_bg" { try drawCalendar(ctx, base: calendar, yearAsset: yearAsset, year: year) }
            }
        }
        drawImageTopLeft(ctx, image: foreground, rect: CGRect(x: 0, y: 0, width: cfg.canvasWidth, height: cfg.canvasHeight))
        try drawSignature(ctx, nickname: nickname)
        try Task.checkCancellation()
        guard let poster = ctx.makeImage() else { try fail("poster_creation_failed") }
        return try pngData(poster)
    }
}
