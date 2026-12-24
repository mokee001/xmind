import Foundation
import CryptoKit
import ImageIO

typealias Row = [String:Any]
enum Failure:Error { case missingEvidence, wrongHash, invalidOutput, invalidAudit, invalidPath }
let fm=FileManager.default
func json(_ url:URL)throws -> Row {
    guard let obj=try JSONSerialization.jsonObject(with:Data(contentsOf:url)) as? Row else {throw Failure.missingEvidence}
    return obj
}
func checkFile(_ file:URL,_ expected:String,_ poster:Bool = false) throws {
    let data=try Data(contentsOf:file,options:.mappedIfSafe)
    guard SHA256.hash(data:data).map({String(format:"%02x",$0)}).joined()==expected else {throw Failure.wrongHash}
    guard let src=CGImageSourceCreateWithData(data as CFData,nil),let image=CGImageSourceCreateImageAtIndex(src,0,nil),
          !poster || (image.width==1800 && image.height==2400) else {throw Failure.invalidOutput}
}
func safe(_ s:String) -> String {
    s.components(separatedBy:.newlines).joined(separator:" ").replacingOccurrences(of:"|",with:"／").replacingOccurrences(of:"\u{60}",with:"ˋ")
}
func publish()throws {
    guard CommandLine.arguments.count==4 else {throw Failure.invalidPath}
    let temp=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
    let final=URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
    let logs=final.appendingPathComponent("logs")
    let staging=temp.appendingPathComponent("result")
    let record=staging.appendingPathComponent("run.json")
    var run=try json(record)
    var calls=0, requests=[String:Int](), operations=[String:Int](), stages=[String:Int]()
    let files=try fm.contentsOfDirectory(at:logs,includingPropertiesForKeys:nil).filter{$0.lastPathComponent.hasPrefix("vision-") && $0.pathExtension=="json"}
    for f in files {
        let a=try json(f)
        guard a["error"]==nil,let phase=a["stage"] as? String,let n=a["performCalls"] as? Int,
              let types=a["requests"] as? [String:Int],let extra=a["resultOperations"] as? [String:Int] else {throw Failure.invalidAudit}
        calls+=n
        stages[phase,default:0]+=n
        for (k,v) in types {requests[k,default:0]+=v}
        for (k,v) in extra {operations[k,default:0]+=v}
    }
    guard let posters=run["outputs"] as? [Row],!posters.isEmpty,let counts=run["counts"] as? Row,
          let archive=counts["archive"] as? [String:Int],let total=archive["input"],let unique=archive["unique"],
          let count=counts["admitted"] as? Int,let state=run["fullAlbumState"] as? String,
          let why=run["reason"] as? String,let used=run["sources"] as? [Row],
          stages["scan-cli"] != nil, stages["engine-cli"] != nil,
          unique>0 || (state=="C05" && calls==0), count==0 || (stages["discover-cli"] ?? 0)>0
          else {throw Failure.invalidAudit}
    if ["C01","C02"].contains(state) {
        guard ["pets-cli","items-cli","render-cli"].allSatisfy({(stages[$0] ?? 0)>0}),
              (requests["VNGenerateForegroundInstanceMaskRequest"] ?? 0)>0 else {throw Failure.invalidAudit}
    }
    let requestCount=requests.values.reduce(0,+)
    run["vision"]=["performCalls":calls,"requestCount":requestCount,"requests":requests,"resultOperations":operations,"phaseCalls":stages] as Row
    let fallback=state=="C01" ? "否":"是"
    var markdown="# 宠物星球 · 本机运行记录\n\n"
    markdown+="候选 \(total) 张，去重后 \(unique) 张，通过初筛 \(count) 张。共使用 \(used.count) 张原片，生成 \(posters.count) 张 1800 × 2400 海报。\n\n"
    markdown+="分档 \(state)，是否兜底为「\(fallback)」。\(why)。\n\n"
    markdown+="Apple Vision 在本机执行 \(calls) 批，共 \(requestCount) 项请求。无外部 API 调用。Swift 负责分配，Core Graphics 与 Accelerate 负责绘制和成像。\n\n"
    if !requests.isEmpty {
        markdown+=requests.keys.sorted().map{"- \($0) × \(requests[$0]!)"}.joined(separator:"\n")+"\n\n"
    }
    let titles=["ribbons":"格纹带与珠链轨道","back":"底景","inset":"框内景","pet":"宠物","ride":"主道具","frame":"相框","stars":"星芒","corner":"角落球体","shadow":"接触阴影","accessory":"配饰","portrait":"整张原照","background":"背景景片","center":"中心星"]
    var copied=Set<String>()
    let assets=temp.appendingPathComponent("selected",isDirectory:true)
    try fm.createDirectory(at:assets,withIntermediateDirectories:false)
    for poster in posters {
        guard let name=poster["file"] as? String,!name.contains("/"),name.hasSuffix(".png"),
              let sha=poster["sha256"] as? String,let slots=poster["slots"] as? [Row],
              let ids=poster["sourceIDs"] as? [String], Set(ids)==Set(slots.compactMap{$0["sourceID"] as? String}),
              poster["version"] as? String == state else {throw Failure.invalidOutput}
        try checkFile(staging.appendingPathComponent(name),sha,true)
        markdown+="## \(name)\n\n| 位置 | 图库原片 | 本次实际文件或绘制方式 |\n|---|---|---|\n"
        for row in slots {
            guard let key=row["slot"] as? String,let processing=row["processing"] as? String else {throw Failure.missingEvidence}
            let title=titles[key] ?? key
            if row["status"] as? String=="omitted_occluded" {markdown+="| \(title) | — | 遮挡，未绘制 |\n";continue}
            if let path=row["file"] as? String {
                guard path.hasPrefix("work/"),!path.split(separator:"/").contains(".."),path.hasSuffix(".png"),
                      let hash=row["sha256"] as? String,let original=row["sourceName"] as? String else {throw Failure.invalidPath}
                let file=temp.appendingPathComponent(path)
                let dest=assets.appendingPathComponent(String(path.dropFirst(5)))
                if copied.insert(path).inserted {
                    try fm.createDirectory(at:dest.deletingLastPathComponent(),withIntermediateDirectories:true)
                    try fm.copyItem(at:file,to:dest)
                }
                try checkFile(dest,hash)
                markdown+="| \(title) | \(safe(original)) | \u{60}\(path)\u{60} |\n"
            }else{
                let from=(row["inputSlots"] as? [String] ?? []).map{titles[$0] ?? $0}.joined(separator:"、")
                markdown+="| \(title) | \(from.isEmpty ? "模板绘制":from) | \(processing) |\n"
            }
        }
        markdown+="\n"
        if let checks=poster["checks"] as? Row {
            guard let detail=checks["composition"] as? Row, detail["accepted"] as? Bool==true,
                  let area=detail["visiblePropArea"] as? Double,let subject=detail["petArea"] as? Double,
                  let edges=detail["distinctEdgeFraction"] as? Double else {throw Failure.invalidAudit}
            markdown+=String(format:"缩略图复核通过。宠物占画面 %.1f%%，可见道具占 %.1f%%，采样轮廓中有 %.1f%% 的边缘与周围形成明显反差。\n\n",subject*100,area*100,edges*100)
        }
        if let proof=poster["speciesPerView"] as? [Bool],proof.count==3 {
            let flags=proof.map{$0 ? "检出":"未检出"}
            markdown+="物种复核结果为大图\(flags[0])、缩略图\(flags[1])、独立抠图\(flags[2])。接触检查只评估二维像素覆盖。\n\n"
        }
    }
    let elapsed=max(0,Int(Date().timeIntervalSince1970)-(Int(CommandLine.arguments[3]) ?? 0))
    run["secondsThroughVerification"]=elapsed
    run["system"]=ProcessInfo.processInfo.operatingSystemVersionString
    run["timestampUTC"]=ISO8601DateFormatter().string(from:Date())
    run["runID"]=final.lastPathComponent
    markdown+="从启动到文件复核用时约 \(elapsed) 秒，含本机编译。文件路径相对于本轮输出目录，详细摘要和选择过程保存在 result/run.json。\n"
    try JSONSerialization.data(withJSONObject:run,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]).write(to:record,options:.atomic)
    try markdown.write(to:staging.appendingPathComponent("record.md"),atomically:true,encoding:.utf8)
    try fm.moveItem(at:assets,to:final.appendingPathComponent("work"))
    try fm.moveItem(at:staging,to:final.appendingPathComponent("result"))
    print("已核验 \(posters.count) 张海报和 \(copied.count) 份素材，\(state)。\(why)。")
}
do {try publish()} catch {
    fputs("成品或调用记录复核失败，\(error)\n",stderr)
    exit(1)
}
