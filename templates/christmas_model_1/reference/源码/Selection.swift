import Foundation
import CoreGraphics
import ImageIO
import CryptoKit

struct Candidate:Codable {
    let source, hash: String
    var status="pending"
    var width=0,height=0
    var quality=0.0, block=0.0, warmth=0.0
    var signature:String?
    var metrics:PixelMetrics?
    var vision:Observation?
    var family="unknown"
}
private func appearance(_ img:CGImage) throws -> (String,Double,Double) {
    let s=24, ctx=try makeContext(width:s,height:s)
    ctx.interpolationQuality = .high
    ctx.draw(img,in:CGRect(x:0,y:0,width:s,height:s))
    guard let buffer=ctx.data else {try fail("no_pixels")}
    let p=buffer.assumingMemoryBound(to:UInt8.self)
    var histogram=[Int:Int](), warmth=0, border=0
    for y in 0..<s {
        for x in 0..<s {
            let i=(y*s+x)*4
            let r=Int(p[i]),g=Int(p[i+1]),b=Int(p[i+2])
            if (r>g+36 && r>b+30) || (g>r+16 && g>b+12) {warmth+=1}
            if min(x,y,s-1-x,s-1-y)<3 {
                histogram[(r>>6)*16+(g>>6)*4+(b>>6),default:0]+=1
                border+=1
            }
        }
    }
    let digest=SHA256.hash(data:Data(bytes:buffer,count:s*s*4)).map{String(format:"%02x",$0)}.joined()
    return (digest, Double(histogram.values.sorted(by:>).prefix(3).reduce(0,+))/Double(border),Double(warmth)/Double(s*s))
}

func listPhotos(_ root:URL, ignoring:[URL]) throws ->[String] {
    let fm=FileManager.default, formats:Set<String>=["jpeg","jpg","png","heic","heif","webp","tiff","tif"]
    let prefix=root.resolvingSymlinksInPath().pathComponents
    let exclude=Set(ignoring.map{$0.resolvingSymlinksInPath().path})
    var problem:Error?
    let keys:[URLResourceKey]=[.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey]
    guard let iter=fm.enumerator(at:root,includingPropertiesForKeys:keys,options:[.skipsHiddenFiles,.skipsPackageDescendants],errorHandler:{_,error in problem=error;return false}) else {try fail("gallery_unreadable")}
    var paths=[String]()
    for case let u as URL in iter {
        let info=try u.resourceValues(forKeys:Set(keys))
        if info.isSymbolicLink==true || u.lastPathComponent=="__MACOSX" || (info.isDirectory==true && exclude.contains(u.resolvingSymlinksInPath().path)) {
            iter.skipDescendants(); continue
        }
        if info.isDirectory==true {
            if fm.fileExists(atPath:u.appendingPathComponent(".echoo-run").path) { iter.skipDescendants() }
            continue
        }
        if info.isRegularFile==true && formats.contains(u.pathExtension.lowercased()) {
            let parts=u.resolvingSymlinksInPath().pathComponents
            guard parts.starts(with:prefix) else {try fail("unexpected_gallery_path")}
            paths.append(parts.dropFirst(prefix.count).joined(separator:"/"))
        }
    }
    if let error=problem { throw error }
    return paths.sorted()
}

func scan(_ root:URL,_ files:[String],_ cfg:TemplateConfig,_ log:VisionLog) throws -> [Candidate] {
    var hashes=Set<String>(), samples=Set<String>(), records=[Candidate]()
    for (i,name) in files.enumerated() {
        let c=try autoreleasepool { () throws -> Candidate in
            let url=root.appendingPathComponent(name)
            let hash=try fileSHA256(url.path)
            var c=Candidate(source:name,hash:hash)
            guard hashes.insert(hash).inserted else { c.status="duplicate";return c }
            guard let src=CGImageSourceCreateWithURL(url as CFURL,nil),
                let props=CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString:Any],
                let w=props[kCGImagePropertyPixelWidth] as? Int,let h=props[kCGImagePropertyPixelHeight] as? Int else {
                c.status="invalid_image";return c
            }
            let rotate=(props[kCGImagePropertyOrientation] as? Int ?? 1)>=5
            c.width=rotate ? h:w; c.height=rotate ? w:h
            if min(w,h)<600 { c.status="insufficient_resolution";return c }
            let image:CGImage
            do {image=try loadImage(path:url.path,maxSize:1200)}
            catch let e as PipelineFailure {
                guard e.code=="image_decode_failed" else {throw e}
                c.status="invalid_image";return c
            }
            let m=try metrics(image)
            let (q,issues)=qualityScore(image:image,values:m)
            c.metrics=m;c.quality=q
            if let reason=issues.first(where:{$0 != "insufficient_resolution"}) {c.status=reason;return c}
            let (digest,block,warmth)=try appearance(image)
            c.signature=digest;c.block=block;c.warmth=warmth
            guard samples.insert(digest).inserted else {c.status="duplicate_pixels";return c}
            let v=try analyze(image,log:log,source:name,stage:"scan",policy:cfg.policy)
            c.vision=v
            if v.privacy>=0.70 || v.textArea>0.60 || (v.textArea>0.28 && v.privacy>=0.20) {
                c.status="risk_or_text";return c
            }
            c.status="eligible"
            if v.count>0 || v.person>0.55 { c.family="people" }
            else if !v.pets.isEmpty || v.animal>0.4 { c.family="animal" }
            else if v.food>=cfg.policy.foodConfidence { c.family="food" }
            else if v.landscape>0.3 || v.labels.contains(where:{["tree","flower","plant","outdoor"].contains($0.tag)}) { c.family="nature" }
            else { c.family="object" }
            return c
        }
        records.append(c)
        if (i+1)%20==0 || i+1==files.count {print("扫描 \(i+1)/\(files.count)");fflush(stdout)}
    }
    return records
}

struct Fit {
    let score:Int
    let match:String
}
func fit(_ item:Candidate, slot:SlotSpec, policy:Policy)->Fit {
    guard let v=item.vision,let m=item.metrics,let role=policy.roles[slot.name] else { return Fit(score:-99999999,match:"unknown") }
    let ratio=Double(item.width)/Double(item.height)
    let scale=ratio/(slot.window.width/slot.window.height)
    let keep=min(scale,1/scale)
    let visibleWidth=min(1,1/scale), visibleHeight=min(1,scale)
    let box=v.focus ?? .zero
    let cut=max(0,box.width-visibleWidth)+max(0,box.height-visibleHeight)
    var score=270*keep + 305*item.quality + 55*item.warmth - 1200*cut
    var status="free"
    if role=="background" {
        let clean=v.count==0 && v.pets.isEmpty && v.person<0.12 && v.animal<0.1
        status=clean ? "clear_scene":"relaxed_scene"
        score += (clean ? 1000000:0) + 540*item.block + 310*v.landscape
        score += 160*min(Double(min(item.width,item.height))/1800,1) - 200*v.textArea
        score -= 175*max(0,m.meanLuminance-0.43)
    } else if role=="food" {
        let ok=v.food>=policy.foodConfidence
        status=ok ? "food":"daily_substitute"
        score += (ok ? 20000:0)+240*v.food
        if v.labels.contains(where:{["dish","dinner","meal","dessert","pastry","cake","coffee","bread","sandwich","pizza","drink","tableware"].contains($0.tag)}) {score+=120}
    } else if role=="single" || role=="group" {
        let primary=slot.name=="image_03"
        // Hands or clothes alone sometimes produce a single body rectangle.
        // Require a face or independent support from the image classifier.
        let personEvidence = !v.faces.isEmpty || v.person >= 0.50
        let ok=role=="single" ? (v.count==1 && personEvidence):v.count>=2
        status=ok ? role:"daily_substitute"
        if ok {
            score += 20000 + (primary ? 2:1)*(145*v.person + min(80,box.width*100) + (v.faces.isEmpty ? 0:190))
            if role=="group" { score += min(5,Double(v.count))*15 }
        } else if role=="single" && v.count<=1 {score+=130*v.person}
        if role=="group" && v.count<2 { score += 85*keep }
    } else {
        if !v.pets.isEmpty {score += slot.name=="image_08" ? 320:215}
        if slot.name=="image_04" {score+=65*item.block}
    }
    return Fit(score:Int(score.rounded()),match:status)
}

private struct Plan {
    var total=0
    var ids=[Int](repeating:-1,count:9)
}
func assign(_ pool:[Candidate],cfg:TemplateConfig)->[String:Candidate] {
    // State is a subset of assigned slots. Processing one semantic family at
    // a time lets the first member of that family earn a single diversity bonus.
    let complete=pool.count>=9
    let slots=cfg.slots.filter{complete || $0.name != "image_bg"}
    let n=1<<slots.count, indices=Dictionary(grouping:pool.indices){pool[$0].family}
    var dp=[Plan?](repeating:nil,count:n)
    dp[0]=Plan()
    let priority=["image_03":9,"image_05":8,"image_02":7,"image_08":6,"image_06":5,"image_07":4,"image_01":3,"image_04":2]
    for family in indices.keys.sorted() {
        var used=[Plan?](repeating:nil,count:n)
        for i in indices[family]!.sorted(by:{pool[$0].hash<pool[$1].hash}) {
            let edges=slots.map{fit(pool[i],slot:$0,policy:cfg.policy).score + (complete ? 0:(priority[$0.name] ?? 0)*50000)}
            for mask in (0..<n).reversed() where used[mask] != nil || dp[mask] != nil {
                let first=(dp[mask]?.total ?? -100000000)+155
                let next=used[mask]?.total ?? -100000000
                let base=first>next ? dp[mask]! : used[mask]!
                for j in slots.indices where mask & (1<<j) == 0 {
                    let dest=mask|(1<<j), score=max(first,next)+edges[j]
                    if score > (used[dest]?.total ?? -100000000) {
                        var p=base;p.total=score;p.ids[j]=i;used[dest]=p
                    }
                }
            }
        }
        for m in 0..<n where (used[m]?.total ?? -100000000) > (dp[m]?.total ?? -100000000) {dp[m]=used[m]}
    }
    let best=dp.indices.filter{$0.nonzeroBitCount==min(9,pool.count)}.compactMap{dp[$0]}.max{$0.total<$1.total}
    var result=[String:Candidate]()
    if let best {for j in slots.indices where best.ids[j]>=0 {result[slots[j].name]=pool[best.ids[j]]}}
    return result
}
