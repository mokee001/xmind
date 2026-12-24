import Foundation
import CryptoKit
import ImageIO

@available(iOS 17.0, macOS 14.0, *)
extension PetPlanetTemplate {
    enum Problem:Error {case invalid,io,pending}
    static func put(_ data:Any,_ url:URL)throws{
        try JSONSerialization.data(withJSONObject:data,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]).write(to:url,options:.atomic)
    }
    static func readJSON<T:Decodable>(_ file:URL)throws->T{ try JSONDecoder().decode(T.self,from:Data(contentsOf:file)) }
    static func raw<T>(_ path:URL)throws->T{
        guard let v=try JSONSerialization.jsonObject(with:Data(contentsOf:path)) as? T else{throw Problem.invalid}
        return v
    }
    static func keyed(_ records:[Row])->[String:Row] {Dictionary(uniqueKeysWithValues:records.map{($0["id"] as! String,$0)})}
    static func digest(_ path:URL)throws->String {
        SHA256.hash(data:try Data(contentsOf:path,options:.mappedIfSafe)).map{String(format:"%02x",$0)}.joined()
    }
    static func writePNG(_ im:CGImage,_ path:URL) throws {
        guard let d=CGImageDestinationCreateWithURL(path as CFURL,"public.png" as CFString,1,nil) else {throw Problem.io}
        CGImageDestinationAddImage(d,im,nil);guard CGImageDestinationFinalize(d) else {throw Problem.io}
    }
    struct Design:Decodable {
        let template,version:String
        let canvas:[Int], seriesLimit,roundLimit:Int
        let detailLimit,detailCandidates:Int
        let frames:[[Int]],palettes,titles:[String],fallbackStyles:[String:Int]
        func validate() throws {
            guard template=="petplanet_model_1",version=="1.2.0",canvas==[1800,2400],
                  (1...4).contains(seriesLimit),(2...9).contains(detailLimit),
                  (detailLimit...30).contains(detailCandidates),(1...3).contains(roundLimit),
                  palettes==["sky","blush","lagoon","night"],titles.count==4,frames.count==4,
                  frames.allSatisfy({$0.count==5 && (100...900).contains($0[0]) && (100...900).contains($0[1])
                    && (620...995).contains($0[2]) && (485...850).contains($0[3]) && (-45...45).contains($0[4])}),
                  ["C03","C04","C05"].allSatisfy({(0...3).contains(fallbackStyles[$0] ?? -1)})
            else {throw Problem.invalid}
        }
    }
    struct Inputs {
        let design:Design
        let w:URL
        let props:[WalkItem],heroes:[WalkProposal],scenery:[Candidate]
        let grades:[String:Double],context:[String:Set<String>]
        let source,jobs,scans:[String:Row]
        let checks:[Row]
        init(_ work:URL,_ design:Design)throws {
            self.design=design
            w=work
            let photos:[Photo]=try readJSON(work.appendingPathComponent("scan/scan.json"))
            let idx=Dictionary(uniqueKeysWithValues:photos.map{($0.id,$0)})
            let catalog=keyed(try raw(work.appendingPathComponent("admitted.json")))
            source=catalog
            let rows=keyed(try raw(work.appendingPathComponent("scan/scan.json")))
            scans=rows
            for id in rows.keys.sorted() where rows[id]?["admission"] as? String == "pending" {


                throw Problem.pending
            }
            let ranking=rows.compactMapValues{row in (row["originalScore"] as? Double).map{$0/4}}
            grades=ranking
            context=Dictionary(uniqueKeysWithValues:photos.map{($0.id,words($0.labels))})
            let detect:[WalkProposal]=try readJSON(work.appendingPathComponent("discover/proposals.json"))
            heroes=detect.filter{catalog[$0.id] != nil && !$0.coveredByBorder && ["Dog","Cat"].contains($0.species)}
            checks=try raw(work.appendingPathComponent("discover/pet-checks.json"))
            guard Set(catalog.keys)==Set(checks.compactMap{$0["id"] as? String}),
                  !checks.contains(where:{$0["status"] as? String=="error"}) else {

                throw Problem.pending
            }
            let rawJobs:[Job]=try readJSON(work.appendingPathComponent("jobs.json"))
            jobs=keyed(try raw(work.appendingPathComponent("jobs.json")))
            props=rawJobs.compactMap{ job in
                guard let pic=idx[job.photo],catalog[job.photo] != nil else{return nil}
                return walkItem(job,pic,ranking[job.photo] ?? 0)
            }.sorted{$0.job.id<$1.job.id}
            var landscapes=[Candidate]()
            for p in photos where p.ok && p.backgroundOK && !detect.contains(where:{$0.id==p.id}){
                if let c=try autoreleasepool(invoking:{try background(p,work)}), c.category=="nature" {landscapes.append(c)}
            }
            scenery=landscapes
        }
        func selector(banned:Set<String>,excluded:Set<String>,fixed:Bool=false)->WalkSelector{
            WalkSelector(subjects:heroes,items:props,skies:scenery,grades:grades,context:context,excluded:excluded,banned:banned,fixed:fixed)
        }
        func prep(_ folder:URL,_ chosen:[WalkChoice],_ vector:[Int],_ options:Int)throws {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            let selected=chosen.map{ x -> Row in
                var row=source[x.hero.id]!
                row["petBox"]=x.hero.box;row["petSpecies"]=x.hero.species
                return row
            }
            let ids=Set(chosen.flatMap{$0.items.map{$0.job.id}})
            let tasks=ids.sorted().compactMap{jobs[$0]}
            let plan=chosen.map{x -> Row in
                ["key":x.key,"photo1":x.base?.id ?? "fixed","photo2":x.sky?.id ?? "fixed","photo3":x.hero.proposalID,"photo4":x.prop.job.id,"decor":x.decor.map{$0.job.id},"accessory":x.wear?.job.id ?? "","style":x.style,"kind":x.prop.part.rawValue,"sourceIDs":x.ids.sorted()]
            }
            try put(["vector":vector,"mappings":plan,"candidates":options],folder.appendingPathComponent("selection.json"))
            try put(selected,folder.appendingPathComponent("subjects.json"))
            try put(tasks,folder.appendingPathComponent("tasks.json"))

        }
    }
}
