# EchOooo 模板归档

`nicetemplate` 保存已上屏模板及其后续修订。当前版本的验证状态与历史上屏回执分别记录，后续修订不会沿用旧版回执。点击名称可查看完整素材和配置。程序可读取 [catalog.json](catalog.json) 中的模板 ID、App 入口、版本、尺寸和验证记录。`verifiedThrough` 记录最近一次验收日期，`appRevision` 指向宿主 App 的源码基线。

| 模板 | App 入口 | 版本 | 成图尺寸 | 当前版本 E590 验证 |
| --- | --- | --- | --- | --- |
| [宝丽来拍立得](assets/templates/template_1/) | 首次出图 / 拍立得 | 1.0.0 | 2000 × 2668 | 2026-10-29 |
| [五宠拼贴](assets/templates/five_pet/) | 宠物 Drop | 0.3.0 | 1800 × 2400 | 2026-11-11 |
| [色彩漫步](assets/templates/colorwalk_model_1/) | 日常 → 颜色 | 0.8.3-no-cutout | 1800 × 2400 | 2026-12-21 |
| [6767](assets/templates/cool_model_1/) | 日常 → 抽象 | 1.0.0-ios.1 | 1800 × 2400 | 2026-12-18 |

色彩漫步 0.8.3 增加人像曝光校正，并将校正后仍缺少高光层次的显著人脸照片从选片、局部复用及重排中排除。2026-12-21 已完成线上更新，iPhone 15 Pro 发起的新投屏通过 E590 显示回执和现场目视确认。具体规则与验证范围见[本次更新记录](docs/colorwalk-0.8.3-20261221.md)。

## 各模板如何生成

- **宝丽来拍立得**使用 8 张照片。首次出图由 [iPhone 渲染](photo-wall-app/modules/local-photo-curation/ios/FirstDisplayRenderer.swift)，常规生成复用[云端模板](backend/template_packages.py)。两端使用相同的布局、字体和背景。
- **五宠拼贴**由 [App 分批补传](photo-wall-app/src/display/albumPublish.ts)，手动入口以 5 张候选为目标，最多补传 6 批。[云端选片](backend/five_pet_selector.py)后，iPhone 通过 Vision 抠图并[原生合成](photo-wall-app/modules/echoo-engine/Sources/EchooApple/FivePetRenderer.swift)。候选数不等于最终入画数。0.3.0 把同一只宠物作为偏好，仍会检查入选资格和摆放条件。
- **色彩漫步**由 iPhone 完成 Vision 预检，云端[选片并合成 PNG](backend/daily_color_worker.py)。App 投屏无需 Mac。随包的 Mac 脚本保留作原始交付参考。
- **6767**由云端[选片并生成 SVG](backend/daily_abstract.py)，iPhone 处理指定前景并[渲染成图](photo-wall-app/modules/local-photo-curation/ios/DailyTemplateRunner.swift)。本分支包含修正顶部留白和底部裁切的 iOS 代码，仅更新素材包不会带入这项修复。

## 如何使用这份归档

本分支只收录模板和相关代码。完整 App 见[对应的宿主工程](https://github.com/mokee001/xmind/tree/f36b1a5a7c58a60d1b5158674501c88e407ec701/photo-wall-app)。本分支的 `photo-wall-app` 仅包含模板相关模块、资源和测试，精简了共享类型与依赖清单。请在宿主工程中构建 App，保留其完整的项目配置、原生桥接和运行依赖。

- [云端代码](backend/)接入既有照片墙服务，使用宿主提供的身份验证、相册、模型网关 `echoo_gateway`、发布和回执能力。五宠入口沿用服务器配置的 `ECHOO_FIVE_PET_DEVICE_ID`。当前模板目录不包含已停用的蓝天绿地，历史协议名仅用于兼容。
- 两个日常模板的 `package` 目录保留原包文件。随包说明记录交付当时的状态，后续接入和复测结果见下文。原压缩包的摘要保存在描述文件中。[日常模板发布清单](daily-template-files.json)覆盖两个目录和 4 个服务模块。
- [日常模板部署与回滚](deploy/install_daily_templates.md)和[真机验收](deploy/verify_daily_displays.md)分别说明服务安装与上屏复核。安装器只保存旧工作区固定配置行的摘要。服务凭证、用户照片、原始设备记录均留在归档之外。

## 真机验收记录

日期和时间均为北京时间。以下为历史验收摘要，本次整理分支时另行执行了离线回归。

| 模板 | 已核对的结果 |
| --- | --- |
| 拍立得 | 首次准备、画面生成、发布、设备刷新和显示回执均有记录。 |
| 五宠拼贴 | 原生合成后完成预览下载和发布，19:33:13 收到对应显示回执。允许按实际可用照片数生成兜底布局。 |
| 色彩漫步 0.8.1 | 2026-12-18 原任务超时后续传，完成 125 张候选分析，选出 10 张，16:37:57 收到回执并确认实屏显示。 |
| 色彩漫步 0.8.3 | 2026-12-21 17:05:35 从卡片新建投屏。从 125 张候选中排除 2 张高光细节不足的照片，选出 10 张不同原图。17:11:30 收到对应显示回执，手机与云端成图一致，现场确认正常。 |
| 6767 | 使用修复后的 App 重新生成，17:32:01 收到对应回执。缓存图为 1800 × 2400，全部像素不透明，四边校验通过，底部小图完整。 |

## 离线检查

从分支根目录运行。建议使用 Python 3.11 以上版本及独立环境，App 测试需要 Node.js 和 npm。安装依赖后，以下测试无需调用线上模型或访问个人相册。

```sh
python3 -m pip install -r requirements.txt
python3 -B -m unittest discover -s tests
python3 -B -m unittest discover -s deploy
python3 -B assets/templates/colorwalk_model_1/package/verify_package.py
(cd assets/templates/colorwalk_model_1/package && python3 -B -m unittest discover)
npm --prefix photo-wall-app install --ignore-scripts --no-package-lock
npm --prefix photo-wall-app test
```

后续收录新版本时，请同步更新对应素材、渲染代码、[目录](catalog.json)和验收摘要。本地验证通过的修订须明确标记真机待复测，并保留旧版设备记录。只有确认当前任务、模板版本与设备显示回执一致后，才可填写当前版本的上屏日期。
