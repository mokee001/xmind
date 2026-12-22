import Foundation
import CoreGraphics
import CoreVideo
import Vision

struct Prediction: Codable {
    var tag: String
    var confidence: Double
}
struct Observation: Codable {
    let labels: [Prediction]
    let people, faces, pets: [CGRect]
    let food, person, animal, landscape, privacy, textArea: Double
    var count: Int { max(people.count,faces.count) }
    var focus: CGRect? {
        let boxes = !faces.isEmpty ? faces : (!people.isEmpty ? people : pets)
        return boxes.reduce(nil as CGRect?) { box, r in box?.union(r) ?? r }
    }
}
struct VisionFailure: Error {
    let stage, source, model, reason: String
}
final class VisionLog {
    private let file: FileHandle
    private(set) var calls=[String:Int]()
    private(set) var failed=0
    init(_ folder: URL) throws {
        let path=folder.appendingPathComponent("vision.jsonl")
        try Data().write(to:path,options:.withoutOverwriting)
        file = try FileHandle(forWritingTo:path)
    }
    deinit { try? file.close() }
    func record(_ stage:String,_ source:String,_ model:String,_ state:String,_ detail:String) throws {
        let event = ["time":timestamp(), "stage":stage, "source":source, "request":model,
                     "status":state, "detail":detail]
        try file.write(contentsOf: JSONSerialization.data(withJSONObject:event,options:.sortedKeys) + Data([10]))
        if state == "ok" { calls[stage+"/"+model,default:0] += 1 }
        if state == "error" { failed += 1 }
    }
}

private func cpuBuffer(_ image:CGImage, gray:Bool = false) throws -> CVPixelBuffer {
    let n=299
    var pix:CVPixelBuffer?
    let status=CVPixelBufferCreate(nil,n,n,gray ? kCVPixelFormatType_OneComponent8 : kCVPixelFormatType_32BGRA,
        [kCVPixelBufferCGImageCompatibilityKey:true,kCVPixelBufferCGBitmapContextCompatibilityKey:true] as CFDictionary,&pix)
    guard status == kCVReturnSuccess, let buf=pix, CVPixelBufferLockBaseAddress(buf,[]) == kCVReturnSuccess
        else { try fail("vision_buffer_failed_\(status)") }
    defer { CVPixelBufferUnlockBaseAddress(buf,[]) }
    guard let address=CVPixelBufferGetBaseAddress(buf),
          let ctx=CGContext(data:address,width:n,height:n,bitsPerComponent:8,
                 bytesPerRow:CVPixelBufferGetBytesPerRow(buf),space:gray ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name:CGColorSpace.sRGB)!,
                 bitmapInfo:gray ? CGImageAlphaInfo.none.rawValue : (CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue))
          else { try fail("vision_bitmap_failed") }
    ctx.interpolationQuality = .high
    ctx.draw(image,in:CGRect(x:0,y:0,width:n,height:n))
    return buf
}

func analyze(_ image:CGImage, log:VisionLog, source:String, stage:String, policy:Policy) throws -> Observation {
    let buf=try cpuBuffer(image)
    let handler=VNImageRequestHandler(cvPixelBuffer:buf,options:[:])
    let classify=VNClassifyImageRequest(), human=VNDetectHumanRectanglesRequest()
    let faces=VNDetectFaceRectanglesRequest(), pets=VNRecognizeAnimalsRequest()
    let text=VNDetectTextRectanglesRequest()
    let requests:[VNRequest] = [classify,human,faces,pets,text]
    for (request,rev) in zip(requests,[1,2,2,2,1]) {
        let name=String(describing:type(of:request)) + ".r\(rev)"
        try log.record(stage,source,name,"started","")
        do {
            guard type(of:request).supportedRevisions.contains(rev) else { try fail("unsupported_revision") }
            request.revision=rev
            request.usesCPUOnly=true
            if let body=request as? VNDetectHumanRectanglesRequest { body.upperBodyOnly=false }
            if request === text {
                let gray=try cpuBuffer(image,gray:true)
                try VNImageRequestHandler(cvPixelBuffer:gray,options:[:]).perform([request])
            } else { try handler.perform([request]) }
            guard let results=request.results, request !== classify || !results.isEmpty else { try fail("no_model_output") }
            try log.record(stage,source,name,"ok","results=\(results.count)")
        } catch {
            let e=error as NSError
            let reason=(error as? PipelineFailure)?.code ?? "\(e.domain)/\(e.code) \(e.localizedDescription)"
            try log.record(stage,source,name,"error",reason)
            throw VisionFailure(stage:stage,source:source,model:name,reason:reason)
        }
    }
    let labels=(classify.results ?? []).filter{$0.confidence >= 0.035}.map {
        Prediction(tag:$0.identifier.lowercased(),confidence:Double($0.confidence))
    }.sorted{ $0.confidence > $1.confidence }
    func confidence(_ keys:Set<String>)->Double {
        labels.first{keys.contains($0.tag)}?.confidence ?? 0
    }
    func boxes(_ observations:[VNDetectedObjectObservation],_ threshold:Double)->[CGRect] {
        let rect=CGRect(x:0,y:0,width:1,height:1)
        return observations.filter{Double($0.confidence)>=threshold}.compactMap {
            let b=$0.boundingBox
            let r=CGRect(x:b.minX,y:1-b.maxY,width:b.width,height:b.height).intersection(rect)
            return r.isEmpty || r.width*r.height<0.001 ? nil:r
        }
    }
    return Observation(labels:Array(labels.prefix(10)),people:boxes(human.results ?? [], policy.personConfidence),
        faces:boxes(faces.results ?? [],0.3),pets:boxes(pets.results ?? [],0.28),
        food:confidence(["food","dish","meal","dessert","burger","hamburger","pastry","sandwich","cake","pizza","breakfast","lunch","dinner","beverage","drink","coffee","baked_goods","fruit","sushi","bread","ice_cream"]),
        person:confidence(["people","person","portrait","adult","child","selfie","baby","man","woman"]),
        animal:confidence(["animal","dog","cat","pet","bird","mammal","fish","insect","wildlife","reptile"]),
        landscape:confidence(["landscape","sky","grass","forest","scenery","mountain","sea","ocean","nature","sunset","cloud","horizon","architecture","beach","field"]),
        privacy:confidence(["screenshot","document","receipt","license_plate","passport","id_card","identity_card","credit_card","medical_record","text_document","screen_capture","pornography","nudity","gore","x_ray"]),
        textArea:(text.results ?? []).reduce(0){$0 + Double($1.boundingBox.width * $1.boundingBox.height)})
}
