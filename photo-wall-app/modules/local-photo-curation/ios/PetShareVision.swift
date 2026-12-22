// Pet Stare 0.3.0: the server ranks normalized Vision measurements. Only the
// selected images undergo foreground extraction and photo-processing-0.2.0.
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import Vision

@available(iOS 17.0, macOS 14.0, *)
enum PetShareVision {
    private enum Failure: Error {
        case invalidPhoto, invalidPlan, graphics, missingResult, invalidMask, noMatchingInstance, quality
    }

    private static func context(_ width: Int, _ height: Int) throws -> CGContext {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure.graphics }
        context.interpolationQuality = .high
        return context
    }

    // ImageIO applies orientation once. Detection and cutout must have the same upright geometry.
    private static func decode(_ data: Data, maxSize: Int) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw Failure.invalidPhoto }
        let ctx = try context(image.width, image.height)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let normalized = ctx.makeImage() else { throw Failure.graphics }
        return normalized
    }

    static func analyze(_ data: Data) throws -> [String: Any] {
        try autoreleasepool {
            try Task.checkCancellation()
            let image = try decode(data, maxSize: 1600)
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            let animals = VNRecognizeAnimalsRequest()
            let faces = VNDetectFaceRectanglesRequest()
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .fast
            try handler.perform([animals])
            try handler.perform([faces])
            try handler.perform([text])
            guard let found = animals.results, let humans = faces.results, let regions = text.results
            else { throw Failure.missingResult }
            let detections = found.compactMap { animal -> [String: Any]? in
                guard let label = animal.labels.first else { return nil }
                let box = animal.boundingBox
                return [
                    "species": label.identifier.lowercased(), "confidence": label.confidence,
                    "box": ["x": box.minX, "y": box.minY, "width": box.width, "height": box.height],
                ]
            }
            // Only the occupied area is needed for screening. No recognized text leaves the phone.
            let textArea = regions.reduce(0.0) { $0 + Double($1.boundingBox.width * $1.boundingBox.height) }
            var classification: [[String: Any]] = []
            var poses: [[String: Any]] = []
            if !detections.isEmpty {
                try Task.checkCancellation()
                let labels = VNClassifyImageRequest()
                let pose = VNDetectAnimalBodyPoseRequest()
                try handler.perform([labels])
                try handler.perform([pose])
                guard let classes = labels.results, let observations = pose.results else { throw Failure.missingResult }
                // Apply the original top-20 cutoff before dropping unrelated labels.
                classification = classes.prefix(20).compactMap { item -> [String: Any]? in
                    guard ["cat", "dog", "people"].contains(item.identifier) else { return nil }
                    return ["label": item.identifier, "confidence": item.confidence]
                }
                let joints: [(String, VNAnimalBodyPoseObservation.JointName)] = [
                    ("nose", .nose), ("leftEye", .leftEye), ("rightEye", .rightEye),
                    ("leftEarTop", .leftEarTop), ("rightEarTop", .rightEarTop), ("neck", .neck),
                ]
                poses = try observations.map { observation in
                    var points: [String: Any] = [:]
                    for (name, joint) in joints {
                        let p = try observation.recognizedPoint(joint)
                        points[name] = ["x": p.x, "y": p.y, "confidence": p.confidence] as [String: Any]
                    }
                    return points
                }
            }
            return [
                "status": "decoded", "width": image.width, "height": image.height,
                "animals": detections, "humanFaceCount": humans.count, "textArea": textArea,
                "classification": classification, "poses": poses,
            ]
        }
    }

    // Score each foreground instance by inside² / total in Vision's bottom-left coordinates.
    private static func match(_ observation: VNInstanceMaskObservation, target: CGRect) throws -> Int {
        let map = observation.instanceMask
        guard CVPixelBufferLockBaseAddress(map, .readOnly) == kCVReturnSuccess else { throw Failure.invalidMask }
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_OneComponent8,
            let base = CVPixelBufferGetBaseAddress(map)
        else { throw Failure.invalidMask }
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
        let stride = CVPixelBufferGetBytesPerRow(map)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var inside = [Int](repeating: 0, count: 256), total = inside
        for y in 0..<h {
            for x in 0..<w {
                let label = Int(bytes[y * stride + x])
                if label == 0 { continue }
                total[label] += 1
                let point = CGPoint(x: (Double(x) + 0.5) / Double(w), y: 1 - (Double(y) + 0.5) / Double(h))
                if target.contains(point) { inside[label] += 1 }
            }
        }
        func score(_ index: Int) -> Double {
            Double(inside[index] * inside[index]) / Double(max(1, total[index]))
        }
        guard let chosen = observation.allInstances.filter({ total.indices.contains($0) }).max(by: { score($0) < score($1) }),
            inside[chosen] > 50, Double(inside[chosen]) / Double(total[chosen]) >= 0.4
        else { throw Failure.noMatchingInstance }
        return chosen
    }

    static func cutout(_ data: Data, spec: [String: Any]) throws -> CGImage {
        try autoreleasepool {
            try Task.checkCancellation()
            guard let box = spec["box"] as? [String: NSNumber],
                let x = box["x"]?.doubleValue, let y = box["y"]?.doubleValue,
                let w = box["width"]?.doubleValue, let h = box["height"]?.doubleValue,
                [x, y, w, h].allSatisfy({ $0.isFinite }), w > 0, h > 0,
                let crop = spec["crop"] as? [Double], crop.count == 4,
                crop.allSatisfy({ $0.isFinite }), crop[2] > 0, crop[3] > 0
            else { throw Failure.invalidPlan }
            let target = CGRect(x: x, y: y, width: w, height: h)
            let image = try decode(data, maxSize: 2400)
            let mask = try foregroundMask(image, target: target)
            try Task.checkCancellation()
            return try enhance(image, mask: mask, crop: crop, settings: spec["processing"] as? [String: Any] ?? [:])
        }
    }

    private static func foregroundMask(_ image: CGImage, target: CGRect) throws -> CGImage {
        try autoreleasepool {
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            let request = VNGenerateForegroundInstanceMaskRequest()
            try handler.perform([request])
            guard let result = request.results?.first, !result.allInstances.isEmpty else { throw Failure.noMatchingInstance }
            let instance = try match(result, target: target)
            let buffer = try result.generateScaledMaskForImage(forInstances: IndexSet(integer: instance), from: handler)
            guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw Failure.graphics }
            let ci = CIContext(options: [.workingColorSpace: space, .outputColorSpace: space])
            let base = CIImage(cgImage: image), mask = CIImage(cvPixelBuffer: buffer)
            let composite = base.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: base.extent),
                kCIInputMaskImageKey: mask,
            ])
            // Check the raw composite before tone correction, as in the delivery package.
            guard let raw = ci.createCGImage(composite, from: base.extent, format: .RGBA8, colorSpace: space),
                let scaled = ci.createCGImage(mask, from: base.extent, format: .RGBA8, colorSpace: space)
            else { throw Failure.invalidMask }
            let pixels = try rgba(raw)
            var alphaCount = 0, first = -1
            var spansColumns = false, spansRows = false
            for i in 0..<(image.width * image.height) where pixels[4 * i + 3] > 32 {
                if first < 0 { first = i }
                if !spansColumns && first % image.width != i % image.width { spansColumns = true }
                if !spansRows && first / image.width != i / image.width { spansRows = true }
                alphaCount += 1
            }
            guard spansColumns, spansRows, Double(alphaCount) / Double(image.width * image.height) >= 0.005
            else { throw Failure.quality }
            return scaled
        }
    }

    private static func rgba(_ image: CGImage) throws -> [UInt8] {
        let ctx = try context(image.width, image.height)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let base = ctx.data else { throw Failure.graphics }
        return Array(UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt8.self), count: image.width * image.height * 4))
    }

    private static func localMean(_ input: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        var temp = [Float](repeating: 0, count: input.count), output = temp
        for y in 0..<h {
            var sum: Float = 0
            for x in 0...min(r, w - 1) { sum += input[y * w + x] }
            for x in 0..<w {
                if x > 0 {
                    if x + r < w { sum += input[y * w + x + r] }
                    if x - r - 1 >= 0 { sum -= input[y * w + x - r - 1] }
                }
                temp[y * w + x] = sum / Float(min(w - 1, x + r) - max(0, x - r) + 1)
            }
        }
        for x in 0..<w {
            var sum: Float = 0
            for y in 0...min(r, h - 1) { sum += temp[y * w + x] }
            for y in 0..<h {
                if y > 0 {
                    if y + r < h { sum += temp[(y + r) * w + x] }
                    if y - r - 1 >= 0 { sum -= temp[(y - r - 1) * w + x] }
                }
                output[y * w + x] = sum / Float(min(h - 1, y + r) - max(0, y - r) + 1)
            }
        }
        return output
    }

    private static func quantile(_ histogram: [Int], _ q: Double) -> Double {
        let target = max(1, Int(Double(histogram.reduce(0, +)) * q))
        var total = 0
        for (i, count) in histogram.enumerated() {
            total += count
            if total >= target { return Double(i) / 255 }
        }
        return 1
    }

    // The guide is the original luminance. Reuse the covariance planes for
    // the two linear coefficients to limit peak memory on large photos.
    private static func guidedAlpha(_ luma: [Float], _ alpha: [Float], _ w: Int, _ h: Int) throws -> [Float] {
        let meanI = localMean(luma, w, h, 2), meanP = localMean(alpha, w, h, 2)
        var a = localMean(luma.map { $0 * $0 }, w, h, 2)
        var b = localMean(zip(luma, alpha).map { $0 * $1 }, w, h, 2)
        try Task.checkCancellation()
        for i in alpha.indices {
            a[i] = (b[i] - meanI[i] * meanP[i]) / (max(0, a[i] - meanI[i] * meanI[i]) + 0.0006)
            b[i] = meanP[i] - a[i] * meanI[i]
        }
        a = localMean(a, w, h, 2)
        b = localMean(b, w, h, 2)
        for i in alpha.indices {
            a[i] = alpha[i] < 0.005 ? 0 : max(0, min(1, 0.65 * (a[i] * luma[i] + b[i]) + 0.35 * alpha[i]))
        }
        return a
    }

    // Follow the original two-pass search for the nearest opaque foreground,
    // up to 12 pixels away. This removes background-colored fringes from fur.
    private static func nearestCore(_ alpha: [Float], _ w: Int, _ h: Int) -> [Int32] {
        let core = localMean(alpha, w, h, 5)
        var nearest = [Int32](repeating: -1, count: alpha.count)
        var distance = [UInt8](repeating: 255, count: alpha.count)
        for i in alpha.indices where alpha[i] > 0.995 && core[i] > 0.995 {
            nearest[i] = Int32(i)
            distance[i] = 0
        }
        func visit(_ i: Int, _ j: Int) {
            if distance[j] < 12 && distance[j] + 1 < distance[i] {
                distance[i] = distance[j] + 1
                nearest[i] = nearest[j]
            }
        }
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                if x > 0 { visit(i, i - 1) }
                if y > 0 { visit(i, i - w) }
            }
        }
        for y in (0..<h).reversed() {
            for x in (0..<w).reversed() {
                let i = y * w + x
                if x + 1 < w { visit(i, i + 1) }
                if y + 1 < h { visit(i, i + w) }
            }
        }
        return nearest
    }

    private static func enhance(_ source: CGImage, mask: CGImage, crop: [Double], settings: [String: Any]) throws -> CGImage {
        let w = source.width, h = source.height, count = w * h
        guard mask.width == w, mask.height == h else { throw Failure.invalidMask }
        var rgb = try rgba(source)
        let maskBytes = try rgba(mask)
        let exposure = settings["exposureCorrection"] as? Bool ?? true
        let edges = settings["edgeRefinement"] as? Bool ?? true
        var alpha = [Float](repeating: 0, count: count), luma = alpha
        var subject = [Int](repeating: 0, count: 256), background = subject
        for i in 0..<count {
            let index = i * 4
            alpha[i] = Float(maskBytes[index]) / 255
            luma[i] = (0.2126 * Float(rgb[index]) + 0.7152 * Float(rgb[index + 1]) + 0.0722 * Float(rgb[index + 2])) / 255
            if i % 4 == 0 {
                let x = Double(i % w) / Double(w), y = Double(i / w) / Double(h)
                let inHead = x >= crop[0] && x <= crop[0] + crop[2] && y >= crop[1] && y <= crop[1] + crop[3] * 0.8
                let bin = min(255, Int(luma[i] * 255))
                if alpha[i] > 0.98 && inHead { subject[bin] += 1 }
                if alpha[i] < 0.02 { background[bin] += 1 }
            }
        }
        let low = quantile(subject, 0.05), mid = quantile(subject, 0.50)
        let high = quantile(subject, 0.98), bg = quantile(background, 0.90)
        let haze = low > 0.16 && high - low < 0.62 && mid < 0.68
        let backlit = bg - mid > 0.25 && mid < 0.5
        if exposure && subject.reduce(0, +) > 100 && (haze || backlit) {
            let black = haze ? min(0.22, max(0, low - 0.045)) : 0
            let white = max(0.72, min(1, high + 0.06))
            let mappedMid = max(0.01, min(0.99, (mid - black) / (white - black)))
            let gamma = max(0.65, min(1.12, log(0.55) / log(mappedMid)))
            for i in 0..<count {
                let y = Double(luma[i]), index = 4 * i
                let factor = pow(max(0, min(1, (y - black) / (white - black))), gamma) / max(y, 0.0001)
                let maxChannel = Double(max(rgb[index], max(rgb[index + 1], rgb[index + 2]))) / 255
                let gain = min(factor, 1 / max(maxChannel, 0.0001))
                for c in index..<(index + 3) {
                    rgb[c] = UInt8(max(0, min(255, (Double(rgb[c]) * gain).rounded())))
                }
            }
        }
        try Task.checkCancellation()
        let refined = edges ? try guidedAlpha(luma, alpha, w, h) : alpha
        let massRatio = Double(refined.reduce(0, +)) / max(0.001, Double(alpha.reduce(0, +)))
        guard massRatio > 0.9 && massRatio < 1.1 else { throw Failure.quality }
        let nearest = edges ? nearestCore(alpha, w, h) : []
        var output = [UInt8](repeating: 0, count: count * 4)
        for i in 0..<count {
            let a = Double(refined[i]), j = edges ? Int(nearest[i]) : -1
            var blend = 0.0
            if a > 0 && j >= 0 && i != j {
                blend = min(0.7, (1 - a) * 0.8)
                if a > 0.9 && Double(luma[i]) - Double(luma[j]) > 0.10 { blend = max(blend, 0.6) }
            }
            for c in 0..<3 {
                let value = Double(rgb[4 * i + c]) * (1 - blend) + (j >= 0 ? Double(rgb[4 * j + c]) * blend : 0)
                output[4 * i + c] = UInt8(max(0, min(255, (value * a).rounded())))
            }
            output[4 * i + 3] = UInt8(max(0, min(255, (a * 255).rounded())))
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: Data(output) as CFData),
            let result = CGImage(
                width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw Failure.graphics }
        return result
    }
}
