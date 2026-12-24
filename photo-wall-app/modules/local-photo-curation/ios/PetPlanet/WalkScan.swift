// Local heuristic gate. No original paths, OCR strings or barcode payloads leave this process.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Vision

@available(iOS 17, macOS 14, *)
extension PetPlanetTemplate.Scan {
    private struct Input: Decodable {
        let id, path: String
    }

    private struct Record: Encodable {
        let id: String
        var file = ""
        var w = 0, h = 0
        var labels: [String] = []
        var faces: [[Int]] = []
        var ok = false, backgroundOK = false
        var reason: String?
        var admission="pending"
        var themes=["daily"]
        var quality:[Double]=[]
        var originalScore:Double?
        var people=false

        func rejected(_ reason: String) -> Record {
            var copy = self
            copy.reason = reason
            copy.themes=[]
            if !["unreadable","decode_failed","vision_failed","vision_incomplete","invalid_face_box","encode_failed"].contains(reason) {copy.admission="excluded"}
            return copy
        }
    }

    private static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    // Vision uses bottom-left coordinates, whereas scan.json uses top-left coordinates.
    // Use the same padded, outward-rounded exclusion boxes for masking and downstream cropping.
    private static func exclusionBox(_ face: CGRect) -> [Int]? {
        let padded = face.insetBy(dx: -max(0.009, face.width * 0.32),
                                  dy: -max(0.009, face.height * 0.42)).intersection(unit)
        guard !padded.isEmpty else { return nil }
        return [Int(floor(padded.minX * 1000)), Int(floor((1 - padded.maxY) * 1000)),
                Int(ceil(padded.maxX * 1000)), Int(ceil((1 - padded.minY) * 1000))]
            .map { min(1000, max(0, $0)) }
    }

    private static let privateLabels: Set<String> = [
        "document", "receipt", "ticket", "invoice", "passport", "id_card", "identity_card",
        "credit_card", "license_plate", "business_card", "banknote", "medical_record",
        "text_document", "screenshot", "screen_capture", "qr_code", "barcode", "x_ray",
        "pornography", "nudity", "violence", "surveillance_camera", "surveillance", "bloodshed"
    ]
    private static let portraitLabels: Set<String> = ["person", "people", "portrait", "selfie", "adult", "child", "baby"]

    // Conservative input rejection, not a guarantee of anonymity.
    private static func risk(_ url: URL, record: Record, type: String, classes: [VNClassificationObservation],
              codes: [VNBarcodeObservation], lines: [VNRecognizedTextObservation]) -> String? {
        if !codes.isEmpty { return "barcode" }
        let name = url.lastPathComponent.lowercased()
        if name.range(of: #"screen[ _-]?(shot|capture)|截屏|截图|截圖|屏幕快照|螢幕快照"#,
                      options: .regularExpression) != nil { return "screenshot" }
        let ratio = Double(max(record.w, record.h)) / Double(min(record.w, record.h))
        if classes.contains(where: { $0.confidence > 0.08 && privateLabels.contains($0.identifier.lowercased()) }) {
            return "sensitive_class"
        }
        let textArea = lines.reduce(CGFloat.zero) { $0 + $1.boundingBox.width * $1.boundingBox.height }
        if lines.count >= 10 || textArea > 0.14 || (ratio > 1.85 && lines.count >= 4) { return "text_heavy" }
        let strings = lines.compactMap { $0.topCandidates(1).first?.string }
        let text = strings.joined(separator: "\n").lowercased().folding(options: .widthInsensitive, locale: nil)
        let compact = text.filter { !$0.isWhitespace }
        let patterns = [
            #"身份证|身份證|护照|護照|驾驶证|駕駛證|证件|證件|住址|出生日期|签发机关|姓名|有效期限|通行证|社会保障"#,
            #"发票|發票|收据|收據|收银|收款|车票|登机|登機|航班号|报销|订单|訂單|快递|运单|实付|交易|票号|票價|票价|合计|付款|支付|银行卡|信用卡|账单|账号|验证码|密码|二维码|條碼|条形码"#,
            #"病历|病歷|病人|患者|诊断|处方|门诊|住院|检验报告|检查报告|医保|手机号|联系电话|收件人"#,
            #"passport|idcard|identitycard|nationalid|driver.?s?licen[sc]e|dateofbirth|boardingpass|receipt|invoice|ticketno|creditcard|accountnumber|password|passcode|medicalrecord"#,
            #"\d(?:[-.()（）]?\d){9,}|[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}"#
        ]
        if patterns.contains(where: { compact.range(of: $0, options: .regularExpression) != nil }) {
            return "sensitive_text"
        }
        return nil
    }

    // ImageIO encodes a new bitmap, never the original source. Discard even the encoder's
    // APP/COM segments (e.g. ICC profile, EXIF and JFIF) before the first JPEG scan.
    private static func strippedJPEG(_ image: CGImage) -> Data? {
        let bytes = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        let data = bytes as Data
        guard data.starts(with: [0xFF, 0xD8]) else { return nil }
        var out = Data(data.prefix(2)), index = 2
        while index + 4 <= data.count {
            guard data[index] == 0xFF else { return nil }
            let marker = data[index + 1]
            if marker == 0xDA {
                out.append(data[index...])
                return out
            }
            let length = Int(data[index + 2]) * 256 + Int(data[index + 3])
            let next = index + 2 + length
            guard length >= 2, next <= data.count else { return nil }
            if !(0xE0...0xEF).contains(marker) && marker != 0xFE { out.append(data[index..<next]) }
            index = next
        }
        return nil
    }

    private static func preview(_ input: CGImage, masks: [[Int]]) -> Data? {
        let factor = min(1.0, 576 / Double(max(input.width, input.height)))
        let w = max(1, Int((Double(input.width) * factor).rounded()))
        let h = max(1, Int((Double(input.height) * factor).rounded()))
        guard let color = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: color, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(input, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(red: 0.34, green: 0.34, blue: 0.34, alpha: 1)
        for b in masks {
            let rect = CGRect(x: b[0], y: 1000 - b[3], width: b[2] - b[0], height: b[3] - b[1])
            ctx.fill(rect.applying(CGAffineTransform(scaleX: CGFloat(w)/1000, y: CGFloat(h)/1000)).integral)
        }
        return ctx.makeImage().flatMap(strippedJPEG)
    }

    private static func scan(_ input: Input, into folder: URL) throws -> Record {
        var result = Record(id: input.id)
        let url = URL(fileURLWithPath: input.path)
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = props[kCGImagePropertyPixelHeight] as? Int, height > 0
        else { return result.rejected("unreadable") }
        let swap = (5...8).contains(props[kCGImagePropertyOrientation] as? Int ?? 1)
        (result.w, result.h) = swap ? (height, width) : (width, height)

        let decode = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: 1536] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, decode)
        else { return result.rejected("decode_failed") }
        let classify = VNClassifyImageRequest(), faces = VNDetectFaceRectanglesRequest()
        let people = VNDetectHumanRectanglesRequest(), codes = VNDetectBarcodesRequest()
        people.upperBodyOnly = false
        let ocr = VNRecognizeTextRequest()
        ocr.recognitionLevel = .accurate
        ocr.recognitionLanguages = ["zh-Hans", "en-US"]
        ocr.usesLanguageCorrection = false
        ocr.minimumTextHeight = 0.006
        try VNImageRequestHandler(cgImage: image).auditedPerform([classify, faces, people, codes, ocr])
        guard let predictions = classify.results, !predictions.isEmpty, let found = faces.results,
              let humans = people.results, let barcodes = codes.results, let lines = ocr.results
        else { try VisionAudit.missing("Incomplete scan response from Vision") }
        result.labels = predictions.filter { $0.confidence >= 0.025 }
            .sorted { $0.confidence > $1.confidence }.prefix(10).map { $0.identifier.lowercased() }
        result.faces = found.compactMap { exclusionBox($0.boundingBox) }
        guard result.faces.count == found.count else { return result.rejected("invalid_face_box") }
        if let reason = risk(url, record: result, type: CGImageSourceGetType(source) as String? ?? "",
                             classes: predictions, codes: barcodes, lines: lines) {
            return result.rejected(reason)
        }
        let personArea = humans.reduce(CGFloat.zero) { $0 + $1.boundingBox.width * $1.boundingBox.height }
        let portrait = predictions.contains { $0.confidence >= 0.45 && portraitLabels.contains($0.identifier.lowercased()) }
        result.people = portrait || !found.isEmpty || personArea>0.06
        let tags=Set(result.labels)
        if result.people {result.themes.append("people")}
        for (theme,group) in [
            ("pets",["cat","dog","puppy","kitten","canine","feline","pet","hamster","parrot","goldfish"]),
            ("nature",["animal","sky","ocean","beach","sea","field","cloud","scenery","garden","flower","nature","plant","tree","water","mountain","park","forest","fruit","landscape","river","lake","cloudy","sunset","horizon","grass"]),
            ("food",["food","meal","dish","dining","dessert","beverage","lunch","dinner","cake","bakery","cuisine"]),
            ("objects",["toy","vehicle","bag","bottle","product","furniture","bowl","plate","cup","tableware","clothing","container","car","packaging","ornament","sculpture","decoration","lamp","hat"])
        ] where !tags.isDisjoint(with:group) {result.themes.append(theme)}
        let sm=Canvas(image,164,164)
        var edges=0.0, clipped=0.0, margin=0.0, chroma=0.0
        for y in 1..<163 { for x in 1..<163 {
            let p=sm.at(x,y),l=lum(p)
            let d=Double(abs(l-lum(sm.at(x+1,y)))+abs(l-lum(sm.at(x,y+1))))
            let high=max(p.x,p.y,p.z), low=min(p.x,p.y,p.z)
            if l<0.017 || l>0.985 {clipped+=1}
            if high>=0.99 && low<=0.03 {chroma+=1}
            if x<14 || x>149 || y<14 || y>149 {margin+=d}
            edges+=d
        }}
        let n=Double(162*162)
        if (clipped/n>0.98 && edges/n<0.002) || min(width,height)<80 {return result.rejected("extreme_quality")}
        func unit(_ x:Double)->Double {max(0,min(1,x))}
        let a=unit(edges/n*11)*0.70+unit(Double(min(width,height))/1200)*0.30
        let b=unit(1-1.75*clipped/n)
        let c=unit(1-margin/max(1,edges))*0.65+unit(Double(min(width,height))/1100)*0.35
        let d=unit(1-3*chroma/n)
        result.quality=[a,b,c,d].map{($0*4*100).rounded()/100}
        result.originalScore=(0.35*a+0.25*b+0.25*c+0.15*d)*4
        guard let data = preview(image, masks: result.faces) else { return result.rejected("encode_failed") }
        result.file = input.id + ".jpg"
        try data.write(to: folder.appendingPathComponent(result.file), options: .atomic)
        result.ok = true
        result.admission="pass"
        result.backgroundOK = found.isEmpty && personArea < 0.12 && !portrait
        return result
    }

    static func run(manifest: URL, folder: URL, progress: (Int, Int) -> Void = { _, _ in }) throws {
        defer { VisionAudit.finish() }
        let data = try Data(contentsOf: manifest)
        let inputs = try JSONDecoder().decode([Input].self, from: data)
        guard Set(inputs.map { $0.id.lowercased() }).count == inputs.count,
              inputs.allSatisfy({ $0.id.range(of: #"^[A-Za-z0-9_-]{1,96}$"#, options: .regularExpression) != nil
                                && $0.path.hasPrefix("/") }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var records: [Record] = []
        for input in inputs {
            VisionAudit.subject = input.id
            let record = try autoreleasepool { try scan(input, into: folder) }
            records.append(record)
            progress(records.count, inputs.count)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(records).write(to: folder.appendingPathComponent("scan.json"), options: .atomic)
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String:Any]] else { throw CocoaError(.fileReadCorruptFile) }
        let filtered=zip(rows,records).compactMap{row,record in record.ok ? row:nil}
        try JSONSerialization.data(withJSONObject:filtered,options:.sortedKeys).write(to:folder.deletingLastPathComponent().appendingPathComponent("admitted.json"),options:.atomic)
        if !records.isEmpty && records.allSatisfy({ $0.admission == "pending" }) {
            throw CocoaError(.fileReadCorruptFile)
        }
    }
}
