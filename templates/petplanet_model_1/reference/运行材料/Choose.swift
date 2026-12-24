import AppKit
let app=NSApplication.shared
app.setActivationPolicy(.accessory)
app.activate(ignoringOtherApps:true)
let picker=NSOpenPanel()
picker.canChooseFiles=true
picker.canChooseDirectories=true
picker.allowsMultipleSelection=false
picker.resolvesAliases=true
picker.title="宠物星球"
picker.message="选择已下载到本机的照片文件夹或 ZIP 图库。"
picker.prompt="开始生成"
guard picker.runModal() == .OK, let url=picker.url else {exit(130)}
print(url.path)
