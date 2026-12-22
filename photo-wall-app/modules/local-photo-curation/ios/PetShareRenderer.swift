import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// Pet Stare 0.3.0. The server supplies the selected slots and text. Only
/// those photos are cut out, one at a time, in the original drawing order.
@available(iOS 17.0, macOS 14.0, *)
enum PetShareRenderer {
    private enum Failure: Error { case invalidPlan, graphics, encoding }

    private struct Plan: Decodable {
        struct Config: Decodable {
            struct Canvas: Decodable { let width, height: Double }
            struct Motif: Decodable { let centerX, top: Double }
            struct Slot: Decodable {
                let id: String
                let centerX, centerY, width, height, rotation: Double
            }
            struct Rules: Decodable { let fallbackOrder: [String] }
            let canvas: Canvas
            let ink: String
            let photoBorder: Double
            let motifs: [Motif]
            let photoSlots: [Slot]
            let rules: Rules
        }
        struct Assignment: Decodable {
            let slotID, sourceID, caption, color: String
            let box: [String: Double]
            let crop: [Double]
        }
        let config: Config
        let paper: String
        let title, badge: [String]
        let assignments: [Assignment]
    }

    private static func color(_ hex: String) throws -> CGColor {
        guard hex.utf8.count == 7, hex.first == "#", let rgb = UInt32(hex.dropFirst(), radix: 16)
        else { throw Failure.invalidPlan }
        return CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    private static func text(_ value: String, in context: CGContext, centerX: Double,
                             top: Double, width: Double, height: Double, size: Double,
                             ink: CGColor, stroke: Bool = false, expanded: Bool = false) {
        func line(_ size: Double) -> CTLine {
            let name = "HelveticaNeue-CondensedBlack" as CFString
            var font = CTFontCreateWithName(name, size, nil)
            if CTFontCopyPostScriptName(font) as String != name as String,
               let bold = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) {
                font = bold
            }
            var attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink,
            ]
            if stroke {
                attributes[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = CGColor(gray: 0, alpha: 1)
                attributes[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = -4.5
            }
            return CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes))
        }
        var rendered = line(size)
        let measured = CTLineGetTypographicBounds(rendered, nil, nil, nil)
        if measured > width { rendered = line(max(12, size * width / measured)) }
        var ascent: CGFloat = 0
        let length = CTLineGetTypographicBounds(rendered, &ascent, nil, nil)
        context.saveGState()
        context.translateBy(x: centerX, y: top - height / 2)
        if expanded { context.scaleBy(x: 1.28, y: 0.85) }
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: -length / 2, y: height / 2 - ceil(ascent))
        CTLineDraw(rendered, context)
        context.restoreGState()
    }

    static func render(plan: [String: Any], sources: [String: Data]) throws -> Data {
        try Task.checkCancellation()
        let spec = try JSONDecoder().decode(Plan.self, from: JSONSerialization.data(withJSONObject: plan))
        let config = spec.config
        let slots = Set(config.photoSlots.map(\.id))
        let filled = Set(spec.assignments.map(\.slotID))
        let ids = Set(spec.assignments.map(\.sourceID))
        guard let rawConfig = plan["config"] as? [String: Any],
              let processing = rawConfig["photoProcessing"] as? [String: Any],
              config.canvas.width == 750, config.canvas.height == 1334,
              config.motifs.count == 9, config.photoSlots.count == 9, slots.count == 9,
              config.photoBorder > 0, config.rules.fallbackOrder.count == 9,
              slots == Set(config.rules.fallbackOrder),
              filled.count == spec.assignments.count, ids.count == filled.count,
              ids == Set(sources.keys), filled == Set(config.rules.fallbackOrder.prefix(filled.count)),
              spec.title.count == 2, spec.badge.count == 2
        else { throw Failure.invalidPlan }

        let width = 1800, height = 2400
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure.graphics }
        context.interpolationQuality = .high
        context.setFillColor(try color(spec.paper))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Keep the 750 × 1334 design at its original aspect ratio. The wider
        // display reveals the side bleed on the same paper, with no stretching.
        let h = config.canvas.height
        let scale = Double(height) / h
        context.translateBy(x: (Double(width) - config.canvas.width * scale) / 2, y: 0)
        context.scaleBy(x: scale, y: scale)
        let ink = try color(config.ink)
        for motif in config.motifs {
            let x = motif.centerX, y = h - motif.top
            text(spec.title[0], in: context, centerX: x, top: y, width: 345, height: 48, size: 42, ink: ink)
            text(spec.title[1], in: context, centerX: x, top: y - 38, width: 345, height: 48, size: 42, ink: ink)
            let badgeTop = y - 114
            context.setStrokeColor(ink)
            context.setLineWidth(2.8)
            context.strokeEllipse(in: CGRect(x: x - 41, y: badgeTop - 47, width: 82, height: 47))
            text(spec.badge[0], in: context, centerX: x, top: badgeTop - 5, width: 52, height: 24,
                 size: 21, ink: ink, expanded: true)
            text(spec.badge[1], in: context, centerX: x, top: badgeTop - 21, width: 52, height: 24,
                 size: 21, ink: ink, expanded: true)
        }

        for slot in config.photoSlots {
            guard let item = spec.assignments.first(where: { $0.slotID == slot.id }) else { continue }
            try Task.checkCancellation()
            try autoreleasepool {
                let crop = item.crop
                guard let data = sources[item.sourceID], !data.isEmpty,
                      crop.count == 4, crop[2] > 0, crop[3] > 0,
                      min(slot.width, slot.height) > 2 * config.photoBorder
                else { throw Failure.invalidPlan }
                let image = try PetShareVision.cutout(data, spec: [
                    "box": item.box, "crop": crop, "processing": processing,
                ])
                context.saveGState()
                defer { context.restoreGState() }
                context.translateBy(x: slot.centerX, y: h - slot.centerY)
                context.rotate(by: -slot.rotation * .pi / 180)
                let oval = CGRect(x: -slot.width / 2, y: -slot.height / 2, width: slot.width, height: slot.height)
                context.setFillColor(ink)
                context.fillEllipse(in: oval)
                let inner = oval.insetBy(dx: config.photoBorder, dy: config.photoBorder)
                context.saveGState()
                context.addEllipse(in: inner)
                context.clip()
                context.setFillColor(try color(item.color))
                context.fill(inner)
                // The crop is normalized from the upper left. Do not clamp it:
                // any portion outside the source should reveal the oval color.
                let drawWidth = inner.width / crop[2]
                let drawHeight = drawWidth * Double(image.height) / Double(image.width)
                context.draw(image, in: CGRect(x: inner.minX - crop[0] * drawWidth,
                                               y: inner.maxY - (1 - crop[1]) * drawHeight,
                                               width: drawWidth, height: drawHeight))
                context.restoreGState()
                text("-" + item.caption, in: context, centerX: 0, top: 39 - slot.height / 2,
                     width: slot.width - 26, height: 34, size: 25, ink: CGColor(gray: 1, alpha: 1), stroke: true)
            }
        }
        try Task.checkCancellation()
        let png = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil)
        else { throw Failure.encoding }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.encoding }
        return png as Data
    }
}
