# EchO 的 PhotoKit 后台相册扩展

使用 Xcode 27 SDK 构建。主 App 支持 iOS 15.1 起的系统。扩展支持 iOS 26.1 起的系统，在 iOS 27 起使用异步入口。在现有原生工程中增删扩展源码后，从 App 根目录运行 `node plugins/withPhotoUpload.js` 重新生成扩展配置。Expo prebuild 会调用同一个插件。

## 工作边界

- 只有登录有效、完整相册授权、正式服务地址和云端协议匹配的日常同步会启用扩展。有限授权或旧系统保留原来的同步路径。退出登录、切换账号或收回权限时停用，扩展在处理之前和发起网络请求之前重新校验。
- 主 App 从新到旧交接照片标识和修改时间。已提交给系统后台传输的照片跳过。扩展优先处理已下载的项目，还会补查主 App 上次交接后新拍的照片。任务按账号、安装来源、审核版本和照片版本校验，收到服务端有效回执后才计入已上传。
- 扩展每轮最多处理 24 项，在约 21 秒后停止领取下一项。iOS 26.4 起使用 PhotoKit 的仅下载任务准备 iCloud 资源。较早版本交给原同步链路处理。系统决定实际调度时间，无法保证固定间隔。
- 扩展只处理静态图。沿用 App 的本机审核模型、文字和证件过滤、相机信息检查。来源或内容无法判定时暂缓。审核后生成长边最多 1600 像素的 JPEG，保留相机品牌和型号，不带 GPS、OCR 或人物特征。
- PhotoKit 直接上传任务会发送相册原始资源。因此扩展在系统分配的运行时间内，用 URLSession 将通过审核的 JPEG 发送到现有接口。扩展不允许跨域重定向、昂贵网络或低数据模式。原有主 App 的后台文件上传队列独立保留。
- 开发包使用专用共享钥匙串，交接最近 48 条，含新发现的项目最多 64 条。主 App 保存全量清单。正式包使用 App Group 容器交接最多 1200 条，再为新照片留出 256 个位置。两种模式的凭据都保存在本机钥匙串。

## 验证

1. 运行 `node --test tests/*.test.cjs` 和 `./node_modules/.bin/tsc --noEmit`。Swift 任务状态测试的编译命令在 `modules/local-photo-curation/tests/PhotoUploadChecks.swift` 文件开头。
2. 在签名产物的 `Extensions/EchoPhotoUpload.appex` 中核对扩展点、受信服务地址、审核模型和共享权限。主 App 和扩展使用不同的默认钥匙串组，专用共享组必须一致。
3. 在真实 iPhone 上登录并授权全部照片。开发包的 `Library/Caches/echo-photo-upload-status.json` 仅记录启用状态或系统错误域、错误码，不含相册内容。看到 `enabled` 仅表示扩展已开启。
4. 用测试账号和不含个人信息的测试照片，分别验证锁屏后同步、网络恢复、编辑后重新检查、登出和收回授权。通过服务端回执核对实际传输，不能用启动成功代替上传确认。

[Apple 的后台相册扩展文档](https://developer.apple.com/documentation/photokit/uploading-asset-resources-in-the-background)
