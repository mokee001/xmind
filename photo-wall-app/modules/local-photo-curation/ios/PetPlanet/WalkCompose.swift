import Foundation
import CoreGraphics
import ImageIO

@available(iOS 17.0, macOS 14.0, *)
extension PetPlanetTemplate {
    struct WalkScene {
        let choice:WalkChoice
        let plan:Row,assets:[Row],subject:Row
    }

    static func buildScene(_ choice:WalkChoice, _ hero:Pet, _ proof:Row,_ objects:[String:Candidate],_ folder:URL, _ fixed:Bool,_ design:Design) throws -> WalkScene? {
        let i=choice.style
        let family=choice.prop.part
        let main=choice.prop.job.id
        guard let raw=objects[main],let surface=family.surface,let anchors=hero.contacts,!anchors.isEmpty else{return nil}
        let rotate=family == .wrapper && raw.aspect<0.92
        let item=rotate ? turn(raw,try read(folder.appendingPathComponent(raw.record["file"] as! String).path,maxSide:350)):raw
        guard let fit=solve(hero,anchors,item,i,surface:surface) else{return nil}
        let h=fit.hero,p=fit.base
        let petID="t"+hero.id
        let pet:[Any]=[petID,h[0]/1.8,h[1]/2.4,h[2]/1.8,h[4],fit.flipped]
        let ride:[Any]=[main,p[0]/1.8,p[1]/2.4,p[2]/1.8,p[4]]
        var assets:[Row]=[["id":petID,"origin":hero.id,"kind":"pet","face":hero.face,"base":hero.base,"file":"pets/"+hero.file],raw.record]
        let left=(hero.face[0]>0.5) != fit.flipped
        let orbX=left ? 158.0:842.0
        // Count the cutouts that actually survived segmentation. Missing secondary
        // objects can be replaced by a globe derived solely from the two plates.
        let usable=choice.decor.filter{ objects[$0.job.id] != nil }
        let placeOrb = !fixed && (choice.orb || usable.count < 2)
        let opposite=1000-orbX
        let lean=left ? -1.0:1.0
        // Balance the orbital corner with a detail on the opposite diagonal.
        let high=[orbX,117.0,216.0,lean*16]
        let across=[opposite,122.0,184.0,-lean*12]
        let low=[opposite,851.0,196.0,-lean*14]
        let near=[left ? 100.0:900.0,532.0,169.0,-lean*17]
        let above=[left ? 846.0:154.0,380.0,144.0,lean*14]
        let foot=[left ? 272.0:728.0,908.0,133.0,lean*10]
        let flank=[left ? 910.0:90.0,626.0,170.0,lean*28]
        let sweep=[left ? 108.0:892.0,288.0,190.0,lean*24]
        let peak=[560.0,82.0,151.0,lean*22]
        let baseSide=[left ? 131.0:869.0,864.0,197.0,-lean*13]
        let spots=placeOrb ? [low,across,near,above,foot,flank,sweep,peak,baseSide] :
                             [high,low,across,near,above,foot,flank,sweep,peak]
        var decor=[[Any]](),extra:Row?
        var motif=main
        if !fixed {
            guard let ground=choice.base,let sky=choice.sky else{return nil}
            assets += [ground.record,sky.record]
            // The current Drop contract accepts at most fourteen distinct originals in 1.2.0.
            // A second, disjoint object in the same photo is allowed. Do not tile
            // copies of an image, and leave the original accessory its own slot.
            var used=Set([choice.hero.id,choice.prop.job.photo,ground.origin,sky.origin])
            if let wear=choice.wear,objects[wear.job.id] != nil {used.insert(wear.job.photo)}
            var chosen=usable
            used.formUnion(chosen.map{$0.job.photo})
            var pool=choice.reserve.filter{ item in
                guard let cut=objects[item.job.id] else {return false}
                return cut.aspect>=0.28 && cut.aspect<=3.5 && cut.sample.coverage>=0.135 &&
                    (cut.supportMetrics["mainShare"] ?? 0)>0.69 && cut.quality>0.43
            }
            while chosen.count<design.detailLimit && !pool.isEmpty {
                let existing=Set(chosen.map{$0.job.name})
                func value(_ index:Int)->Double {
                    let a=pool[index], cut=objects[a.job.id]!
                    if used.count>=14 && !used.contains(a.job.photo) {return -1}
                    let repeatCount=chosen.filter{$0.job.name==a.job.name}.count
                    let diversity=(existing.contains(a.job.name) ? -0.22*Double(repeatCount):0.34)+(used.contains(a.job.photo) ? 0.0:0.24)
                    return diversity+cut.quality+0.15*min(1,cut.sample.saturation*3)-Double(index)*0.014
                }
                guard let best=pool.indices.max(by:{value($0)<value($1)}),value(best) > -0.45 else {break}
                let next=pool.remove(at:best)
                chosen.append(next)
                used.insert(next.job.photo)
            }
            for a in chosen {
                guard let cut=objects[a.job.id] else{continue}
                let at=spots[decor.count]
                assets.append(cut.record)
                decor.append([cut.id,at[0],at[1],at[2]*min(1.15,max(0.68,sqrt(cut.aspect))),at[3]])
                if motif==main {motif=cut.id}
            }
            if let a=choice.wear,let cut=objects[a.job.id] {
                let eyes=hero.eyes ?? [], crown=hero.crown ?? []
                let glasses=a.part == .glasses
                if glasses && eyes.count==2 && cut.aspect>1.35 && cut.sample.coverage<0.55 {
                    let dx=eyes[1][0]-eyes[0][0],dy=eyes[1][1]-eyes[0][1]
                    let at=[eyes[0][0]+dx/2,eyes[0][1]+dy/2]
                    let angle=atan2(dy*h[3],dx*h[2])*180/Double.pi
                    if abs(angle)<35 && at[1]<0.56 && hero.pose != "lie" {
                        extra=["id":cut.id,"at":at,"angle":angle,"width":min(0.36,abs(dx)*2.3),"glasses":true]
                    }
                }else if !glasses && crown.count==2 && crown[1]<0.28 && cut.aspect>0.55 && cut.aspect<1.18 && hero.face[1]<0.5 && h[1]-h[3]/2>h[2]*0.22/cut.aspect+80 {
                    extra=["id":cut.id,"at":crown,"angle":0.0,"width":0.22,"glasses":false]
                }
                if extra != nil {assets.append(cut.record)}
            }
        }
        // Put the upper paper edge behind the pet instead of boxing in the entire pair.
        let titles=design.titles
        var frame=design.frames[i]
        if !fixed {
            let top=min(590.0,max(345.0,h[1]-0.37*h[3]))
            let bottom=min(2140.0,max(1805.0,p[1]+p[3]*0.41))
            frame[1]=Int(((top+bottom)/4.8).rounded())
            frame[3]=Int(min(710.0,max(520.0,(bottom-top)/2.4)).rounded())
        }
        let stage:Row=["hero":h,"base":p,"soles":anchors,"style":i,"family":family.rawValue]
        var data:Row=["index":i+1,"title":titles[i],"palette":design.palettes[i],
            "back":fixed ? "fixed":choice.base!.id,"inset":fixed ? "fixed":choice.sky!.id,
            "pet":pet,"ride":ride,"motif":motif,"pose":hero.pose ?? "unknown","stage":stage,
            "surface":surface,"frame":frame,"corner":placeOrb ? [orbX,119,225]:[],
            "decor":decor,"quarterTurn":rotate,"action":family.idiom]
        if let a=extra {data["accessory"]=a}
        return WalkScene(choice:choice,plan:data,assets:assets,subject:proof)
    }

    struct WalkReview {
        let inputs:Inputs
        let out:URL
        var outputs=[Row](),attempts=[Row](),sources=Set<String>(),errors=[String]()
        var valid=[String:Row]()
        var kept=[(WalkScene,URL)]()
        var missing=Set<String>()
        let fm=FileManager.default
        var w:URL{inputs.w}

        mutating func export(_ name:String,_ file:URL,_ code:String,_ mode:String,_ roles:[String:String],_ info:Row=[:])throws {
            let target=out.appendingPathComponent(name)
            let all=Set(roles.values)
            guard all.count<=14,all.isSubset(of:Set(inputs.source.keys)),!fm.fileExists(atPath:target.path),
                let provider=CGImageSourceCreateWithURL(file as CFURL,nil),let im=CGImageSourceCreateImageAtIndex(provider,0,nil),
                im.width==1800 && im.height==2400 else {throw Problem.invalid}
            try fm.copyItem(at:file,to:target)
            let hash=try digest(target)
            guard try digest(file)==hash else{throw Problem.io}
            var row=info
            row["file"]=name;row["version"]=code;row["mode"]=mode;row["sha256"]=hash
            row["sourceIDs"]=all.sorted();row["roles"]=roles
            outputs.append(row);sources.formUnion(all)
        }

        mutating func assemble(_ scene:WalkScene,_ folder:URL,_ code:String,_ mode:String,_ decision:inout Row)throws ->Bool {
            let fixed=code=="C02"
            let stage=folder.appendingPathComponent(code+"-render-"+String(scene.choice.style))
            try fm.createDirectory(at:stage,withIntermediateDirectories:true)
            var table=[String:Row]()
            let origin=Set(scene.assets.compactMap{$0["origin"] as? String})
            for var a in scene.assets{
                if let f=a["file"] as? String { a["file"]="../"+f }
                table[a["id"] as! String]=a
            }
            let catalog=origin.sorted().compactMap{inputs.source[$0]}
            guard catalog.count==origin.count else{throw Problem.invalid}
            try put(prepareSources(catalog,scene),stage.appendingPathComponent("manifest.json"))
            try put(table.keys.sorted().map{table[$0]!},stage.appendingPathComponent("pool.json"))
            try put(["plans":[scene.plan]],stage.appendingPathComponent("layout.json"))
            try renderStage(stage)
            let rows:[Row]=try raw(stage.appendingPathComponent("result/checks.json"))
            guard let c=rows.first,let used=c["sources"] as? [String:String],let file=c["file"] as? String else{throw Problem.invalid}
            let views=["full","thumbnail","isolated"].compactMap{c[$0] as? Row}
            guard views.count==3,views.allSatisfy({$0["status"] as? String=="ok"}) else {throw Problem.pending}
            guard let check=c["composition"] as? Row,let accepted=check["accepted"] as? Bool,
                  let quality=check["score"] as? Double else {throw Problem.pending}
            decision["composition"]=check
            guard accepted else {return false}
            let support=c["supportChecks"] as? [Row] ?? []
            guard c["multipleAnimals"] as? Bool==false,c["withinMargins"] as? Bool==true,
                  c["fixedSky"] as? Bool==fixed,!support.isEmpty,support.allSatisfy({$0["supported"] as? Bool==true}) else {return false}
            guard scene.subject["speciesVerified"] as? Bool==true,scene.subject["singleSubject"] as? Bool==true else{return false}
            let matches=views.map{($0["labels"] as? [String] ?? []).contains(scene.choice.hero.species)}
            let fileName=fixed ? "C02.png":String(format:"candidate-%02d.png",kept.count+1)
            let slots=try archive(scene,folder,fileName,used)
            let details=(c["decor"] as? [Row] ?? []).filter{$0["actual"] != nil}
            let orb=(scene.plan["corner"] as? [Double] ?? []).count==3
            let layers=details.count+(orb ? 1:0)
            let visibility=matches.prefix(2).filter{$0}.count
            let priority=0.80*quality + 0.07*Double(min(2,layers)) + 0.03*Double(visibility)
            let info:Row=["displayPriority":priority,"secondaryLayers":layers,"slots":slots,"plan":scene.plan,"checks":c,"petEvidence":scene.subject,"speciesPerView":matches]
            try export(fileName,stage.appendingPathComponent("result/"+file),code,mode,used,info)
            return true
        }

        mutating func standard()throws {
            var rejected=Set<String>(),blocked=Set<String>(),occupied=Set<Int>(),busy=Set<String>()
            var fixed=inputs.scenery.isEmpty
            for round in 1...inputs.design.roundLimit {
                try Task.checkCancellation()
                if kept.count>=inputs.design.seriesLimit {break}
                var solver=inputs.selector(banned:rejected,excluded:blocked,fixed:fixed)
                var choices=solver.options().filter{!busy.contains($0.hero.id) && !occupied.contains($0.style)}
                // A scenery candidate might already be needed as the support or hero.
                if choices.isEmpty && kept.isEmpty && !fixed {
                    fixed=true
                    solver=inputs.selector(banned:rejected,excluded:blocked,fixed:true)
                    choices=solver.options()
                }
                var picked=solver.select(choices,limit:fixed ? 1:inputs.design.seriesLimit-kept.count)
                if picked.isEmpty {break}
                let folder=w.appendingPathComponent("pass\(round)")
                let list=folder.appendingPathComponent("subjects.json"),pets=folder.appendingPathComponent("pets")
                let tasks=folder.appendingPathComponent("tasks.json"),items=folder.appendingPathComponent("items")
                guard !fm.fileExists(atPath:folder.path) else {throw Problem.invalid}
                try inputs.prep(folder,picked,solver.vector(picked),choices.count)
                try autoreleasepool { try Pets.run(manifest:list,directory:pets,mode:"pets") }
                try autoreleasepool { try Pets.run(manifest:list,directory:pets,mode:"refine") }
                let petRows:[Row]=try raw(pets.appendingPathComponent("pets.json"))
                if !fixed {
                    let found=Set(petRows.compactMap{$0["id"] as? String})
                    var ids=Set(picked.flatMap{$0.items.map{$0.job.id}})
                    for k in picked.indices where found.contains(picked[k].hero.id) {
                        let more=solver.detailPool(picked[k],inputs.scans,inputs.design.detailCandidates)
                        picked[k].reserve=more
                        ids.formUnion(more.map{$0.job.id})
                    }
                    try put(ids.sorted().compactMap{inputs.jobs[$0]},tasks)
                }
                try autoreleasepool { try Items.run(manifest:tasks,directory:items) }
                let cuts:[Cut]=try readJSON(items.appendingPathComponent("items.json"))
                let people:[Pet]=try readJSON(pets.appendingPathComponent("pets.json"))
                let tested=keyed(try raw(pets.appendingPathComponent("pet-checks.json")))
                let jobs:[Job]=try readJSON(tasks)
                var available=[String:Candidate]()
                for cut in cuts {
                    guard let job=jobs.first(where:{$0.id==cut.id}) else {throw Problem.invalid}
                    if let c=try autoreleasepool(invoking:{try object(job,cut,folder)}) {available[job.id]=c}
                }
                var result=[Row]()
                for x in picked {
                    var data:Row=["candidate":x.hero.proposalID,"style":x.style,"family":x.prop.part.rawValue,"prop":x.prop.job.id]
                    defer{result.append(data)}
                    blocked.insert(x.key)
                    if tested[x.hero.id]?["status"] as? String=="error" {errors.append("pet_detection_error");data["status"]="pending";continue}
                    guard let pet=people.first(where:{$0.id==x.hero.id && $0.species==x.hero.species}),
                        let proof=petRows.first(where:{$0["file"] as? String==pet.file})?["evidence"] as? Row,
                        proof["speciesVerified"] as? Bool==true,proof["singleSubject"] as? Bool==true,
                        proof["edgeContactPixels"] as? Int==0 else{
                        rejected.insert(x.hero.proposalID);data["status"]="no_verified_single_cutout"
                        let reasons=(tested[x.hero.id]?["checks"] as? [Row] ?? []).compactMap{$0["reason"] as? String}
                        data["reasons"]=Array(Set(reasons)).sorted()
                        if reasons.contains("candidateError") {errors.append("pet_candidate_error")}
                        continue
                    }
                    valid[pet.id]=proof
                    guard let object=available[x.prop.job.id] else {rejected.insert(x.prop.job.id);data["status"]="prop_cutout_rejected";continue}
                    data["supportShape"]=object.supportMetrics
                    guard object.supportQuality>=Candidate.minimumSupportQuality else {
                        data["status"]="fragmented_support"
                        rejected.insert(x.prop.job.id)
                        continue
                    }
                    guard let scene=try buildScene(x,pet,proof,available,folder,fixed,inputs.design) else{
                        // The shape passed. A failed match may reflect this animal’s
                        // stance, so keep the same support available to other pets.
                        data["status"]="no_support"
                        for style in 0..<4 {blocked.insert(String(style)+"|"+x.hero.proposalID+"|"+x.prop.job.id)}
                        continue
                    }
                    let ok=try assemble(scene,folder,fixed ? "C02":"C01","full_album",&data)
                    if ok {
                        data["status"]="ok";kept.append((scene,folder));busy.insert(x.hero.id);occupied.insert(x.style)
                        rejected.insert(x.prop.job.id)
                        if fixed {break}
                    }else{
                        data["status"]="composite_rejected"
                        // Change the support, not just the colour of the exact same failed pair.
                        for style in 0..<4 { blocked.insert(String(style)+"|"+x.hero.proposalID+"|"+x.prop.job.id) }
                    }
                }
                var mapping:Row=try raw(folder.appendingPathComponent("selection.json"))
                mapping["optionalCutouts"]=picked.map{$0.reserve.map{$0.job.id}}
                attempts.append(["pass":round,"selection":mapping,"results":result])

                if fixed && !kept.isEmpty{break}
            }
            if !kept.isEmpty && !fixed {
                // Drop uses the first file. Rank only post-rendered and verified
                // scenes, then rename them in lockstep with the evidence.
                outputs.sort {
                    let a=$0["displayPriority"] as? Double ?? 0
                    let b=$1["displayPriority"] as? Double ?? 0
                    if a != b {return a>b}
                    return ($0["file"] as! String)<($1["file"] as! String)
                }
                for i in outputs.indices {
                    guard let file=outputs[i]["file"] as? String else {throw Problem.invalid}
                    let dst=String(format:"standard-%02d.png",i+1)
                    try fm.moveItem(at:out.appendingPathComponent(file),to:out.appendingPathComponent(dst))
                    outputs[i]["file"]=dst
                }
            }
            if kept.isEmpty && errors.isEmpty {
                let unresolved=inputs.heroes.filter{!rejected.contains($0.proposalID)}
                let possible=inputs.selector(banned:rejected,excluded:blocked,fixed:fixed).options()
                if !possible.isEmpty && attempts.count==inputs.design.roundLimit {errors.append("replacement_budget_exhausted")}
                if !valid.keys.contains(where:canShowPhoto) && !unresolved.isEmpty && errors.isEmpty {
                    try qualifyPortrait(unresolved)
                }
            }
        }

        // A valid isolated cutout is not proof that the entire source can be shown.
        func canShowPhoto(_ id:String)->Bool {
            guard let scan=inputs.scans[id],scan["people"] as? Bool==false,
                  let faces=scan["faces"] as? [Any],faces.isEmpty,
                  let check=inputs.checks.first(where:{$0["id"] as? String==id}),
                  let proposals=check["proposals"] as? [String],proposals.count==1 else{return false}
            return true
        }

        // No viable support pair: independently choose a whole-photo portrait from the same pool.
        mutating func qualifyPortrait(_ options:[WalkProposal])throws{
            let ranked=options.filter{canShowPhoto($0.id)}.sorted{a,b in
                let l=a.score+(inputs.grades[a.id] ?? 0)/4
                let r=b.score+(inputs.grades[b.id] ?? 0)/4
                return l==r ? a.proposalID<b.proposalID:l>r
            }
            for (idx,p) in ranked.enumerated() {
                if idx>=inputs.design.roundLimit {errors.append("portrait_candidates_pending");break}
                var subject=inputs.source[p.id]!
                subject["petBox"]=p.box;subject["petSpecies"]=p.species
                let dir=w.appendingPathComponent("portrait-\(idx)")
                try fm.createDirectory(at:dir,withIntermediateDirectories:true)
                let list=dir.appendingPathComponent("chosen.json")
                try put([subject],list)
                try autoreleasepool { try Pets.run(manifest:list,directory:dir,mode:"pets") }
                try autoreleasepool { try Pets.run(manifest:list,directory:dir,mode:"refine") }
                let records:[Row]=try raw(dir.appendingPathComponent("pet-checks.json"))
                let candidates:[Row]=try raw(dir.appendingPathComponent("pets.json"))
                if records.contains(where:{$0["status"] as? String=="error"}) {errors.append("portrait_review_error");break}
                if let proof=candidates.first?["evidence"] as? Row, proof["speciesVerified"] as? Bool==true,
                    proof["singleSubject"] as? Bool==true,proof["edgeContactPixels"] as? Int==0 {
                    valid[p.id]=proof
                    return
                }
            }
        }

        // Exactly one fallback mode may be selected for an album. No preview fixtures.
        mutating func fallbackIfNeeded()throws {
            guard kept.isEmpty else {return}
            guard missing.isEmpty && errors.isEmpty else {throw Problem.pending}
            let order=valid.keys.filter(canShowPhoto).sorted{a,b in
                let x=inputs.grades[a] ?? -1,y=inputs.grades[b] ?? -1
                return x==y ? a<b:x>y
            }
            var roles=[String:String]()
            var photo:CGImage?,landscape:CGImage?
            var info:Row=[:]
            if let id=order.first {
                let sel=inputs.selector(banned:[],excluded:[])
                let land=inputs.scenery.filter{$0.origin != id && inputs.scans[$0.origin]?["people"] as? Bool==false}.max{sel.landscape($0,2,false)<sel.landscape($1,2,false)}
                roles["portrait"]=id
                photo=try read(preparePortrait(id).path)
                if let ground=land {
                    roles["background"]=ground.origin
                    landscape=try read(preparePortrait(ground.origin).path)
                }
                info["wholePhoto"]=true
                info["petEvidence"]=valid[id]
            }
            let code=photo == nil ? "C05" : (landscape == nil ? "C04":"C03")
            guard let style=inputs.design.fallbackStyles[code] else {throw Problem.invalid}
            let name=code+".png", temp=w.appendingPathComponent(name)
            try writePNG(walkPortrait(photo,landscape,style),temp)
            info["slots"]=try archivePortrait(name,roles)
            try export(name,temp,code,"full_album",roles,info)
        }
        mutating func report() throws {
            let metrics:Row=try raw(w.appendingPathComponent("inventory.json"))
            let rejection=inputs.scans.values.filter{$0["admission"] as? String=="excluded"}.count
            let unknown=inputs.scans.values.filter{$0["admission"] as? String=="pending"}.count
            let counts:Row=["archive":metrics,"admitted":inputs.source.count,"excluded":rejection,"pending":unknown,
                 "petProposals":inputs.heroes.count,"verifiedPetSources":valid.count,"objectBoxes":inputs.jobs.count,
                 "eligibleBackgrounds":inputs.scenery.count,"eligibleObjects":inputs.props.count,"standardCount":outputs.filter{$0["version"] as? String=="C01"}.count]
            if inputs.checks.contains(where:{$0["status"] as? String=="error"}) || unknown>0 {errors.append("incomplete_input_evidence")}
            let evidence=sources.sorted().map{ id -> Row in
                let row=inputs.scans[id]!
                var themes=Set(row["themes"] as? [String] ?? [])
                if valid[id] != nil {themes.insert("pets")}
                if inputs.scenery.contains(where:{$0.origin==id}) {themes.insert("nature")}
                for i in inputs.props where i.job.photo==id {
                    switch i.part {
                    case .fruit,.blossom,.greenery: themes.insert("nature")
                    case .platter,.confection:themes.insert("food")
                    default:themes.insert("objects")
                    }
                }
                return ["id":id,"sourceName":inputs.source[id]!["sourceName"]!,"sourceSHA256":inputs.source[id]!["digest"]!,"admission":row["admission"]!,"themes":themes.sorted(),"quality":row["quality"]!,"score":row["originalScore"]!]
            }
            for s in inputs.source.values {
                try Task.checkCancellation()
                let url=URL(fileURLWithPath:s["path"] as! String)
                guard try digest(url)==s["digest"] as? String else{throw Problem.invalid}
            }
            guard errors.isEmpty,let state=outputs.first?["version"] as? String,
                  outputs.allSatisfy({$0["version"] as? String==state}) else {throw Problem.pending}
            let modeReasons=["C01":"完整宠物、可用道具和独立背景均可分配",
                "C02":"已有宠物和道具，缺少可独立使用的背景，改用固定天空",
                "C03":"无适用承托搭配，保留整幅宠物照并使用图库背景",
                "C04":"只有合格宠物照可用，使用固定天空和原照斜框",
                "C05":inputs.scans.isEmpty ? "未发现支持的照片，仅绘制固定设计":"没有可用的承托组合或可整张展示的单宠原片，仅绘制固定设计"]
            let report:Row=["template":inputs.design.template,"version":inputs.design.version,
                "pipeline":"Apple Vision + Swift local","fallback":state != "C01","reason":modeReasons[state]!,
                "counts":counts,"size":inputs.design.canvas,"externalAPICalls":0,"manualPhotoChoices":0,"fullAlbumState":state,
                "scores":"clarity 35%, exposure 25%, framing 25%, colour 15%","sources":evidence,
                "attempts":attempts,"outputs":outputs,"pending":errors,"missing":missing.sorted()]
            try put(report,out.appendingPathComponent("run.json"))

        }
    }
}
