// Portable, local ImageIO + Apple Vision analysis. No network or credentials.
// Each invocation creates fresh normalized images; no prior results are reused.
import Foundation
import ImageIO
import CoreGraphics
import Vision
import CryptoKit

struct NativeError: Error { let category: String; init(_ value: String) { category = value } }
struct Manifest: Decodable {
    struct Item: Decodable { let image_id: String; let source_path: String; let source_sha256: String }
    let items: [Item]
}
struct Label: Codable { let identifier: String; let confidence: Double }
struct OCR: Codable { let status: String; let text_block_count: Int; let risk_codes: [String] }
struct Transparency: Codable {
    let has_alpha: Bool
    let has_transparent_pixels: Bool
    let scan_precision: String
    let min_alpha: Double
    let source_bits_per_component: Int
    let scanned_pixels: Int
    let total_pixels: Int
}
struct BoxNormalization: Codable {
    let raw_vision_bottom_left: [Double]
    let raw_top_left: [Double]
    let normalized_top_left: [Double]
    let clipped_to_image: Bool
    let visible_intersection_fraction: Double
}
struct Evidence: Codable {
    let status: String
    let render_sha256: String
    let coordinate_basis: String
    let faces: [[Double]]
    let animals: [[Double]]
    let attention: [[Double]]
    let faces_status: String
    let animals_status: String
    let attention_status: String
    let box_normalization: [String:[BoxNormalization]]
    let clipped_box_count: Int
}
struct Record: Codable {
    let image_id: String
    let status: String
    let error_category: String?
    let source_path: String
    let source_sha256: String
    let original_sha256: String
    let render_path: String?
    let render_sha256: String?
    let oriented_size: [Int]?
    let source_orientation: Int?
    let frame: Int?
    let evidence: Evidence?
    let labels: [Label]
    let ocr: OCR?
    let task_calls: [String:Int]
    let task_revisions: [String:Int]
    var transparency: Transparency? = nil
}
struct Report: Codable {
    let schema_version: Int
    let status: String
    let model: String
    let generated_at: String
    let manifest_sha256: String
    let network_requests: Int
    let paid_model_calls: Int
    let analysis_max_edge: Int
    let fresh_run: Bool
    let os_version: String
    let limitations: [String]
    let items: [Record]
    let task_calls: [String:Int]
    let clipped_box_count: Int
}

func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format:"%02x",$0) }.joined() }
func normalizeBox(_ rect: CGRect) throws -> BoxNormalization {
    // Vision detections may legitimately extend outside the image. Protect only
    // the observed intersection; never invent content beyond source boundaries.
    let raw=[Double(rect.origin.x),Double(rect.origin.y),Double(rect.width),Double(rect.height)]
    guard raw.allSatisfy({$0.isFinite}),raw[2]>0,raw[3]>0 else { throw NativeError("vision_box_invalid") }
    let top=[raw[0],1-(raw[1]+raw[3]),raw[2],raw[3]]
    let area=raw[2]*raw[3]
    guard top.allSatisfy({$0.isFinite}),area.isFinite,area>0 else { throw NativeError("vision_box_invalid") }
    let left=max(0,top[0]),upper=max(0,top[1])
    let right=min(1,top[0]+top[2]),bottom=min(1,top[1]+top[3])
    guard right>left,bottom>upper else { throw NativeError("vision_box_outside_image") }
    let normalized=[left,upper,right-left,bottom-upper]
    let clipped=left != top[0] || upper != top[1] || right != top[0]+top[2] || bottom != top[1]+top[3]
    return BoxNormalization(raw_vision_bottom_left:raw,raw_top_left:top,
        normalized_top_left:normalized,clipped_to_image:clipped,
        visible_intersection_fraction:min(1,(normalized[2]*normalized[3])/area))
}
func auditedBoxes(_ rectangles:[CGRect]) throws -> [BoxNormalization] {
    try rectangles.map { try normalizeBox($0) }.sorted { a,b in
        let x=a.normalized_top_left,y=b.normalized_top_left
        return x[1] == y[1] ? x[0] < y[0] : x[1] < y[1]
    }
}
func srgb(_ decoded: CGImage, width: Int? = nil, height: Int? = nil) throws -> CGImage {
    let w=width ?? decoded.width,h=height ?? decoded.height
    guard let space=CGColorSpace(name:CGColorSpace.sRGB),
          let context=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
              space:space,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { throw NativeError("srgb_context_failed") }
    context.setFillColor(CGColor(red:1,green:1,blue:1,alpha:1))
    context.fill(CGRect(x:0,y:0,width:w,height:h));context.interpolationQuality = .high
    context.draw(decoded,in:CGRect(x:0,y:0,width:w,height:h))
    guard let result=context.makeImage() else { throw NativeError("srgb_conversion_failed") }
    return result
}
func sourceTransparency(_ source: CGImageSource, index: Int) throws -> Transparency {
    // Decode the actual primary frame before thumbnailing or alpha flattening.
    // Looking only at HasAlpha/PNG/RGBA would wrongly reject opaque images and
    // thumbnail/8-bit scans can miss a single 16-bit near-opaque alpha sample.
    let options: [CFString:Any] = [kCGImageSourceShouldCacheImmediately:true,
                                  kCGImageSourceShouldAllowFloat:true]
    guard let decoded = CGImageSourceCreateImageAtIndex(source,index,options as CFDictionary),
          decoded.width > 0, decoded.height > 0 else {
        throw NativeError("source_alpha_decode_unavailable")
    }
    let total = decoded.width * decoded.height
    switch decoded.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast:
        return Transparency(has_alpha:false,has_transparent_pixels:false,
            scan_precision:"decoded_raster_has_no_alpha_channel",min_alpha:1,
            source_bits_per_component:decoded.bitsPerComponent,scanned_pixels:0,total_pixels:total)
    case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
        break
    @unknown default:
        throw NativeError("source_alpha_info_unsupported")
    }
    guard let space = CGColorSpace(name:CGColorSpace.extendedLinearSRGB) else {
        throw NativeError("source_alpha_color_space_unavailable")
    }
    let info = CGImageAlphaInfo.premultipliedLast.rawValue
        | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    var minimum:Float = 1
    var scanned = 0
    // At most 4096*64*16=4MiB of conversion scratch at a time. Crops contain
    // original source pixels, never resampled thumbnails. Alpha is unaffected
    // by the RGB color-space conversion and remains Float32 precision.
    for y in stride(from:0,to:decoded.height,by:64) {
        for x in stride(from:0,to:decoded.width,by:4096) {
            let w = min(4096,decoded.width-x), h = min(64,decoded.height-y)
            let tileMinimum:Float = try autoreleasepool {
                guard let tile = decoded.cropping(to:CGRect(x:x,y:y,width:w,height:h)),
                      let context = CGContext(data:nil,width:w,height:h,bitsPerComponent:32,
                        bytesPerRow:w*16,space:space,bitmapInfo:info),
                      let storage = context.data else {
                    throw NativeError("source_alpha_scan_context_unavailable")
                }
                context.setBlendMode(.copy)
                context.interpolationQuality = .none
                context.draw(tile,in:CGRect(x:0,y:0,width:w,height:h))
                let floats = storage.assumingMemoryBound(to:Float.self)
                let rowStride = context.bytesPerRow / MemoryLayout<Float>.size
                var result:Float = 1
                for row in 0..<h {
                    for column in 0..<w {
                        let value = floats[row*rowStride+column*4+3]
                        guard value.isFinite, value >= 0, value <= 1 else {
                            throw NativeError("source_alpha_scan_invalid_value")
                        }
                        result = min(result,value)
                    }
                }
                return result
            }
            minimum = min(minimum,tileMinimum)
            scanned += w*h
        }
    }
    guard scanned == total else {throw NativeError("source_alpha_scan_incomplete")}
    return Transparency(has_alpha:true,has_transparent_pixels:minimum < 1,
        scan_precision:"full_resolution_primary_frame_float32_tiled_no_resize",
        min_alpha:Double(minimum),source_bits_per_component:decoded.bitsPerComponent,
        scanned_pixels:scanned,total_pixels:total)
}
func rules() throws -> [(String,NSRegularExpression)] {
    let patterns:[(String,String)]=[
        ("CN_MOBILE",#"(?<!\d)(?:\+?86[\s-]*)?1[3-9](?:[\s-]*\d){9}(?!\d)"#),
        ("CN_ID",#"(?<![\dA-Z])(?:[1-9]\d{5}(?:18|19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dX]|[1-9]\d{14})(?![\dA-Z])"#),
        ("LONG_FINANCIAL_NUMBER",#"(?<!\d)\d(?:[ \t-]*\d){12,18}(?![ \t-]*\d)"#),
        ("EMAIL",#"[A-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Z0-9](?:[A-Z0-9-]*[A-Z0-9])?(?:\.[A-Z0-9](?:[A-Z0-9-]*[A-Z0-9])?)+"#),
        ("CREDENTIAL_KEYWORD",#"密码|密碼|口令|验证码|驗證碼|动态码|動態碼|助记词|助記詞|私钥|私鑰|\b(?:password|passwd|passcode|secret[ _-]?key|api[ _-]?key|one[ -]?time[ -]?password|OTP)\b"#),
        ("ACCOUNT_KEYWORD",#"账户|帳戶|账号|帳號|开户|開戶|收款人|持卡人|\b(?:account[ _-]?(?:number|no|id)|IBAN|cardholder|beneficiary)\b"#),
        ("FINANCIAL_KEYWORD",#"财务|財務|银行卡|銀行卡|信用卡|账单|帳單|对账|對帳|余额|餘額|转账|轉帳|汇款|匯款|银行流水|銀行流水|工资单|工資單|\b(?:bank[ -]?statement|credit[ -]?card|debit[ -]?card|balance|payroll|financial[ -]?statement)\b"#),
        ("MEDICAL_KEYWORD",#"病历|病歷|诊断|診斷|处方|處方|患者|检验报告|檢驗報告|检查报告|檢查報告|住院|门诊|門診|医保|醫保|\b(?:medical[ -]?record|patient|diagnosis|prescription|lab[ -]?(?:result|report))\b"#),
        ("IDENTITY_KEYWORD",#"身份证|身份證|护照|護照|驾驶证|駕駛證|社保号|社保號|\b(?:passport|social[ -]?security|driver.?s[ -]?license)\b"#)]
    return try patterns.map { ($0.0,try NSRegularExpression(pattern:$0.1,options:[.caseInsensitive])) }
}
func writeJSON<T:Encodable>(_ value:T,to url:URL) throws {
    let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
    try encoder.encode(value).write(to:url,options:.atomic)
    try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
}

let arguments=CommandLine.arguments
if arguments.count==2 && arguments[1]=="--self-check" {
    do { let b=try normalizeBox(CGRect(x:0.1,y:0.2,width:0.3,height:0.4)).normalized_top_left
        guard zip(b,[0.1,0.4,0.3,0.4]).allSatisfy({abs($0-$1)<1e-6}) else { throw NativeError("coordinate_check_failed") }
        let clipped=try normalizeBox(CGRect(x:-0.1,y:-0.2,width:0.8,height:1.3))
        guard clipped.clipped_to_image,
              zip(clipped.normalized_top_left,[0,0,0.7,1]).allSatisfy({abs($0-$1)<1e-6}),
              clipped.visible_intersection_fraction>0,clipped.visible_intersection_fraction<1 else { throw NativeError("intersection_check_failed") }
        for invalid in [CGRect(x:2,y:0,width:0.1,height:0.1),CGRect(x:0,y:0,width:0,height:1),
                        CGRect(x:CGFloat.nan,y:0,width:1,height:1)] {
            do { _=try normalizeBox(invalid);throw NativeError("invalid_box_was_accepted") }
            catch let error as NativeError where error.category != "invalid_box_was_accepted" { }
        }
        _=try rules();print("PASS: top-left boxes; audited visible intersections; invalid/empty/NaN rejection; local OCR rules")
    } catch { fputs("native_self_check_failed\n",stderr);exit(1) };exit(0)
}
guard arguments.count==5,arguments[1]=="--manifest",arguments[3]=="--output" else {
    fputs("Usage: vision_preflight --manifest FILE --output FILE\n",stderr);exit(2)
}
var stage="manifest";var currentID="";var records:[Record]=[]
let requested=URL(fileURLWithPath:arguments[4]).standardizedFileURL
let output=requested.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(requested.lastPathComponent)
do {
    guard !FileManager.default.fileExists(atPath:output.path) else { throw NativeError("output_already_exists") }
    let manifestURL=URL(fileURLWithPath:arguments[2]).standardizedFileURL.resolvingSymlinksInPath()
    let data=try Data(contentsOf:manifestURL);let manifest=try JSONDecoder().decode(Manifest.self,from:data)
    guard Set(manifest.items.map(\.image_id)).count==manifest.items.count,
          manifest.items.allSatisfy({$0.image_id.range(of:"^[A-Za-z0-9][A-Za-z0-9_.-]{0,79}$",options:.regularExpression) != nil})
        else { throw NativeError("manifest_ids_invalid") }
    let destination=output.deletingLastPathComponent().appendingPathComponent("normalized",isDirectory:true)
    if FileManager.default.fileExists(atPath:destination.path) {
        guard try FileManager.default.contentsOfDirectory(atPath:destination.path).isEmpty else { throw NativeError("normalized_directory_not_empty_no_cache_reuse") }
    } else { try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700]) }
    guard destination.path==destination.resolvingSymlinksInPath().path else { throw NativeError("normalized_directory_symlink") }
    let ocrRules=try rules();var allCalls:[String:Int]=[:]
    for item in manifest.items {
        currentID=item.image_id
        let record:Record=try autoreleasepool {
            stage="source_read"
            let sourceURL=URL(fileURLWithPath:item.source_path).standardizedFileURL.resolvingSymlinksInPath()
            let bytes=try Data(contentsOf:sourceURL,options:.mappedIfSafe)
            guard sha(bytes)==item.source_sha256 else { throw NativeError("source_sha256_mismatch") }
            guard let source=CGImageSourceCreateWithData(bytes as CFData,nil),CGImageSourceGetCount(source)>0 else {
                return Record(image_id:item.image_id,status:"invalid_resource",error_category:"confirmed_image_decode_invalid",
                    source_path:sourceURL.path,source_sha256:item.source_sha256,original_sha256:item.source_sha256,
                    render_path:nil,render_sha256:nil,oriented_size:nil,source_orientation:nil,frame:nil,evidence:nil,labels:[],ocr:nil,task_calls:[:],task_revisions:[:])
            }
            let primary=CGImageSourceGetPrimaryImageIndex(source)
            guard let properties=CGImageSourceCopyPropertiesAtIndex(source,primary,nil) as? [String:Any],
                  let w=(properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue,
                  let h=(properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue,w>0,h>0 else { throw NativeError("source_properties_unavailable") }
            let orientation=(properties[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
            guard (1...8).contains(orientation) else { throw NativeError("source_orientation_invalid") }
            let dimensions=[5,6,7,8].contains(orientation) ? [h,w] : [w,h]
            stage="transparency_scan"
            let transparency = try sourceTransparency(source,index:primary)
            if transparency.has_transparent_pixels {
                return Record(image_id:item.image_id,status:"excluded_transparent",error_category:"transparent_image",
                    source_path:sourceURL.path,source_sha256:item.source_sha256,original_sha256:item.source_sha256,
                    render_path:nil,render_sha256:nil,oriented_size:dimensions,source_orientation:orientation,frame:primary,
                    evidence:nil,labels:[],ocr:nil,task_calls:[:],task_revisions:[:],transparency:transparency)
            }
            stage="normalization"
            let options:[CFString:Any]=[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:max(w,h),kCGImageSourceShouldCacheImmediately:true]
            guard let decoded=CGImageSourceCreateThumbnailAtIndex(source,primary,options as CFDictionary),
                  [decoded.width,decoded.height]==dimensions else { throw NativeError("image_decode_unavailable") }
            let full=try srgb(decoded)
            let target=destination.appendingPathComponent(item.image_id+".png")
            guard !FileManager.default.fileExists(atPath:target.path),
                  let encoder=CGImageDestinationCreateWithURL(target as CFURL,"public.png" as CFString,1,nil) else { throw NativeError("normalized_output_unavailable") }
            CGImageDestinationAddImage(encoder,full,[kCGImagePropertyOrientation:1] as CFDictionary)
            guard CGImageDestinationFinalize(encoder) else { throw NativeError("normalized_png_write_failed") }
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:target.path)
            let renderSHA=sha(try Data(contentsOf:target))
            let scale=min(1.0,1024.0/Double(max(full.width,full.height)))
            let analysis=try srgb(full,width:max(1,Int((Double(full.width)*scale).rounded())),height:max(1,Int((Double(full.height)*scale).rounded())))
            let handler=VNImageRequestHandler(cgImage:analysis,orientation:.up,options:[:])
            let faceRequest=VNDetectFaceRectanglesRequest();faceRequest.revision=VNDetectFaceRectanglesRequestRevision3
            stage="vision_faces"
            print("\(item.image_id): Apple Vision analysing (first initialization can take about one minute)")
            fflush(stdout)
            try handler.perform([faceRequest])
            guard let faceResults=faceRequest.results else { throw NativeError("vision_faces_result_missing") }
            let faceAudit=try auditedBoxes(faceResults.map { $0.boundingBox })
            let faces=faceAudit.map { $0.normalized_top_left }
            let animalRequest=VNRecognizeAnimalsRequest()
            stage="vision_animals";try handler.perform([animalRequest])
            guard let animalResults=animalRequest.results else { throw NativeError("vision_animals_result_missing") }
            let animalAudit=try auditedBoxes(animalResults.filter { ($0.labels.first?.confidence ?? 0)>=0.3 }.map { $0.boundingBox })
            let animals=animalAudit.map { $0.normalized_top_left }
            let attentionRequest=VNGenerateAttentionBasedSaliencyImageRequest()
            stage="vision_attention";try handler.perform([attentionRequest])
            guard let attentionResults=attentionRequest.results else { throw NativeError("vision_attention_result_missing") }
            let attentionAudit=try auditedBoxes(attentionResults.flatMap { $0.salientObjects ?? [] }.filter { $0.confidence>=0.1 }.map { $0.boundingBox })
            let attention=attentionAudit.map { $0.normalized_top_left }
            let classifyRequest=VNClassifyImageRequest()
            stage="vision_classification";try handler.perform([classifyRequest])
            guard let classifyResults=classifyRequest.results else { throw NativeError("vision_classification_result_missing") }
            let labels=classifyResults.prefix(20).map { Label(identifier:$0.identifier,confidence:Double($0.confidence)) }
            let textRequest=VNRecognizeTextRequest();textRequest.recognitionLevel = .accurate
            textRequest.recognitionLanguages=["zh-Hans","en-US"];textRequest.usesLanguageCorrection=true;textRequest.minimumTextHeight=0.003
            stage="vision_ocr";try handler.perform([textRequest])
            guard let texts=textRequest.results else { throw NativeError("vision_ocr_result_missing") }
            var strings:[String]=[];var uncertain=false
            for observation in texts {
                guard let top=observation.topCandidates(1).first else { uncertain=true;continue }
                strings.append(top.string.precomposedStringWithCompatibilityMapping)
                if top.confidence<0.30 { uncertain=true }
            }
            let text=strings.joined(separator:"\n");let range=NSRange(text.startIndex..<text.endIndex,in:text)
            var codes=ocrRules.compactMap { $0.1.firstMatch(in:text,range:range)==nil ? nil : $0.0 }
            let riskFound = !codes.isEmpty
            if uncertain { codes.append("OCR_LOW_CONFIDENCE_OR_MISSING_CANDIDATE") }
            let ocr=OCR(status:riskFound ? "needs_review" : uncertain ? "unknown" : "clear",text_block_count:texts.count,risk_codes:codes.sorted())
            let evidence=Evidence(status:"known",render_sha256:renderSHA,coordinate_basis:"exif_oriented_normalized_top_left",
                faces:faces,animals:animals,attention:attention,faces_status:faces.isEmpty ? "none" : "detected",
                animals_status:animals.isEmpty ? "none" : "detected",attention_status:attention.isEmpty ? "none" : "detected",
                box_normalization:["faces":faceAudit,"animals":animalAudit,"attention":attentionAudit],
                clipped_box_count:(faceAudit+animalAudit+attentionAudit).filter { $0.clipped_to_image }.count)
            let calls=["VNDetectFaceRectanglesRequest":1,"VNRecognizeAnimalsRequest":1,"VNGenerateAttentionBasedSaliencyImageRequest":1,
                "VNClassifyImageRequest":1,"VNRecognizeTextRequest":1]
            let revisions=["VNDetectFaceRectanglesRequest":faceRequest.revision,"VNRecognizeAnimalsRequest":animalRequest.revision,
                "VNGenerateAttentionBasedSaliencyImageRequest":attentionRequest.revision,"VNClassifyImageRequest":classifyRequest.revision,"VNRecognizeTextRequest":textRequest.revision]
            return Record(image_id:item.image_id,status:"ok",error_category:nil,source_path:sourceURL.path,source_sha256:item.source_sha256,original_sha256:item.source_sha256,
                render_path:target.path,render_sha256:renderSHA,oriented_size:dimensions,source_orientation:orientation,frame:primary,evidence:evidence,labels:labels,ocr:ocr,task_calls:calls,task_revisions:revisions,transparency:transparency)
        }
        records.append(record);for (name,count) in record.task_calls { allCalls[name,default:0]+=count }
        print("\(item.image_id): \(record.status); \(records.count)/\(manifest.items.count)")
        fflush(stdout)
    }
    let report=Report(schema_version:1,status:"complete",model:"Apple Vision (on-device)",generated_at:ISO8601DateFormatter().string(from:Date()),
        manifest_sha256:sha(data),network_requests:0,paid_model_calls:0,analysis_max_edge:1024,fresh_run:true,
        os_version:ProcessInfo.processInfo.operatingSystemVersionString,
        limitations:["OCR risk codes are local screening, not comprehensive privacy proof.","No detection is not proof a subject is absent; saliency is a model estimate.",
            "Animals request recognizes supported companion animals, not every species.","Classification labels are estimates, not identities or guaranteed admission.",
            "Normalized PNG is lossless after ImageIO/sRGB conversion, not lossless wide-gamut camera preservation.",
            "Out-of-image Vision boxes are intersected with the observed image; raw coordinates and clipping evidence are retained, not extrapolated."],
        items:records,task_calls:allCalls,clipped_box_count:records.reduce(0) { $0+($1.evidence?.clipped_box_count ?? 0) })
    try writeJSON(report,to:output)
} catch {
    let category=(error as? NativeError)?.category ?? (stage.hasPrefix("vision_") ? "apple_vision_request_failed" : "native_resource_or_io_failed")
    let failure:[String:Any]=["schema_version":1,"status":"failed","error_category":category,"stage":stage,"image_id":currentID,
        "completed_items":records.count,"network_requests":0,"paid_model_calls":0,"automatic_retry":false]
    if !FileManager.default.fileExists(atPath:output.path),let bytes=try? JSONSerialization.data(withJSONObject:failure,options:[.prettyPrinted,.sortedKeys]) {
        try? bytes.write(to:output,options:.atomic)
    }
    fputs("\(category); stage=\(stage); image_id=\(currentID)\n",stderr);exit(1)
}
