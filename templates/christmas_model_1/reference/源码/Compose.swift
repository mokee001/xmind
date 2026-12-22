import Foundation
import CoreGraphics

struct Placement: Codable {
    let slot:String
    var source:String?
    var sourceSHA256:String?
    var selectedFocus: [Double]?
    var observation:Observation?
    var comparisonScore:Int?
    let match, processed:String
    var processedSHA256=""
    var before, after, gainEV:Double?
}
struct Report: Codable {
    let runID, templateID, version, status, startedAt, finishedAt:String
    let elapsedSeconds:Double
    let candidateCount, eligibleCount, selectedCount, year:Int
    let fallback:Bool
    let reasons:[String:Int]
    let visionCalls:[String:Int]
    let modelFailures:Int
    let slots:[Placement]
    let posterSHA256:String
    let layoutSHA256:String
}

private func focus(_ v:Observation, _ image:CGImage, _ role:String) throws -> (Double,Double) {
    if let r=v.focus {
        // Face centres stay above the vertical middle to leave room for shoulders.
        let dy = v.faces.isEmpty ? 0.0 : min(0.08,r.height*0.28)
        return (r.midX, min(1,r.midY+dy))
    }
    if role=="background" {return (0.5,0.5)}
    // Within object/food pictures favour local contrast, using a centre prior.
    let n=48, ctx=try makeContext(width:n,height:n)
    ctx.interpolationQuality = .high
    ctx.draw(image,in:CGRect(x:0,y:0,width:n,height:n))
    guard let base=ctx.data?.assumingMemoryBound(to:UInt8.self) else {try fail("no_pixels")}
    var sx=0.0,sy=0.0,sum=0.0
    for y in 1..<(n-1) {
        for x in 1..<(n-1) {
            let i=4*(y*n+x), u=(Double(x)+0.5)/Double(n), t=(Double(y)+0.5)/Double(n)
            var e=0
            for j in i..<(i+3) {
                e+=abs(Int(base[j-4])-Int(base[j+4]))+abs(Int(base[j-4*n])-Int(base[j+4*n]))
            }
            let w=min(450.0,Double(e))*(0.35+u*(1-u)*t*(1-t)*10)
            sx+=w*u; sy+=w*t;sum+=w
        }
    }
    let weight = v.food>=0.15 ? 1.20 : (v.landscape>=0.50 ? 0.40:0.92)
    return sum>0 ? (0.5+(sx/sum-0.5)*weight,0.5+(sy/sum-0.5)*weight) : (0.5,0.5)
}

func compose(cfg:TemplateConfig, configHash:String, design:URL, gallery:URL, folder:URL, original:[Candidate],
             log:VisionLog, year:Int, nickname:String, runID:String, start:Date, started:String) throws -> Report {
    let processed=folder.appendingPathComponent("processed")
    try FileManager.default.createDirectory(at:processed,withIntermediateDirectories:false)
    var candidates=original
    var placements=[Placement](), layers=[String:CGImage]()
    var chosen=[String:Candidate]()
    while true {
        let pool=candidates.filter{$0.status=="eligible"}
        chosen=assign(pool,cfg:cfg)
        guard chosen.count==min(9,pool.count),Set(chosen.values.map(\.hash)).count==chosen.count else {try fail("invalid_assignment")}
        placements.removeAll();layers.removeAll()
        var rejected=Set<String>()
        for s in cfg.slots {
            let path="processed/\(s.name).png"
            let w=Int(s.window.width.rounded()),h=Int(s.window.height.rounded())
            guard let item=chosen[s.name] else {
                layers[s.name]=try makeFestiveCard(slot:s.name,width:w,height:h)
                placements.append(Placement(slot:s.name,match:"festive_illustration",processed:path))
                continue
            }
            try autoreleasepool {
                let url=gallery.appendingPathComponent(item.source)
                guard try fileSHA256(url.path)==item.hash else {try fail("source_changed_during_run")}
                let image=try loadImage(path:url.path,maxSize:max(2700,2*max(w,h)))
                let obs=try analyze(image,log:log,source:item.source,stage:"process",policy:cfg.policy)
                let role=cfg.policy.roles[s.name]!
                let (x,y)=try focus(obs,image,role)
                let output=try cropForFill(image,targetWidth:w,targetHeight:h,focusX:x,focusY:y)
                let m=try metrics(output)
                if m.highlightFraction>0.32 || m.sharpness<0.009 || obs.privacy>0.75 || obs.textArea>0.65 {
                    rejected.insert(item.hash)
                    return
                }
                if let first=item.vision, role=="background", first.count==0 && first.pets.isEmpty,
                   (obs.count>0 || !obs.pets.isEmpty) {
                    if let i=candidates.firstIndex(where:{$0.hash==item.hash}) {candidates[i].vision=obs}
                    return
                }
                let fitResult=fit(item,slot:s,policy:cfg.policy)
                placements.append(Placement(slot:s.name,source:item.source,sourceSHA256:item.hash,selectedFocus:[x,y],
                    observation:obs,comparisonScore:fitResult.score,match:fitResult.match,processed:path,before:m.meanLuminance))
                layers[s.name]=output
            }
        }
        if placements.count==9 {break}
        for i in candidates.indices where rejected.contains(candidates[i].hash) {candidates[i].status="processing_review_failed"}
    }
    try writeJSON(candidates,path:folder.appendingPathComponent("candidates.json").path)
    let means=placements.compactMap{$0.before}.sorted()
    let target=means.isEmpty ? 0.0:min(cfg.policy.maxLight,max(cfg.policy.minLight,means[means.count/2]))
    for i in placements.indices {
        let p=placements[i]
        guard var image=layers[p.slot] else {try fail("missing_output")}
        if let before=p.before {
            let ev=min(cfg.policy.maxGain,max(-cfg.policy.maxGain,log2(target/max(before,0.04))))
            image=try exposureAdjusted(image,ev:ev)
            let stats=try metrics(image)
            guard stats.highlightFraction<=0.32 else {try fail("highlight_review_failed")}
            placements[i].gainEV=ev
            placements[i].after=stats.meanLuminance
        }
        let path=folder.appendingPathComponent(p.processed).path
        try saveImage(image,path:path)
        placements[i].processedSHA256=try fileSHA256(path)
    }
    layers.removeAll()
    let ctx=try makeContext(width:cfg.canvasWidth,height:cfg.canvasHeight)
    ctx.translateBy(x:0,y:CGFloat(cfg.canvasHeight))
    ctx.scaleBy(x:1,y:-1)
    func asset(_ name:String)throws->CGImage {try loadImage(path:design.appendingPathComponent(name).path,maxSize:4096)}
    for (slot,p) in zip(cfg.slots,placements) {
        let path=folder.appendingPathComponent(p.processed).path
        guard slot.name==p.slot,try fileSHA256(path)==p.processedSHA256 else {try fail("processed_hash_mismatch")}
        let layer=try loadImage(path:path,maxSize:4096)
        guard layer.width==Int(slot.window.width.rounded()),layer.height==Int(slot.window.height.rounded()) else {try fail("processed_dimensions")}
        try drawSlot(ctx,image:layer,slot:slot)
        if slot.name=="image_bg" {
            try drawCalendar(ctx,base:asset(cfg.calendarAsset),yearAsset:asset(cfg.yearAsset),year:year)
        }
    }
    try drawImageTopLeft(ctx,image:asset(cfg.foregroundAsset),rect:CGRect(x:0,y:0,width:cfg.canvasWidth,height:cfg.canvasHeight))
    try drawSignature(ctx,nickname:nickname)
    guard let poster=ctx.makeImage() else {try fail("poster_creation_failed")}
    let dest=folder.appendingPathComponent("poster.png")
    try saveImage(poster,path:dest.path)
    try saveImage(resized(poster,width:900,height:1200),path:folder.appendingPathComponent("preview.jpg").path,jpeg:true)
    let reasons=Dictionary(grouping:candidates,by:\.status).mapValues{$0.count}
    return Report(runID:runID,templateID:cfg.templateID,version:cfg.version,
                  status:chosen.count==9 ? "standard":(chosen.isEmpty ? "empty":"partial"),
                  startedAt:started,finishedAt:timestamp(),elapsedSeconds:Date().timeIntervalSince(start),
                  candidateCount:candidates.count,eligibleCount:reasons["eligible"] ?? 0,
                  selectedCount:chosen.count,year:year,fallback:chosen.count<9,reasons:reasons,
                  visionCalls:log.calls,modelFailures:log.failed,slots:placements,
                  posterSHA256:try fileSHA256(dest.path),layoutSHA256:configHash)
}
