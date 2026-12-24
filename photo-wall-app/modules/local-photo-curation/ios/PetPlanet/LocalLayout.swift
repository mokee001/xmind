import Foundation
import Vision
import CoreGraphics

@available(iOS 17.0, macOS 14.0, *)
extension PetPlanetTemplate {
    // In this target all recognition is on-device. No previous layout, material list or network client.
    struct Photo:Decodable {
        let id:String, labels:[String], ok:Bool, backgroundOK:Bool, w:Int, h:Int
    }
    struct Pet:Decodable {
        let pose:String?
        let contacts,eyes:[[Double]]?
        let crown:[Double]?
        struct Evidence:Decodable {let soles:[[Double]]?}
        let evidence:Evidence?
        let id,file,species:String
        let face,base:[Double]
        let score:Double
        let w,h:Int
    }
    struct Job:Decodable {
        let id,photo,name,role:String
        let nearPerson:Bool?
        let score:Double
        let bbox:[Double]
        let labels:[String]?
    }
    struct Cut:Decodable {
        let id,file:String
        let score:Double
        let w,h:Int
    }
    typealias Row = [String:Any]
    struct Sample {
        let rgb:Pixel
        let brightness, contrast, clutter, saturation, coverage, flatness, blue, green, smoothTop:Double
        // The opaque portion of the cutout supports paws, transparent gaps do not.
        let mask:[UInt8]
        let topProfile,bottomProfile:[Int]
        let supportMetrics:[String:Double]
        // A paw on a detached scrap does not support the animal. Work on the same
        // 96x96 alpha thumbnail used for layout. Never fill holes in the image.
        private static func largest(_ input:[UInt8]) -> [Int] {
            var pending=input
            var best=[Int](), queue=[Int]()
            func push(_ i:Int) {
                if pending[i] >= 135 { pending[i]=0; queue.append(i) }
            }
            for seed in pending.indices where pending[seed] >= 135 {
                queue.removeAll(keepingCapacity:true)
                push(seed)
                var cursor=0
                while cursor < queue.count {
                    let i=queue[cursor]
                    cursor+=1
                    if i%96>0 {push(i-1)}
                    if i%96<95 {push(i+1)}
                    if i>=96 {push(i-96)}
                    if i<96*95 {push(i+96)}
                }
                if queue.count>best.count {best=queue}
            }
            return best
        }
        func contains(_ x:Double,_ y:Double) -> Bool {
            guard x>=0 && y>=0 && x<1 && y<1 else {return false}
            return mask[Int(y*96)*96+Int(x*96)]>120
        }
        init(_ src:CGImage) {
            let a = Canvas(src,96,96)
            var total = Pixel.zero
            var area = 0.0, second = 0.0, edges = 0.0, sat = 0.0, sky = 0.0, foliage = 0.0, smooth = 0.0
            var alpha = [UInt8]()
            for y in 0..<96 {
                for x in 0..<96 {
                    let pos=(y*96+x)*4
                    let t=a.ptr[pos+3]
                    alpha.append(t)
                    if t<135 {continue}
                    let p=a.rgbAt(pos)*(255/Float(t))
                    let l=Double(lum(p)), range=Double(max(p.x,p.y,p.z)-min(p.x,p.y,p.z))
                    total+=p; area+=1; second+=l*l; sat+=range
                    let local=Double(abs(lum(a.at(x-1,y))-lum(p))+abs(lum(a.at(x,y-1))-lum(p)))
                    edges+=min(0.32,local)
                    if y<50 && local<0.06 {smooth+=1}
                    if p.z>p.x+0.07 && p.z>p.y-0.03 {sky+=1}
                    if p.y>p.x+0.03 && p.y>p.z+0.02 {foliage+=1}
                }
            }
            let n=max(1,area)
            rgb=total/Float(n)
            brightness=Double(lum(rgb))
            contrast=sqrt(max(0,second/n-brightness*brightness))
            coverage=area/9216
            clutter=min(1,edges/n*7)
            saturation=sat/n
            blue=sky/n
            green=foliage/n
            smoothTop=smooth/4800
            let body=Sample.largest(alpha)
            var first=Array(repeating:96,count:96),last=Array(repeating:0,count:96)
            var main=[UInt8](repeating:0,count:9216)
            var core=main, perimeter=0
            for i in body {
                let x=i%96,y=i/96
                main[i]=alpha[i]
                first[x]=min(first[x],y)
                last[x]=max(last[x],y+1)
            }
            // Erode one pixel to expose narrow bridges between disconnected pieces.
            // This eroded version is only a measurement, not a drawing mask.
            for i in body {
                let x=i%96,y=i/96
                if x==0 || main[i-1]==0 {perimeter+=1}
                if x==95 || main[i+1]==0 {perimeter+=1}
                if y==0 || main[i-96]==0 {perimeter+=1}
                if y==95 || main[i+96]==0 {perimeter+=1}
                if x>0 && x<95 && y>0 && y<95 &&
                    main[i-97]>0 && main[i-96]>0 && main[i-95]>0 &&
                    main[i-1]>0 && main[i+1]>0 &&
                    main[i+95]>0 && main[i+96]>0 && main[i+97]>0 {core[i]=255}
            }
            let mass=Double(body.count)
            let central=Double(Sample.largest(core).count)/max(1,mass)
            let share=mass/n
            let compact=min(1,16*mass/max(1,Double(perimeter)*Double(perimeter)))
            let fill=mass/9216
            // Do not let large area compensate for fragmentation, or vice versa.
            let weighted=0.34*share+0.28*central+0.24*min(1,fill/0.64)+0.14*compact
            let score=max(0,min(weighted,(share-0.58)*2.48,(central-0.23)*1.5,fill*1.85,compact*6))
            supportMetrics=["mainCoverage":fill,"mainShare":share,"coreRetention":central,
                            "compactness":compact,"score":score]
            mask=main
            topProfile=first
            bottomProfile=last
            // Measure the longest reasonably level span on the upper silhouette.
            var best=0
            for start in 0..<96 where first[start]<52 {
                var lo=first[start],hi=lo
                for x in start..<96 {
                    lo=min(first[x],lo); hi=max(first[x],hi)
                    if hi-lo>16 {break}
                    best=max(best,x-start+1)
                }
            }
            flatness=Double(best)/96
        }
    }
    struct Candidate {
        let id,origin,category:String
        let sample:Sample
        let aspect:Double
        let quality:Double
        let record:Row
        static let minimumSupportQuality=0.52
        var supportMetrics:[String:Double] {sample.supportMetrics}
        var supportQuality:Double {sample.supportMetrics["score"] ?? 0}
    }
    private static func bounded(_ a:Double) -> Double { min(1,max(0,a)) }
    static func words(_ labels:[String]) -> Set<String> {
        var all=Set(labels)
        for label in labels {
            all.formUnion(label.lowercased().split(whereSeparator:{ !$0.isLetter }).map(String.init))
        }
        return all
    }
    private static func category(_ labels:[String]) -> String {
        let tags=words(labels)
        for (name,group) in [
            ("botanical",["flower","floral","rose","petal","blossom","leaf","fruit","plant","bouquet"]),
            ("travel",["vehicle","aircraft","transportation","transport","airplane","ship","car","train","boat","bicycle"]),
            ("table",["food","dish","plate","meal","bowl","dessert","drink","beverage","bakery","cup","glass","snack"]),
            ("toy",["toy","doll","teddy","balloon","sculpture","decoration","artwork","figurine","game"]),
            ("sound",["music","instrument","musical","speaker"])
        ] where !tags.isDisjoint(with:group) {return name}
        return "other"
    }
    private static func containsPeopleOrPet(_ raw:CGImage) throws -> Bool {
        let c=Canvas(raw.width,raw.height)
        fill(c,rgb(162,169,181))
        c.place(raw,CGFloat(c.width)/2,CGFloat(c.height)/2,CGFloat(c.width))
        let person=VNDetectHumanRectanglesRequest(), faces=VNDetectFaceRectanglesRequest()
        person.upperBodyOnly=false
        let animal=VNRecognizeAnimalsRequest()
        try VNImageRequestHandler(cgImage:c.image).auditedPerform([person,faces,animal])
        return !(faces.results ?? []).isEmpty || (person.results ?? []).contains{$0.confidence>0.45}
           || (animal.results ?? []).contains{($0.labels.first?.confidence ?? 0)>0.42}
    }
    static func background(_ p:Photo,_ work:URL) throws -> Candidate? {
        guard p.ok && p.backgroundOK && min(p.w,p.h)>=350 else {return nil}
        let tags=words(p.labels)
        let nature=["sky","sunset","sunrise","nature","mountain","wilderness","landscape","scenery","lake","ocean","water","sea","beach","coast","outdoor","horizon","cloud","clouds","night","forest","river","tree","trees","park","garden","field","grass","snow","hill","rainbow","sun"]
        let city=["architecture","cityscape","building","skyline","bridge","city","park","landmark","street"]
        let reject=["dog","cat","puppy","kitten","canine","feline","portrait","selfie","food","meal","menu","dish","person","baby","adult","child","document","text","screenshot"]
        guard tags.isDisjoint(with:reject) else {return nil}
        let kind = !tags.isDisjoint(with:nature) ? "nature" : (!tags.isDisjoint(with:city) ? "city":"texture")
        VisionAudit.subject=p.id
        let raw=try read(work.appendingPathComponent("scan/"+p.id+".jpg").path)
        if try containsPeopleOrPet(raw) {return nil}
        let s=Sample(raw)
        let space=0.35*s.smoothTop+0.28*(1-s.clutter)+0.20*bounded(s.contrast*5)+0.17*bounded(Double(p.w)/1800)
        let natureScore=kind=="nature" ? 0.43:(kind=="city" ? 0.24:0)
        let score=space*0.52+natureScore+0.12*max(s.blue,s.green)
        let id="b"+String(p.id.dropFirst())
        let record:Row=["id":id,"kind":"background","name":kind,"origin":p.id,"box":[0,0,1000,1000],"quality":score]
        return Candidate(id:id,origin:p.id,category:kind,sample:s,aspect:Double(p.w)/Double(p.h),quality:score,record:record)
    }
    static func object(_ job:Job,_ cut:Cut,_ work:URL) throws -> Candidate? {
        VisionAudit.subject=job.photo
        let file="items/"+cut.file
        let raw=try read(work.appendingPathComponent(file).path,maxSide:640)
        let s=Sample(raw)
        guard min(cut.w,cut.h)>=55, s.coverage>0.075, s.coverage<0.971, cut.score>=0.54 else {return nil}
        if try containsPeopleOrPet(raw){return nil}
        let kind=category((job.labels ?? [])+[job.name])
        let score=0.44*cut.score+0.20*job.score/100+0.14*bounded(s.saturation*3.2)
           + 0.11*bounded(Double(max(cut.w,cut.h))/950)+0.11*bounded(s.contrast*5)
        let record:Row=["id":job.id,"origin":job.photo,"kind":"item","name":job.name,"role":job.role,
                        "file":file,"quality":score,"w":cut.w,"h":cut.h,"category":kind,"bbox":job.bbox]
        return Candidate(id:job.id,origin:job.photo,category:kind,sample:s,aspect:Double(cut.w)/Double(cut.h),quality:score,record:record)
    }
}
