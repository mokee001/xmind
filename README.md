# EchOooo 模板归档

`nicetemplate` 只收录已通过真机上屏验证的模板版本。每次修订均需重新核对对应的显示回执和实屏画面。点击名称可查看完整素材和配置。程序可读取 [catalog.json](catalog.json) 中的模板 ID、App 入口、版本、尺寸和验证记录。`verifiedThrough` 记录最近一次验收日期，`appRevision` 指向宿主 App 的源码基线。

| 模板 | App 入口 | 版本 | 成图尺寸 | 当前版本 E590 验证 |
| --- | --- | --- | --- | --- |
| [宝丽来拍立得](assets/templates/template_1/) | 首次出图 / 拍立得 | 1.0.0 | 2000 × 2668 | 2026-10-29 |
| [宠物公园](assets/templates/five_pet/) | 宠物&儿童 → 宠物公园 | 0.3.0 | 1800 × 2400 | 2026-12-23 |
| [色彩漫步](assets/templates/colorwalk_model_1/) | 日常 → 颜色 | 0.8.3-no-cutout | 1800 × 2400 | 2026-12-21 |
| [6767](assets/templates/cool_model_1/) | 日常 → 抽象 | 1.0.0-ios.1 | 1800 × 2400 | 2026-12-18 |
| [镭射贴纸](assets/templates/sticker_model_1/) | 日常 → 抽象 | 0.2.5 | 1800 × 2400 | 2026-12-21 |
| [颜色验证码](assets/templates/colorwalk_model_2/) | 更多主题 → 颜色 | 0.4.0 | 1800 × 2400 | 2026-12-22 |
| [宠物盯](assets/templates/petshare_model_1/) | 更多主题 → 宠物&儿童 | 0.3.0 | 1800 × 2400 | 2026-12-22 |
| [宠物星球 Pet Planet](assets/templates/petplanet_model_1/) | 更多主题 → 宠物&儿童 | 1.2.0 | 1800 × 2400 | 2026-12-24 |
| [圣诞限定](assets/templates/christmas_model_1/) | 更多主题 → 圣诞 | 1.0.0 | 1800 × 2400 | 2026-12-22 |
| [旅行日记](assets/templates/traveljournal_model_1/) | 更多主题 → 日常 | 1.0.0 | 1800 × 2400 | 2026-12-22 |
| [那年今日老黄历](assets/templates/calendar_model_1/) | 更多主题 → 日常 | 1.0.0 | 1800 × 2400 | 2026-12-22 |
| [我的日常](assets/templates/dailylife_model_1/) | 更多主题 → 日常 | 0.5.15 | 1800 × 2400 | 2026-12-22 |
| [超赞 gogo](assets/templates/go_model_1/) | 更多主题 → 抽象 | 1.0.2 | 1800 × 2400 | 2026-12-23 |

色彩漫步 0.8.3 增加人像曝光校正，并将校正后仍缺少高光层次的显著人脸照片从选片、局部复用及重排中排除。2026-12-21 已完成线上更新，iPhone 15 Pro 发起的新投屏通过 E590 显示回执和现场目视确认。具体规则与验证范围见[本次更新记录](docs/colorwalk-0.8.3-20261221.md)。

## 各模板如何生成

- **宝丽来拍立得**使用 8 张照片。首次出图由 [iPhone 渲染](photo-wall-app/modules/local-photo-curation/ios/FirstDisplayRenderer.swift)，常规生成复用[云端模板](backend/template_packages.py)。两端使用相同的布局、字体和背景。
- **宠物公园**沿用五宠拼贴 0.3.0。优先选择 Apple Vision 标记的宠物照片，每批最多 8 张新候选。iPhone 抠图后由[云端对照透明图四边](backend/five_pet_job.py)，交给[模板联合排位](backend/five_pet_selector.py)。保留能入画的照片，满 5 张或候选用尽后由 [iPhone 原生合成](photo-wall-app/modules/echoo-engine/Sources/EchooApple/FivePetRenderer.swift)。
- **色彩漫步**由 iPhone 完成 Vision 预检，云端[选片并合成 PNG](backend/daily_color_worker.py)。App 投屏无需 Mac。随包的 Mac 脚本保留作原始交付参考。
- **6767**由云端[选片并生成 SVG](backend/daily_abstract.py)，iPhone 处理指定前景并[渲染成图](photo-wall-app/modules/local-photo-curation/ios/DailyTemplateRunner.swift)。本分支包含修正顶部留白和底部裁切的 iOS 代码，仅更新素材包不会带入这项修复。
- **镭射贴纸**使用 [iPhone 原生处理与渲染](photo-wall-app/modules/local-photo-curation/ios/StickerTemplate.swift)和[云端联合选片](backend/daily_native.py)。最多使用 5 张不同照片，缺图时逐个位置使用原稿素材。0.2.5 已换成 [A 款整条红封面](docs/sticker-0.2.5-20261221.md)。
- **颜色验证码**使用 [iPhone Vision 和原生合成](photo-wall-app/modules/local-photo-curation/ios/ColorwalkTwo.swift)。云端逐张分析通过初筛的预览，核对实际裁切范围和背景露出区域的颜色，再复核成图。无合适背景时使用同色渐变。详见[0.4.0 真机验收记录](docs/colorwalk-2-0.4.0-20261222.md)。
- **宠物盯**在「宠物&儿童」单独提供。iPhone 使用 [Vision 识别和抠图](photo-wall-app/modules/local-photo-curation/ios/PetShareVision.swift)，由[云端联合选片](backend/petshare.py)并在 [iPhone 原生合成](photo-wall-app/modules/local-photo-curation/ios/PetShareRenderer.swift)。最多使用 9 张猫狗照片，空位连同边框和短句一起隐藏。详见[接入和验收记录](docs/petshare-0.3.0-20261222.md)。
- **宠物星球 Pet Planet** 在 iPhone 端通过 [Apple Vision 和本地合成程序](photo-wall-app/modules/local-photo-curation/ios/PetPlanet/) 选片、抠图并绘制。极繁版最多绘制 9 件相册小物和 26 枚景片贴纸。相册素材不足时按可用宠物、承托物和背景降级。另附 [Mac 独立运行包源码和设计快照](templates/petplanet_model_1/reference/)。
- **圣诞限定**使用一张背景和八张拍立得。iPhone 用 [Vision 识别和加工照片](photo-wall-app/modules/local-photo-curation/ios/ChristmasVision.swift)，[云端去重并为九个位置选片](backend/christmas.py)，再由 [iPhone 绘制十二月月历](photo-wall-app/modules/local-photo-curation/ios/ChristmasGraphics.swift)。缺少照片时用节日插画补位。署名在手机上绘制，原片不重复使用。
- **旅行日记**使用 [iPhone 原生 Vision 选片和合成](photo-wall-app/modules/local-photo-curation/ios/TravelJournalTemplate.swift)，最多 10 张。先确定城市，缺乏城市证据时按地点特征或通用标题排版。
- **那年今日老黄历**使用 [iPhone 日期筛选与红白日历合成](photo-wall-app/modules/local-photo-curation/ios/AlmanacTemplate.swift)。最多 6 张往年同月同日照片，找不到时显示当天日历与提示。
- **我的日常**在 [iPhone 分析日常照片](photo-wall-app/modules/local-photo-curation/ios/DailyLifeTemplate.swift)，[云端去重和均衡选片](backend/dailylife/)，再由 [iPhone 复核裁切并合成](photo-wall-app/modules/local-photo-curation/ios/DailyLifeRenderer.swift)最多 4 张。
- **超赞 gogo**由[云端](backend/daily_album.py)提供已审核的相册清单。运行 iOS 17 或更高版本的 iPhone 使用 [Vision 选片和原生渲染](photo-wall-app/modules/local-photo-curation/ios/GoTemplate.swift)，最多放入一个头像。首选不合适时依次尝试下一位，分析完成且全部不合适时保留纯装饰画面。云端核对选片报告和成图，再下发到设备。

## 如何使用这份归档

本分支只收录模板和相关代码。完整 App 见[对应的宿主工程](https://github.com/mokee001/xmind/tree/f36b1a5a7c58a60d1b5158674501c88e407ec701/photo-wall-app)。本分支的 `photo-wall-app` 仅包含模板相关模块、资源和测试，精简了共享类型与依赖清单。请在宿主工程中构建 App，保留其完整的项目配置、原生桥接和运行依赖。

- [云端代码](backend/)接入既有照片墙服务，使用宿主提供的身份验证、相册、模型网关 `echoo_gateway`、发布和回执能力。五宠入口沿用服务器配置的 `ECHOO_FIVE_PET_DEVICE_ID`。当前模板目录不包含已停用的蓝天绿地，历史协议名仅用于兼容。
- 色彩漫步、6767、镭射贴纸、颜色验证码和宠物盯的 `package` 目录保留原包文件。圣诞限定的 `package` 保存设计快照，[原版参考](templates/christmas_model_1/reference/)保留交付源码和校验清单。随包说明记录交付当时的状态，后续接入和复测结果见下文。原压缩包的摘要保存在描述文件中。[相册模板发布清单](daily-template-files.json)覆盖十一个相册模板和依赖的服务代码。
- [相册模板部署与回滚](deploy/install_daily_templates.md)和[真机验收](deploy/verify_daily_displays.md)分别说明服务安装与上屏复核。安装器只保存旧工作区固定配置行的摘要。服务凭证、用户照片、原始设备记录均留在归档之外。

## 「日常」三款、gogo 与宠物星球的接入

[五套 iPhone 模板](photo-wall-app/modules/local-photo-curation/ios/DailyAlbumRunner.swift)共用[已审核相册来源](backend/daily_album.py)，从宿主工程接入 PhotoKit 和 PhotoReview 资源包。将 [46 个素材和许可文件](photo-wall-app/modules/local-photo-curation/ios/Resources/)按原名放入模块的 Resources 目录，再更新原生依赖。各模板的 `package/manifest.json` 记录逻辑文件名和原始摘要。「我的日常」与「超赞 gogo」的 PNG 文件名保留额外的 `.bin` 后缀。App 入口和封面见[更多主题](photo-wall-app/src/home/MoreThemes.tsx)。

只有用户授权本次坐标查询的测试构建才启用 `ECHOO_TRAVEL_APPLE_LOOKUP`。旅行日记只对入选且相册和离线地图均无法确认城市的照片使用 Apple 反查。默认构建不发送坐标。`ECHOO_ALBUM_ACCEPTANCE` 仅供本机诊断，保存一个可覆盖的处理步骤、序号和错误代号，不保存图片内容或位置。

## 真机验收记录

日期和时间均为北京时间。以下为历史验收摘要，本次整理分支时另行执行了离线回归。

| 模板 | 已核对的结果 |
| --- | --- |
| 拍立得 | 首次准备、画面生成、发布、设备刷新和显示回执均有记录。 |
| 五宠拼贴 | 原生合成后完成预览下载和发布，19:33:13 收到对应显示回执。允许按实际可用照片数生成兜底布局。 |
| [宠物公园](docs/pet-park-0.3.0-20261223.md) | 2026-12-23 17:59:42 手动发起一次，36 张候选中经两批精筛 16 张，11 张抠图后选出 5 张。18:02:05 手机收到 E590 对应显示回执。 |
| 色彩漫步 0.8.1 | 2026-12-18 原任务超时后续传，完成 125 张候选分析，选出 10 张，16:37:57 收到回执并确认实屏显示。 |
| 色彩漫步 0.8.3 | 2026-12-21 17:05:35 从卡片新建投屏。从 125 张候选中排除 2 张高光细节不足的照片，选出 10 张不同原图。17:11:30 收到对应显示回执，手机与云端成图一致，现场确认正常。 |
| 6767 | 使用修复后的 App 重新生成，17:32:01 收到对应回执。缓存图为 1800 × 2400，全部像素不透明，四边校验通过，底部小图完整。 |
| 镭射贴纸 0.2.4 | 2026-12-21 17:33:26 发起，125 张候选中选用 5 张不同原片，5 个位置均未使用兜底图。17:38:14 收到对应回执，现场确认显示正常。 |
| 颜色验证码 0.3.3 | 2026-12-21 17:39:51 发起，125 张候选经逐张分析，选用 10 张不同原片，绿色九宫格及背景复核通过。17:50:14 收到对应回执，现场确认显示正常。 |
| [颜色验证码 0.4.0](docs/colorwalk-2-0.4.0-20261222.md) | 2026-12-22 18:46:06 发起。125 张候选中选用 9 张不同原片，橙色九宫格和渐变背景通过整图复核。18:54:42 收到 E590 显示回执，现场确认画面正常。此前另一次同版生成未通过主题色复核。 |
| 镭射贴纸 0.2.5 | 2026-12-21 18:01:53 发起。125 张候选中选出 5 张不同照片，无兜底。下载中断后原任务续传，18:09:09 收到显示回执。红封面与原稿逐像素一致，现场确认正常。 |
| [宠物盯 0.3.0](docs/petshare-0.3.0-20261222.md) | 2026-12-22 13:32:14 发起，125 张候选中 22 张检测到动物，选出 7 张不同的猫咪照片。13:35:44 收到显示回执，现场确认 7 个头像显示正常。 |
| [宠物星球 1.2.0](docs/petplanet-1.2.0-20261224.md) | 2026-12-24 17:10:47 发起。124 张候选中实际使用 12 张。C01 绘制 9 件相册小物、26 枚景片贴纸和 1 个球体。相框取图连接一度中断，17:26:25 收到同一发布版本显示回执，无重试。用户确认上屏和画面丰富度。其余四档仅做离线回放。 |
| [圣诞限定 1.0.0](docs/christmas-1.0.0-20261222.md) | 2026-12-22 16:44:30 发起，125 张候选中 123 张合格，9 张不同原片组成背景和八张拍立得。16:48:31 收到显示回执。用户目视确认 E590 上的圣诞月历显示正常。 |
| [旅行日记 1.0.0](docs/traveljournal-1.0.0-20261222.md) | 2026-12-22 17:32:32 发起，17:33:58 收到 E590 显示回执。125 张本机原片都通过初筛，10 张不同照片入画，裁切复核没有失败。未取得可用城市名，按地点特征使用标题「Views Along the Way」。现场确认白底、编号、10 张照片和标题显示正常。 |
| [那年今日老黄历 1.0.0](docs/calendar-1.0.0-20261222.md) | 2026-12-22 17:34:17 发起，17:35:28 收到 E590 显示回执。125 张本机原片均有日期，往年 12 月 22 日命中 0 张。原版无匹配版显示 2026 年 12 月 22 日、星期二和对应提示，现场确认红白日历正常。有照片的版式只做了离线回放。 |
| [我的日常 0.5.15](docs/dailylife-0.5.15-20261222.md) | 2026-12-22 17:36:21 发起，17:38:14 收到 E590 显示回执。125 张本机原片产生 96 个完整候选，28 张证据未决、1 张被排除。4 个位置各使用 1 张不同的照片，现场确认四张完整、画面正常。 |
| [超赞 gogo 1.0.2](docs/go-1.0.2-20261223.md) | 2026-12-23 12:52:48 发起。125 张本机原片中有 11 个合格头像，第二个入画。12:54:13 E590 已显示，12:55:18 App 记录成功。成图与用户确认过的实屏原图完全一致。 |

## 离线检查

从分支根目录运行。建议使用 Python 3.11 以上版本及独立环境，App 测试需要 Node.js 和 npm。安装依赖后，以下测试无需调用线上模型或访问个人相册。

```sh
python3 -m pip install -r requirements.txt
python3 -B -m unittest discover -s tests
python3 -B -m unittest discover -s deploy
python3 -B -m unittest discover -s assets/templates/petshare_model_1/package/tests
python3 -B assets/templates/colorwalk_model_1/package/verify_package.py
(cd assets/templates/colorwalk_model_1/package && python3 -B -m unittest discover)
(cd assets/templates/colorwalk_model_2/package && python3 -B runtime/check_integrity.py . && python3 -B -m unittest discover -s runtime)
npm --prefix photo-wall-app install --ignore-scripts --no-package-lock
npm --prefix photo-wall-app test
```

后续收录新版本时，请同步更新对应素材、渲染代码、[目录](catalog.json)和验收摘要。新版本在工作分支完成测试。用 App 新建投屏，核对任务、版本、E590 显示回执及实际画面后，再将本次通过的版本和摘要同步到本分支。
