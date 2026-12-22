import AppKit
import CoreGraphics
import CoreText
import Foundation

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

private func drawCalendarText(_ ctx: CGContext, _ text: String, font: NSFont, color: CGColor,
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

func drawCalendar(_ ctx: CGContext, base: CGImage, yearAsset: CGImage, year: Int) throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    guard (1...9999).contains(year),
          let first = calendar.date(from: DateComponents(year: year, month: 12, day: 1)) else {
        throw NSError(domain: "ChristmasCalendar", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid year"])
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
    let font = NSFont.systemFont(ofSize: 68 * scale, weight: .regular)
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

func drawSignature(_ ctx: CGContext, nickname: String) throws {
    let clean = nickname.components(separatedBy: .controlCharacters).joined()
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let name = clean.count > 20 ? String(clean.prefix(19)) + "…" : clean
    let font = NSFont(name: "BradleyHandITCTT-Bold", size: 63)
        ?? NSFont(name: "Noteworthy-Light", size: 57.6) ?? .systemFont(ofSize: 57.6, weight: .medium)
    ctx.saveGState()
    defer { ctx.restoreGState() }
    ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 6, color: CGColor(gray: 0, alpha: 0.60))
    drawCalendarText(ctx, name.isEmpty ? "Plog" : name + "’Plog", font: font,
                     color: CGColor(gray: 1, alpha: 1),
                     in: CGRect(x: 390, y: 2256, width: 1020, height: 80), spacing: 2.3)
}
