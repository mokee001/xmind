import Foundation
import CoreGraphics
import ImageIO

@available(iOS 17.0, macOS 14.0, *)
// Each trace is relative to the current run. No links to the original
// directory, input ZIP, previous sessions or another user's home folder.
extension PetPlanetTemplate.WalkReview {
    typealias Row = PetPlanetTemplate.Row
    typealias WalkScene = PetPlanetTemplate.WalkScene
    typealias Problem = PetPlanetTemplate.Problem
    private func plateURL(_ id:String) -> URL {
        w.appendingPathComponent("plates",isDirectory:true).appendingPathComponent(id+".png")
    }

    // Use fresh, orientation-corrected PNGs as the actual raster inputs for
    // plates and full-photo layouts. Source metadata is not copied.
    func preparePortrait(_ id:String) throws -> URL {
        guard let source=inputs.source[id],let path=source["path"] as? String,
              let hash=source["digest"] as? String,try PetPlanetTemplate.digest(URL(fileURLWithPath:path))==hash,
              id=="p"+String(hash.prefix(16)) else {throw Problem.invalid}
        let file=plateURL(id)
        try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try autoreleasepool {
            guard let src=CGImageSourceCreateWithURL(URL(fileURLWithPath:path) as CFURL,nil),
                  let im=CGImageSourceCreateThumbnailAtIndex(src,0,[
                     kCGImageSourceCreateThumbnailFromImageAlways:true,
                     kCGImageSourceCreateThumbnailWithTransform:true,
                     kCGImageSourceThumbnailMaxPixelSize:3600] as CFDictionary),
                  let dst=CGImageDestinationCreateWithURL(file as CFURL,"public.png" as CFString,1,nil) else {throw Problem.io}
            CGImageDestinationAddImage(dst,Canvas(im).image,nil)
            guard CGImageDestinationFinalize(dst) else {throw Problem.io}
        }
        return file
    }

    func prepareSources(_ rows:[Row],_ scene:WalkScene) throws -> [Row] {
        let plates=Set(scene.assets.compactMap { $0["box"] != nil ? $0["origin"] as? String : nil })
        return try rows.map { row -> Row in
            guard let id=row["id"] as? String else {throw Problem.invalid}
            if !plates.contains(id) {return row}
            let file=try preparePortrait(id)
            var result=row
            result["originalDigest"]=row["digest"]
            result["digest"]=try PetPlanetTemplate.digest(file)
            result["path"]=file.path
            return result
        }
    }

    private func traceSlot(_ slot:String,_ id:String,_ file:URL,_ processing:String) throws -> Row {
        let root=w.resolvingSymlinksInPath().standardizedFileURL.path+"/"
        let target=file.resolvingSymlinksInPath().standardizedFileURL
        guard target.path.hasPrefix(root),let input=inputs.source[id],
              let title=input["sourceName"] as? String,let hash=input["digest"] as? String,
              let image=CGImageSourceCreateWithURL(target as CFURL,nil),
              CGImageSourceGetCount(image)>0 else {throw Problem.invalid}
        let relative="work/"+String(target.path.dropFirst(root.count))
        return ["slot":slot,"sourceID":id,"sourceName":title,"sourceSHA256":hash,
                "file":relative,"sha256":try PetPlanetTemplate.digest(target),"processing":processing]
    }

    private func drawn(_ slot:String,_ processing:String) -> Row {
        ["slot":slot,"kind":"procedural","processing":processing]
    }

    func archive(_ scene:WalkScene,_ folder:URL,_ name:String,_ actual:[String:String]) throws -> [Row] {
        let fixed=scene.plan["back"] as? String=="fixed"
        let stage=folder.appendingPathComponent((fixed ? "C02":"C01")+"-render-"+String(scene.choice.style))
        let reports:[Row]=try PetPlanetTemplate.raw(stage.appendingPathComponent("result/checks.json"))
        let catalog:[Row]=try PetPlanetTemplate.raw(stage.appendingPathComponent("manifest.json"))
        guard let report=reports.first,let decor=report["decor"] as? [Row],
              let back=scene.plan["back"] as? String, let inset=scene.plan["inset"] as? String,
              let motif=scene.plan["motif"] as? String,
              let hero=(scene.plan["pet"] as? [Any])?.first as? String,
              let ride=(scene.plan["ride"] as? [Any])?.first as? String else { throw Problem.invalid }
        var rows=[Row](),seen=Set<String>()
        func place(_ slot:String,_ id:String,_ processing:String)throws{
            guard let origin=actual[id],
                  let asset=scene.assets.first(where:{$0["id"] as? String==id}),
                  asset["origin"] as? String==origin else {throw Problem.invalid}
            let file:URL
            if asset["box"] != nil {
                guard let row=catalog.first(where:{$0["id"] as? String==origin}),
                      let path=row["path"] as? String,path==plateURL(origin).path,
                      let hash=row["digest"] as? String,try PetPlanetTemplate.digest(plateURL(origin))==hash else {throw Problem.invalid}
                file=plateURL(origin)
            }else{
                guard let path=asset["file"] as? String else {throw Problem.invalid}
                file=folder.appendingPathComponent(path)
            }
            var entry=try traceSlot(slot,origin,file,processing)
            entry["assetID"]=id
            rows.append(entry)
            seen.insert(id)
        }
        if fixed {
            rows.append(drawn("back","walkPaper"))
            rows.append(drawn("inset","walkPaper"))
        }else{
            try place("back",back,"paperScene / background")
            try place("inset",inset,"paperScene / inset")
        }
        rows.append(drawn("frame","Canvas.place / milk border + rim"))
        try place("stars",fixed ? ride:motif,"storySpark")
        if !fixed,(scene.plan["corner"] as? [Any])?.count==3 {
            rows.append(["slot":"corner","kind":"derived","inputSlots":["inset","back"],"processing":"storyGlobe"])
        }
        if !fixed,let pieces=report["orbitCharms"] as? [Row] {
            rows.append(["slot":"ribbons","kind":"derived","inputSlots":["inset","back"],"processing":"OrbitArt.trails"])
            for (index,piece) in pieces.enumerated() {
                guard let plate=piece["plate"] as? String,["back","inset"].contains(plate),
                    let shape=piece["shape"] as? String else {throw Problem.invalid}
                rows.append(["slot":"orbit-\(index+1)","kind":"derived","inputSlots":[plate],"processing":"OrbitArt.charm / "+shape])
            }
        }
        for (index,d) in decor.enumerated() {
            guard let id=d["id"] as? String else {throw Problem.invalid}
            let slot="decor-\(index+1)"
            if d["actual"] != nil {try place(slot,id,"item cutout / unified")}
            else {rows.append(["slot":slot,"status":"omitted_occluded","processing":"omitted"])}
        }
        try place("ride",ride,"item cutout / glazedProp")
        try place("pet",hero,"verified pet cutout / graded + protectCoat")
        rows.append(["slot":"shadow","kind":"derived","inputSlots":["ride","pet"],"processing":"contacts"])
        if let id=(scene.plan["accessory"] as? Row)?["id"] as? String {
            try place("accessory",id,"item cutout / face fitting")
        }
        guard seen==Set(actual.keys) else {throw Problem.invalid}
        return rows
    }

    func archivePortrait(_ name:String,_ roles:[String:String]) throws -> [Row] {
        var rows=[drawn("back","walkPaper")]
        if let id=roles["background"] {rows.append(try traceSlot("background",id,plateURL(id),"paperScene / background"))}
        rows.append(drawn("frame","walkPaper / tilted borders + rim"))
        rows.append(drawn("stars","paperStars + paperSpark"))
        if let id=roles["portrait"] {
            rows.append(try traceSlot("portrait",id,plateURL(id),"walkPortrait / whole photo"))
        }else{
            guard roles.isEmpty else {throw Problem.invalid}
            rows.append(drawn("center","paperSpark / central star"))
        }
        return rows
    }
}
