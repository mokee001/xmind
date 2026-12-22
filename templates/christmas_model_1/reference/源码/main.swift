import Foundation
import AppKit
import UniformTypeIdentifiers

let fm=FileManager.default
let binaryDir=URL(fileURLWithPath:CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
let design=binaryDir.appendingPathComponent("设计快照")
let runID=UUID().uuidString
let start=Date(), started=timestamp()
var folder:URL?
var stage="options"

func readConfig() throws -> (TemplateConfig,String) {
    let layout=design.appendingPathComponent("layout.json")
    let cfg=try JSONDecoder().decode(TemplateConfig.self,from:Data(contentsOf:layout))
    let expected=["image_bg"]+(1...8).map{"image_0\($0)"}
    guard cfg.templateID=="christmas_model_1", cfg.version=="1.0.0", cfg.canvasWidth==1800,cfg.canvasHeight==2400,
          cfg.slots.map(\.name)==expected,Set(cfg.policy.roles.keys)==Set(expected),
          Set(cfg.policy.roles.values).isSubset(of:["background","food","group","single","free"]),
          (0...1).contains(cfg.policy.foodConfidence),(0...1).contains(cfg.policy.personConfidence),
          (0...1).contains(cfg.policy.minLight),(cfg.policy.minLight...1).contains(cfg.policy.maxLight),
          (0...1.5).contains(cfg.policy.maxGain) else {try fail("invalid_template_config")}
    for s in cfg.slots {
        guard (10...2400).contains(s.window.width),(10...2400).contains(s.window.height),
              s.name=="image_bg" || (s.paper != nil && s.mat != nil && s.inner?.count==2 && s.shadow != nil)
            else {try fail("invalid_template_slot")}
    }
    let assets = [(cfg.foregroundAsset,1800,2400),(cfg.calendarAsset,1455,1887),(cfg.yearAsset,179,61)]
    for (name,w,h) in assets {
        guard !name.contains("/"),name.hasSuffix(".png") else {try fail("invalid_asset_name")}
        let image=try loadImage(path:design.appendingPathComponent(name).path,maxSize:4096)
        guard image.width==w && image.height==h else {try fail("invalid_asset_size")}
    }
    return (cfg,try fileSHA256(layout.path))
}

func galleryURL(_ input:URL, _ temp:URL)throws->URL {
    var dir:ObjCBool=false
    guard fm.fileExists(atPath:input.path,isDirectory:&dir),fm.isReadableFile(atPath:input.path)
        else {try fail("gallery_not_readable")}
    if dir.boolValue {return input.resolvingSymlinksInPath()}
    guard input.pathExtension.lowercased()=="zip" else {try fail("expected_folder_or_zip")}
    try fm.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    let proc=Process()
    proc.executableURL=URL(fileURLWithPath:"/usr/bin/ditto")
    proc.arguments=["-x","-k","--norsrc",input.path,temp.path]
    proc.standardInput=FileHandle.nullDevice
    try proc.run();proc.waitUntilExit()
    guard proc.terminationStatus==0 else {try fail("archive_extraction_failed_\(proc.terminationStatus)")}
    return temp.resolvingSymlinksInPath()
}

func summary(_ r:Report) -> String {
    let labels=["standard":"标准版","partial":"照片不足，使用圣诞卡纸补位","empty":"无合格照片，使用完整圣诞插画版"]
    let matches=["single":"单人","food":"食物或饮品","group":"多人","daily_substitute":"偏好不足，用日常照","free":"日常","clear_scene":"背景未检出人或动物","relaxed_scene":"背景条件放宽","festive_illustration":"本次绘制的圣诞插画"]
    let relaxed = r.slots.filter { ["relaxed_scene","daily_substitute"].contains($0.match) }.map(\.slot)
    let illustration = r.slots.filter { $0.source == nil }.count
    var rows=["# christmas_model_1 · \(r.version)","", "运行编号 `\(r.runID)`，开始于 \(r.startedAt)。耗时 \(String(format:"%.2f",r.elapsedSeconds)) 秒。","",
              "输入 \(r.candidateCount) 张，合格且去重后 \(r.eligibleCount) 张，自动采用 \(r.selectedCount) 张。\(labels[r.status] ?? r.status)。",
              "插画补位 \(illustration) 处。放宽内容偏好的位置为 \(relaxed.isEmpty ? "无" : relaxed.joined(separator:"、"))。",
              "本次合成为 \(r.year) 年 12 月，1800 × 2400 像素。照片裁剪与亮度由本机处理。","",
              "| 位置 | 原片相对路径 | 本次加工文件 | 用途 |","|---|---|---|---|"]
    for p in r.slots {
        let file=(p.source ?? "—").replacingOccurrences(of:"|",with:"／").replacingOccurrences(of:"\n",with:" ")
        rows.append("| \(p.slot) | `\(file)` | `\(p.processed)` | \(matches[p.match] ?? p.match) |")
    }
    rows+=["","## Apple Vision","","扫描和入选加工分开统计。共成功 \(r.visionCalls.values.reduce(0,+)) 次请求，失败 \(r.modelFailures) 次。外部模型调用 0 次。",""]
    for key in r.visionCalls.keys.sorted(){rows.append("- \(key) × \(r.visionCalls[key]!)")}
    rows+=["","## 处理统计",""]
    for key in r.reasons.keys.sorted(){rows.append("- \(key) × \(r.reasons[key]!)")}
    rows+=["","海报 SHA-256 为 `\(r.posterSHA256)`。每张原片与成图用文件的校验值在 report.json 中。"]
    return rows.joined(separator:"\n")+"\n"
}

func execute() throws {
    var args=Array(CommandLine.arguments.dropFirst())
    var input:URL?, output:URL?
    var nickname="", year=Calendar(identifier:.gregorian).component(.year,from:Date())
    while !args.isEmpty {
        let key=args.removeFirst()
        switch key {
        case "--out","--nickname","--year":
            guard !args.isEmpty else {try fail("missing_option_value")}
            let value=args.removeFirst()
            if key=="--out" {output=URL(fileURLWithPath:value)}
            else if key=="--year" {
                guard let n=Int(value),(1900...9999).contains(n) else {try fail("invalid_year")}
                year=n
            } else {nickname=value}
        case "--help","-h":
            print("Start.command [图库文件夹或 ZIP] [--out 输出目录] [--nickname 昵称] [--year 年份]");return
        default:
            guard !key.hasPrefix("-"),input==nil else {try fail("unknown_argument")}
            input=URL(fileURLWithPath:key)
        }
    }
    let gui=input==nil
    if gui {
        let app=NSApplication.shared
        app.setActivationPolicy(.accessory);app.activate(ignoringOtherApps:true)
        let panel=NSOpenPanel()
        panel.title="选择照片文件夹或 ZIP"
        panel.prompt="生成圣诞海报"
        panel.canChooseDirectories=true;panel.canChooseFiles=true;panel.allowsMultipleSelection=false
        panel.allowedContentTypes=[.folder,.zip]
        guard panel.runModal() == .OK,let selected=panel.url else {try fail("cancelled")}
        input=selected
    }
    guard let input=input?.standardizedFileURL else {try fail("gallery_required")}
    let parent=output ?? input.deletingLastPathComponent()
    let run=parent.appendingPathComponent("Christmas-\(runID)")
    try fm.createDirectory(at:run,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    folder=run
    try Data(runID.utf8).write(to:run.appendingPathComponent(".echoo-run"),options:.withoutOverwriting)
    print("输出目录 \(run.path)");fflush(stdout)
    stage="layout"
    let (cfg,hash)=try readConfig()
    stage="input"
    let temp=fm.temporaryDirectory.appendingPathComponent("echoo-input-\(runID)")
    defer {if fm.fileExists(atPath:temp.path) {try? fm.removeItem(at:temp)}}
    let gallery=try galleryURL(input,temp)
    guard gallery.path != binaryDir.deletingLastPathComponent().path,
          !fm.fileExists(atPath:gallery.appendingPathComponent(".echoo-run").path)
        else {try fail("expected_original_gallery")}
    let names=try listPhotos(gallery,ignoring:[run,binaryDir.deletingLastPathComponent()])
    print("候选文件 \(names.count) 张");fflush(stdout)
    let log=try VisionLog(run)
    stage="scan"
    let items=try scan(gallery,names,cfg,log)
    try writeJSON(items,path:run.appendingPathComponent("candidates.json").path)
    stage="process"
    let report=try compose(cfg:cfg,configHash:hash,design:design,gallery:gallery,folder:run,original:items,log:log,
                           year:year,nickname:nickname,runID:runID,start:start,started:started)
    stage="report"
    try writeJSON(report,path:run.appendingPathComponent("report.json").path)
    try summary(report).write(to:run.appendingPathComponent("生成记录.md"),atomically:true,encoding:.utf8)
    print("完成 \(report.status) · \(report.selectedCount) 张不同原图 · \(run.appendingPathComponent("poster.png").path)")
    if gui {NSWorkspace.shared.activateFileViewerSelecting([run.appendingPathComponent("poster.png")])}
}

do {try execute()} catch {
    var reason=(error as? PipelineFailure)?.code ?? "\((error as NSError).domain)/\((error as NSError).code) \(error.localizedDescription)"
    var result=["runID":runID,"time":timestamp(),"stage":stage,"status":"failed"]
    if let e=error as? VisionFailure {
        result["stage"]=e.stage;result["source"]=e.source;result["request"]=e.model
        result["status"]="vision_failed"
        reason="Apple Vision \(e.model) · \(e.source) · \(e.reason)"
    }
    result["reason"]=reason
    if let folder=folder {try? writeJSON(result,path:folder.appendingPathComponent("error.json").path)}
    fputs("未生成有效结果 [\(stage)] \(reason)\n",stderr)
    exit(reason=="cancelled" ? 130:2)
}
