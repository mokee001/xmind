// Local prop discovery. Compile with ImageKit.swift. Uses only the current run's
// originals and Scan.swift output, never previously selected crops or plans.
import Foundation
import CoreGraphics
import Vision

@available(iOS 17, macOS 14, *)
private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
    var fromVision: CGRect { CGRect(x:minX,y:1-maxY,width:width,height:height).intersection(PetPlanetTemplate.Objects.unit) }
    func normalized(in window: CGRect) -> CGRect {
        CGRect(x:window.minX+minX*window.width,y:window.minY+minY*window.height,
               width:width*window.width,height:height*window.height)
    }
    func iou(_ other: CGRect) -> CGFloat {
        let a = intersection(other).area
        return a / max(1e-8, area + other.area - a)
    }
    func cropped(_ im: CGImage) -> CGImage? {
        let scale = CGAffineTransform(scaleX: CGFloat(im.width), y: CGFloat(im.height))
        return im.cropping(to: intersection(PetPlanetTemplate.Objects.unit).applying(scale).integral)
    }
}

@available(iOS 17, macOS 14, *)
extension PetPlanetTemplate.Objects {
    private struct Input: Decodable { let id, path: String }
    private struct Scan: Decodable {
        let id: String
        let ok: Bool
        let w, h: Int
        let faces: [[Int]]
        let labels:[String]
    }
    private struct Job: Encodable {
        var id = ""
        let photo, path: String
        let bbox: [Int]
        let score: Int
        let name, role: String
        let labels: [String]
        let spectral:Int, nearPerson:Bool, faces:[[Int]]
    }
    private struct Log: Encodable {
        let id: String
        var proposals = 0
        var selected = 0
        var rejected: [String:Int] = [:]
        mutating func drop(_ reason: String) { rejected[reason,default:0] += 1 }
    }
    fileprivate static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    private struct Proposal {
        let rect: CGRect
        let confidence: CGFloat
        var spectral = -1
    }
    private struct Extent {
        var x0 = Int.max, y0 = Int.max, x1 = 0, y1 = 0, pixels = 0, edge = 0
        mutating func add(_ x: Int,_ y: Int,_ w: Int,_ h: Int){
            x0 = min(x0,x); y0 = min(y0,y); x1 = max(x1,x+1); y1 = max(y1,y+1)
            pixels += 1
            if x == 0 || y == 0 || x == w-1 || y == h-1 { edge += 1 }
        }
    }

    // The instance map contains a different integer for every foreground instance.
    // Test contact with each crop's edge before converting to whole-photo coordinates.
    private static func proposals(_ map: CVPixelBuffer, window: CGRect) -> [Proposal] {
        guard CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(map,.readOnly) == kCVReturnSuccess else { return [] }
        defer { CVPixelBufferUnlockBaseAddress(map,.readOnly) }
        guard let raw = CVPixelBufferGetBaseAddress(map) else { return [] }
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
        let pitch = CVPixelBufferGetBytesPerRow(map)
        var extents = [Extent](repeating: Extent(), count: 256)
        for y in 0..<h {
            let line = raw.advanced(by:y*pitch).assumingMemoryBound(to:UInt8.self)
            for x in 0..<w where line[x] != 0 { extents[Int(line[x])].add(x,y,w,h) }
        }
        var found = [Proposal]()
        for e in extents where e.pixels >= 40 {
            let dx = e.x1-e.x0, dy = e.y1-e.y0
            let fill = CGFloat(e.pixels)/CGFloat(dx*dy)
            if fill < 0.095 || fill > 0.99 || e.edge > max(2,min(dx,dy)/12) { continue }
            let b = CGRect(x:e.x0,y:e.y0,width:dx,height:dy)
            let box = b.applying(CGAffineTransform(scaleX:1/CGFloat(w),y:1/CGFloat(h)))
            found.append(Proposal(rect:box.normalized(in:window),confidence:0.77+0.23*min(1,fill*2)))
        }
        return found
    }

    private static let unsafe: Set<String> = [
        "face","person","people","portrait","selfie","adult","child","baby","man","woman","hand",
        "human","head","arm","foot","skin","cat","dog","canine","feline","kitten","puppy","pet",
        "document","receipt","passport","license_plate","business_card","barcode","screenshot","qr_code"
    ]
    private static let scenic: Set<String> = [
        "sky","cloud","clouds","mountain","scenery","landscape","horizon","sunset","sunrise",
        "forest","ocean","beach","cityscape","road","water","building","street","architecture"
    ]
    private static let floral: Set<String> = ["flower","blossom","bloom","flora","rose","daisy","petal","sunflower","bouquet","leaf"]
    private static let diverse = Set([
        "toy","fruit","food","dessert","dish","meal","vegetable","bowl","cuisine","drink","beverage","bottle",
        "glass","tableware","vehicle","transportation","musical_instrument","instrument","decoration",
        "car","airplane","boat","snack","lamp","figurine","ornament","sculpture","balloon","clock","game",
        "hat","shoe","bag","plant","bicycle","cake","sandwich","furniture","device"
    ]).union(floral)
    private static let generic: Set<String> = ["object","material","structure","thing","indoor","outdoor","equipment","artifact"]

    // Deliberately conservative, mutually exclusive chromatic seeds. These are
    // only region proposals: identity still requires local Vision evidence.
    private static func band(_ r:Int,_ g:Int,_ b:Int) -> Int {
        if r>118 && g>76 && g*10>r*5 && min(r,g)>b+38 && r+26>g {return 0}
        if r>114 && b>85 && r>g+32 && b>g+14 {return 1}
        if r>125 && r>g+56 && r>b+42 {return 2}
        if g>115 && g>r+25 && g>b+46 {return 3}
        if b>112 && b>r+46 && b>g+30 {return 4}
        return -1
    }

    // Isolate the centers of high-chroma objects, including individual blossoms
    // sitting on a bush that Vision might otherwise merge into one large mask.
    private static func patches(_ im:CGImage) -> [Proposal] {
        let scale=480.0/Double(max(im.width,im.height))
        let w=Int(Double(im.width)*scale), h=Int(Double(im.height)*scale)
        guard min(w,h)>24 else {return []}
        let a=Canvas(im,w,h)
        var ids=[Int8](repeating:-1,count:w*h)
        for i in 0..<(w*h) {
            ids[i]=Int8(band(Int(a.ptr[i*4]),Int(a.ptr[i*4+1]),Int(a.ptr[i*4+2])))
        }
        var rows=[(Double,Proposal)]()
        for i in ids.indices where ids[i]>=0 {
            let group=ids[i]
            var box=Extent(),queue=[i], cursor=0
            ids[i] = -1
            while cursor<queue.count {
                let q=queue[cursor],x=q%w,y=q/w
                box.add(x,y,w,h)
                cursor+=1
                for py in max(0,y-2)...min(h-1,y+2) {
                    for px in max(0,x-2)...min(w-1,x+2) {
                        let j=py*w+px
                        if ids[j]==group { ids[j] = -1;queue.append(j) }
                    }
                }
            }
            let rw=box.x1-box.x0,rh=box.y1-box.y0
            let ratio=Double(rw)/Double(rh)
            let coverage=Double(box.pixels)/Double(rw*rh)
            guard box.edge==0 && min(rw,rh)>14 && ratio>0.38 && ratio<2.7 && coverage>0.31
              && Double(rw*rh)/Double(w*h)<0.48 else {continue}
            let rect=CGRect(x:box.x0,y:box.y0,width:rw,height:rh)
                .applying(CGAffineTransform(scaleX:1/CGFloat(w),y:1/CGFloat(h)))
            let priority=coverage*sqrt(Double(box.pixels))*(group<2 ? 1.22:1)
            rows.append((priority,Proposal(rect:rect,confidence:0.71+0.22*coverage,spectral:Int(group))))
        }
        return rows.sorted{$0.0>$1.0}.prefix(4).map{$0.1}
    }

    private static let wear:Set<String>=["eyeglasses","sunglasses","eyewear","glasses","hat","headgear","crown","party_hat","cap","bow_tie","headphones"]
    private static let storyStrong:Set<String>=["drum","drum_kit","musical_instrument","instrument","ice_cream","candy","packaging","package","cake","dessert","bottle","gift","present","party","balloon","bouquet","toy","flower","airplane","fruit","blossom","flowerpot","bloom"]
    private static let skinTerms:Set<String>=["skin","human_face","finger","fingers","limb","hand","arm","leg","selfie","person","girl","boy","body","dress","clothing","shirt","hair","jeans","pants","sock","foot","toe"]
    private static let bloomWords:Set<String>=["flower","blossom","rose","floral","petal","daisy","bouquet","sunflower","wildflower","bloom","flowers"]

    private static func discover(_ input: Input,_ scan: Scan,_ log: inout Log) throws -> [Job] {
        let photo = try read(input.path,maxSide:1536)
        let humans = VNDetectHumanRectanglesRequest(), animals = VNRecognizeAnimalsRequest()
        humans.upperBodyOnly = false
        let salient = VNGenerateObjectnessBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cgImage:photo)
        try handler.auditedPerform([humans,animals,salient])
        guard scan.faces.allSatisfy({ $0.count == 4 && $0.allSatisfy { (0...1000).contains($0) } }) else { throw CocoaError(.fileReadCorruptFile) }
        let faces = scan.faces.map { v in
            CGRect(x:v[0],y:v[1],width:v[2]-v[0],height:v[3]-v[1])
                .applying(CGAffineTransform(scaleX:0.001,y:0.001))
        }
        let people = (humans.results ?? []).map { $0.boundingBox.fromVision }
        let pets = (animals.results ?? []).map { $0.boundingBox.fromVision }
        let hotspots = (salient.results?.first?.salientObjects ?? []).map { $0.boundingBox.fromVision }
        var candidates = patches(photo)
        // Overlapping views promote smaller subjects missed by the full-frame model.
        var windows = [unit] + [0.0,0.38].flatMap { x in
            [0.0,0.38].map { y in CGRect(x:x,y:y,width:0.62,height:0.62) }
        }
        // Shift the windows by half a tile at a second scale. Objects near a
        // parent subject can emerge as separate components in these local views.
        let smallWindows = [0.0,0.275,0.55].flatMap { x in
            [0.0,0.275,0.55].map { y in CGRect(x:x,y:y,width:0.45,height:0.45) }
        }
        if !people.isEmpty || !faces.isEmpty || !Set(scan.labels).isDisjoint(with:storyStrong.union(wear).union(floral)) {
            windows += smallWindows
        } else {
            windows += [CGRect(x:0.17,y:0.17,width:0.66,height:0.66)]
        }
        for focus in hotspots.prefix(2) where focus.area<0.34 {
            windows.append(focus.insetBy(dx:-focus.width*0.4,dy:-focus.height*0.4).intersection(unit))
        }
        for window in windows {
            if faces.contains(where: { window.intersection($0).area > 0.26*window.area }) { continue }
            guard let tile = window.cropped(photo) else { continue }
            try autoreleasepool {
                let request = VNGenerateForegroundInstanceMaskRequest()
                try VNImageRequestHandler(cgImage:tile).auditedPerform([request])
                if let map = request.results?.first?.instanceMask {
                    candidates += proposals(map,window:window)
                }
            }
        }
        candidates += hotspots.map { Proposal(rect:$0,confidence:0.48) }
        log.proposals = candidates.count
        var unique = [CGRect](), results = [(CGRect,Job)]()
        for c in candidates.sorted(by: { $0.confidence > $1.confidence }) {
            let r = c.rect
            let w = r.width * CGFloat(scan.w), h = r.height * CGFloat(scan.h)
            guard r.area >= 0.0015, r.area <= 0.78, min(w,h) >= 44, max(w,h) >= 110,
                  max(w/h,h/w) < 8 else { log.drop("size");continue }
            let nearPerson=people.contains(where:{r.intersection($0).area>0}) || !faces.isEmpty
            // A loose human detection box is not a silhouette. Accept isolated
            // items nearby and defer full-resolution separation to StoryItems.
            guard !faces.contains(where: { r.intersection($0).area > 0.045*r.area }),
                  !pets.contains(where: { r.intersection($0).area > 0.35*min($0.area,r.area) })
            else { log.drop("excluded_subject");continue }
            guard !unique.contains(where: { r.iou($0)>0.62 }) else { log.drop("duplicate");continue }
            guard let crop = r.insetBy(dx:-0.05*r.width,dy:-0.05*r.height).cropped(photo) else { continue }
            let classify = VNClassifyImageRequest(), localFace = VNDetectFaceRectanglesRequest()
            let localHuman = VNDetectHumanRectanglesRequest(), localAnimal = VNRecognizeAnimalsRequest()
            localHuman.upperBodyOnly = false
            try VNImageRequestHandler(cgImage:crop).auditedPerform([classify,localFace,localHuman,localAnimal])
            guard localFace.results?.isEmpty==true,localAnimal.results?.isEmpty==true,
                let predictions=classify.results,let detected=localHuman.results,detected.isEmpty else {
                log.drop("local_exclusion");continue
            }
            let labels=predictions.filter{$0.confidence>0.018}.sorted{$0.confidence>$1.confidence}
               .prefix(16).map{$0.identifier.lowercased()}.filter{!unsafe.contains($0)}
            let present=Set(labels)
            let strong=labels.first(where:{storyStrong.contains($0) || wear.contains($0)})
            let threshold:Float=strong != nil ? 0.32:0.115
            if predictions.contains(where:{$0.confidence>threshold && unsafe.union(skinTerms).contains($0.identifier.lowercased())}) {
                log.drop("local_exclusion");continue
            }
            let relevant=strong ?? labels.first(where:{diverse.contains($0)})
            let flowers = !present.isDisjoint(with:bloomWords) ||
                (c.spectral>=0 && c.spectral<=1 && present.contains("plant") && !Set(scan.labels).isDisjoint(with:bloomWords))
            if c.spectral>=0 && !flowers && (strong==nil || nearPerson) {
                log.drop("ambiguous_color");continue
            }
            if nearPerson && relevant==nil {log.drop("ambiguous_near_person");continue}
            let name=flowers ? "flower" : (relevant ?? labels.first(where:{!generic.contains($0)}) ?? "object")
            if relevant==nil && scenic.contains(name) { log.drop("scenery");continue }
            if c.spectral<0 || flowers {unique.append(r)}
            let role=wear.contains(name) ? "accessory" : (floral.contains(name) ? "motif":(w>=h*0.88 && w>=280 ? "support":"charm"))
            let saliency = hotspots.map { r.iou($0) }.max() ?? 0
            let resolution = min(1,sqrt(w*h)/750)
            let quality = 35 + 28*c.confidence + 16*resolution + 8*saliency
            let bonus = (flowers && c.spectral>=0) ? 19 : (relevant != nil ? 13 : (name == "object" ? -6 : 2))
            let score = min(100,Int(quality.rounded())+bonus)
            let bbox = [r.minX,r.minY,r.maxX,r.maxY].map { min(1000,max(0,Int(($0*1000).rounded()))) }
            results.append((r,Job(photo:input.id,path:input.path,bbox:bbox,score:score,name:name,role:role,labels:labels,spectral:c.spectral,nearPerson:nearPerson,faces:scan.faces)))
        }
        var picked = [CGRect](), jobs = [Job]()
        for (rect,var job) in results.sorted(by:{ $0.1.score > $1.1.score }) {
            if picked.contains(where: { rect.iou($0)>0.44 }) { continue }
            job.id = "i"+input.id.dropFirst()+"_"+String(jobs.count)
            picked.append(rect)
            jobs.append(job)
            if jobs.count == 7 { break }
        }
        log.selected = jobs.count
        return jobs
    }

    static func run(root: URL, progress: (Int, Int) -> Void = { _, _ in }) throws {
        defer { VisionAudit.finish() }
        func load<T:Decodable>(_ filename:String) throws -> T {
            try JSONDecoder().decode(T.self,from:Data(contentsOf:root.appendingPathComponent(filename)))
        }
        let entries:[Input] = try load("manifest.json")
        let scans:[Scan] = try load("scan/scan.json")
        let eligible = try Dictionary(scans.filter(\.ok).map { ($0.id, $0) }, uniquingKeysWith: { _, _ in throw CocoaError(.fileReadCorruptFile) })
        let inputs = entries.compactMap { e in eligible[e.id].map { (e, $0) } }
        var jobs = [Job](), logs = [Log]()
        for (e, scan) in inputs {
            try Task.checkCancellation()
            VisionAudit.subject = e.id
            var log = Log(id:e.id)
            jobs += try autoreleasepool { try discover(e,scan,&log) }
            logs.append(log)
            progress(logs.count, inputs.count)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        try encoder.encode(logs).write(to:root.appendingPathComponent("objects-log.json"),options:.atomic)
        try encoder.encode(jobs).write(to:root.appendingPathComponent("jobs.json"),options:.atomic)
    }
}
