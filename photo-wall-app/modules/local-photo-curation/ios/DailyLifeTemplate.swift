// 我的日常 · dailylife_model_1 v0.5.15 — iOS port of the original per-photo
// Vision pipeline. Local paths, OCR content, landmarks, and masks stay on device.
import Foundation
import CoreGraphics
import ImageIO
import Vision
import CryptoKit
import CoreVideo

// Local, per-image geometry/technical evidence. No identity or cross-image matching.
private let analyzerVersion = "0.5.15"
private let null = NSNull()
private let humanThreshold: Float = 0.45
private let faceThreshold: Float = 0.60
private let weakThreshold: Float = 0.20
private let landmarkThreshold: Float = 0.50
private let frontalAngle = 0.35 // radians; explicit engineering default, not A3 aesthetics.
private let minPrimaryHumanArea = 0.06
private let minPrimaryFaceArea = 0.006
private let laplacianScale = 0.0025
private let statueRiskThreshold: Float = 0.45
private let printedPageThreshold: Float = 0.20
private let screenMonitorThreshold: Float = 0.25
private let screenLaptopThreshold: Float = 0.35
private let screenElectronicsThreshold: Float = 0.35
private let riskLabelNames: Set<String> = ["statue", "sculpture", "printed_page", "art", "painting",
    "illustrations", "frame", "screenshot", "computer_monitor", "consumer_electronics", "laptop"]
private let lifeLabelNames: Set<String> = ["people","animal","cat","dog","rabbit","outdoor","sky","plant","mountain",
    "lake","river","ocean","forest","beach","garden","flower","food","meal","dessert","cake","bread","fruit",
    "table","document","book","screenshot","art","painting","illustrations","statue","printed_page",
    "architecture","building","bridge","tower","cityscape","street","road","window","door",
    "indoor","indoors","interior","room","furniture","floor","chair","sofa","bed",
    "object","toy","vase","bottle","cup","plate","bowl","tableware","cutlery","utensil",
    "boat","watercraft","harbor","water","restaurant","dish","beverage","pot"]
private let portraitPeopleThreshold: Float = 0.30
private let faceCaptureQualityThreshold = 0.20
private let portraitROISSharpnessThreshold = 0.35

private struct PhotoInput: Decodable { let id: String; let path: String; let sha256: String }
private struct Failure: Error { let category: String }
private func optional<T>(_ value: T?) -> Any { value.map { $0 as Any } ?? null }
private func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
private func finite(_ value: Double) -> Double { value.isFinite ? value : 0 }
private func now() -> Double { ProcessInfo.processInfo.systemUptime }
private func rectJSON(_ r: CGRect) -> [String: Double] {
    ["x": Double(r.minX), "y": Double(r.minY), "width": Double(r.width), "height": Double(r.height)]
}
private func topRect(_ r: CGRect) -> CGRect {
    CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
}
private func expand(_ r: CGRect, x: CGFloat, top: CGFloat, bottom: CGFloat) -> CGRect {
    CGRect(x: r.minX - x, y: r.minY - top, width: r.width + 2*x, height: r.height + top + bottom)
        .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
}
private func area(_ r: CGRect) -> Double { r.isNull ? 0 : Double(r.width * r.height) }
private func iou(_ a: CGRect, _ b: CGRect) -> Double {
    let intersection = area(a.intersection(b))
    return intersection / max(0.0000001, area(a) + area(b) - intersection)
}
private func primaryPersonDecision(personDetected: Bool?, hasPrimaryBody: Bool, hasPrimaryFace: Bool) -> Bool? {
    if hasPrimaryBody || hasPrimaryFace { return true }
    // A detected small/incomplete person is not evidence of a person-free scene.
    if personDetected == false { return false }
    return nil
}
private func thumbnail(_ source: CGImageSource, edge: Int) throws -> CGImage {
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: edge,
        kCGImageSourceShouldCacheImmediately: true
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        throw Failure(category: "thumbnail_decode_failed")
    }
    return image
}

private struct Raster {
    let width: Int
    let height: Int
    let luma: [Double]
    init(_ image: CGImage) throws {
        let w = image.width, h = image.height
        width = w; height = h
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        let made = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h,
                    bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard made else { throw Failure(category: "technical_raster_failed") }
        // CGImage raster scan rows are top-to-bottom; Vision y is converted separately.
        var values = [Double]()
        values.reserveCapacity(w*h)
        for p in stride(from: 0, to: rgba.count, by: 4) {
            let red = Double(rgba[p]) * 0.2126
            let green = Double(rgba[p+1]) * 0.7152
            let blue = Double(rgba[p+2]) * 0.0722
            values.append((red + green + blue) / 255.0)
        }
        luma = values
    }
    func sharpness(region: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> [String: Any] {
        let x0 = max(1, Int(floor(region.minX * Double(width))))
        let x1 = min(width - 1, Int(ceil(region.maxX * Double(width))))
        let y0 = max(1, Int(floor(region.minY * Double(height))))
        let y1 = min(height - 1, Int(ceil(region.maxY * Double(height))))
        guard x1 - x0 >= 2, y1 - y0 >= 2 else {
            return ["status": "unknown_region_too_small", "raw_laplacian_variance": null, "normalized": null]
        }
        var sum = 0.0, sum2 = 0.0, gradient = 0.0, n = 0
        for y in y0..<y1 { for x in x0..<x1 {
            let p = y * width + x
            let lap = luma[p-1] + luma[p+1] + luma[p-width] + luma[p+width] - 4*luma[p]
            let gx = (luma[p+1] - luma[p-1]) / 2
            let gy = (luma[p+width] - luma[p-width]) / 2
            sum += lap; sum2 += lap*lap; gradient += sqrt(gx*gx + gy*gy); n += 1
        }}
        let variance = max(0, sum2/Double(n) - pow(sum/Double(n), 2))
        let normalized = variance / (variance + laplacianScale)
        return ["status": "measured", "raw_laplacian_variance": variance,
                "normalized": normalized, "normalization": "raw/(raw+0.0025)",
                "mean_gradient_magnitude": gradient/Double(n), "sample_count": n,
                "analysis_width": width, "analysis_height": height,
                "region": rectJSON(region),
                "technical_suggestion": normalized >= 0.35 ? "clear_detail_evidence" :
                    (normalized < 0.15 ? "low_detail_or_blur" : "uncertain"),
                "is_aesthetic_score": false, "automatic_admission": false]
    }
    func exposure() -> [String: Any] {
        var histogram = [Int](repeating: 0, count: 256)
        var sum = 0.0, sum2 = 0.0, dark = 0, bright = 0, nonclipped = 0
        for value in luma {
            histogram[min(255, max(0, Int((value*255).rounded())))] += 1
            sum += value; sum2 += value*value
            if value <= 0.03 { dark += 1 }; if value >= 0.97 { bright += 1 }
            if value > 0.02 && value < 0.98 { nonclipped += 1 }
        }
        func quantile(_ p: Double) -> Double {
            let target = max(1, Int(ceil(p*Double(luma.count))))
            var cumulative = 0
            for (index, count) in histogram.enumerated() {
                cumulative += count; if cumulative >= target { return Double(index)/255 }
            }
            return 1
        }
        let n = Double(luma.count), mean = sum/n
        return ["luma_model": "sRGB_encoded_Rec709_coefficients", "mean": mean,
                "standard_deviation": sqrt(max(0, sum2/n - mean*mean)),
                "p01": quantile(0.01), "p05": quantile(0.05), "p50": quantile(0.5),
                "p95": quantile(0.95), "p99": quantile(0.99),
                "dark_fraction_luma_le_0_03": Double(dark)/n,
                "bright_fraction_luma_ge_0_97": Double(bright)/n,
                "nonclipped_fraction_0_02_to_0_98": Double(nonclipped)/n,
                "analysis_nonclipped_pixels": nonclipped, "analysis_pixel_count": luma.count,
                "automatic_admission": false]
    }
}

private func runRequest<T>(_ request: VNRequest, image: CGImage, name: String,
                   counter: inout Int, results: () -> [T]?) -> (items: [T]?, record: [String: Any]) {
    if Task.isCancelled { return (nil, ["name": name, "status": "unknown"]) }
    let start = now(); counter += 1
    request.preferBackgroundProcessing = true
    do {
        try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:]).perform([request])
        guard let values = results() else {
            return (nil, ["name": name, "status": "unknown", "error_category": "nil_results",
                          "seconds": now()-start, "revision": request.revision])
        }
        return (values, ["name": name, "status": "succeeded", "results_count": values.count,
                         "seconds": now()-start, "revision": request.revision,
                         "analysis_width": image.width, "analysis_height": image.height])
    } catch {
        let error = error as NSError
        return (nil, ["name": name, "status": "failed", "error_category": "vision_request_failed",
                      "error_domain": error.domain, "error_code": error.code,
                      "seconds": now()-start, "revision": request.revision])
    }
}

private struct FaceEvidence {
    let observation: VNFaceObservation
    let pose: VNFaceObservation?
    let edge: Int
    var yaw: Double? { pose?.yaw?.doubleValue ?? observation.yaw?.doubleValue }
    var pitch: Double? { pose?.pitch?.doubleValue ?? observation.pitch?.doubleValue }
    var roll: Double? { pose?.roll?.doubleValue ?? observation.roll?.doubleValue }
    var poseSource: String { pose == nil ? "landmarks_internal_detector" : "face_rectangles_revision3" }
}
private func runFaces(image: CGImage, edge: Int, counter: inout Int) -> (items: [FaceEvidence]?, records: [[String: Any]]) {
    // Rectangle revision 3 explicitly supplies continuous roll/yaw/pitch. The
    // landmarks request's internal detector is not assumed to use that revision.
    let rectangles = VNDetectFaceRectanglesRequest()
    rectangles.revision = VNDetectFaceRectanglesRequestRevision3
    let poses = runRequest(rectangles, image: image, name: "face_rectangles_revision3_\(edge)", counter: &counter) { rectangles.results }
    if let detected = poses.items, detected.isEmpty { return ([], [poses.record]) }
    let landmarks = VNDetectFaceLandmarksRequest()
    landmarks.revision = VNDetectFaceLandmarksRequestRevision3
    landmarks.constellation = .constellation76Points
    if let detected = poses.items { landmarks.inputFaceObservations = detected }
    let faces = runRequest(landmarks, image: image, name: "face_landmarks_\(edge)", counter: &counter) { landmarks.results }
    let observations = faces.items.map { values in values.map { face -> FaceEvidence in
        let best = poses.items?.max { iou($0.boundingBox, face.boundingBox) < iou($1.boundingBox, face.boundingBox) }
        let pose = best.flatMap { iou($0.boundingBox, face.boundingBox) >= 0.5 ? $0 : nil }
        return FaceEvidence(observation: face, pose: pose, edge: edge)
    }}
    return (observations, [poses.record, faces.record])
}
private func localPoints(_ region: VNFaceLandmarkRegion2D?) -> [CGPoint] {
    guard let region = region else { return [] }
    return (0..<region.pointCount).map { region.normalizedPoints[$0] }
}
private func landmarkPoints(_ region: VNFaceLandmarkRegion2D?, face: CGRect) -> [[String: Double]] {
    guard let region = region else { return [] }
    return (0..<region.pointCount).map { index in
        let p = region.normalizedPoints[index]
        return ["x": Double(face.minX + p.x*face.width), "y": Double(1 - (face.minY + p.y*face.height))]
    }
}
// Pure function: face-local points use Vision's lower-left normalized coordinates.
// No missing angle is filled with zero. Relative geometry is roll-invariant.
private func frontalGeometry(yaw: Double?, pitch: Double?, confidence: Float, landmarkConfidence: Float?,
    leftEye: [CGPoint], rightEye: [CGPoint], nose: [CGPoint], mouth: [CGPoint]) ->
    (value: Bool?, reason: String, geometry: [String: Any]) {
    guard confidence >= faceThreshold else { return (nil, "face_confidence_below_default", [:]) }
    guard let yaw = yaw, yaw.isFinite else { return (nil, "yaw_unknown", [:]) }
    if abs(yaw) > frontalAngle { return (false, "yaw_outside_frontal_default", [:]) }
    if let pitch = pitch {
        guard pitch.isFinite else { return (nil, "pitch_nonfinite", [:]) }
        if abs(pitch) > frontalAngle { return (false, "pitch_outside_frontal_default", [:]) }
    }
    guard let landmarkConfidence = landmarkConfidence, landmarkConfidence >= landmarkThreshold else {
        return (nil, "landmarks_unknown_or_low_confidence", [:])
    }
    let features = [leftEye, rightEye, nose, mouth]
    guard features.allSatisfy({ $0.count >= 3 && $0.allSatisfy {
        $0.x.isFinite && $0.y.isFinite && (0...1).contains($0.x) && (0...1).contains($0.y)
    }}) else { return (nil, "required_feature_geometry_unknown", [:]) }
    func center(_ points: [CGPoint]) -> CGPoint {
        CGPoint(x: points.reduce(0) { $0 + $1.x } / CGFloat(points.count),
                y: points.reduce(0) { $0 + $1.y } / CGFloat(points.count))
    }
    var eyes = [center(leftEye), center(rightEye)].sorted { $0.x < $1.x }
    let a = eyes.removeFirst(), b = eyes.removeFirst()
    let dx = b.x-a.x, dy = b.y-a.y, distance = hypot(dx, dy)
    guard distance >= 0.15 && distance <= 0.75 else { return (nil, "eye_separation_geometry_unknown", [:]) }
    let horizontal = CGPoint(x: dx/distance, y: dy/distance)
    let down = CGPoint(x: horizontal.y, y: -horizontal.x)
    let eyeCenter = CGPoint(x: (a.x+b.x)/2, y: (a.y+b.y)/2)
    func projected(_ point: CGPoint) -> (lateral: CGFloat, below: CGFloat) {
        let x = point.x-eyeCenter.x, y = point.y-eyeCenter.y
        return ((x*horizontal.x+y*horizontal.y)/distance, (x*down.x+y*down.y)/distance)
    }
    func span(_ points: [CGPoint]) -> CGFloat {
        let values = points.map { $0.x*horizontal.x+$0.y*horizontal.y }
        return values.max()! - values.min()!
    }
    let leftSpan = span(leftEye), rightSpan = span(rightEye)
    let n = projected(center(nose)), m = projected(center(mouth))
    let eyeSpanRatio = leftSpan/max(0.000001, rightSpan)
    let geometry: [String: Any] = ["coordinate_space": "face_local_lower_left_normalized",
        "inter_eye_distance_face_units": Double(distance), "left_eye_span": Double(leftSpan),
        "right_eye_span": Double(rightSpan), "eye_span_ratio": Double(eyeSpanRatio),
        "nose_lateral_eye_units": Double(n.lateral), "nose_below_eye_units": Double(n.below),
        "mouth_lateral_eye_units": Double(m.lateral), "mouth_below_eye_units": Double(m.below)]
    guard leftSpan >= 0.01 && rightSpan >= 0.01 && (0.4...2.5).contains(eyeSpanRatio),
          abs(n.lateral) <= 0.35 && (0.05...1.15).contains(n.below),
          abs(m.lateral) <= 0.40 && (0.25...1.90).contains(m.below),
          m.below >= n.below + 0.10 && span(mouth) >= 0.03 else {
        return (nil, "bilateral_eye_nose_mouth_relative_geometry_unknown", geometry)
    }
    return (true, pitch == nil ? "yaw_and_bilateral_geometry_proxy_pitch_unknown" :
        "pose_and_bilateral_eye_nose_mouth_geometry", geometry)
}
private func frontalEvidence(_ evidence: FaceEvidence) -> (value: Bool?, reason: String, geometry: [String: Any]) {
    let face = evidence.observation, landmarks = face.landmarks
    return frontalGeometry(yaw: evidence.yaw, pitch: evidence.pitch, confidence: face.confidence,
        landmarkConfidence: landmarks?.confidence, leftEye: localPoints(landmarks?.leftEye),
        rightEye: localPoints(landmarks?.rightEye), nose: localPoints(landmarks?.nose), mouth: localPoints(landmarks?.outerLips))
}

private struct RiskRectangle {
    let id: String
    let confidence: Float
    let corners: [CGPoint] // top-left image-normalized polygon, clockwise or counterclockwise
    var polygonArea: Double {
        guard corners.count == 4 else { return 0 }
        var sum: CGFloat = 0
        for index in corners.indices {
            let a = corners[index], b = corners[(index+1)%corners.count]
            sum += a.x*b.y - b.x*a.y
        }
        return abs(Double(sum))/2
    }
}
private func pointInRiskPolygon(_ point: CGPoint, polygon: [CGPoint]) -> Bool {
    guard polygon.count == 4 else { return false }
    var positive = false, negative = false
    for index in polygon.indices {
        let a = polygon[index], b = polygon[(index+1)%polygon.count]
        let cross = (b.x-a.x)*(point.y-a.y) - (b.y-a.y)*(point.x-a.x)
        if cross > 0.000001 { positive = true }; if cross < -0.000001 { negative = true }
    }
    return !(positive && negative)
}
private func nestedPrimaryFaceEvidence(rectangles: [RiskRectangle], faces: [CGRect]) -> [[String: Any]] {
    var matches: [[String: Any]] = []
    for rectangle in rectangles {
        guard rectangle.confidence >= 0.90, (0.05...0.90).contains(rectangle.polygonArea) else { continue }
        for (index, face) in faces.enumerated() {
            let xs = [face.minX,face.midX,face.maxX], ys = [face.minY,face.midY,face.maxY]
            let inside = xs.reduce(0) { total, x in
                total + ys.filter { pointInRiskPolygon(CGPoint(x:x,y:$0),polygon:rectangle.corners) }.count
            }
            let ratio = rectangle.polygonArea/max(0.000001,area(face))
            if inside == 9 && ratio >= 2 {
                matches.append(["rectangle_id":rectangle.id,"primary_face_index":index,
                    "rectangle_confidence":rectangle.confidence,"rectangle_polygon_area":rectangle.polygonArea,
                    "face_box":rectJSON(face),"face_probe_points_inside":inside,"face_probe_count":9,
                    "rectangle_polygon_to_face_bbox_area_ratio":ratio])
            }
        }
    }
    return matches
}
private func estimatedHeadBand(body: CGRect, upperBodyOnly: Bool) -> CGRect {
    CGRect(x:body.minX,y:body.minY,width:body.width,height:body.height*(upperBodyOnly ? 0.35 : 0.25))
        .intersection(body).intersection(CGRect(x:0,y:0,width:1,height:1))
}
private func assessDepictionRisk(primary: Bool?, classificationComplete: Bool, scores: [String: Float],
    hasPrimaryFace: Bool, rectangleComplete: Bool?, nestedFaces: [[String: Any]]) -> (status: String, reasons: [String]) {
    guard let primary = primary else { return ("unknown",["primary_geometry_unknown"]) }
    guard primary else { return ("not_applicable",["no_primary_person_geometry"]) }
    guard classificationComplete else { return ("unknown",["classification_unavailable"]) }
    if max(scores["statue"] ?? 0,scores["sculpture"] ?? 0) >= statueRiskThreshold {
        return ("pending_medium_risk",["strong_statue_or_sculpture_classifier_proxy"])
    }
    if (scores["consumer_electronics"] ?? 0)>=screenElectronicsThreshold &&
        ((scores["computer_monitor"] ?? 0)>=screenMonitorThreshold || (scores["laptop"] ?? 0)>=screenLaptopThreshold) {
        return ("pending_medium_risk",["screen_context_requires_review"])
    }
    if (scores["printed_page"] ?? 0) >= printedPageThreshold {
        guard hasPrimaryFace else {
            return ("no_risk_detected_proxy",["printed_context_without_primary_face_nesting_evidence"])
        }
        guard rectangleComplete == true else { return ("unknown",["printed_context_rectangle_request_unknown"]) }
        if !nestedFaces.isEmpty {
            return ("pending_medium_risk",["printed_page_and_confident_rectangle_contains_primary_face"])
        }
        return ("no_risk_detected_proxy",["printed_context_without_confirming_rectangle_nesting"])
    }
    return ("no_risk_detected_proxy",["no_configured_depiction_risk_detected_not_liveness_proof"])
}

private struct OCRLineEvidence { let rect:CGRect; let confidence:Float; let characters:Int }
private struct OCRLayoutEvidence {
    let lines:[OCRLineEvidence]
    let trusted:[OCRLineEvidence]
    let aligned:[OCRLineEvidence]
    var textArea:Double { rectangleUnionArea(trusted.map{$0.rect}) }
    var alignedCharacters:Int { aligned.reduce(0){$0+$1.characters} }
    var json:[String:Any] {
        let bounds=aligned.reduce(CGRect.null){$0.union($1.rect)}
        let confidence=trusted.map{Double($0.confidence)}
        return ["line_count":trusted.count,"character_count":trusted.reduce(0){$0+$1.characters},
            "text_union_area_fraction":textArea,"aligned_large_line_count":aligned.count,
            "aligned_large_character_count":alignedCharacters,
            "aligned_block_bbox_area":bounds.isNull ? 0:Double(bounds.width*bounds.height),
            "aligned_block_text_union_area":rectangleUnionArea(aligned.map{$0.rect}),
            "mean_confidence":confidence.isEmpty ? null:confidence.reduce(0,+)/Double(confidence.count),
            "lines":lines.map{["box":rectJSON($0.rect),"confidence":$0.confidence,"characters":$0.characters] as [String:Any]},
            "ocr_text_persisted":false,"is_overlay_proof":false]
    }
}
private func rectangleUnionArea(_ rectangles:[CGRect])->Double {
    let xs=Array(Set(rectangles.flatMap{[$0.minX,$0.maxX]})).sorted()
    guard xs.count>1 else{return 0}
    var total:CGFloat=0
    for index in 0..<(xs.count-1) {
        let left=xs[index],right=xs[index+1],middle=(left+right)/2
        let intervals=rectangles.filter{$0.minX<middle && $0.maxX>middle}.map{($0.minY,$0.maxY)}.sorted{$0.0<$1.0}
        var covered:CGFloat=0,low:CGFloat=0,high:CGFloat=0,first=true
        for interval in intervals {
            if first{low=interval.0;high=interval.1;first=false}
            else if interval.0<=high{high=max(high,interval.1)}
            else{covered+=high-low;low=interval.0;high=interval.1}
        }
        if !first{covered+=high-low};total+=(right-left)*covered
    }
    return Double(total)
}
private func summarizeOCRLines(_ lines:[OCRLineEvidence])->OCRLayoutEvidence {
    let trusted=lines.filter{$0.confidence>=0.50 && $0.characters>0}
    let large=trusted.filter{$0.rect.height>=0.03 && $0.rect.width>=0.25 && $0.characters>=4}
    var best:[OCRLineEvidence]=[]
    for anchor in large { for centerAligned in [false,true] {
        let position=centerAligned ? anchor.rect.midX:anchor.rect.minX
        let group=large.filter{abs((centerAligned ? $0.rect.midX:$0.rect.minX)-position)<=0.04}
        if group.reduce(0,{$0+$1.characters})>best.reduce(0,{$0+$1.characters}){best=group}
    }}
    return OCRLayoutEvidence(lines:lines,trusted:trusted,aligned:best)
}
private func summarizeOCR(_ observations:[VNRecognizedTextObservation])->OCRLayoutEvidence {
    let lines=observations.compactMap{observation->OCRLineEvidence? in
        guard let candidate=observation.topCandidates(1).first else{return nil}
        // Strings remain in Vision RAM only. Do not retain, log, or output content.
        return OCRLineEvidence(rect:topRect(observation.boundingBox),confidence:candidate.confidence,
            characters:candidate.string.count)
    }
    return summarizeOCRLines(lines)
}
private struct CountBody {let box:CGRect;let upperBodyOnly:Bool}
private func associatedPrimaryFaces(body:CGRect,faces:[CGRect])->[Int] {
    let headZone=CGRect(x:body.minX-0.03,y:body.minY-0.03,width:body.width+0.06,height:body.height*0.45+0.06)
    return faces.indices.filter{headZone.contains(CGPoint(x:faces[$0].midX,y:faces[$0].midY))}
}
private struct BodyDuplicateLink {let nonprimaryIndex:Int;let primaryIndex:Int;let faceIndex:Int;let containment:Double}
private func duplicateNonprimaryBodyLinks(primary:[CountBody],nonprimary:[CountBody],faces:[CGRect])->[BodyDuplicateLink] {
    var links:[BodyDuplicateLink]=[]
    for (otherIndex,other) in nonprimary.enumerated() {
        let otherFaces=associatedPrimaryFaces(body:other.box,faces:faces)
        guard otherFaces.count==1 else{continue}
        for (mainIndex,main) in primary.enumerated() {
            guard main.upperBodyOnly != other.upperBodyOnly else{continue}
            let mainFaces=associatedPrimaryFaces(body:main.box,faces:faces)
            guard mainFaces.count==1,mainFaces[0]==otherFaces[0] else{continue}
            let overlap=area(main.box.intersection(other.box))/max(0.000001,min(area(main.box),area(other.box)))
            if overlap>=0.80 {
                links.append(BodyDuplicateLink(nonprimaryIndex:otherIndex,primaryIndex:mainIndex,faceIndex:otherFaces[0],containment:overlap))
                break
            }
        }
    }
    return links
}
private struct SubjectComposition {
    let layout:String;let count:Int?;let reasons:[String]
    let bodyCount:Int;let faceCount:Int
    var json:[String:Any] {
        ["layout":layout,"primary_person_count_estimate":optional(count),
         "single_person_candidate":layout=="unknown" ? null:(layout=="single"),
         "group_candidate":layout=="unknown" ? null:(layout=="group"),
         "ambiguity_reasons":reasons,"primary_body_observations":bodyCount,"primary_face_observations":faceCount,
         "method":"same_image_body_face_association_v1","is_identity_evidence":false,
         "is_exact_total_person_count":false,"missed_people_possible":true]
    }
}
private func composeSubjects(personDetected:Bool?,primary:Bool?,bodies:[CountBody],faces:[CGRect],
    complete:Bool,additionalPeopleEvidence:Bool)->SubjectComposition {
    func result(_ layout:String,_ count:Int?,_ reasons:[String])->SubjectComposition {
        SubjectComposition(layout:layout,count:count,reasons:reasons,bodyCount:bodies.count,faceCount:faces.count)
    }
    if personDetected==false && primary==false{return result("none",0,[])}
    guard primary==true,complete else{return result("unknown",nil,["primary_geometry_or_requests_unknown"])}
    guard !additionalPeopleEvidence else{return result("unknown",nil,["additional_unassigned_or_weak_people_evidence"])}
    guard !faces.isEmpty else{return result("unknown",nil,["body_only_does_not_establish_single_person"])}
    for i in faces.indices {for j in faces.indices where j>i {
        if iou(faces[i],faces[j])>=0.25{return result("unknown",nil,["overlapping_face_observations_ambiguous"])}
    }}
    var assignments:[[Int]]=[]
    for body in bodies {
        let matches=associatedPrimaryFaces(body:body.box,faces:faces)
        guard matches.count==1 else{return result("unknown",nil,[matches.isEmpty ? "body_without_associated_primary_face":"body_spans_multiple_faces"])}
        assignments.append(matches)
    }
    guard !bodies.isEmpty else{return result("unknown",nil,["one_or_more_faces_without_supporting_body_geometry"])}
    guard faces.indices.allSatisfy({index in assignments.contains{ $0.contains(index) }}) else {
        return result("unknown",nil,["primary_face_without_supporting_body_geometry"])
    }
    for index in faces.indices {
        let sameFace=bodies.indices.filter{assignments[$0].contains(index)}
        for a in sameFace {for b in sameFace where b>a {
            let first=bodies[a],second=bodies[b]
            let intersection=area(first.box.intersection(second.box))
            let containment=intersection/max(0.000001,min(area(first.box),area(second.box)))
            if first.upperBodyOnly==second.upperBodyOnly {
                if iou(first.box,second.box)<0.65{return result("unknown",nil,["distinct_same_detector_bodies_share_one_face"])}
            } else if containment<0.80 {return result("unknown",nil,["full_upper_body_merge_not_supported"])}
        }}
    }
    return result(faces.count==1 ? "single":"group",faces.count,[])
}
private struct PortraitFaceQuality {let id:String;let capture:Double?;let roiSharpness:Double?}
private struct PortraitQuality {
    let clear:Bool?;let reasons:[String];let faces:[PortraitFaceQuality]
    var json:[String:Any] {
        ["clear_person":optional(clear),"technical_reason_codes":reasons,
         "faces":faces.map{["face_id":$0.id,"capture_quality":optional($0.capture),"roi_sharpness_normalized":optional($0.roiSharpness)] as [String:Any]},
         "people_classifier_min":portraitPeopleThreshold,"capture_quality_min":faceCaptureQualityThreshold,
         "roi_sharpness_min":portraitROISSharpnessThreshold,"is_aesthetic_A3_score":false,
         "is_liveness_or_identity_proof":false]
    }
}
private func assessPortraitQuality(primary:Bool?,peopleScore:Float,geometryComplete:Bool,
    requestComplete:Bool,faces:[PortraitFaceQuality])->PortraitQuality {
    func result(_ clear:Bool?,_ reasons:[String])->PortraitQuality {PortraitQuality(clear:clear,reasons:reasons,faces:faces)}
    if primary==false{return result(false,["no_primary_person"])}
    guard primary==true,geometryComplete else{return result(nil,["primary_or_subject_protection_geometry_unknown"])}
    guard peopleScore>=portraitPeopleThreshold else{return result(nil,["people_classifier_positive_evidence_insufficient"])}
    guard requestComplete,!faces.isEmpty else{return result(nil,["associated_primary_face_quality_unknown"])}
    for face in faces {
        guard let capture=face.capture,let sharpness=face.roiSharpness,capture.isFinite,sharpness.isFinite else {
            return result(nil,["capture_quality_or_roi_measurement_unknown"])
        }
        if capture<faceCaptureQualityThreshold{return result(false,["primary_face_capture_quality_below_technical_default"])}
        if sharpness<portraitROISSharpnessThreshold{return result(false,["primary_face_roi_detail_below_technical_default"])}
    }
    return result(true,["primary_people_and_associated_face_technical_evidence"])
}
private let captureFieldNames=["camera_make_present","camera_model_present","date_time_original_valid",
    "exposure_time_valid","iso_valid","fnumber_valid"]
private struct CameraCaptureEvidence {
    let fields:[String:Bool];let known:Bool
    var strong:Bool? {known ? captureFieldNames.allSatisfy{fields[$0]==true}:nil}
    var json:[String:Any] {
        ["status":known ? (strong==true ? "complete":"incomplete"):"unknown",
         "strong":optional(strong),"fields":Dictionary(uniqueKeysWithValues:captureFieldNames.map{($0,optional(fields[$0]))}),
         "basis":"camera_capture_metadata_validity_proxy_v1","is_authenticity_guarantee":false,
         "raw_values_persisted":false]
    }
    static var unknown:CameraCaptureEvidence {CameraCaptureEvidence(fields:[:],known:false)}
}
private func cameraCaptureEvidence(tiff:[CFString:Any],exif:[CFString:Any])->CameraCaptureEvidence {
    func present(_ value:Any?)->Bool {
        guard let text=value as? String else{return false}
        return !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
    }
    func positive(_ value:Any?)->Bool {
        guard let value=value as? NSNumber,CFGetTypeID(value) != CFBooleanGetTypeID() else{return false}
        return value.doubleValue.isFinite && value.doubleValue>0
    }
    let rawDate=exif[kCGImagePropertyExifDateTimeOriginal] as? String
    let formatter=DateFormatter();formatter.locale=Locale(identifier:"en_US_POSIX")
    formatter.timeZone=TimeZone(secondsFromGMT:0);formatter.dateFormat="yyyy:MM:dd HH:mm:ss";formatter.isLenient=false
    let dateValid=rawDate.map{date in
        date.range(of:"^[0-9]{4}:[0-9]{2}:[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$",options:.regularExpression) != nil &&
            formatter.date(from:date) != nil
    } ?? false
    let isoValue=exif[kCGImagePropertyExifISOSpeedRatings]
    let isoValid=(isoValue as? [NSNumber]).map{!$0.isEmpty && $0.allSatisfy{positive($0)}} ?? positive(isoValue)
    return CameraCaptureEvidence(fields:["camera_make_present":present(tiff[kCGImagePropertyTIFFMake]),
        "camera_model_present":present(tiff[kCGImagePropertyTIFFModel]),"date_time_original_valid":dateValid,
        "exposure_time_valid":positive(exif[kCGImagePropertyExifExposureTime]),"iso_valid":isoValid,
        "fnumber_valid":positive(exif[kCGImagePropertyExifFNumber])],known:true)
}
private struct CaptureContentRisk {
    let status:String;let reasons:[String];let complete:Bool
    var safe:Bool {complete && status=="no_risk_detected_proxy"}
    var json:[String:Any] {["status":status,"reasons":reasons,"assessment_complete":complete,
        "basis":"capture_scene_full_existing_classification_and_ocr_risk_v1","is_authenticity_guarantee":false]}
    static var unknown:CaptureContentRisk {CaptureContentRisk(status:"unknown",reasons:["risk_requests_unknown"],complete:false)}
}
private func assessCaptureContentRisk(classificationComplete:Bool,ocrComplete:Bool,scores:[String:Float],
    ocr:OCRLayoutEvidence?)->CaptureContentRisk {
    guard classificationComplete,ocrComplete,let ocr=ocr,
          scores.values.allSatisfy({$0.isFinite && (0...1).contains($0)}) else{return .unknown}
    func risk(_ reason:String)->CaptureContentRisk {CaptureContentRisk(status:"pending_medium_risk",reasons:[reason],complete:true)}
    if (scores["screenshot"] ?? 0)>=0.75{return risk("strong_screenshot_classifier_proxy")}
    if ocr.aligned.count>=3 && ocr.alignedCharacters>=32 && ocr.textArea>=0.075 &&
        max(scores["document"] ?? 0,scores["book"] ?? 0)>=0.60 {
        return risk("large_aligned_caption_and_document_context_proxy")
    }
    if max(scores["art"] ?? 0,max(scores["painting"] ?? 0,scores["illustrations"] ?? 0))>=0.60 {
        return risk("strong_graphic_art_style_conflict")
    }
    if max(scores["statue"] ?? 0,scores["sculpture"] ?? 0)>=statueRiskThreshold {
        return risk("strong_statue_or_sculpture_classifier_proxy")
    }
    if (scores["consumer_electronics"] ?? 0)>=screenElectronicsThreshold &&
        ((scores["computer_monitor"] ?? 0)>=screenMonitorThreshold || (scores["laptop"] ?? 0)>=screenLaptopThreshold) {
        return risk("screen_context_requires_review")
    }
    if (scores["printed_page"] ?? 0)>=printedPageThreshold {
        return risk("printed_context_without_verified_primary_face_nesting_requires_review")
    }
    return CaptureContentRisk(status:"no_risk_detected_proxy",
        reasons:["full_capture_scene_risk_scan_no_configured_risk_not_authenticity_proof"],complete:true)
}
private struct ScenePresentation {
    let decision:Bool?;let status:String;let reasons:[String]
    let person:Bool?;let primary:Bool?;let humans:Int;let faces:Int;let requestsComplete:Bool
    let captureSupported:Bool;let risk:CaptureContentRisk;let detail:Double?
    var json:[String:Any] {
        ["decision":optional(decision),"status":status,"scope":"background_people_scene",
         "basis":"capture_and_technical_incidental_scene_proxy_v1",
         "all_person_requests_complete":requestsComplete,"no_primary_human_or_face":humans==0 && faces==0,
         "risk_assessment_complete":risk.complete,"risk_status":risk.status,"source_capture_supported":captureSupported,
         "does_not_establish_person_or_frontal":true,"counts_as_portrait":false,"counts_as_frontal":false,
         "raw_person_detected":optional(person),"raw_person_is_primary":optional(primary),
         "primary_human_count":humans,"primary_face_count":faces,"global_normalized_detail":optional(detail),
         "positive_reasons":decision==true ? reasons:[],"risk_reasons":decision==true ? []:reasons]
    }
}
private func assessScenePresentation(person:Bool?,primary:Bool?,primaryHumans:Int,primaryFaces:Int,
    personRequestsComplete:Bool,capture:CameraCaptureEvidence,risk:CaptureContentRisk,
    life:Bool?,global:Double?,portraitClear:Bool?)->ScenePresentation {
    func result(_ decision:Bool?,_ status:String,_ reasons:[String])->ScenePresentation {
        ScenePresentation(decision:decision,status:status,reasons:reasons,person:person,primary:primary,
            humans:primaryHumans,faces:primaryFaces,requestsComplete:personRequestsComplete,
            captureSupported:capture.strong==true,risk:risk,detail:global)
    }
    if primary != nil || person==false {return result(nil,"not_applicable",["not_raw_unknown_primary_background_scene"])}
    guard person==true,personRequestsComplete,primaryHumans==0,primaryFaces==0 else {
        return result(nil,"pending_scene_evidence",["background_scene_geometry_or_requests_unknown"])
    }
    guard portraitClear != false else{return result(nil,"pending_scene_evidence",["known_unclear_portrait_cannot_become_scene"])}
    guard capture.strong==true else{return result(nil,"pending_scene_evidence",["complete_capture_metadata_unknown"])}
    guard risk.safe else{return result(nil,"pending_scene_evidence",["capture_scene_content_risk_or_unknown"])}
    guard let global=global,global.isFinite,global>=0.35 else{return result(nil,"pending_scene_evidence",["scene_technical_detail_insufficient_or_unknown"])}
    guard life==true else{return result(nil,"pending_scene_evidence",["positive_life_capture_not_established"])}
    return result(true,"accepted_local_scene_proxy",["camera_capture_and_clear_scene_with_only_incidental_detected_people"])
}

private struct LifeAdmission {
    let decision:Bool?;let positive:[String];let risks:[String]
    var json:[String:Any] {
        ["decision":optional(decision),"status":decision==true ? "accepted_local_proxy":(decision==false ? "rejected_nonlife_proxy":"unknown"),
         "positive_reasons":positive,"risk_reasons":risks,"basis":"local_evidence_proxy_v2_separated_roles",
         "is_authenticity_guarantee":false,"identity_inferred":false]
    }
}
// Initial engineering thresholds for complementary semantic families. Aliases
// within a family contribute only their maximum score, never summed votes.
private let nonportraitContextThresholds:[String:[String:Float]] = [
    "vessel_table":["vessel_min":0.85,"table_min":0.25],
    "tableware_arrangement":["tableware_min":0.80,"table_min":0.35,"complement_min":0.35],
    "beverage_support":["beverage_min":0.75,"vessel_min":0.60,"support_min":0.25],
    "road_environment":["road_min":0.60,"outdoor_min":0.65,"sky_min":0.45],
    "architecture_openings":["architecture_min":0.65,"outdoor_min":0.60,"opening_min":0.40],
    "sky_water":["sky_min":0.75,"outdoor_min":0.80,"water_min":0.40]]
private func nonportraitContextReason(_ scores:[String:Float])->String? {
    func highest(_ names:[String])->Float {
        names.compactMap{scores[$0]}.filter{$0.isFinite && (0...1).contains($0)}.max() ?? 0
    }
    let vessel=highest(["cup","bottle"])
    let table=highest(["table"])
    let ware=highest(["tableware","utensil","cutlery","plate","bowl","pot"])
    let food=highest(["food","meal","dessert","cake","bread","fruit"])
    let beverage=highest(["beverage"])
    let plant=highest(["plant","flower"])
    let support=highest(["indoor","indoors","interior","room","floor","furniture","chair","sofa","bed","table"])
    let road=highest(["road","street"])
    let outdoor=highest(["outdoor"]),sky=highest(["sky"])
    let architecture=highest(["architecture","building","bridge","tower","cityscape"])
    let opening=highest(["window","door"])
    let water=highest(["water","lake","river","ocean"])
    let v=nonportraitContextThresholds["vessel_table"]!
    if vessel>=v["vessel_min"]! && table>=v["table_min"]! {
        return "strong_vessel_and_physical_table_context_proxy"
    }
    let t=nonportraitContextThresholds["tableware_arrangement"]!
    if ware>=t["tableware_min"]! && table>=t["table_min"]! && max(plant,max(food,beverage))>=t["complement_min"]! {
        return "strong_tableware_table_and_complementary_physical_object_context_proxy"
    }
    let b=nonportraitContextThresholds["beverage_support"]!
    if beverage>=b["beverage_min"]! && vessel>=b["vessel_min"]! && support>=b["support_min"]! {
        return "beverage_vessel_and_physical_support_context_proxy"
    }
    let r=nonportraitContextThresholds["road_environment"]!
    if road>=r["road_min"]! && outdoor>=r["outdoor_min"]! && sky>=r["sky_min"]! {
        return "road_outdoor_and_sky_context_proxy"
    }
    let a=nonportraitContextThresholds["architecture_openings"]!
    if architecture>=a["architecture_min"]! && outdoor>=a["outdoor_min"]! && opening>=a["opening_min"]! {
        return "architecture_outdoor_and_openings_context_proxy"
    }
    let w=nonportraitContextThresholds["sky_water"]!
    if sky>=w["sky_min"]! && outdoor>=w["outdoor_min"]! && water>=w["water_min"]! {
        return "sky_outdoor_and_water_context_proxy"
    }
    return nil
}
private func assessLifeAdmission(classificationComplete:Bool,ocrComplete:Bool,scores:[String:Float],ocr:OCRLayoutEvidence?,
    personDetected:Bool?,primary:Bool?,depictionRiskStatus:String,composition:SubjectComposition,
    portraitClear:Bool?,globalSharpness:Double?,localizedAnimal:Bool?=nil,
    capture:CameraCaptureEvidence?=nil,captureRisk:CaptureContentRisk?=nil,
    sceneGeometryEligible:Bool=false)->LifeAdmission {
    func unknown(_ reason:String)->LifeAdmission {LifeAdmission(decision:nil,positive:[],risks:[reason])}
    guard classificationComplete,ocrComplete,let ocr=ocr else{return unknown("classification_or_ocr_request_unknown")}
    if (scores["screenshot"] ?? 0)>=0.75{return LifeAdmission(decision:false,positive:[],risks:["strong_screenshot_classifier_proxy"])}
    let document=max(scores["document"] ?? 0,scores["book"] ?? 0)
    if ocr.aligned.count>=3 && ocr.alignedCharacters>=32 && ocr.textArea>=0.075 && document>=0.60 {
        return LifeAdmission(decision:false,positive:[],risks:["large_aligned_caption_and_document_context_proxy"])
    }
    let contentRisk=captureRisk ?? assessCaptureContentRisk(classificationComplete:classificationComplete,
        ocrComplete:ocrComplete,scores:scores,ocr:ocr)
    let sceneRiskEligible=sceneGeometryEligible && personDetected==true && primary==nil &&
        depictionRiskStatus=="unknown" && contentRisk.safe
    guard depictionRiskStatus=="no_risk_detected_proxy" || depictionRiskStatus=="not_applicable" || sceneRiskEligible else {
        return unknown("depiction_risk_or_unknown_blocks_admission")
    }
    if max(scores["art"] ?? 0,max(scores["painting"] ?? 0,scores["illustrations"] ?? 0))>=0.60{return unknown("strong_graphic_art_style_conflict")}
    let captureStrong=capture?.strong==true
    if captureStrong && primary != true && !contentRisk.safe {
        return unknown("camera_capture_content_risk_unresolved")
    }
    let cameraPeopleConflict=personDetected==false && primary==false &&
        (scores["people"] ?? 0)>=portraitPeopleThreshold
    if captureStrong,let detail=globalSharpness,detail.isFinite,detail>=0.35,contentRisk.safe,
        primary==true || (personDetected==false && primary==false && !cameraPeopleConflict) || sceneRiskEligible {
        return LifeAdmission(decision:true,positive:[sceneRiskEligible ?
            "strong_camera_metadata_and_technical_scene_capture_proxy":
            "strong_camera_metadata_and_technical_capture_proxy"],risks:[])
    }
    // Life-capture evidence is separate from presentation quality and exact
    // single/group geometry. The latter fields retain their unknown values.
    if primary==true {
        guard (scores["people"] ?? 0)>=portraitPeopleThreshold else{return unknown("primary_person_classification_positive_insufficient")}
        return LifeAdmission(decision:true,positive:["primary_person_geometry_and_people_classification_proxy"],risks:[])
    }
    guard personDetected==false,primary==false else{return unknown("person_or_primary_subject_unknown")}
    guard let sharpness=globalSharpness,sharpness.isFinite,sharpness>=0.35 else{return unknown("nonportrait_technical_detail_insufficient")}
    // Independent sky-photography proxy: a strong sky plus outdoor context.
    // A second natural object/water label is intentionally not required.
    if (scores["sky"] ?? 0)>=0.75 && (scores["outdoor"] ?? 0)>=0.80 && contentRisk.safe {
        return LifeAdmission(decision:true,positive:["strong_sky_and_outdoor_photography_proxy"],risks:[])
    }
    let animal=max(scores["cat"] ?? 0,max(scores["dog"] ?? 0,scores["rabbit"] ?? 0))
    if animal>=0.80 && (scores["animal"] ?? 0)>=0.80 {
        return LifeAdmission(decision:true,positive:["strong_specific_animal_and_animal_context_proxy"],risks:[])
    }
    if localizedAnimal==true && max(scores["cat"] ?? 0,scores["dog"] ?? 0)>=0.65 && (scores["animal"] ?? 0)>=0.65 {
        return LifeAdmission(decision:true,positive:["specific_animal_classifier_and_independent_localized_animal_proxy"],risks:[])
    }
    let nature=["sky","plant","mountain","lake","river","ocean","forest","beach","garden"].map{scores[$0] ?? 0}
    if (scores["outdoor"] ?? 0)>=0.80 && (nature.max() ?? 0)>=0.70 && nature.filter({$0>=0.40}).count>=2 {
        return LifeAdmission(decision:true,positive:["strong_outdoor_and_multiple_natural_scene_proxies"],risks:[])
    }
    let food=["food","meal","dessert","cake","bread","fruit"].map{scores[$0] ?? 0}.max() ?? 0
    if food>=0.80 && (scores["table"] ?? 0)>=0.20 {
        return LifeAdmission(decision:true,positive:["strong_food_and_physical_table_context_proxy"],risks:[])
    }
    func highest(_ labels:[String])->Float { labels.map{scores[$0] ?? 0}.max() ?? 0 }
    let interior=highest(["indoor","indoors","interior","room"])
    let furniture=highest(["furniture","chair","sofa","bed","table"])
    let physicalSupport=max(interior,highest(["floor","furniture","chair","sofa","bed","table"]))
    if animal>=0.65 && (scores["animal"] ?? 0)>=0.65 && physicalSupport>=0.20 {
        return LifeAdmission(decision:true,positive:["specific_animal_with_physical_room_or_support_context"],risks:[])
    }
    let structural=highest(["architecture","building","bridge","tower","cityscape"])
    let transport=highest(["boat","watercraft","harbor"])
    if (scores["outdoor"] ?? 0)>=0.80 && (scores["sky"] ?? 0)>=0.70 && max(structural,transport)>=0.25 {
        return LifeAdmission(decision:true,positive:["strong_sky_outdoor_with_physical_architecture_or_watercraft_context"],risks:[])
    }
    let tableware=highest(["plate","bowl","tableware","cutlery","utensil","pot"])
    if food>=0.35 && (scores["table"] ?? 0)>=0.65 && tableware>=0.30 {
        return LifeAdmission(decision:true,positive:["food_table_and_specific_tableware_context_joint_proxy"],risks:[])
    }
    if structural>=0.70 && (scores["outdoor"] ?? 0)>=0.45 && highest(["window","door","street","road","sky","plant"])>=0.25 {
        return LifeAdmission(decision:true,positive:["architecture_outdoor_and_physical_surroundings_joint_proxy"],risks:[])
    }
    if interior>=0.65 && furniture>=0.45 && highest(["floor","window","door","table","chair","bed","sofa"])>=0.30 {
        return LifeAdmission(decision:true,positive:["interior_furniture_and_physical_room_geometry_context_proxy"],risks:[])
    }
    let specificObject=highest(["flower","plant","vase","toy","bottle","cup"])
    if specificObject>=0.65 && physicalSupport>=0.35 && highest(["table","floor","window","door","furniture"])>=0.20 {
        return LifeAdmission(decision:true,positive:["specific_physical_object_and_supporting_room_context_proxy"],risks:[])
    }
    // Only reached after classification/OCR, depiction/art, explicit no-person
    // and the unchanged nonportrait technical-sharpness gates have succeeded.
    if let reason=nonportraitContextReason(scores) {
        return LifeAdmission(decision:true,positive:[reason],risks:[])
    }
    if captureStrong && cameraPeopleConflict{return unknown("camera_capture_people_geometry_unresolved")}
    return unknown("no_sufficient_positive_life_capture_evidence")
}



private struct PersonMaskEvidence {
    let box:CGRect?;let width:Int;let height:Int;let foreground:Int;let status:String
    // Ephemeral local buffer only. Never serialized, logged, or used for identity.
    var pixels:[UInt8]=[]
    var fraction:Double { width*height>0 ? Double(foreground)/Double(width*height):0 }
    var json:[String:Any] {
        ["status":status,"extent":optional(box.map{rectJSON($0)}),
         "mask_width":width,"mask_height":height,"foreground_pixel_count":foreground,
         "foreground_fraction":fraction,"threshold":0.25,"threshold_u8":64,
         "quality":"balanced","request_revision":1,"extent_margin_image_fraction":0.01,
         "basis":"all_foreground_person_mask_bbox_top_left_normalized_plus_margin",
         "includes_background_people":true,"is_identity_evidence":false,"is_physical_completeness_guarantee":false]
    }
}
private func personMaskExtent(values:[UInt8],width:Int,height:Int)->PersonMaskEvidence {
    guard width>0,height>0,values.count==width*height else {
        return PersonMaskEvidence(box:nil,width:width,height:height,foreground:0,status:"unknown_invalid_mask")
    }
    var x0=width,y0=height,x1 = -1,y1 = -1,count=0
    for y in 0..<height {for x in 0..<width where values[y*width+x]>=64 {
        x0=min(x0,x);x1=max(x1,x);y0=min(y0,y);y1=max(y1,y);count+=1
    }}
    guard count>=4,Double(count)/Double(width*height)>=0.005,Double(count)/Double(width*height)<0.98 else {
        return PersonMaskEvidence(box:nil,width:width,height:height,foreground:count,status:"unknown_empty_tiny_or_saturated_mask")
    }
    let r=CGRect(x:Double(x0)/Double(width),y:Double(y0)/Double(height),
        width:Double(x1-x0+1)/Double(width),height:Double(y1-y0+1)/Double(height))
    return PersonMaskEvidence(box:expand(r,x:0.01,top:0.01,bottom:0.01),width:width,height:height,
        foreground:count,status:"measured_all_foreground_extent_proxy",pixels:values)
}
private func extractPersonMask(_ buffer:CVPixelBuffer)throws->PersonMaskEvidence {
    guard CVPixelBufferGetPixelFormatType(buffer)==kCVPixelFormatType_OneComponent8 else {
        throw Failure(category:"person_segmentation_unexpected_pixel_format")
    }
    guard CVPixelBufferLockBaseAddress(buffer,.readOnly)==kCVReturnSuccess else {
        throw Failure(category:"person_segmentation_mask_lock_failed")
    }
    defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
    let width=CVPixelBufferGetWidth(buffer),height=CVPixelBufferGetHeight(buffer),stride=CVPixelBufferGetBytesPerRow(buffer)
    guard width>0,height>0,width<=4096,height<=4096,stride>=width,let base=CVPixelBufferGetBaseAddress(buffer) else {
        throw Failure(category:"person_segmentation_mask_buffer_invalid")
    }
    let bytes=base.assumingMemoryBound(to:UInt8.self)
    var values=[UInt8]();values.reserveCapacity(width*height)
    for y in 0..<height { values.append(contentsOf:UnsafeBufferPointer(start:bytes+y*stride,count:width)) }
    return personMaskExtent(values:values,width:width,height:height)
}
private func maskSupportsPrimary(_ mask:PersonMaskEvidence,bodies:[CGRect],faces:[CGRect])->Bool {
    guard mask.status=="measured_all_foreground_extent_proxy",let box=mask.box else{return false}
    let targets=bodies.isEmpty ? faces:bodies
    return !targets.isEmpty && targets.allSatisfy{area(box.intersection($0))/max(0.000001,area($0))>=0.60}
}
private struct MaskedHeadDetail {
    let source:String;let roi:CGRect;let rasterWidth:Int;let rasterHeight:Int
    let samples:Int;let roiPixels:Int;let variance:Double?;let normalized:Double?
    var occupancy:Double { roiPixels>0 ? Double(samples)/Double(roiPixels):0 }
    var isClear:Bool { samples>=32 && occupancy>=0.15 && normalized.map{$0.isFinite && $0>=0.35}==true }
    var json:[String:Any] {
        ["source":source,"roi":rectJSON(roi),"analysis_width":rasterWidth,"analysis_height":rasterHeight,
         "status":isClear ? "clear_local_masked_head_detail_proxy":"unknown_local_masked_head_detail",
         "decision":isClear ? true:null,"sample_count":samples,"roi_pixel_count":roiPixels,
         "mask_interior_occupancy":occupancy,"raw_laplacian_variance":optional(variance),"normalized":optional(normalized),
         "mask_threshold_u8":128,"mask_threshold":0.50,"mask_erosion_pixels":2,
         "normalized_min":0.35,"sample_count_min":32,"occupancy_min":0.15,
         "roi_method":"body_top_head_band_inner_60_percent_width_80_percent_height",
         "is_face_localization_or_blur_guarantee":false,"low_value_means_pending_not_confirmed_blur":true]
    }
}
private func measureMaskedHead(raster:Raster,mask:PersonMaskEvidence,body:CountBody,source:String)->MaskedHeadDetail {
    let height=body.box.height*(body.upperBodyOnly ? 0.35:0.25)
    let roi=CGRect(x:body.box.minX+body.box.width*0.20,y:body.box.minY+height*0.10,
        width:body.box.width*0.60,height:height*0.80).intersection(CGRect(x:0,y:0,width:1,height:1))
    func result(_ n:Int,_ total:Int,_ variance:Double?)->MaskedHeadDetail {
        MaskedHeadDetail(source:source,roi:roi,rasterWidth:raster.width,rasterHeight:raster.height,
            samples:n,roiPixels:total,variance:variance,normalized:variance.map{$0/($0+laplacianScale)})
    }
    guard !roi.isNull,mask.width>4,mask.height>4,mask.pixels.count==mask.width*mask.height,
          mask.status=="measured_all_foreground_extent_proxy" else{return result(0,0,nil)}
    let x0=max(1,Int(roi.minX*Double(raster.width))),x1=min(raster.width-1,Int(roi.maxX*Double(raster.width)))
    let y0=max(1,Int(roi.minY*Double(raster.height))),y1=min(raster.height-1,Int(roi.maxY*Double(raster.height)))
    guard x1>x0,y1>y0 else{return result(0,0,nil)}
    var count=0,sum=0.0,sum2=0.0
    for y in y0..<y1 {for x in x0..<x1 {
        let mx=x*mask.width/raster.width,my=y*mask.height/raster.height
        guard mx>=2,my>=2,mx<mask.width-2,my<mask.height-2 else{continue}
        var interior=true
        for dy in -2...2 {for dx in -2...2 {
            if mask.pixels[(my+dy)*mask.width+mx+dx]<128{interior=false}
        }}
        if !interior{continue}
        let p=y*raster.width+x
        let lap=raster.luma[p-1]+raster.luma[p+1]+raster.luma[p-raster.width]+raster.luma[p+raster.width]-4*raster.luma[p]
        count+=1;sum+=lap;sum2+=lap*lap
    }}
    guard count>0 else{return result(0,(x1-x0)*(y1-y0),nil)}
    return result(count,(x1-x0)*(y1-y0),max(0,sum2/Double(count)-pow(sum/Double(count),2)))
}
private struct PersonPresentation {
    let decision:Bool?;let status:String;let positive:[String];let risks:[String]
    var json:[String:Any] {
        ["decision":optional(decision),"status":status,"positive_reasons":positive,"risk_reasons":risks,
         "basis":"local_body_face_technical_and_mask_proxy_v1","single_group_required":false,
         "frontal_required":false,"body_roi_min":0.35,"global_detail_min":0.35,
         "body_only_masked_head_detail_required":true,"masked_head_detail_min":0.35,
         "masked_head_samples_min":32,"masked_head_occupancy_min":0.15,
         "is_aesthetic_score":false,"is_identity_or_liveness_proof":false]
    }
}
private func assessPersonPresentation(person:Bool?,primary:Bool?,risk:String,peopleScore:Float,
    geometryComplete:Bool,legacyPortrait:PortraitQuality,global:Double?,bodyDetail:[Double?],maskSupported:Bool,
    maskedHeads:[MaskedHeadDetail]=[])->PersonPresentation {
    func pending(_ code:String)->PersonPresentation {PersonPresentation(decision:nil,status:"pending_person_presentation_evidence",positive:[],risks:[code])}
    func reject(_ code:String)->PersonPresentation {PersonPresentation(decision:false,status:"rejected_unclear_primary",positive:[],risks:[code])}
    if person==false{return PersonPresentation(decision:nil,status:"not_applicable_no_person",positive:[],risks:[])}
    guard risk=="no_risk_detected_proxy" else{return pending("depiction_risk_or_unknown")}
    guard primary==true,geometryComplete else{return pending("primary_or_request_geometry_unknown")}
    // Geometry/hand uncertainty can make the legacy aggregate nil before it
    // evaluates these measurements; already measured poor faces still reject.
    if legacyPortrait.faces.contains(where:{face in
        (face.capture.map{$0.isFinite && $0<faceCaptureQualityThreshold} ?? false) ||
        (face.roiSharpness.map{$0.isFinite && $0<portraitROISSharpnessThreshold} ?? false)
    }) {return reject("measured_primary_face_capture_or_detail_insufficient")}
    if legacyPortrait.clear==false {return reject("measured_primary_face_capture_or_detail_insufficient")}
    guard peopleScore>=portraitPeopleThreshold else{return pending("people_classification_positive_insufficient")}
    guard let global=global,global.isFinite else{return pending("global_technical_detail_unknown")}
    if global<0.15{return reject("measured_global_detail_below_low_detail_default")}
    guard global>=0.35 else{return pending("global_detail_not_clear_default")}
    guard maskSupported else{return pending("person_segmentation_or_primary_extent_support_unknown")}
    if legacyPortrait.clear==true {
        return PersonPresentation(decision:true,status:"accepted_local_proxy",positive:["clear_primary_face_and_supported_all_person_mask_extent"],risks:[])
    }
    guard !bodyDetail.isEmpty,bodyDetail.allSatisfy({$0 != nil && $0!.isFinite}) else{return pending("primary_body_detail_unknown")}
    let minimum=bodyDetail.compactMap{$0}.min()!
    if minimum<0.15{return reject("measured_primary_body_detail_below_low_detail_default")}
    guard minimum>=0.35 else{return pending("primary_body_detail_not_clear_default")}
    guard !maskedHeads.isEmpty,maskedHeads.allSatisfy({$0.isClear}) else {
        return pending("local_masked_head_detail_or_interior_support_insufficient")
    }
    return PersonPresentation(decision:true,status:"accepted_local_proxy",positive:["clear_primary_body_masked_head_people_and_supported_mask_extent_without_required_frontal_face"],risks:[])
}

// The current subject-centered profile permits hands/body edges to be cropped.
// This evidence-completion flag is separate from legacy full-person protection.
private func mainSubjectRequestsComplete(personRequests:Bool,person:Bool?,maskSupported:Bool,
    animalRequired:Bool,animalStatus:String,sceneAccepted:Bool=false)->Bool {
    personRequests && (person==false || maskSupported || sceneAccepted) && (!animalRequired || animalStatus=="measured")
}

private struct AnimalHeadAnchor {let point:CGPoint;let confidence:Float}
private struct AnimalHeadGeometry {
    let box:CGRect?;let confidence:Float?;let reasons:[String]
    var json:[String:Any] {
        ["status":box == nil ? "unknown":"measured","box":optional(box.map{rectJSON($0)}),
         "confidence":optional(confidence),"reason_codes":reasons,
         "basis":"animal_pose_nose_bilateral_eyes_and_ear_tops_plus_head_margin_v1",
         "is_pixel_exact_boundary_or_authenticity_proof":false]
    }
}
private func animalHeadGeometry(_ joints:[String:AnimalHeadAnchor])->AnimalHeadGeometry {
    let required=["nose","leftEye","rightEye","leftEarTop","rightEarTop"]
    func unknown(_ code:String)->AnimalHeadGeometry {AnimalHeadGeometry(box:nil,confidence:nil,reasons:[code])}
    guard required.allSatisfy({name in
        guard let p=joints[name] else{return false}
        return p.confidence.isFinite && p.confidence>=0.50 && p.point.x.isFinite && p.point.y.isFinite &&
            (0...1).contains(p.point.x) && (0...1).contains(p.point.y)
    }) else{return unknown("required_nose_eye_or_ear_top_anchor_unknown_or_low_confidence")}
    let points=required.map{joints[$0]!.point}
    guard points.allSatisfy({$0.x>0.004 && $0.x<0.996 && $0.y>0.004 && $0.y<0.996}) else {
        return unknown("required_head_anchor_touches_source_boundary")
    }
    let left=joints["leftEye"]!.point,right=joints["rightEye"]!.point
    let earLeft=joints["leftEarTop"]!.point,earRight=joints["rightEarTop"]!.point
    let eyeSpan=hypot(left.x-right.x,left.y-right.y),earSpan=hypot(earLeft.x-earRight.x,earLeft.y-earRight.y)
    guard eyeSpan>=0.012,earSpan>=0.020,earSpan/eyeSpan>=0.8,earSpan/eyeSpan<=8 else {
        return unknown("animal_head_anchor_geometry_degenerate")
    }
    let optionalNames=["leftEarMiddle","rightEarMiddle","leftEarBottom","rightEarBottom"]
    let additional=optionalNames.compactMap{name->CGPoint? in
        guard let p=joints[name],p.confidence.isFinite,p.confidence>=0.50,p.point.x.isFinite,p.point.y.isFinite,
              (0...1).contains(p.point.x),(0...1).contains(p.point.y) else{return nil}
        return p.point
    }
    let all=points+additional
    let x0=all.map{$0.x}.min()!,x1=all.map{$0.x}.max()!,y0=all.map{$0.y}.min()!,y1=all.map{$0.y}.max()!
    guard x1-x0>=0.02,y1-y0>=0.02 else{return unknown("animal_head_anchor_extent_too_small")}
    let raw=CGRect(x:x0,y:y0,width:x1-x0,height:y1-y0)
    let box=expand(raw,x:max(raw.width*0.15,0.006),top:max(raw.height*0.12,0.006),bottom:max(raw.height*0.25,0.008))
    return AnimalHeadGeometry(box:box,confidence:required.map{joints[$0]!.confidence}.min(),reasons:[])
}
@available(macOS 14.0,iOS 17.0,*)
private func parseAnimalHeadObservations(_ observations:[VNAnimalBodyPoseObservation],edge:Int)->
    (regions:[[String:Any]],details:[[String:Any]],complete:Bool) {
    let names:[(String,VNAnimalBodyPoseObservation.JointName)]=[
        ("nose",.nose),("leftEye",.leftEye),("rightEye",.rightEye),
        ("leftEarTop",.leftEarTop),("rightEarTop",.rightEarTop),
        ("leftEarMiddle",.leftEarMiddle),("rightEarMiddle",.rightEarMiddle),
        ("leftEarBottom",.leftEarBottom),("rightEarBottom",.rightEarBottom)]
    var regions=[[String:Any]](),details=[[String:Any]](),complete = !observations.isEmpty
    for(index,observation)in observations.enumerated() {
        let source="animal_pose_\(edge)_\(index)_head"
        do {
            let values=try observation.recognizedPoints(.all)
            var anchors=[String:AnimalHeadAnchor]()
            for(name,key)in names {if let value=values[key] {
                anchors[name]=AnimalHeadAnchor(point:CGPoint(x:value.location.x,y:1-value.location.y),confidence:value.confidence)
            }}
            let geometry=animalHeadGeometry(anchors)
            var record=geometry.json
            record["source"]=source;record["analysis_max_edge"]=edge
            record["anchors"]=anchors.keys.sorted().map{name->[String:Any] in
                let anchor=anchors[name]!
                return ["name":name,"x":anchor.point.x,"y":anchor.point.y,"confidence":anchor.confidence]
            }
            details.append(record)
            if let box=geometry.box,let confidence=geometry.confidence {
                regions.append(["kind":"animal_head","box":rectJSON(box),"source":source,"confidence":confidence])
            }else{complete=false}
        }catch{complete=false;details.append(["source":source,"status":"unknown","reason_codes":["animal_pose_head_points_unreadable"]])}
    }
    return(regions,details,complete)
}
private func subjectFocus(personRegions:[[String:Any]],animalRequired:Bool,animalStatus:String,animalRegions:[[String:Any]])->[String:Any] {
    let regions=personRegions+(animalStatus=="measured" ? animalRegions:[])
    let status=animalRequired && animalStatus != "measured" ? "unknown":(regions.isEmpty ? "not_applicable":"measured")
    return ["status":status,"regions":regions,"animal_head_required":animalRequired,"animal_head_status":animalStatus,
        "basis":"animal_pose_head_and_existing_primary_person_head_geometry_v1"]
}


private func errorRow(_ input: PhotoInput, category: String) -> [String: Any] {
    ["id": input.id, "path": input.path, "sha256": input.sha256.lowercased(), "status": "error",
     "error_category": category, "oriented_width": null, "oriented_height": null,
     "person_detected": null, "person_is_primary": null, "frontal_face_detected": null,
     "primary_person_geometry_reason":"source_analysis_error",
     "primary_frontal_face_detected": null, "protection_requests_complete": false,
     "main_subject_requests_complete":false, "protection_is_exhaustive": false,
     "all_person_requests_complete":false,
     "capture_metadata_evidence":CameraCaptureEvidence.unknown.json,
     "scene_depiction_risk":CaptureContentRisk.unknown.json,
     "scene_presentation_admission":assessScenePresentation(person:nil,primary:nil,primaryHumans:0,primaryFaces:0,
        personRequestsComplete:false,capture:.unknown,risk:.unknown,life:nil,global:nil,portraitClear:nil).json,
     "person_is_primary_geometry":null,"primary_frontal_face_detected_geometry":null,
     "depiction_risk":["status":"unknown","reasons":["source_analysis_error"],"is_liveness_proof":false],
     "life_photo_admission":LifeAdmission(decision:nil,positive:[],risks:["source_analysis_error"]).json,
     "person_presentation_admission":PersonPresentation(decision:nil,status:"pending_person_presentation_evidence",positive:[],risks:["source_analysis_error"]).json,
     "person_segmentation":["status":"unknown_source_analysis_error","is_physical_completeness_guarantee":false],
     "subject_focus":["status":"unknown","regions":[],"animal_head_required":false,
        "animal_head_status":"not_applicable","basis":"source_analysis_error"],
     "animal_head_focus":["status":"unknown","reason_codes":["source_analysis_error"]],
     "subject_composition":SubjectComposition(layout:"unknown",count:nil,reasons:["source_analysis_error"],bodyCount:0,faceCount:0).json,
     "portrait_quality":PortraitQuality(clear:nil,reasons:["source_analysis_error"],faces:[]).json,
     "human_boxes": [], "face_boxes": [], "hand_boxes": [], "protected_regions": [],
     "sharpness": null, "exposure": null, "usable_pixel": null,
     "scene_labels": [], "scene_analysis_status": "not_run", "requests": []]
}

private func analyzePhoto(_ input: PhotoInput, base: URL, counter: inout Int) -> [String: Any] {
    let start = now()
    do {
        let inputURL = URL(fileURLWithPath: input.path, relativeTo: base).standardizedFileURL
        let bytes = try Data(contentsOf: inputURL, options: .mappedIfSafe)
        let actualHash = digest(bytes)
        guard actualHash == input.sha256.lowercased() else { throw Failure(category: "source_sha256_mismatch") }
        guard let source = CGImageSourceCreateWithData(bytes as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let rawHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              rawWidth > 0, rawHeight > 0 else { throw Failure(category: "image_metadata_unreadable") }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        guard (1...8).contains(orientation) else { throw Failure(category: "invalid_exif_orientation") }
        let swapped = (5...8).contains(orientation)
        let width = swapped ? rawHeight : rawWidth, height = swapped ? rawWidth : rawHeight
        let captureMetadata=cameraCaptureEvidence(
            tiff:properties[kCGImagePropertyTIFFDictionary] as? [CFString:Any] ?? [:],
            exif:properties[kCGImagePropertyExifDictionary] as? [CFString:Any] ?? [:])
        let coarse = try thumbnail(source, edge: 512)
        let raster = try Raster(coarse)
        var requests: [[String: Any]] = []
        let fullRequest = VNDetectHumanRectanglesRequest()
        fullRequest.revision = VNDetectHumanRectanglesRequestRevision2
        fullRequest.upperBodyOnly = false
        let full = runRequest(fullRequest, image: coarse, name: "human_full_512", counter: &counter) { fullRequest.results }
        requests.append(full.record)
        let upperRequest = VNDetectHumanRectanglesRequest()
        upperRequest.revision = VNDetectHumanRectanglesRequestRevision2
        upperRequest.upperBodyOnly = true
        let upper = runRequest(upperRequest, image: coarse, name: "human_upper_512", counter: &counter) { upperRequest.results }
        requests.append(upper.record)
        let coarseFaces = runFaces(image: coarse, edge: 512, counter: &counter)
        requests += coarseFaces.records
        var faces = coarseFaces.items ?? []
        var faceRequestComplete = coarseFaces.items != nil
        let humanObservations = (full.items ?? []) + (upper.items ?? [])
        let credibleHumans = humanObservations.filter { $0.confidence >= humanThreshold }
        let refinementNeeded = max(width, height) > 512 &&
            (!credibleHumans.isEmpty || !faces.isEmpty) &&
            (faces.isEmpty || faces.contains {
                $0.observation.boundingBox.width*CGFloat(coarse.width) < 96 ||
                $0.yaw == nil || $0.pitch == nil || $0.observation.landmarks == nil
            })
        var detailedRaster: Raster? = nil
        var detailedImage: CGImage? = nil
        if refinementNeeded {
            do {
                let detail = try thumbnail(source, edge: 1024)
                detailedImage = detail
                detailedRaster = try Raster(detail)
                let refined = runFaces(image: detail, edge: 1024, counter: &counter)
                requests += refined.records
                if let observations = refined.items {
                    let additions = observations
                    faces = additions + faces.filter { old in
                        !additions.contains { iou(old.observation.boundingBox, $0.observation.boundingBox) > 0.25 }
                    }
                    faceRequestComplete = true // Successful higher-resolution request supersedes a coarse failure.
                } else { faceRequestComplete = false }
            } catch {
                requests.append(["name": "face_landmarks_1024", "status": "failed", "error_category": "detail_thumbnail_failed"])
                faceRequestComplete = false
            }
        }
        let handRequest = VNDetectHumanHandPoseRequest()
        handRequest.revision = VNDetectHumanHandPoseRequestRevision1
        handRequest.maximumHandCount = 6
        let hands = runRequest(handRequest, image: coarse, name: "hand_pose_512", counter: &counter) { handRequest.results }
        requests.append(hands.record)
        // Only exact, non-sensitive whitelist matches are emitted. Unmatched raw
        // Vision labels (including any person/demographic label) are never output.
        let sceneWhitelist: [String: Set<String>] = [
            "food": ["food", "dessert", "baked_goods", "fruit", "vegetable", "meal", "bread", "cake"],
            "pet": ["pet", "dog", "cat", "domestic_cat"],
            "landscape": ["landscape", "nature", "mountain", "beach", "sea", "ocean", "forest", "lake", "sunset", "sky", "river"],
            "architecture": ["architecture", "building", "bridge", "tower", "church", "temple", "monument"],
            "objects": ["object", "furniture", "toy", "flower", "plant", "book"],
            "indoor": ["indoor", "indoors", "interior"],
            "outdoor": ["outdoor", "outdoors"],
            "activity": ["sport", "sports", "hiking", "cycling", "cooking", "gardening", "swimming"]
        ]
        let sceneRequest = VNClassifyImageRequest()
        let scene: (items: [VNClassificationObservation]?, record: [String: Any])
        if #available(macOS 14.0, iOS 17.0, *) {
            sceneRequest.revision = VNClassifyImageRequestRevision2
            scene = runRequest(sceneRequest, image: coarse, name: "scene_and_depiction_whitelist_revision2_512", counter: &counter) { sceneRequest.results }
        } else {
            scene = (nil,["name":"scene_and_depiction_whitelist_revision2_512","status":"unsupported",
                "error_category":"classification_revision2_requires_macos14_or_ios17","revision":2])
        }
        requests.append(scene.record)
        var sceneLabels: [[String: Any]] = []
        var sceneLabelEvidence: [[String: Any]] = []
        var depictionScores: [String:Float] = [:]
        var depictionLabels: [[String:Any]] = []
        var lifeScores:[String:Float]=[:]
        if let classifications = scene.items {
            for classification in classifications where lifeLabelNames.contains(classification.identifier) {
                lifeScores[classification.identifier]=classification.confidence
            }
            for classification in classifications where riskLabelNames.contains(classification.identifier) {
                depictionScores[classification.identifier] = classification.confidence
                if classification.confidence >= 0.001 {
                    depictionLabels.append(["identifier":classification.identifier,"confidence":classification.confidence,
                        "request_revision":sceneRequest.revision])
                }
            }
            for category in sceneWhitelist.keys.sorted() {
                let matches = classifications.filter {
                    let normalized = $0.identifier.lowercased().replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "-", with: "_")
                    return $0.confidence >= 0.20 && sceneWhitelist[category]!.contains(normalized)
                }
                if let confidence = matches.map({ $0.confidence }).max() {
                    sceneLabels.append(["identifier": category, "confidence": confidence,
                        "source_identifiers": matches.map { $0.identifier }.sorted(), "is_proxy_evidence": true])
                    sceneLabelEvidence += matches.map { ["category": category, "vision_identifier": $0.identifier,
                        "confidence": $0.confidence, "request_revision": sceneRequest.revision] }
                }
            }
        }
        let ocrRequest=VNRecognizeTextRequest()
        let ocrResult:(items:[VNRecognizedTextObservation]?,record:[String:Any])
        if #available(macOS 13.0,iOS 16.0,*) {
            ocrRequest.revision=VNRecognizeTextRequestRevision3;ocrRequest.recognitionLevel = .accurate
            ocrRequest.usesLanguageCorrection=false;ocrRequest.automaticallyDetectsLanguage=true
            ocrRequest.minimumTextHeight=0.01
            ocrResult=runRequest(ocrRequest,image:coarse,name:"ocr_layout_only_512",counter:&counter){ocrRequest.results}
        }else{ocrResult=(nil,["name":"ocr_layout_only_512","status":"unsupported","error_category":"ocr_revision3_requires_macos13_or_ios16"])}
        requests.append(ocrResult.record)
        let ocrEvidence=ocrResult.items.map{summarizeOCR($0)}

        let credibleFaces = faces.filter { $0.observation.confidence >= faceThreshold }
        let allPersonRequestsComplete = full.items != nil && upper.items != nil && faceRequestComplete
        let weakHuman = humanObservations.contains { $0.confidence >= weakThreshold && $0.confidence < humanThreshold }
        let weakFace = faces.contains { $0.observation.confidence >= weakThreshold && $0.observation.confidence < faceThreshold }
        let personDetected: Bool? = !credibleHumans.isEmpty || !credibleFaces.isEmpty ? true :
            (allPersonRequestsComplete && !weakHuman && !weakFace ? false : nil)
        let largestHumanArea = credibleHumans.map { area($0.boundingBox) }.max() ?? 0
        let primaryHumans = credibleHumans.filter {
            area($0.boundingBox) >= minPrimaryHumanArea && area($0.boundingBox) >= largestHumanArea*0.4
        }
        let associatedFaces = credibleFaces.filter { evidence in
            guard !primaryHumans.isEmpty else { return true }
            let f = topRect(evidence.observation.boundingBox)
            return primaryHumans.contains { human in
                let body = topRect(human.boundingBox)
                let headZone = CGRect(x: body.minX - 0.03, y: body.minY - 0.03,
                    width: body.width + 0.06, height: body.height*0.45 + 0.06)
                return headZone.contains(CGPoint(x: f.midX, y: f.midY))
            }
        }
        let largestAssociatedFaceArea = associatedFaces.map { area($0.observation.boundingBox) }.max() ?? 0
        let primaryFaces = associatedFaces.filter {
            area($0.observation.boundingBox) >= minPrimaryFaceArea && area($0.observation.boundingBox) >= largestAssociatedFaceArea*0.4
        }
        let primaryPerson = primaryPersonDecision(personDetected:personDetected,
            hasPrimaryBody:!primaryHumans.isEmpty,hasPrimaryFace:!primaryFaces.isEmpty)
        let primaryGeometryReason = primaryPerson == true ? "sufficient_primary_body_or_face_geometry" :
            (personDetected == false ? "no_person_detected" :
                (personDetected == true ? "credible_person_without_sufficient_primary_geometry" : "person_detection_unknown"))
        let primaryCountBodies=primaryHumans.map{CountBody(box:topRect($0.boundingBox),upperBodyOnly:$0.upperBodyOnly)}
        let nonprimaryHumans=credibleHumans.filter{human in !primaryHumans.contains{$0 === human}}
        let nonprimaryCountBodies=nonprimaryHumans.map{CountBody(box:topRect($0.boundingBox),upperBodyOnly:$0.upperBodyOnly)}
        let primaryCountFaces=primaryFaces.map{topRect($0.observation.boundingBox)}
        let duplicateBodyLinks=duplicateNonprimaryBodyLinks(primary:primaryCountBodies,nonprimary:nonprimaryCountBodies,faces:primaryCountFaces)
        let unassignedCredibleHumans=nonprimaryHumans.count-Set(duplicateBodyLinks.map{$0.nonprimaryIndex}).count
        let unassignedCredibleFaces=credibleFaces.count-primaryFaces.count
        let composition=composeSubjects(personDetected:personDetected,primary:primaryPerson,
            bodies:primaryCountBodies,faces:primaryCountFaces,complete:allPersonRequestsComplete,
            additionalPeopleEvidence:weakHuman || weakFace || unassignedCredibleHumans>0 || unassignedCredibleFaces>0)
        var compositionJSON=composition.json
        compositionJSON["duplicate_nonprimary_body_observations"]=duplicateBodyLinks.map{link->[String:Any] in
            ["nonprimary_human_id":"human_\(humanObservations.firstIndex{$0 === nonprimaryHumans[link.nonprimaryIndex]}!)",
             "primary_human_id":"human_\(humanObservations.firstIndex{$0 === primaryHumans[link.primaryIndex]}!)",
             "same_unique_primary_face_index":link.faceIndex,"smaller_box_containment":link.containment,
             "nonprimary_box":rectJSON(nonprimaryCountBodies[link.nonprimaryIndex].box),
             "primary_box":rectJSON(primaryCountBodies[link.primaryIndex].box),
             "method":"opposite_full_upper_same_unique_face_and_0_80_containment_v1"]
        }
        compositionJSON["additional_unassigned_credible_human_count"]=unassignedCredibleHumans
        compositionJSON["additional_unassigned_credible_face_count"]=unassignedCredibleFaces
        compositionJSON["weak_human_observation_count"]=humanObservations.filter{$0.confidence>=weakThreshold && $0.confidence<humanThreshold}.count
        compositionJSON["weak_face_observation_count"]=faces.filter{$0.observation.confidence>=weakThreshold && $0.observation.confidence<faceThreshold}.count
        var riskRectangles: [RiskRectangle] = []
        var rectangleComplete: Bool? = nil
        var rectangleRecord: [String:Any] = ["status":"not_run_not_needed"]
        let statueSignal = max(depictionScores["statue"] ?? 0,depictionScores["sculpture"] ?? 0) >= statueRiskThreshold
        let printedTrigger = primaryPerson == true && scene.items != nil && !primaryFaces.isEmpty &&
            !statueSignal && (depictionScores["printed_page"] ?? 0) >= printedPageThreshold
        if printedTrigger {
            let request = VNDetectRectanglesRequest()
            request.maximumObservations = 20; request.minimumConfidence = 0.45
            request.minimumSize = 0.08; request.minimumAspectRatio = 0.15
            request.maximumAspectRatio = 1; request.quadratureTolerance = 35
            let rectangles = runRequest(request,image:coarse,name:"printed_context_rectangles_512",counter:&counter) { request.results }
            requests.append(rectangles.record); rectangleRecord = rectangles.record
            rectangleComplete = rectangles.items != nil
            riskRectangles = (rectangles.items ?? []).enumerated().map { index, observation in
                RiskRectangle(id:"rectangle_\(index)",confidence:observation.confidence,
                    corners:[observation.topLeft,observation.topRight,observation.bottomRight,observation.bottomLeft]
                        .map { CGPoint(x:$0.x,y:1-$0.y) })
            }
        }
        let nestedFaces = nestedPrimaryFaceEvidence(rectangles:riskRectangles,
            faces:primaryFaces.map { topRect($0.observation.boundingBox) })
        let depictionRisk = assessDepictionRisk(primary:primaryPerson,classificationComplete:scene.items != nil,
            scores:depictionScores,hasPrimaryFace:!primaryFaces.isEmpty,
            rectangleComplete:rectangleComplete,nestedFaces:nestedFaces)
        // assessDepictionRisk intentionally preserves its legacy primary=nil
        // early return. The capture/scene path must scan all existing risk scores
        // independently; no additional Vision request or inferred no-person flag.
        var captureRiskScores=lifeScores
        for(key,value)in depictionScores {captureRiskScores[key]=value}
        let captureContentRisk=assessCaptureContentRisk(classificationComplete:scene.items?.isEmpty==false,
            ocrComplete:ocrResult.items != nil,scores:captureRiskScores,ocr:ocrEvidence)
        let sceneGeometryEligible=primaryPerson==nil && personDetected==true && allPersonRequestsComplete &&
            primaryHumans.isEmpty && primaryFaces.isEmpty && depictionRisk.status=="unknown" &&
            depictionRisk.reasons==["primary_geometry_unknown"]
        let suppressPrimary = primaryPerson == true &&
            (depictionRisk.status == "pending_medium_risk" || depictionRisk.status == "unknown")
        var protected: [[String: Any]] = []
        var personMask=PersonMaskEvidence(box:nil,width:0,height:0,foreground:0,status:"not_run_no_eligible_primary_person")
        var maskRecord:[String:Any]=["status":"not_run_no_eligible_primary_person"]
        if primaryPerson==true && depictionRisk.status=="no_risk_detected_proxy" {
            let request=VNGeneratePersonSegmentationRequest()
            request.revision=VNGeneratePersonSegmentationRequestRevision1
            request.qualityLevel = .balanced
            request.outputPixelFormat=kCVPixelFormatType_OneComponent8
            let segmentation=runRequest(request,image:coarse,name:"person_segmentation_balanced_revision1_512",counter:&counter){request.results}
            requests.append(segmentation.record);maskRecord=segmentation.record
            if let observations=segmentation.items,observations.count==1 {
                do {personMask=try extractPersonMask(observations[0].pixelBuffer)}
                catch {personMask=PersonMaskEvidence(box:nil,width:0,height:0,foreground:0,status:"unknown_mask_processing_failed")}
            }else{personMask=PersonMaskEvidence(box:nil,width:0,height:0,foreground:0,status:"unknown_request_or_mask_result")}
            maskRecord["mask_processing_status"]=personMask.status
            if let extent=personMask.box {
                protected.append(["kind":"body","box":rectJSON(extent),"source":"person_segmentation_all_foreground_extent",
                    "confidence":0.25,"confidence_applies_to":"foreground_probability_cutoff_not_extent_accuracy",
                    "method":"all_visible_person_mask_bbox_threshold_0_25_plus_1_percent_margin",
                    "includes_background_people":true,"is_segmentation_extent_proxy":true,
                    "does_not_guarantee_all_physical_parts_detected":true])
                if primaryFaces.isEmpty {
                    protected.append(["kind":"head","box":rectJSON(estimatedHeadBand(body:extent,upperBodyOnly:false)),
                        "source":"person_segmentation_all_foreground_extent","confidence":0.25,
                        "confidence_applies_to":"mask_cutoff_not_head_location","estimated":true,
                        "method":"estimated_head_top_quarter_of_all_person_mask_extent_in_addition_to_body_head_band",
                        "head_location_verified":false,"does_not_establish_frontal_face":true])
                }
            }
        }
        let maskSupported=maskSupportsPrimary(personMask,bodies:primaryCountBodies.map{$0.box},faces:primaryCountFaces)
        var localizedAnimal:Bool?=nil
        var animalLocalization:[String:Any]=["status":"not_run_not_needed","is_authenticity_guarantee":false]
        let animalScore=lifeScores["animal"] ?? 0
        let catDogScore=max(lifeScores["cat"] ?? 0,lifeScores["dog"] ?? 0)
        if personDetected==false && scene.items != nil && animalScore>=0.65 && catDogScore>=0.65 &&
            (animalScore<0.80 || catDogScore<0.80) {
            let request=VNRecognizeAnimalsRequest();request.revision=VNRecognizeAnimalsRequestRevision2
            let result=runRequest(request,image:coarse,name:"conditional_animal_localization_revision2_512",counter:&counter){request.results}
            requests.append(result.record)
            let matches=(result.items ?? []).compactMap{observation->[String:Any]? in
                let labels=observation.labels.filter{["cat","dog"].contains($0.identifier.lowercased()) && $0.confidence>=0.65}
                guard observation.confidence>=0.50,!labels.isEmpty,area(observation.boundingBox)>=0.02 else{return nil}
                return ["box":rectJSON(topRect(observation.boundingBox)),"confidence":observation.confidence,
                    "labels":labels.map{["identifier":$0.identifier.lowercased(),"confidence":$0.confidence]}]
            }
            localizedAnimal=result.items == nil ? nil:(!matches.isEmpty)
            animalLocalization=["status":result.items == nil ? "unknown":"measured",
                "request":result.record,"localized_positive":optional(localizedAnimal),"observations":matches,
                "label_confidence_min":0.65,"object_confidence_min":0.50,"bbox_min_image_area":0.02,
                "is_authenticity_guarantee":false,"is_identity_evidence":false]
        }
        var humanBoxes: [[String: Any]] = []
        for (index, human) in humanObservations.enumerated() {
            let r = topRect(human.boundingBox)
            let primary = human.confidence >= humanThreshold && area(human.boundingBox) >= minPrimaryHumanArea && area(human.boundingBox) >= largestHumanArea*0.4
            var record: [String: Any] = ["id": "human_\(index)", "box": rectJSON(r),
                "confidence": human.confidence, "upper_body_only": human.upperBodyOnly,
                "is_primary_candidate": primary, "passes_confidence_default": human.confidence >= humanThreshold]
            record["source"] = human.upperBodyOnly ? "human_upper_512" : "human_full_512"
            humanBoxes.append(record)
            if primary {
                protected.append(["kind": "body", "box": rectJSON(expand(r, x: 0.025, top: 0.025, bottom: 0.025)),
                    "source": "human_\(index)", "confidence": human.confidence,
                    "method": "detector_bbox_plus_2_5_percent_image_margin"])
                let headZone = CGRect(x:r.minX-0.03,y:r.minY-0.03,width:r.width+0.06,height:r.height*0.45+0.06)
                let hasAssociatedFace = primaryFaces.contains {
                    let face = topRect($0.observation.boundingBox)
                    return headZone.contains(CGPoint(x:face.midX,y:face.midY))
                }
                if !hasAssociatedFace {
                    protected.append(["kind":"head","box":rectJSON(estimatedHeadBand(body:r,upperBodyOnly:human.upperBodyOnly)),
                        "source":"human_\(index)","confidence":human.confidence,
                        "confidence_applies_to":"human_detection_not_head_estimate","estimated":true,
                        "method":"estimated_head_top_band_of_primary_human_bbox",
                        "body_height_fraction":human.upperBodyOnly ? 0.35 : 0.25,
                        "head_location_verified":false,"does_not_establish_frontal_face":true,
                        "uncertainty":"bbox_band_not_head_segmentation_may_include_raised_arms_or_miss_tilted_head"])
                }
            }
        }
        var faceBoxes: [[String: Any]] = []
        var frontalValues: [Bool?] = []
        var primaryFrontalValues: [Bool?] = []
        for (index, evidence) in faces.enumerated() {
            let face = evidence.observation, r = topRect(face.boundingBox), landmarks = face.landmarks
            let frontal = frontalEvidence(evidence)
            frontalValues.append(frontal.value)
            let primary = primaryFaces.contains { $0.observation === face }
            if primary { primaryFrontalValues.append(frontal.value) }
            let regionEvidence: [String: Any] = [
                "left_eye": landmarkPoints(landmarks?.leftEye, face: face.boundingBox),
                "right_eye": landmarkPoints(landmarks?.rightEye, face: face.boundingBox),
                "nose": landmarkPoints(landmarks?.nose, face: face.boundingBox),
                "outer_lips": landmarkPoints(landmarks?.outerLips, face: face.boundingBox),
                "face_contour": landmarkPoints(landmarks?.faceContour, face: face.boundingBox)]
            faceBoxes.append(["id": "face_\(index)", "box": rectJSON(r), "confidence": face.confidence,
                "analysis_max_edge": evidence.edge, "is_primary_candidate": primary,
                "yaw_radians": optional(evidence.yaw), "pitch_radians": optional(evidence.pitch),
                "roll_radians": optional(evidence.roll), "pose_source": evidence.poseSource,
                "pitch_unknown": evidence.pitch == nil, "landmarks_confidence": optional(landmarks?.confidence),
                "landmark_points": regionEvidence, "frontal_geometry": optional(frontal.value),
                "frontal_reason": frontal.reason, "frontal_relative_geometry": frontal.geometry,
                "physical_feature_visibility_verified": false,
                "technical_sharpness": (evidence.edge == 1024 ? detailedRaster ?? raster : raster).sharpness(region: r)])
            if primary {
                protected.append(["kind": "head", "box": rectJSON(expand(r, x: r.width*0.35, top: r.height*0.65, bottom: r.height*0.25)),
                    "source": "face_\(index)", "confidence": face.confidence,
                    "method": "estimated_head_from_face_plus_conservative_hair_hat_margin"])
                protected.append(["kind": "face", "box": rectJSON(r), "source": "face_\(index)", "confidence": face.confidence,
                    "method": "face_detector_bbox"])
            }
        }
        func aggregateFrontal(_ values: [Bool?], complete: Bool) -> Bool? {
            if values.contains(where: { $0 == true }) { return true }
            if complete && !values.contains(where: { $0 == nil }) { return false }
            return nil
        }
        var handBoxes: [[String: Any]] = []
        var handGeometryComplete = hands.items != nil
        for (index, hand) in (hands.items ?? []).enumerated() {
            do {
                let points = try hand.recognizedPoints(.all).values.filter { $0.confidence >= 0.30 }
                guard points.count >= 4 else {
                    handGeometryComplete = false
                    handBoxes.append(["id": "hand_\(index)", "status": "unknown_too_few_confident_joints", "joint_count": points.count])
                    continue
                }
                let xs = points.map { $0.location.x }, ys = points.map { 1 - $0.location.y }
                let r = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                let padded = expand(r, x: max(0.02, r.width*0.15), top: max(0.02, r.height*0.15), bottom: max(0.02, r.height*0.15))
                let confidence = points.map { $0.confidence }.min()!
                let associatedWithPrimaryBody = primaryHumans.contains {
                    expand(topRect($0.boundingBox), x: 0.08, top: 0.08, bottom: 0.08).intersects(padded)
                }
                let associatedWithPrimaryFace = primaryFaces.contains {
                    let face = topRect($0.observation.boundingBox)
                    return expand(face, x: face.width*2, top: face.height*0.5, bottom: face.height*5).intersects(padded)
                }
                let primaryHand = associatedWithPrimaryBody || associatedWithPrimaryFace
                handBoxes.append(["id": "hand_\(index)", "status": "detected_joints", "box": rectJSON(padded),
                    "joint_count": points.count, "minimum_joint_confidence": confidence,
                    "associated_with_primary_candidate": primaryHand,
                    "points": points.map { ["x": Double($0.location.x), "y": Double(1-$0.location.y), "confidence": Double($0.confidence)] }])
                if primaryHand {
                    protected.append(["kind": "hand", "box": rectJSON(padded), "source": "hand_\(index)", "confidence": confidence,
                        "method": "visible_joints_envelope_plus_margin_near_primary_body_or_face"])
                }
            } catch {
                handGeometryComplete = false
                handBoxes.append(["id": "hand_\(index)", "status": "unknown", "error_category": "hand_joint_read_failed"])
            }
        }
        let exposure = raster.exposure()
        let nonclipped = exposure["nonclipped_fraction_0_02_to_0_98"] as! Double
        var captureRecord:[String:Any]=["status":"not_run_no_eligible_primary_face"]
        var captureResults:[VNFaceObservation]?=nil
        if primaryPerson==true && depictionRisk.status=="no_risk_detected_proxy" && !primaryFaces.isEmpty {
            let qualityRequest=VNDetectFaceCaptureQualityRequest()
            if #available(macOS 14.0,iOS 17.0,*) {
                qualityRequest.revision=VNDetectFaceCaptureQualityRequestRevision3
                qualityRequest.inputFaceObservations=primaryFaces.map{$0.observation}
                let result=runRequest(qualityRequest,image:detailedImage ?? coarse,name:"primary_face_capture_quality",counter:&counter){qualityRequest.results}
                requests.append(result.record);captureRecord=result.record;captureResults=result.items
            }else{captureRecord=["status":"unsupported","error_category":"capture_quality_revision3_requires_macos14_or_ios17"]}
        }
        let portraitFaces=primaryFaces.enumerated().map{index,evidence->PortraitFaceQuality in
            let face=evidence.observation,r=topRect(face.boundingBox)
            let matched=captureResults?.max{ iou($0.boundingBox,face.boundingBox)<iou($1.boundingBox,face.boundingBox) }
            let quality:Double?=matched.flatMap{observation in
                guard iou(observation.boundingBox,face.boundingBox)>=0.5 else{return nil}
                return observation.faceCaptureQuality.map{Double($0)}
            }
            let localRaster=evidence.edge==1024 ? detailedRaster ?? raster:raster
            let roi=localRaster.sharpness(region:r)["normalized"] as? Double
            return PortraitFaceQuality(id:"primary_face_\(index)",capture:quality,roiSharpness:roi)
        }
        let portrait=assessPortraitQuality(primary:suppressPrimary ? nil:primaryPerson,peopleScore:lifeScores["people"] ?? 0,
            geometryComplete:allPersonRequestsComplete,requestComplete:captureResults != nil,faces:portraitFaces)
        let globalSharpness=raster.sharpness()
        let bodyDetails=primaryCountBodies.map{raster.sharpness(region:$0.box)["normalized"] as? Double}
        let maskedHeads: [MaskedHeadDetail] = portrait.clear == nil ? primaryHumans.map{human in
            let index=humanObservations.firstIndex{$0 === human}!
            return measureMaskedHead(raster:detailedRaster ?? raster,mask:personMask,
                body:CountBody(box:topRect(human.boundingBox),upperBodyOnly:human.upperBodyOnly),source:"human_\(index)")
        }:[]
        let presentation=assessPersonPresentation(person:personDetected,primary:suppressPrimary ? nil:primaryPerson,
            risk:depictionRisk.status,peopleScore:lifeScores["people"] ?? 0,geometryComplete:allPersonRequestsComplete,
            legacyPortrait:portrait,global:globalSharpness["normalized"] as? Double,bodyDetail:bodyDetails,maskSupported:maskSupported,
            maskedHeads:maskedHeads)
        var presentationJSON=presentation.json
        presentationJSON["primary_body_roi_normalized_detail"]=bodyDetails.map{optional($0)}
        presentationJSON["masked_head_details"]=maskedHeads.map{$0.json}
        presentationJSON["quality_path"]=portrait.clear == true ? "legacy_clear_primary_face":"body_only_fallback_or_pending"
        presentationJSON["mask_supports_primary_geometry"]=maskSupported
        presentationJSON["hand_geometry_complete_required"]=false
        presentationJSON["head_protection_basis"]=primaryFaces.isEmpty ? "body_bbox_head_band_plus_all_mask_top_quarter_estimates":"associated_face_head_guard"
        presentationJSON["legacy_face_quality_remains_unknown_for_body_only"]=portrait.clear == nil
        var maskJSON=personMask.json;maskJSON["request"]=maskRecord
        maskJSON["supports_primary_geometry"]=maskSupported
        let protectionComplete=allPersonRequestsComplete &&
            handGeometryComplete && (personDetected==false || maskSupported)
        let admission=assessLifeAdmission(classificationComplete:scene.items != nil,ocrComplete:ocrResult.items != nil,
            scores:lifeScores,ocr:ocrEvidence,personDetected:personDetected,primary:suppressPrimary ? nil:primaryPerson,
            depictionRiskStatus:depictionRisk.status,composition:composition,portraitClear:portrait.clear,
            globalSharpness:globalSharpness["normalized"] as? Double,localizedAnimal:localizedAnimal,
            capture:captureMetadata,captureRisk:captureContentRisk,sceneGeometryEligible:sceneGeometryEligible)
        let scenePresentation=assessScenePresentation(person:personDetected,primary:primaryPerson,
            primaryHumans:primaryHumans.count,primaryFaces:primaryFaces.count,personRequestsComplete:allPersonRequestsComplete,
            capture:captureMetadata,risk:captureContentRisk,life:admission.decision,
            global:globalSharpness["normalized"] as? Double,portraitClear:portrait.clear)
        var admissionJSON=admission.json
        admissionJSON["ocr_layout_summary"]=ocrEvidence?.json ?? ["status":"unknown","ocr_text_persisted":false]
        admissionJSON["classification_status"]=scene.record["status"] ?? "unknown"
        admissionJSON["ocr_status"]=ocrResult.record["status"] ?? "unknown"
        admissionJSON["safe_classification_labels"]=lifeScores.keys.sorted().filter{lifeScores[$0]!>=0.001}.map{
            ["identifier":$0,"confidence":lifeScores[$0]!] as [String:Any]
        }
        let animalHeadRequired=animalScore>=0.20 && max(catDogScore,lifeScores["rabbit"] ?? 0)>=0.20
        var animalHeadStatus=animalHeadRequired ? "unknown":"not_applicable"
        var animalHeadRegions=[[String:Any]]()
        var animalHeadFocus:[String:Any]=["status":animalHeadStatus,"request_revision":1,
            "reason_codes":animalHeadRequired ? ["life_admission_not_positive_or_pose_not_run"]:[],
            "no_full_animal_body_crop_requirement":true,"is_authenticity_or_identity_proof":false]
        if animalHeadRequired && admission.decision==true {
            if #available(macOS 14.0,iOS 17.0,*) {
                let request=VNDetectAnimalBodyPoseRequest();request.revision=VNDetectAnimalBodyPoseRequestRevision1
                let result=runRequest(request,image:coarse,name:"animal_body_pose_head_512",counter:&counter){request.results}
                requests.append(result.record)
                let coarseCount=result.items?.count ?? 0
                var parsed=parseAnimalHeadObservations(result.items ?? [],edge:512)
                var records:[String:Any]=["coarse_request":result.record,"coarse_observations":parsed.details,
                    "refinement_used":false,"chosen_analysis_max_edge":512]
                if !parsed.complete && max(width,height)>512 {
                    do {
                        let image=try (detailedImage ?? thumbnail(source,edge:1024))
                        let detailRequest=VNDetectAnimalBodyPoseRequest();detailRequest.revision=VNDetectAnimalBodyPoseRequestRevision1
                        let detail=runRequest(detailRequest,image:image,name:"animal_body_pose_head_1024",counter:&counter){detailRequest.results}
                        requests.append(detail.record)
                        let finer=parseAnimalHeadObservations(detail.items ?? [],edge:1024)
                        records["refinement_used"]=true;records["detail_request"]=detail.record
                        records["detail_observations"]=finer.details;records["chosen_analysis_max_edge"]=1024
                        parsed=finer
                        if (detail.items?.count ?? 0)<coarseCount {
                            parsed.complete=false
                            records["refinement_lost_coarse_animal_observation"]=true
                        }
                    }catch{parsed.complete=false;records["detail_error_category"]="animal_detail_thumbnail_failed"}
                }
                if parsed.complete {
                    animalHeadStatus="measured";animalHeadRegions=parsed.regions
                    for region in animalHeadRegions {
                        protected.append(["kind":"head","box":region["box"]!,"source":region["source"]!,
                            "confidence":region["confidence"]!,"subject_type":"animal",
                            "confidence_applies_to":"required_anchor_min_confidence_not_full_outline_accuracy",
                            "method":"animal_pose_nose_bilateral_eyes_and_ear_tops_plus_head_margin_v1",
                            "no_full_body_requirement":true,"is_pixel_exact_boundary":false])
                    }
                }
                animalHeadFocus=["status":animalHeadStatus,"request_revision":1,"records":records,
                    "reason_codes":parsed.complete ? []:["one_or_more_animal_heads_or_ear_tops_unknown"],
                    "no_full_animal_body_crop_requirement":true,"is_authenticity_or_identity_proof":false]
            }else{animalHeadFocus["reason_codes"]=["animal_pose_requires_macos14_or_ios17"]}
        }
        let personFocusRegions=protected.compactMap{region->[String:Any]? in
            guard region["kind"] as? String=="head",let source=region["source"] as? String,
                  source.hasPrefix("face_") || source.hasPrefix("human_"),
                  let box=region["box"],let confidence=region["confidence"] else{return nil}
            return ["kind":"person_head","box":box,"source":source,"confidence":confidence]
        }
        let focus=subjectFocus(personRegions:personFocusRegions,animalRequired:animalHeadRequired,
            animalStatus:animalHeadStatus,animalRegions:animalHeadRegions)
        let finalProtectionComplete=protectionComplete && (!animalHeadRequired || animalHeadStatus=="measured")
        let mainSubjectComplete=mainSubjectRequestsComplete(personRequests:allPersonRequestsComplete,
            person:personDetected,maskSupported:maskSupported,animalRequired:animalHeadRequired,animalStatus:animalHeadStatus,
            sceneAccepted:scenePresentation.decision==true)
        var portraitJSON=portrait.json;portraitJSON["capture_quality_request"]=captureRecord
        let after = try Data(contentsOf: inputURL, options: .mappedIfSafe)
        guard digest(after) == actualHash else { throw Failure(category: "source_changed_during_analysis") }
        let rawPrimaryFrontal = aggregateFrontal(primaryFrontalValues,complete:faceRequestComplete && primaryPerson != nil)
        let risk: [String:Any] = ["status":depictionRisk.status,"reasons":depictionRisk.reasons,
            "classification_revision":2,"classification_status":scene.record["status"] ?? "unknown",
            "classification_labels":depictionLabels.sorted { ($0["identifier"] as! String) < ($1["identifier"] as! String) },
            "rectangle_request":rectangleRecord,"rectangles":riskRectangles.map {
                ["id":$0.id,"confidence":$0.confidence,"polygon_area":$0.polygonArea,
                 "corners":$0.corners.map { ["x":Double($0.x),"y":Double($0.y)] }] as [String:Any]
            },"nested_primary_faces":nestedFaces,"is_liveness_proof":false,
            "unconfirmed_risk_is_not_confirmed_non_person":true]
        let rowStatus = admission.decision==false ? "rejected_nonlife_proxy":
            (depictionRisk.status == "pending_medium_risk" ? "pending_medium_risk" :
                (!finalProtectionComplete || primaryPerson == nil || suppressPrimary || admission.decision == nil ||
                    (personDetected != false && presentation.decision == nil) ? "partial" : "analyzed"))
        return ["id": input.id, "path": inputURL.path, "sha256": actualHash,
            "status": rowStatus,
            "source_sha256_verified": true, "source_unchanged": true,
            "raw_width": rawWidth, "raw_height": rawHeight, "exif_orientation": orientation,
            "oriented_width": width, "oriented_height": height,
            "analysis_width": coarse.width, "analysis_height": coarse.height,
            "person_detected": optional(personDetected), "person_is_primary": suppressPrimary ? null : optional(primaryPerson),
            "person_is_primary_geometry":optional(primaryPerson),
            "all_person_requests_complete":allPersonRequestsComplete,
            "capture_metadata_evidence":captureMetadata.json,
            "scene_depiction_risk":captureContentRisk.json,
            "scene_presentation_admission":scenePresentation.json,
            "primary_person_geometry_reason":primaryGeometryReason,
            "frontal_face_detected": optional(aggregateFrontal(frontalValues, complete: faceRequestComplete)),
            "primary_frontal_face_detected": suppressPrimary ? null : optional(rawPrimaryFrontal),
            "primary_frontal_face_detected_geometry":optional(rawPrimaryFrontal),"depiction_risk":risk,
            "life_photo_admission":admissionJSON,"subject_composition":compositionJSON,"portrait_quality":portraitJSON,
            "person_presentation_admission":presentationJSON,"person_segmentation":maskJSON,"animal_localization":animalLocalization,
            "subject_focus":focus,"animal_head_focus":animalHeadFocus,
            "human_boxes": humanBoxes, "face_boxes": faceBoxes, "hand_boxes": handBoxes,
            "protected_regions": protected, "protection_requests_complete":finalProtectionComplete,
            "main_subject_requests_complete":mainSubjectComplete,
            "legacy_hand_geometry_complete":handGeometryComplete,
            "protection_completion_basis":animalHeadRequired ? "required_animal_head_pose_plus_existing_person_protection":"existing_person_or_no_person_protection",
            "protection_is_exhaustive": false, "sharpness": globalSharpness, "exposure": exposure,
            "usable_pixel": ["oriented_pixel_count": width*height,
                "analysis_pixel_count": coarse.width*coarse.height,
                "analysis_nonclipped_pixels": exposure["analysis_nonclipped_pixels"]!,
                "estimated_source_nonclipped_pixels": Int((Double(width)*Double(height)*nonclipped).rounded()),
                "estimate_method": "source_pixel_count_times_coarse_nonclipped_luma_fraction",
                "is_semantic_usability_or_crop_resolution": false],
            "scene_labels": sceneLabels, "scene_label_evidence": sceneLabelEvidence,
            "scene_analysis_status": scene.items == nil ? "unknown_request_failed" :
                (sceneLabels.isEmpty ? "succeeded_no_whitelisted_match" : "analyzed"),
            "face_refinement_used": refinementNeeded, "requests": requests,
            "analysis_seconds": now()-start, "automatic_admission": false,
            "identity_analysis_performed": false, "sensitive_attribute_inference_performed": false]
    } catch let error as Failure { return errorRow(input, category: error.category) }
      catch { return errorRow(input, category: "source_read_or_analysis_failed") }
}

private func raster(_ image:CGImage, _ width:Int, _ height:Int) -> (gray:[Double],rgb:[UInt8])? {
    var rgba=[UInt8](repeating:0,count:width*height*4)
    let success=rgba.withUnsafeMutableBytes { data -> Bool in
        guard let context=CGContext(data:data.baseAddress,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,
              space:CGColorSpace(name:CGColorSpace.sRGB)!,
              bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
        // Start transparent, not white: a silently failed ImageIO draw must not
        // become an apparently valid all-white signature or exact alias.
        context.interpolationQuality = .high
        context.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        return true
    }
    guard success, (0..<width*height).contains(where:{rgba[$0*4+3] > 0}) else { return nil }
    var rgb=[UInt8](); rgb.reserveCapacity(width*height*3)
    let values=(0..<width*height).map { index -> Double in
        let p=index*4
        let background=255-Int(rgba[p+3])
        let red=min(255,Int(rgba[p])+background),green=min(255,Int(rgba[p+1])+background),blue=min(255,Int(rgba[p+2])+background)
        rgb.append(contentsOf:[UInt8(red),UInt8(green),UInt8(blue)])
        return (0.2126*Double(red)+0.7152*Double(green)+0.0722*Double(blue))/255
    }
    return (values,rgb)
}
private let cosine=(0..<8).map { frequency in (0..<32).map { pixel in cos(Double((2*pixel+1)*frequency)*Double.pi/64) } }
private func pHash(_ pixels:[Double])->String {
    var coefficients=[Double]()
    for v in 0..<8 { for u in 0..<8 where u != 0 || v != 0 {
        var sum=0.0
        for y in 0..<32 { for x in 0..<32 { sum += pixels[y*32+x]*cosine[u][x]*cosine[v][y] } }
        coefficients.append(sum)
    }}
    let median=coefficients.sorted()[31]
    return coefficients.map { $0 > median ? "1":"0" }.joined()
}
private func dHash(_ pixels:[Double])->String {
    (0..<8).flatMap { y in (0..<8).map { x in pixels[y*9+x] > pixels[y*9+x+1] ? "1":"0" } }.joined()
}
private func lifeSignature(_ photo: DailyAlbumPhoto) throws -> [String: Any] {
    let id = photo.id, sha = photo.id
    var row:[String:Any]=["id":id,"sha256":sha,"path":id,"status":"error"]
    do {
        let url = photo.url
        let values=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw NSError(domain:"visual_similarity_source_not_regular",code:1)
        }
        let data=try Data(contentsOf:url)
        let actual=SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        row["source_sha256"]=actual
        guard actual == sha else { throw NSError(domain:"visual_similarity_source_sha_mismatch",code:1) }
        guard let source=CGImageSourceCreateWithData(data as CFData,nil),
              let properties=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width=(properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height=(properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0, width <= 100000, height <= 100000 else {
            throw NSError(domain:"visual_similarity_metadata_invalid",code:1)
        }
        let orientation=(properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        guard (1...8).contains(orientation) else { throw NSError(domain:"visual_similarity_orientation_invalid",code:1) }
        let options:[CFString:Any]=[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,
            kCGImageSourceThumbnailMaxPixelSize:512,kCGImageSourceShouldCacheImmediately:true]
        guard let image=CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary),
              let small=raster(image,32,32), let difference=raster(image,9,8), let normalized=raster(image,64,64) else {
            throw NSError(domain:"visual_similarity_decode_failed",code:1)
        }
        row.merge(["status":"complete","raw_width":width,"raw_height":height,"exif_orientation":orientation,
                   "oriented_width":orientation >= 5 ? height:width,"oriented_height":orientation >= 5 ? width:height,
                   "preview_width":image.width,"preview_height":image.height,
                   "signature":["phash63":pHash(small.gray),"dhash64":dHash(difference.gray),
                                "rgb64_sha256":SHA256.hash(data:Data(normalized.rgb)).map { String(format:"%02x",$0) }.joined(),
                                "gray64":normalized.gray.map { Int(($0*255).rounded()) }]]) { _,new in new }
    }
    return row
}

private typealias LifeRow = [String: Any]

// Whitelist the evidence used by normalize_native and the original solver.
// Absent decisions stay NSNull, never silently coerced to false.
private func selectionEvidence(_ row: LifeRow) -> LifeRow {
    func fields(_ record: LifeRow, _ names: Set<String>) -> LifeRow {
        record.filter { names.contains($0.key) }
    }
    var result = fields(row, ["id", "sha256", "status", "oriented_width", "oriented_height",
        "source_sha256_verified", "source_unchanged", "main_subject_requests_complete",
        "protection_requests_complete", "scene_analysis_status", "person_is_primary",
        "primary_frontal_face_detected", "subject_focus", "primary_person_geometry_reason"])
    result["path"] = row["id"]
    let keys: [String: Set<String>] = [
        "life_photo_admission": ["status", "decision", "classification_status", "ocr_status", "positive_reasons", "risk_reasons"],
        "person_presentation_admission": ["decision", "status"],
        "portrait_quality": ["clear_person"],
        "subject_composition": ["single_person_candidate", "group_candidate"],
        "depiction_risk": ["status", "reasons"],
        "sharpness": ["normalized"]
    ]
    for (key, names) in keys {
        if let object = row[key] as? LifeRow { result[key] = fields(object, names) }
    }
    let scene = row["scene_presentation_admission"] as? LifeRow
    if scene?["decision"] as? Bool == true {
        // The incidental-background-people exception is valid only with all
        // request, camera-presence and geometry evidence. No actual EXIF values.
        for name in ["scene_presentation_admission", "capture_metadata_evidence", "person_detected",
                     "person_is_primary_geometry", "all_person_requests_complete", "face_refinement_used"] {
            result[name] = row[name]
        }
        if let risk = row["scene_depiction_risk"] as? LifeRow {
            result["scene_depiction_risk"] = fields(risk, ["status"])
        }
        for name in ["human_boxes", "face_boxes"] {
            if let boxes = row[name] as? [LifeRow] {
                result[name] = boxes.map { fields($0, ["is_primary_candidate", "box", "confidence", "analysis_max_edge"]) }
            }
        }
        if let records = row["requests"] as? [LifeRow] {
            result["requests"] = records.map { fields($0, ["name", "status", "results_count", "revision"]) }
        }
    } else if let scene {
        result["scene_presentation_admission"] = fields(scene, ["status", "decision"])
    }
    if let protected = row["protected_regions"] as? [LifeRow] {
        result["protected_regions"] = protected.map { fields($0, ["kind", "box"]) }
    }
    result["scene_labels"] = (row["scene_labels"] as? [Any])?.compactMap {
        ($0 as? String) ?? (($0 as? LifeRow)?["identifier"] as? String)
    }
    return result
}

enum DailyLifeTemplate {
    @available(iOS 17.0, macOS 14.0, *)
    static func analyze(photos: [DailyAlbumPhoto], progress: @escaping @Sendable (String) -> Void) async throws -> Data {
        guard Set(photos.map(\.id)).count == photos.count else { throw Failure(category: "duplicate_original_photos") }
        var native = [LifeRow](), signatures = [LifeRow](), count = 0
        for (index, photo) in photos.enumerated() {
            try Task.checkCancellation()
            progress("正在分析日常照片（\(index + 1)/\(photos.count)）…")
            try autoreleasepool {
                let props = try photo.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard photo.url.isFileURL, props.isRegularFile == true, props.isSymbolicLink != true else {
                    throw Failure(category: "life_source_not_regular")
                }
                let input = PhotoInput(id: photo.id, path: photo.url.path, sha256: photo.id)
                let row = analyzePhoto(input, base: photo.url.deletingLastPathComponent(), counter: &count)
                try Task.checkCancellation()
                guard let status = row["status"] as? String, status != "error",
                      row["sha256"] as? String == photo.id, row["source_unchanged"] as? Bool == true else {
                    throw Failure(category: "life_source_analysis_failed")
                }
                native.append(selectionEvidence(row))
                // The server intersects this set with prepare() before grouping.
                if let admission = row["life_photo_admission"] as? LifeRow,
                   admission["decision"] as? Bool == true, admission["status"] as? String == "accepted_local_proxy",
                   status == "analyzed" || status == "partial", row["main_subject_requests_complete"] as? Bool == true {
                    signatures.append(try lifeSignature(photo))
                }
            }
            await Task.yield()
        }
        try Task.checkCancellation()
        let document: LifeRow = [
            "native": ["schema": "echoo-native-analysis-v0.5", "analyzer_version": analyzerVersion,
                       "vision_request_count": count, "photos": native] as LifeRow,
            "similarity": ["schema": "echoo-visual-similarity-signatures-v1",
                           "method": "imageio-whole-image-phash63-dhash64-gray64-v1",
                           "status": "complete", "photos": signatures, "source_count": signatures.count,
                           "failed_count": 0, "model_api_calls": 0, "vision_requests": 0,
                           "identity_features": false] as LifeRow
        ]
        return try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
    }
}
