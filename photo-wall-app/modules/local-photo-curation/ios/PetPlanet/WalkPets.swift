// A single in-process worker runs discovery, extraction and optional held-pet refinement.
// Vision and ImageIO only. Coordinates in this file use a top-left origin.
import Foundation
import CoreImage
import ImageIO
import Vision

@available(iOS 17, macOS 14, *)
private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
    var center: CGPoint { CGPoint(x: midX, y: midY) }
    var xywh: [CGFloat] { [minX, minY, width, height] }
    func padded(_ ratio: CGFloat) -> CGRect {
        let pad = ratio * max(width, height)
        return insetBy(dx: -pad, dy: -pad)
    }
    func overlap(_ other: CGRect) -> CGFloat {
        let common = intersection(other).area
        return common / max(1, area + other.area - common)
    }
    // Project lower-left Vision coordinates into an upright source region.
    func mapPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: minX + p.x * width, y: maxY - p.y * height)
    }
    func mapBox(_ b: CGRect) -> CGRect {
        CGRect(x: minX + b.minX * width, y: maxY - b.maxY * height,
               width: b.width * width, height: b.height * height)
    }
    func normalized(_ p: CGPoint) -> [CGFloat] {
        [min(1, max(0, (p.x - minX) / width)), min(1, max(0, (p.y - minY) / height))]
    }
}

@available(iOS 17, macOS 14, *)
extension PetPlanetTemplate.Pets {
    private struct Source: Decodable {
        let id: String
        let path: String
        // An optional assignment to a specific candidate on a multi-pet source.
        let petBox: [CGFloat]?
        let petSpecies: String?
    }
    private typealias Record = [String: Any]
    private static let ci = CIContext(options: [.cacheIntermediates: false])
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private enum Failure: Error { case usage, duplicateOrUnsafeID, decode, render, visionUnavailable }
    private enum Mode: String { case discover, pets, refine }

    private struct Joint {
        let key: String
        let p: CGPoint
        var isHead: Bool { key.contains("eye") || key.contains("nose") || key.contains("ear") }
        var isFace: Bool { key.contains("eye") || key.contains("nose") }
        var isRear: Bool { key.contains("back") || key.contains("tail") || key.contains("hind") }
        var isPaw: Bool { key.contains("paw") }
    }
    private struct Pose {
        let points: [Joint]
        let bounds: CGRect
        let face: CGPoint
        init?(_ pts: [Joint]) {
            let eyes = pts.filter(\.isFace)
            let head = eyes.isEmpty ? pts.filter(\.isHead) : eyes
            guard !head.isEmpty, pts.count >= 5 else { return nil }
            points = pts
            bounds = pts.reduce(CGRect.null) { $0.union(CGRect(origin: $1.p, size: CGSize(width: 1, height: 1))) }
            face = CGPoint(x: head.map(\.p.x).reduce(0,+) / CGFloat(head.count),
                           y: head.map(\.p.y).reduce(0,+) / CGFloat(head.count))
        }
        var viable: Bool {
            if points.count>=13 && points.filter(\.isHead).count>=2 && points.contains(where:\.isRear) {return true}
            return points.count >= 10 && points.contains(where: \.isFace) && points.contains(where: \.isRear)
                && (points.contains(where: \.isPaw) || points.count>=16) && points.filter(\.isHead).count >= 2
        }
    }
    private struct Animal {
        let species: String
        let confidence: CGFloat
        let box: CGRect
        func fits(_ pose: Pose) -> Bool {
            box.padded(0.25).contains(pose.face) || box.overlap(pose.bounds) > 0.4
        }
    }
    private struct Scan {
        var animals: [Animal] = []
        var poses: [Pose] = []
        var faces: [CGRect] = []


        // Vision rotates/mirrors the view but the original and the alpha bitmap stay
        // upright. Return coordinates in the original photo's top-left convention.
        init(_ image: CGImage, in region: CGRect, local: Bool,
             orientation: CGImagePropertyOrientation = .up) throws {
            func restore(_ p:CGPoint)->CGPoint {
                let x=p.x, y=1-p.y
                let uv:(CGFloat,CGFloat)
                switch orientation {
                case .upMirrored: uv=(1-x,y)
                case .left: uv=(1-y,x)
                case .right: uv=(y,1-x)
                case .down: uv=(1-x,1-y)
                case .rightMirrored: uv=(1-y,1-x)
                case .leftMirrored: uv=(y,x)
                case .downMirrored: uv=(x,1-y)
                default: uv=(x,y)
                }
                return CGPoint(x:region.minX+uv.0*region.width, y:region.minY+uv.1*region.height)
            }
            func restoreBox(_ b:CGRect)->CGRect {
                let p=restore(b.origin), q=restore(CGPoint(x:b.maxX,y:b.maxY))
                return CGRect(x:min(p.x,q.x),y:min(p.y,q.y),width:abs(p.x-q.x),height:abs(p.y-q.y)).intersection(region)
            }
            let animalsRequest = VNRecognizeAnimalsRequest()
            let poseRequest = VNDetectAnimalBodyPoseRequest()
            let faceRequest = VNDetectFaceRectanglesRequest()
            var requests: [VNRequest] = [animalsRequest, poseRequest]
            if local { requests.append(faceRequest) }
            try VNImageRequestHandler(cgImage: image, orientation: orientation).auditedPerform(requests)
            for detection in animalsRequest.results ?? [] {
                guard let label = detection.labels.first else { continue }
                animals.append(Animal(species: label.identifier, confidence: CGFloat(label.confidence),
                                      box: restoreBox(detection.boundingBox)))
            }
            for observation in poseRequest.results ?? [] {
                let joints = try VisionAudit.read("animalPoints") { try observation.recognizedPoints(.all) }.compactMap { key, value -> Joint? in
                    guard value.confidence >= 0.05 else { return nil }
                    return Joint(key: key.rawValue.rawValue.lowercased(), p: restore(value.location))
                }
                if let pose = Pose(joints) { poses.append(pose) }
            }
            if local { faces = (faceRequest.results ?? []).map { restoreBox($0.boundingBox) } }
        }
    }

    // Decode EXIF once. A cheap whole-photo thumbnail and overlapping tiles find pets
    // that would otherwise be tiny in a high resolution photograph.
    private static func scanPhoto(_ url: URL, frame: CGRect) throws -> [Scan] {
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 1920]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
        else { throw Failure.decode }
        var scans = [try Scan(thumb, in: frame, local: false)]
        let width = CGFloat(thumb.width), height = CGFloat(thumb.height)
        if max(width, height) >= 768 {
            for x in [0.0, 0.38] {
                for y in [0.0, 0.38] {
                    let box = CGRect(x: x * width, y: y * height, width: 0.62 * width, height: 0.62 * height)
                        .integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
                    guard let tile = thumb.cropping(to: box) else { continue }
                    let region = box.applying(CGAffineTransform(scaleX: frame.width / width, y: frame.height / height))
                    scans.append(try Scan(tile, in: region, local: false))
                }
            }
        }

        if !scans.contains(where: { $0.poses.contains(where:\.viable) }) {
            // Distinguish absence of a pose on the full frame from a missing animal.
            // Resample whole foreground subjects and smaller, overlapping windows.
            let picture=CGRect(x:0,y:0,width:width,height:height)
            let tr=CGAffineTransform(scaleX:frame.width/width,y:frame.height/height)
            let handler=VNImageRequestHandler(cgImage:thumb)
            let salient=VNGenerateObjectnessBasedSaliencyImageRequest()
            let attention=VNGenerateAttentionBasedSaliencyImageRequest()
            var regions=[CGRect]()
            func add(_ raw:CGRect) {
                let area=raw.integral.intersection(picture)
                guard area.area>picture.area*0.003, min(area.width,area.height)>55,
                      area.area<picture.area*0.96,
                      !regions.contains(where:{$0.overlap(area)>0.84}) else {return}
                regions.append(area)
            }
            try handler.auditedPerform([salient])
            var focused=(salient.results?.first?.salientObjects ?? []).map {picture.mapBox($0.boundingBox)}
            try handler.auditedPerform([attention])
            focused += (attention.results?.first?.salientObjects ?? []).map { picture.mapBox($0.boundingBox) }
            for focus in focused {add(focus.padded(0.15))}
            for focus in focused {add(focus.padded(0.5))}
            let side=min(width,height)*0.56
            for i in 0..<3 {for j in 0..<3 {
                let rect=CGRect(x:(width-side)*CGFloat(i)*0.5,y:(height-side)*CGFloat(j)*0.5,width:side,height:side)
                add(rect)
            }}
            var deeper=[CGRect]()
            for r in regions {
                guard let tile=thumb.cropping(to:r) else {continue}
                let scan = try autoreleasepool { try Scan(tile,in:r.applying(tr),local:false) }
                scans.append(scan)
                if !scan.poses.isEmpty || !scan.animals.isEmpty {
                    deeper.append(r)
                }
            }
            // Mirror the strongest object proposals even when the initial detector
            // missed the subject. A short list of rotated rechecks avoids an
            // unbounded tile search on ordinary landscapes.
            let first=regions.prefix(min(5,focused.count+1))
            var tested=[CGRect]()
            for r in Array(deeper.prefix(3))+first+[picture] {
                if tested.contains(where:{$0.overlap(r)>0.89}) {continue}
                tested.append(r)
                guard let tile=thumb.cropping(to:r) else {continue}
                for turn:CGImagePropertyOrientation in [.upMirrored,.left,.right,.leftMirrored,.rightMirrored] {
                    let check = try autoreleasepool { try Scan(tile,in:r.applying(tr),local:false,orientation:turn) }
                    scans.append(check)
                    if check.poses.contains(where:{$0.viable && $0.points.count>=21}) {break}
                }
                if scans.contains(where:{$0.poses.contains(where:{$0.viable && $0.points.count>=22})}) {break}
            }
        }
        return scans
    }

    // Rescue a weak multi-joint view before assuming a landscape is empty.
    // At this stage anatomy is only a proposal. Species, outline and pose
    // coverage are always checked on the original unrotated foreground.
    private static func rescan(_ image: CIImage, _ initial: [Scan]) throws -> [Scan] {
        let frame = image.extent
        var extra = [Scan](), tested = [CGRect]()
        func visit(_ candidate:CGRect, turns:[CGImagePropertyOrientation]) throws {
            let region = candidate.integral.intersection(frame)
            guard min(region.width,region.height) >= 116,
                  !tested.contains(where: {$0.overlap(region)>0.93}) else {return}
            tested.append(region)
            try autoreleasepool {
                let src = CGRect(x:region.minX,y:frame.height-region.maxY,width:region.width,height:region.height)
                guard let tile = ci.createCGImage(image,from:src,format:.RGBA8,colorSpace:sRGB) else{return}
                for turn in turns {
                    let pass = try autoreleasepool { try Scan(tile,in:region,local:false,orientation:turn) }
                    extra.append(pass)
                    if !pass.animals.isEmpty && pass.poses.contains(where:{$0.viable && $0.points.count >= 19}) {break}
                }
            }
        }
        let angles:[CGImagePropertyOrientation] = [.up,.upMirrored,.leftMirrored,.rightMirrored,.left,.right,.down]
        let short = min(frame.width,frame.height)
        let suspects = initial.flatMap(\.poses).sorted{$0.points.count > $1.points.count}
        for p in suspects.prefix(5) {
            for pad in [CGFloat(0.16),0.42,0.85] {try visit(p.bounds.padded(pad),turns:angles)}
        }
        if extra.contains(where:{$0.poses.contains(where:{$0.viable && $0.points.count>=19})}) {return extra}
        // Independent native-resolution tiles. A face hidden by overlapping
        // people in a thumbnail can resolve into animal joints in a closer view.
        for factor in [CGFloat(0.37),0.26] {
            let side = short*factor
            let cols = min(7,max(3,Int(ceil(frame.width/side*1.32))))
            let rows = min(7,max(3,Int(ceil(frame.height/side*1.32))))
            for j in 0..<rows { for i in 0..<cols {
                let x=(frame.width-side)*CGFloat(i)/CGFloat(cols-1)
                let y=(frame.height-side)*CGFloat(j)/CGFloat(rows-1)
                try visit(CGRect(x:x,y:y,width:side,height:side),turns:[.up])
            }}
            let found=extra.flatMap(\.poses).sorted{$0.points.count > $1.points.count}
            if found.first?.viable == true {break}
        }
        let proposed=extra.flatMap(\.poses).sorted{ $0.points.count > $1.points.count }
        for p in proposed.prefix(5) {
            for pad in [CGFloat(0.12),0.34,0.68] {try visit(p.bounds.padded(pad),turns:angles)}
        }
        let boxes=extra.flatMap(\.animals).sorted{$0.confidence>$1.confidence}
        for a in boxes.prefix(4) {try visit(a.box.padded(0.26),turns:angles)}
        return extra
    }

    private struct Seed {
        let box: CGRect
        let pose: Pose?
        let animal: Animal?
    }
    private static func seeds(_ scans: [Scan]) -> [Seed] {
        let labels = scans.flatMap(\.animals).sorted { $0.confidence > $1.confidence }
        var result = [Seed]()
        let poses = scans.flatMap(\.poses).sorted { $0.points.count > $1.points.count }
        for pose in poses {
            let animal = labels.first { $0.fits(pose) }
            guard animal != nil || pose.viable || pose.points.count>=6 else { continue }
            if result.contains(where: { seed in
                guard let prior = seed.pose else { return false }
                return prior.bounds.overlap(pose.bounds) > 0.5 ||
                    hypot(prior.face.x - pose.face.x, prior.face.y - pose.face.y) < 0.10 * max(prior.bounds.width, prior.bounds.height)
            }) { continue }
            let box = pose.bounds.union(animal?.box ?? .null)
            result.append(Seed(box: box, pose: pose, animal: animal))
        }
        for label in labels {
            if result.contains(where: { $0.pose.map(label.fits) ?? ($0.box.overlap(label.box) > 0.38) }) { continue }
            result.append(Seed(box: label.box, pose: nil, animal: label))
        }
        return result
    }

    // An objectness window and a viable pose are only hypotheses. They may supply
    // scale and orientation, but never species evidence.
    private struct SpeciesVote {
        let cat, dog, wildlife:Float
        let wildlifeLabel:String
        let depiction, pattern, garment: Float
        let depictionLabel:String
        func value(_ species:String)->Float { species=="Cat" ? cat : dog }
        func other(_ species:String)->Float { species=="Cat" ? dog : cat }
        var excludes:Bool {wildlife >= 0.15 && wildlife > max(cat,dog)}
        func record(discovering: Bool = false) -> Record {
            if discovering {
                return ["cat":cat, "dog":dog,"nonpet":wildlife,"nonpetLabel":wildlifeLabel]
            }
            return ["cat":cat, "dog":dog,"nonpet":wildlife,"nonpetLabel":wildlifeLabel,
                    "depiction":depiction,"depictionLabel":depictionLabel,"pattern":pattern,"garment":garment]
        }
        init(_ image:CGImage) throws {
            let request=VNClassifyImageRequest()
            try VNImageRequestHandler(cgImage:image).auditedPerform([request])
            guard let results=request.results,!results.isEmpty else { throw Failure.visionUnavailable }
            var c:Float=0,d:Float=0,w:Float=0,reason=""
            var artificial:Float=0,print:Float=0,fabric:Float=0,depictedBy=""
            for label in results where label.confidence>0.025 {
                let key=label.identifier.lowercased().replacingOccurrences(of:" ",with:"_")
                switch key {
                case "artwork","sculpture","doll","figurine","plush_toy","toy","toy_animal","stuffed_animal",
                     "teddy_bear","statue","taxidermy","mannequin","plastic_figure","puppet","carving","cartoon",
                     "illustration","animation","drawing","sketch","painting","poster","graffiti","sticker",
                     "projector","projection","screen","computer_screen","screenshot","monitor","television",
                     "tv_screen","projection_screen","comic","mural","photograph_of_photograph":
                    if label.confidence>artificial {artificial=label.confidence;depictedBy=key}
                case "graphic_design","print","art","pattern","text","logo","embroidery","design","decoration",
                     "graphic","sign","label","fabric_print","graphic_art","drawing_art":
                    print=max(print,label.confidence)
                case "clothing","clothes","t_shirt","shirt","sweatshirt","tshirt","textile","jacket","apparel":
                    fabric=max(fabric,label.confidence)
                default:break
                }
                switch key {
                case "cat","kitten","adult_cat","house_cat","domestic_cat","kitty": c=max(c,label.confidence)
                case "dog","puppy","adult_dog","domestic_dog": d=max(d,label.confidence)
                case "deer","buck","elk","antelope","reindeer","moose","stag","fawn","cervid","zebra",
                     "horse","donkey","goat","cow","cattle","pony","sheep","camel","giraffe","lion",
                     "tiger","leopard","wolf","fox","rabbit","panda","bear","llama","alpaca","gazelle",
                     "raccoon","monkey","statue","plush_toy","stuffed_animal","figurine","taxidermy":
                    if label.confidence>w {w=label.confidence;reason=key}
                default: break
                }
            }
            cat=c;dog=d;wildlife=w;wildlifeLabel=reason
            depiction=artificial;depictionLabel=depictedBy;pattern=print;garment=fabric
        }
    }
    private static func approximatePose(_ p:Pose) -> String {
        let ps=p.points.filter(\.isPaw), front=ps.filter{$0.key.contains("front")}
        let low=ps.filter{p.bounds.normalized($0.p)[1] >= 0.68}.count
        let ratio=p.bounds.width / max(p.bounds.height,1)
        if low>=3 && !front.isEmpty && ps.contains(where:\.isRear) && ratio<1.90 {return "stand"}
        if ratio>1.60 && p.bounds.normalized(p.face)[1]>0.30 {return "lie"}
        if !front.isEmpty && !ps.contains(where:\.isRear) && p.bounds.normalized(p.face)[1]>0.43 {return "lean"}
        return "sit"
    }
    private struct Candidate {
        // Discovery only consumes the evidence. A CGImage crop would retain
        // its full-resolution parent until all proposals have been sorted.
        let image: CGImage?
        let box: CGRect
        let score: CGFloat
        let species: String
        let face: [CGFloat]
        let base: [CGFloat]
        let poseCount: Int
        let evidence: Record
    }


    // Preserve the complete area between joints, not isolated circles around
    // each one. This only prevents subtraction from an existing foreground.
    private static func silhouetteCore(_ pose:Pose,_ region:CGRect,_ margin:CGFloat) -> [UInt8] {
        var points:[CGPoint]=pose.points.map { joint in
            CGPoint(x:joint.p.x-region.minX,y:joint.p.y-region.minY)
        }
        points.sort { (a:CGPoint,b:CGPoint) -> Bool in
            if a.x==b.x {return a.y<b.y}
            return a.x<b.x
        }
        func half(_ pts:[CGPoint]) -> [CGPoint] {
            var path=[CGPoint]()
            for p in pts {
                while path.count>1 {
                    let a=path[path.count-2], b=path[path.count-1]
                    if (b.x-a.x)*(p.y-a.y) > (b.y-a.y)*(p.x-a.x) {break}
                    path.removeLast()
                }
                path.append(p)
            }
            return Array(path.dropLast())
        }
        let path=half(points)+half(Array(points.reversed()))
        let w=Int(region.width), h=Int(region.height)
        var core=[UInt8](repeating:0,count:w*h)
        core.withUnsafeMutableBytes { bytes in
            guard let c=CGContext(data:bytes.baseAddress,width:w,height:h,bitsPerComponent:8,
                                   bytesPerRow:w,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) else {return}
            c.translateBy(x:0,y:CGFloat(h));c.scaleBy(x:1,y:-1)
            c.setFillColor(gray:1,alpha:1);c.setStrokeColor(gray:1,alpha:1)
            c.setLineJoin(.round)
            c.setLineWidth(2*margin*max(pose.bounds.width,pose.bounds.height))
            c.addLines(between:path);c.closePath();c.drawPath(using:.fillStroke)
        }
        return core
    }

    // Person segmentation sometimes includes pets in a person's arms.
    private struct HumanMatte {
        let map:[UInt8]
        let width,height:Int
        init?(_ local:CGImage,pose:Pose,region:CGRect,full:CGImage?=nil,margin:CGFloat=0.12) throws {
            let hands=VNDetectHumanHandPoseRequest()
            let h=VNImageRequestHandler(cgImage:local)
            try VisionAudit.perform(h,[hands])
            let joints=try (hands.results ?? []).flatMap { hand in
                try VisionAudit.read("handPoints") { try hand.recognizedPoints(.all) }.values.filter{$0.confidence>0.32}.map{
                    CGPoint(x:$0.location.x,y:1-$0.location.y)
                }
            }
            if full == nil && joints.count<3 {return nil}
            let seg=VNGeneratePersonSegmentationRequest()
            seg.qualityLevel = .accurate
            seg.outputPixelFormat=kCVPixelFormatType_OneComponent8
            try VisionAudit.perform(full.map{VNImageRequestHandler(cgImage:$0)} ?? h,[seg])
            guard let buffer=seg.results?.first?.pixelBuffer,
                  CVPixelBufferGetPixelFormatType(buffer)==kCVPixelFormatType_OneComponent8,
                  CVPixelBufferLockBaseAddress(buffer,.readOnly)==kCVReturnSuccess else {return nil}
            defer {CVPixelBufferUnlockBaseAddress(buffer,.readOnly)}
            guard let raw=CVPixelBufferGetBaseAddress(buffer) else {return nil}
            let w=CVPixelBufferGetWidth(buffer), hh=CVPixelBufferGetHeight(buffer), stride=CVPixelBufferGetBytesPerRow(buffer)
            guard w > 0, hh > 0 else { return nil }
            let coords=pose.points.map{region.normalized($0.p)}
            if let full {
                let nx=Int(region.width),ny=Int(region.height)
                let core=silhouetteCore(pose,region,margin)
                var out=[UInt8](repeating:0,count:nx*ny)
                for y in 0..<ny {
                    let j=min(hh-1,(Int(region.minY)+y)*hh/full.height)
                    let row=raw.advanced(by:j*stride).assumingMemoryBound(to:UInt8.self)
                    for x in 0..<nx {
                        let i=min(w-1,(Int(region.minX)+x)*w/full.width)
                        if row[i]>100 && core[y*nx+x]==0 {out[y*nx+x]=1}
                    }
                }
                width=nx;height=ny;map=out
                return
            }
            var cut=[UInt8](repeating:0,count:w*hh)
            for y in 0..<hh {
                let row=raw.advanced(by:y*stride).assumingMemoryBound(to:UInt8.self)
                for x in 0..<w where row[x]>155 {
                    let u=CGFloat(x)/CGFloat(w), v=CGFloat(y)/CGFloat(hh)
                    guard joints.contains(where:{hypot(u-$0.x,v-$0.y)<0.235}),
                          !coords.contains(where:{hypot(u-$0[0],v-$0[1])<0.063}) else {continue}
                    cut[y*w+x]=1
                }
            }
            width=w;height=hh;map=cut
        }
    }
    private static func confirmHead(_ local:CGImage, in region:CGRect, pose:Pose) throws -> Animal? {
        let heads=pose.points.filter(\.isHead)
        let size=max(pose.bounds.width,pose.bounds.height)
        let extent=heads.reduce(CGRect.null){$0.union(CGRect(origin:$1.p,size:CGSize(width:1,height:1)))}
        let side=max(extent.width*1.65,extent.height*1.65,size*0.42)
        let scales:[CGFloat]=[1,1.55,0.8,1.2,2.1]
        for scale in scales {
            let d=side*scale
            let tile=CGRect(x:extent.midX-d/2,y:extent.midY-d/2,width:d,height:d).integral.intersection(region)
            guard !tile.isEmpty,let crop=local.cropping(to:tile.offsetBy(dx:-region.minX,dy:-region.minY)) else {continue}
            for turn:CGImagePropertyOrientation in [.up,.upMirrored,.right,.left,.leftMirrored,.rightMirrored] {
                let request=VNRecognizeAnimalsRequest()
                try VNImageRequestHandler(cgImage:crop,orientation:turn).auditedPerform([request])
                if let label=request.results?.first?.labels.first {
                    return Animal(species:label.identifier,confidence:CGFloat(label.confidence)*0.95,box:tile)
                }
            }
            // Semantic confirmation in the animal's head region. A generic
            // "animal" label is insufficient. Require an explicit cat/dog class.
            let classify=VNClassifyImageRequest()
            try VNImageRequestHandler(cgImage:crop).auditedPerform([classify])
            for prediction in classify.results ?? [] where prediction.confidence>=0.48 {
                let species:String
                switch prediction.identifier.lowercased() {
                case "dog","puppy","canine": species="Dog"
                case "cat","kitten","feline": species="Cat"
                default: continue
                }
                return Animal(species:species,confidence:CGFloat(prediction.confidence)*0.84,box:tile)
            }
        }
        return nil
    }

    private static func inspect(_ buffer: CVPixelBuffer, pose: Pose, animal: Animal, region: CGRect, human: HumanMatte?,
                         frame: CGRect, faces: [CGRect], peers:[Pose], vote:SpeciesVote, refine: Bool, evidence: inout Record) throws -> Candidate? {
        let masked = CIImage(cvPixelBuffer: buffer)
        guard let sourceCG = ci.createCGImage(masked, from: masked.extent, format: .RGBA8, colorSpace: sRGB) else {
            throw Failure.render
        }
        let w = sourceCG.width, h = sourceCG.height
        guard let rgba = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4,
                                   space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = rgba.data?.assumingMemoryBound(to: UInt8.self) else { throw Failure.render }
        defer { withExtendedLifetime(rgba) {} }
        rgba.draw(sourceCG, in: CGRect(x: 0, y: 0, width: w, height: h))
        var trimmed=0
        if let human {
            for y in 0..<h {
                let row = (y*human.height/h)*human.width
                for x in 0..<w where human.map[row+x*human.width/w] != 0 {
                    let k=(y*w+x)*4
                    if bytes[k+3]>0 {trimmed+=1}
                    for delta in 0...3 {bytes[k+delta]=0}
                }
            }
        }
        if refine {
            evidence["widePerson"]=true
            if trimmed>0 {
                var groups=[Int32](repeating:0,count:w*h), best:Int32=0, seq:Int32=0, score=0
                let joints=pose.points.compactMap { p -> Int? in
                    let x=Int(p.p.x-region.minX),y=Int(p.p.y-region.minY)
                    return x>=0 && x<w && y>=0 && y<h ? y*w+x:nil
                }
                for start in 0..<w*h where bytes[start*4+3]>15 && groups[start]==0 {
                    seq+=1
                    var stack=[start], n=0
                    groups[start]=seq
                    while let index=stack.popLast() {
                        n+=1
                        let x=index%w
                        for k in [index-w,index+w,x>0 ? index-1 : -1,x<w-1 ? index+1 : -1] where k>=0 && k<w*h && groups[k]==0 && bytes[k*4+3]>15 {
                            groups[k]=seq
                            stack.append(k)
                        }
                    }
                    let votes=joints.filter{groups[$0]==seq}.count
                    let rank=votes*w*h+n
                    if rank>score {best=seq;score=rank}
                }
                for index in 0..<w*h where groups[index] != best {
                    for c in 0...3 {bytes[4*index+c]=0}
                }
            }
        }
        evidence["humanPixelsRemoved"]=trimmed
        guard let cg = trimmed==0 ? sourceCG:rgba.makeImage() else {throw Failure.render}
        func alpha(_ x: Int, _ y: Int) -> UInt8 { bytes[(y*w+x)*4+3] }
        var left = w, right = -1, top = h, bottom = -1, pixels = 0, edges = 0
        for y in 0..<h {
            for x in 0..<w where alpha(x,y) > 15 {
                left = min(left,x); right = max(right,x); top = min(top,y); bottom = max(bottom,y)
                if alpha(x,y) >= 128 { pixels += 1 }
                if x == 0 || y == 0 || x == w-1 || y == h-1 { edges += 1 }
            }
        }
        guard right > left, bottom > top else { evidence["reason"] = "empty"; return nil }
        let bounds = CGRect(x: left, y: top, width: right-left+1, height: bottom-top+1)
        let absolute = bounds.offsetBy(dx: region.minX, dy: region.minY)
        evidence["bounds"] = absolute.xywh
        evidence["edgeContactPixels"] = edges
        evidence["marginsLTRB"] = [absolute.minX, absolute.minY, frame.maxX-absolute.maxX, frame.maxY-absolute.maxY]
        let margin = min(left,top,w-right-1,h-bottom-1)
        guard edges == 0, margin > 1 else { evidence["reason"] = "clipped"; return nil }
        let density = CGFloat(pixels) / bounds.area
        guard max(bounds.width,bounds.height) >= 240, density >= 0.14 else {
            evidence["reason"] = "insufficientPixels"; return nil
        }
        // A joint often falls just outside fur. Permit a narrow, scale-relative tolerance.
        let radius = max(2, Int(max(bounds.width,bounds.height) * 0.018))
        func covered(_ p: CGPoint, tolerance: Int) -> Bool {
            let x = Int(p.x - region.minX), y = Int(p.y - region.minY)
            guard x >= -tolerance, y >= -tolerance, x < w+tolerance, y < h+tolerance else { return false }
            for j in max(0,y-tolerance)...min(h-1,y+tolerance) {
                for i in max(0,x-tolerance)...min(w-1,x+tolerance) where alpha(i,j) >= 100 { return true }
            }
            return false
        }
        if faces.contains(where: { covered($0.center, tolerance: 0) }) {
            evidence["reason"] = "mixedWithHuman"; return nil
        }
        // A separate animal in the same photograph is allowed. Its face and
        // skeleton must not reappear on the selected instance's actual alpha.
        let scaleRef=max(pose.bounds.width,pose.bounds.height)
        for other in peers where other.viable {
            let delta=hypot(other.face.x-pose.face.x,other.face.y-pose.face.y)
            guard delta>scaleRef*0.15, other.bounds.overlap(pose.bounds)<0.65 else {continue}
            let head=other.points.filter(\.isHead)
            let headsOnMask=head.filter{covered($0.p,tolerance:1)}.count
            let otherCovered=other.points.filter{covered($0.p,tolerance:1)}.count
            if headsOnMask>=2 && otherCovered*2>=other.points.count {
                evidence["reason"]="joinedAnimals";return nil
            }
        }
        let matched = pose.points.filter { covered($0.p, tolerance: radius) }
        let coverage = CGFloat(matched.count) / CGFloat(pose.points.count)
        let paws = pose.points.filter(\.isPaw), matchedPaws = matched.filter(\.isPaw)
        evidence["matchedJoints"] = matched.count
        evidence["pawCount"] = matchedPaws.count
        evidence["coverage"] = coverage
        let headPresent=matched.contains(where:\.isFace) || (matched.count>=13 && matched.filter(\.isHead).count>=2)
        guard coverage >= 0.85, headPresent, matched.contains(where: \.isRear),
              matchedPaws.count == paws.count, pose.bounds.area / bounds.area >= 0.19 else {
            evidence["reason"] = "incompletePose"; return nil
        }
        // Estimate support from low, opaque contact pixels, preferentially near detected paws.
        let low = max(top, bottom - Int(bounds.height * 0.05))
        let footXs = matchedPaws.filter { $0.p.y > absolute.maxY - 0.16 * bounds.height }.map { $0.p.x - region.minX }
        var allX = 0, allN = 0, nearX = 0, nearN = 0, contactY = low
        for y in low...bottom {
            for x in left...right where alpha(x,y) >= 128 {
                allX += x; allN += 1; contactY = y
                if footXs.contains(where: { abs(CGFloat(x)-$0) < 0.10*bounds.width }) { nearX += x; nearN += 1 }
            }
        }
        let contactX = nearN > 0 ? nearX / nearN : (allN > 0 ? allX / allN : (left+right)/2)
        let pad = max(4, Int(max(bounds.width,bounds.height) * 0.009))
        let crop = bounds.insetBy(dx: -CGFloat(pad), dy: -CGFloat(pad))
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard let image = cg.cropping(to: crop) else { throw Failure.render }
        // Re-detect after subtraction. A successful pose on the source alone
        // cannot rule out missing fur between joints on the finished silhouette.
        let scale=min(1,850/CGFloat(max(image.width,image.height)))
        let fw=Int(CGFloat(image.width)*scale),fh=Int(CGFloat(image.height)*scale)
        guard let flat=CGContext(data:nil,width:fw+80,height:fh+80,bitsPerComponent:8,bytesPerRow:0,
                                 space:sRGB,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {throw Failure.render}
        flat.setFillColor(gray:0.68,alpha:1)
        flat.fill(CGRect(x:0,y:0,width:fw+80,height:fh+80))
        flat.draw(image,in:CGRect(x:40,y:40,width:fw,height:fh))
        guard let sample=flat.makeImage() else {throw Failure.render}
        let testBox=CGRect(x:0,y:0,width:sample.width,height:sample.height)
        let tests=[try Scan(sample,in:testBox,local:true),
                   try Scan(sample,in:testBox,local:false,orientation:.upMirrored)]
        let maxPoses=tests.map{$0.poses.filter{$0.viable}.count}.max() ?? 0
        let maxAnimals=tests.map{$0.animals.filter{$0.confidence>=0.50}.count}.max() ?? 0
        let isolated=tests.flatMap(\.animals)
        let jointCount=tests.flatMap(\.poses).map{$0.points.count}.max() ?? 0
        evidence["isolatedJoints"]=jointCount
        evidence["isolatedSpecies"]=Array(Set(isolated.map(\.species))).sorted()
        evidence["isolatedPoseCount"]=maxPoses
        evidence["isolatedAnimalCount"]=maxAnimals
        guard maxPoses<=1,maxAnimals<=1 else {evidence["reason"]="joinedAnimals";return nil}
        guard jointCount>=10, maxPoses==1, tests[0].faces.isEmpty, density>=0.22 else {
            evidence["reason"]="brokenSilhouette";return nil
        }
        let after=try SpeciesVote(sample)
        evidence["isolatedClassification"]=after.record()
        guard !after.excludes else {evidence["reason"]="nonPet";return nil}
        // Reject identified representations, including motifs printed on fabric.
        // Clothing alone is not a veto: a live dog can be wearing a jacket.
        let artificial=max(after.depiction,vote.depiction)
        let garment=max(after.garment,vote.garment)
        let ink=max(after.pattern,vote.pattern)
        guard artificial < 0.30, !(garment>=0.30 && ink>=0.20),
              !(density>0.91 && (artificial>0.07 || ink>0.15 || garment>0.20)) else {
            evidence["reason"]="depictionOrPrintedAnimal";return nil
        }
        let species=animal.species
        let detected=isolated.filter{$0.species==species}.map(\.confidence).max() ?? 0
        let opposing=isolated.filter{$0.species != species}.map(\.confidence).max() ?? 0
        let semantic=max(vote.value(species),after.value(species))
        let otherClass=max(vote.other(species),after.other(species))
        evidence["isolatedConfidence"]=detected
        evidence["semanticConfidence"]=semantic
        // Original crop: localized pet label. After matting: require a new
        // recognition on the isolated animal, and a separate classification
        // agreeing on cat or dog somewhere on the pair of crops. Joint count
        // has no positive influence on these species checks.
        let independent=detected>=0.50 || after.value(species)>=0.45
        guard independent, semantic>=0.12, semantic>otherClass, opposing<0.65 else {
            evidence["reason"]="unconfirmedIsolatedSpecies";return nil
        }
        evidence["speciesVerified"]=true
        evidence["singleSubject"]=true
        evidence["depictionVeto"]=false
        // Use each Vision paw independently. A leg on the far side of the body
        // may end much higher in the image than the nearest paw.
        let anchors = matchedPaws.sorted { $0.key < $1.key }
        let soles: [[CGFloat]] = anchors.map { joint in
            let u = Int((joint.p.x - region.minX).rounded())
            let v = Int((joint.p.y - region.minY).rounded())
            let reach = max(5, Int(bounds.width * 0.052))
            let lower = min(bottom, v + Int(bounds.height * 0.088))
            let upper = max(top, v - Int(bounds.height * 0.050))
            var bestX = u, bestY = v, best = -Double.infinity
            if lower >= upper {
                for x in min(w-2,max(1,u-reach))...max(1,min(w-2,u+reach)) {
                    for y in upper...lower where alpha(x,y) > 148 {
                        if alpha(x,y+1) > 127 {continue}
                        // Reject stray hairs and very narrow mask fragments.
                        let window = max(2,reach/4)
                        let mid = max(0,y-window)
                        let n = (max(0,x-window)...min(w-1,x+window)).filter {alpha($0,mid)>135}.count
                        guard n >= window else {continue}
                        let score = Double(y-v) - 0.52*Double(abs(x-u)) + 0.22*Double(n)
                        if score > best {bestX=x; bestY=y; best=score}
                    }
                }
            }
            return crop.normalized(CGPoint(x:bestX,y:bestY))
        }
        evidence["soles"] = soles
        evidence["pawKeys"] = anchors.map(\.key)

        let localBounds=crop.offsetBy(dx:region.minX,dy:region.minY)
        let eyes=matched.filter{$0.key.contains("eye")}.map{localBounds.normalized($0.p)}.sorted{$0[0]<$1[0]}
        let ears=matched.filter{$0.key.contains("ear")}
        let nose=matched.first{$0.key.contains("nose")}
        var crown=[CGFloat]()
        if ears.count>=2 {
            let a=ears.reduce(CGPoint.zero) { CGPoint(x:$0.x+$1.p.x, y:$0.y+$1.p.y) }
            let targetX=a.x/CGFloat(ears.count)-region.minX
            let x=Int(max(0,min(CGFloat(w-1),targetX)))
            if let y=(top...bottom).first(where:{alpha(x,$0)>=145}), CGFloat(y)<pose.face.y-region.minY {
                crown=crop.normalized(CGPoint(x:x,y:y))
            }
        }
        let anchorsFront=zip(anchors,soles).filter{$0.0.key.contains("front")}.map{$0.1}
        let anchorsRear=zip(anchors,soles).filter{$0.0.key.contains("back") || $0.0.key.contains("hind")}.map{$0.1}
        let lowPaws=soles.filter{$0[1]>0.70}
        let chin=localBounds.normalized(pose.face)
        let hind=matched.filter{$0.isRear && !$0.isPaw}.map{localBounds.normalized($0.p)}
        let bent=hind.filter{$0[1]>0.68}.count
        let ratio=bounds.width/bounds.height
        var kind="sit"
        if lowPaws.count>=3 && !anchorsFront.isEmpty && !anchorsRear.isEmpty && bent<3 && ratio<1.9 {
            kind="stand"
        } else if ratio>1.60 && chin[1]>0.30 {
            kind="lie"
        } else if anchorsRear.isEmpty && anchorsFront.count>=1 && chin[1]>0.43 {
            kind="lean"
        }
        // Along a seated/rim-occluded or lying silhouette, sample actual lower
        // contour segments instead of treating hidden joints as dangling paws.
        var contacts=[[CGFloat]]()
        if kind=="stand" {contacts=lowPaws}
        else {
            let ranges:[(CGFloat,CGFloat)]=[(0.15,0.36),(0.40,0.60),(0.64,0.85)]
            for band in ranges {
                let start=Int(bounds.minX+band.0*bounds.width)
                let end=Int(bounds.minX+band.1*bounds.width)
                var lows=[(x:Int,y:Int)]()
                for x in stride(from:start,through:end,by:max(1,(end-start)/28)) {
                    if let y=(top...bottom).last(where:{alpha(x,$0)>158}) {lows.append((x,y))}
                }
                let sorted=lows.sorted{l,r in l.y>r.y}
                guard sorted.count>=4 else {continue}
                let pt=sorted[sorted.count/5]
                let candidate=crop.normalized(CGPoint(x:pt.x,y:pt.y))
                if candidate[1]>=0.72 {contacts.append(candidate)}
            }
            for p in anchorsFront where p[1]>=0.77 && !contacts.contains(where:{abs(p[0]-$0[0])<0.11}) {
                contacts.append(p)
            }
        }
        if contacts.isEmpty {contacts=[crop.normalized(CGPoint(x:contactX,y:contactY))]}
        evidence["pose"]=kind
        evidence["contacts"]=contacts
        evidence["eyes"]=eyes.count==2 && eyes[1][0]-eyes[0][0]>0.035 ? eyes:[]
        evidence["crown"]=crown
        if let point=nose {evidence["nose"]=localBounds.normalized(point.p)}
        let resolution = min(1, max(bounds.width,bounds.height) / 1200)
        let score = 0.35 * coverage + 0.25 * animal.confidence + 0.2 * resolution
            + 0.2 * min(1, CGFloat(matched.count)/24)
        evidence["reason"] = "pass"
        evidence["score"] = score
        return Candidate(image: image, box: absolute, score: score, species: animal.species,
                         face: crop.offsetBy(dx: region.minX, dy: region.minY).normalized(pose.face),
                         base: crop.normalized(CGPoint(x:contactX, y:contactY)),
                         poseCount:pose.points.count, evidence:evidence)
    }

    // Re-detect in progressively wider windows. A touching alpha mask is never
    // accepted, even if the first detector placed its box inside the photograph.
    private static func extract(_ seed: Seed, original: CIImage, peers:[Pose], source:Source, mode: Mode, checks: inout [Record]) throws -> Candidate? {
        let frame = original.extent
        // Track a high confidence pose across expanding crops only during refinement.
        var tracked: Pose?
        let paddings: [CGFloat]
        if mode == .refine {
            paddings = [0.16,0.28,0.42,0.55,0.65,0.75,0.85,0.95,1.1,1.35]
        } else {
            paddings = seed.pose?.viable == true ? [0.14,0.24,0.32,0.49,0.65,0.95] : [0.16,0.27,0.42,0.7,1,2]
        }
        var previous = CGRect.null
        for padding in paddings {
            let region = seed.box.padded(padding).integral.intersection(frame)
            if region == previous || min(region.width,region.height) < 60 { continue }
            previous = region
            let pick = try autoreleasepool { () throws -> Candidate? in
                let from = CGRect(x:region.minX, y:frame.height-region.maxY, width:region.width, height:region.height)
                guard let local = ci.createCGImage(original, from: from, format:.RGBA8, colorSpace:sRGB) else { throw Failure.render }
                let scan = try autoreleasepool { try Scan(local, in:region, local:true) }
                var check: Record = ["region":region.xywh, "localAnimals":scan.animals.count,
                                     "localPoses":scan.poses.map { $0.points.count }]
                var localPoses=scan.poses,localAnimals=scan.animals
                if !localPoses.contains(where:\.viable) || localAnimals.isEmpty {
                    for turn: CGImagePropertyOrientation in [.upMirrored,.left,.right,.leftMirrored,.rightMirrored] {
                        let extra = try autoreleasepool { try Scan(local,in:region,local:false,orientation:turn) }
                        localPoses+=extra.poses
                        localAnimals+=extra.animals
                        if !localAnimals.isEmpty && localPoses.contains(where:{$0.viable && $0.points.count>=20}) {break}
                    }
                }
                check["orientedPoses"]=localPoses.map{$0.points.count}
                let matches = localPoses.filter { p in
                    guard p.viable else { return false }
                    if let pose = seed.pose {
                        return p.bounds.overlap(pose.bounds) > 0.2 ||
                            hypot(p.face.x-pose.face.x,p.face.y-pose.face.y) < max(seed.box.width,seed.box.height)*0.15
                    }
                    return seed.animal?.fits(p) == true
                }
                var poses = matches
                if let pose = seed.pose, pose.viable { poses.append(pose) }
                if let old=tracked, region.contains(old.bounds) {poses.append(old)}
                guard let pose = poses.max(by: { $0.points.count < $1.points.count }) else {
                    check["reason"] = "weakPose"; checks.append(check); return nil
                }
                var animals = (localAnimals + [seed.animal].compactMap { $0 }).filter { $0.fits(pose) }
                if animals.isEmpty, let headMatch=try confirmHead(local,in:region,pose:pose) {
                    animals.append(headMatch)
                    check["speciesFromHead"]=true
                }
                guard let animal = animals.max(by: { $0.confidence < $1.confidence }) else {
                    check["reason"] = "unconfirmedSpecies"; checks.append(check); return nil
                }
                check["species"] = animal.species
                check["confidence"] = animal.confidence
                check["joints"] = pose.points.count
                guard ["Cat","Dog"].contains(animal.species) else {
                    check["reason"]="unsupportedSpecies";checks.append(check);return nil
                }
                let cropBox=pose.bounds.padded(0.12).integral.intersection(region)
                guard let detail=local.cropping(to:cropBox.offsetBy(dx:-region.minX,dy:-region.minY)) else {
                    throw Failure.render
                }
                let vote=try SpeciesVote(detail)
                check["classification"]=vote.record(discovering: mode == .discover)
                guard !vote.excludes else {check["reason"]="nonPet";checks.append(check);return nil}
                if mode == .discover {
                    let box=pose.bounds.union(animal.box).intersection(frame)
                    check["reason"]="proposal"
                    check["pose"]=approximatePose(pose)
                    check["box"]=[box.minX/frame.width,box.minY/frame.height,box.width/frame.width,box.height/frame.height]
                    check["face"]=frame.normalized(pose.face)
                    check["coveredByBorder"]=pose.bounds.minX<=1 || pose.bounds.minY<=1 ||
                        pose.bounds.maxX>=frame.width-1 || pose.bounds.maxY>=frame.height-1
                    let rating=0.45*animal.confidence + 0.30*CGFloat(vote.value(animal.species))
                        + 0.25*min(1,CGFloat(pose.points.count)/24)
                    check["score"]=rating
                    checks.append(check)
                    return Candidate(image:nil,box:box,score:rating,species:animal.species,face:frame.normalized(pose.face),
                                     base:[],poseCount:pose.points.count,evidence:check)
                }
                if let expected=source.petSpecies,expected != animal.species {
                    check["reason"]="differentSpecies";checks.append(check);return nil
                }
                if let b=source.petBox,b.count==4 {
                    let target=CGRect(x:b[0]*frame.width,y:b[1]*frame.height,width:b[2]*frame.width,height:b[3]*frame.height)
                    let proposal=pose.bounds.union(animal.box).intersection(frame)
                    if proposal.overlap(target)<0.32 || !target.padded(0.05).contains(pose.face) {
                        check["reason"]="differentSubject";checks.append(check);return nil
                    }
                }
                if mode == .refine { tracked=pose }
                let request = VNGenerateForegroundInstanceMaskRequest()
                let handler = VNImageRequestHandler(cgImage:local, orientation:.up)
                try handler.auditedPerform([request])
                guard let mask = request.results?.first, !mask.allInstances.isEmpty else {
                    check["reason"] = "noForeground"; checks.append(check); return nil
                }
                let whole = mode == .refine ? ci.createCGImage(original,from:frame) : nil
                let margins: [CGFloat] = mode == .refine && padding >= 0.4 ? [0.12,0.09,0.065,0.045] : [0.12]
                var best: Candidate?
                for safety in margins {
                    let human = try autoreleasepool { try HumanMatte(local,pose:pose,region:region,full:whole,margin:safety) }
                    for index in mask.allInstances {
                        var record = check
                        if whole != nil { record["coreMargin"]=safety }
                        record["instance"] = index
                        let candidate = try autoreleasepool { () throws -> Candidate? in
                            let buffer = try VisionAudit.read("generateMaskedImage") { try mask.generateMaskedImage(ofInstances:IndexSet(integer:index), from:handler,
                                                                       croppedToInstancesExtent:false) }
                            return try inspect(buffer, pose:pose, animal:animal, region:region,human:human,
                                               frame:frame, faces:scan.faces, peers:peers+scan.poses, vote:vote, refine: mode == .refine, evidence:&record)
                        }
                        checks.append(record)
                        if let c = candidate, c.score > best?.score ?? 0 { best = c }
                    }
                    if best != nil {break}
                }
                return best
            }
            if let pick { return pick }
        }
        return nil
    }
    private static func process(_ entry:Source, directory:URL, mode: Mode, report:inout Record) throws -> [Record] {
        let url = URL(fileURLWithPath:entry.path)
        guard let oriented = CIImage(contentsOf:url, options:[.applyOrientationProperty:true]) else { throw Failure.decode }
        guard !oriented.extent.isEmpty, !oriented.extent.isInfinite,
              oriented.extent.width.isFinite, oriented.extent.height.isFinite else { throw Failure.decode }
        let image = oriented.transformed(by:CGAffineTransform(translationX:-oriented.extent.minX,y:-oriented.extent.minY))
        var scans = try scanPhoto(url, frame:image.extent)
        if !scans.contains(where:{$0.poses.contains(where:\.viable)}) ||
           !scans.contains(where:{!$0.animals.isEmpty}) {
            let zooms = try rescan(image,scans)
            report["nativeResolutionScans"]=zooms.count
            scans += zooms
        }
        let proposals = seeds(scans)
        report["sourceSize"] = [image.extent.width,image.extent.height]
        report["views"] = scans.count
        report["detections"] = scans.flatMap(\.animals).map { ["species":$0.species, "confidence":$0.confidence, "box":$0.box.xywh] as Record }
        report["poseCounts"] = scans.flatMap(\.poses).map { $0.points.count }
        report["candidateCount"] = proposals.count
        var checks = [Record](), candidates = [Candidate]()
        for seed in proposals {
            do {
                if let c = try extract(seed, original:image, peers:scans.first?.poses ?? [], source:entry, mode:mode, checks:&checks) {
                    candidates.append(c)
                }
            } catch let error as Failure {
                checks.append(["reason":"candidateError","domain":(error as NSError).domain,"code":(error as NSError).code])
            }
        }
        report["checks"] = checks
        var result = [Record](), boxes = [CGRect]()
        for c in candidates.sorted(by: { $0.score > $1.score }) {
            if boxes.contains(where: { $0.overlap(c.box) > 0.5 }) { continue }
            if mode == .discover {
                var row=c.evidence
                row["id"]=entry.id
                row["proposalID"]="\(entry.id)-candidate-\(result.count+1)"
                result.append(row)
            } else {
                guard let image = c.image, let pose = c.evidence["pose"], let contacts = c.evidence["contacts"],
                      let crown = c.evidence["crown"], let eyes = c.evidence["eyes"] else { throw Failure.render }
                let file = "\(entry.id)-pet-\(result.count+1).png"
                let destination = directory.appendingPathComponent(file)
                try ci.writePNGRepresentation(of:CIImage(cgImage:image), to:destination, format:.RGBA8, colorSpace:sRGB)
                result.append(["id":entry.id, "file":file, "w":image.width, "h":image.height, "species":c.species,
                               "pose":pose, "contacts":contacts, "crown":crown,
                               "eyes":eyes, "score":c.score, "face":c.face, "base":c.base, "poses":c.poseCount, "evidence":c.evidence])
            }
            boxes.append(c.box)
        }
        let candidateError=checks.contains{($0["reason"] as? String)=="candidateError"}
        report["status"] = !result.isEmpty ? "accepted" : (candidateError ? "error" : (proposals.isEmpty ? "noCandidate" : "rejected"))
        if mode == .discover {
            if !result.isEmpty {report["status"]="proposed"}
            report["proposals"]=result.compactMap{$0["proposalID"]}
        } else {
            report["files"] = result.compactMap { $0["file"] }
        }
        return result
    }

    static func run(manifest: URL, directory: URL, mode rawMode: String,
                    progress: (Int, Int) -> Void = { _, _ in }) throws {
        defer { VisionAudit.finish() }
        guard let mode = Mode(rawValue: rawMode) else { throw Failure.usage }
        let inputs = try JSONDecoder().decode([Source].self,from:Data(contentsOf:manifest))
        var ids = Set<String>()
        guard inputs.allSatisfy({ !$0.id.isEmpty && $0.id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
                                && ids.insert($0.id).inserted }) else { throw Failure.duplicateOrUnsafeID }
        try FileManager.default.createDirectory(at:directory, withIntermediateDirectories:true)
        var reports = [Record](), pets = [Record]()
        var past = [String: Record]()
        var refinements = Set<String>()
        if mode == .refine {
            func records(_ name: String) throws -> [Record] {
                let data = try Data(contentsOf: directory.appendingPathComponent(name))
                guard let rows = try JSONSerialization.jsonObject(with: data) as? [Record] else { throw Failure.decode }
                return rows
            }
            for prior in try records("pet-checks.json") {
                guard let id = prior["id"] as? String, past[id] == nil else { throw Failure.decode }
                past[id] = prior
                guard ids.contains(id), (prior["status"] as? String) != "accepted" else { continue }
                let checks = prior["checks"] as? [Record] ?? []
                if checks.contains(where: { c in
                    (c["reason"] as? String) == "clipped" && (c["joints"] as? Int ?? 0) >= 14 &&
                    (c["humanPixelsRemoved"] as? Int ?? 0) > 0 &&
                    ((c["marginsLTRB"] as? [NSNumber])?.map { $0.doubleValue }.min() ?? 0) > 2
                }) { refinements.insert(id) }
            }
            pets = try records("pets.json")
        }
        let total = mode == .refine ? refinements.count : inputs.count
        var completed = 0
        for input in inputs {
            try Task.checkCancellation()
            VisionAudit.subject = input.id
            var checks = [Record]()
            if mode == .refine {
                guard let prior = past[input.id] else { throw Failure.decode }
                guard refinements.contains(input.id) else { reports.append(prior); continue }
                checks = prior["checks"] as? [Record] ?? []
            }
            var report: Record = ["id":input.id]
            do {
                let rows = try autoreleasepool { try process(input, directory:directory, mode:mode, report:&report) }
                pets.append(contentsOf:rows)
            } catch let error as Failure {
                report["status"] = "error"
                report["domain"] = (error as NSError).domain
                report["code"] = (error as NSError).code
            }
            if mode == .refine { report["checks"]=checks + (report["checks"] as? [Record] ?? []) }
            reports.append(report)
            completed += 1
            progress(completed, total)
        }
        guard pets.allSatisfy({ $0["score"] is NSNumber }) else { throw Failure.decode }
        pets.sort { (($0["score"] as? NSNumber)?.doubleValue ?? 0) > (($1["score"] as? NSNumber)?.doubleValue ?? 0) }
        let output = mode == .discover ? "proposals.json" : "pets.json"
        for (filename,rows) in [("pet-checks.json",reports),(output,pets)] {
            let data = try JSONSerialization.data(withJSONObject:rows, options:[.prettyPrinted,.sortedKeys])
            try data.write(to:directory.appendingPathComponent(filename),options:.atomic)
        }
        let errors = reports.filter { $0["status"] as? String == "error" }.count
        if errors > 0 { throw Failure.visionUnavailable }
    }
}
