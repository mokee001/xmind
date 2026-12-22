宠物盯 · 自动照片模板 0.3.0

支持环境
  Apple Silicon（M 系列）Mac，macOS 14+。
  Xcode Command Line Tools（Swift 5.9+）与 Python 3.9+。
  不支持在 iPhone/iPad 上直接运行；Intel Mac 未纳入支持范围。
  使用 Apple 系统框架与 Python 标准库，无 pip/npm、API Key 或付费模型依赖。
  图片处理均在本机。iCloud 图库文件需先下载到 Mac，并允许 Terminal 读取。

启动（只需指定图库，不需要指定照片或蒙版）
  1. 将 ZIP 解压到可写文件夹；运行包和输出目录应位于图库以外。
  2. 双击 run.command，选择图库文件夹。
     或在终端执行：sh "/解压位置/pet-stare/run.command" "/完整图库路径"
  3. 等待扫描、自动选片、真实模型加工和合成。终端最后显示 OUTPUT 目录。
     打开该目录下 review.html，查看两版海报、原片/加工对照及逐位置来源。

  检查依赖：python3 --version；xcrun swiftc --version。
  如缺命令行工具，可运行 xcode-select --install，安装完成后再启动。
  每次运行重新编译原生程序并创建 runs/<时间-随机编号>/，不复用旧加工文件。

可选参数
  sh run.command "/图库" --seed 42 --species auto
  sh run.command "/图库" --output "/尚不存在的输出目录"
  同次输出 lemon.png（seed）与 alternate.png（seed+1），均为 1500×2668 PNG。
  参数 --species 可选 auto/cat/dog。失败后请使用新输出目录重跑。
  命令可从任意工作目录执行；路径含空格、中文时加引号。

正式兜底
  ≥9 张合格原片：全候选联合选片、9 个不同原片填满九槽。
  1–8 张：优先中央，再填侧边和画布边缘；不放宽准入，不重复原片。
         空位的照片、彩底、边框、短句一同隐藏，固定标题和徽标保留。
  0 张：扫描成功后仅输出纸底、通用标题与徽标，不调用抠图。
       空目录零模型调用；有照片但均不合格时，分析调用照实记录。
  失败：图库读取、解码、模型、加工或渲染错误均非零退出，记录原因；
       不冒充零张兜底，不发布最终海报。详见 failure.json 和 logs/。

本次输出
  lemon.png / alternate.png    新生成的两版海报
  运行记录.txt / review.html   简要记录与本轮对照预览
  *.plan.json                 每个位置的原片、哈希、抠图/蒙版路径、裁切和文案
  processed/<原片SHA256>/      本轮生成的抠图、蒙版、调光原图、处理记录及原始对照
  scan/scan.private.json      全图库清单、解码、分析结果与模型调用
  selection.json              候选、排除原因与规则状态
  report.json                 图片/候选/加工数量、模型次数、兜底与运行环境
  model-calls.json             Apple Vision 实际 request、revision、状态与错误
  artifacts.json              本轮加工文件与海报的 SHA256
  template.snapshot.json      本轮实际使用的配置快照
  run.json / logs/             运行编号、状态、编译和原生输出日志

复核本轮文件与原片（不会重新加工）
  python3 "/解压位置/pet-stare/src/verify_run.py" "/本次输出目录" --check-sources

固定素材与边界
  背景、椭圆、边框、重复标题和徽标均由包内配置与代码绘制，索引见
  config/design-assets.json，无包外位图或字体下载依赖。系统字体缺失时回退系统粗体。
  config/template.json 为执行配置；布局索引为派生数据。模型由系统 Vision 提供，
  不把聊天人工看图当作模型调用，不包含旧选片、照片、预抠图或旧成品。
  原图只读；曝光和毛发修正不生成替代五官。复杂遮挡仍需检查实际成片。
  运行细则、兜底条件和未测范围见 docs/portable.md。

验证范围
  最终 ZIP 的解压实测记录和海报随交付单独提供，验证范围为：
  “本机解压实测通过，跨设备未实测”。具体系统、数量和调用以本次记录为准。
  不代表所有 macOS 14+、狗图库或 iOS 已实测；最终视觉批准单独记录。

开发检查与重新打包
  python3 -m unittest discover -s tests -v
  python3 src/release.py "/尚不存在的运行包.zip"
  打包白名单不含任何用户照片、运行产物或缓存。
