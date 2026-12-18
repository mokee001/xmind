# cool_model_1 · iOS 接入包
发布模板使用 Template/ 中的数据与素材。iOS/ 是随 EchO0o App 编译一次的 Swift Package，可在开发工程中添加本地 Package 并导入 CoolModelVision。手机只需使用已集成该能力的 App。目标为 iOS 17 及以上的 iPhone。
App 在后台任务中调用 try CoolModelVision.foregroundPNG(original: bytes, region: rect)，将返回数据交给 App 的任务上传接口。输入为用户授权的原片字节，rect 为云端指定的扩边区域。无法识别前景时返回 noSubject，其他错误交给任务层处理。
现有工程的 ApplePetCutout 为单实例宠物流程，本模板的局部目标处理使用独立适配器。云端注册、任务下发与回传、选片、轮廓细化和海报合成仍需对接实际服务。此包供开发接入，模板资源可单独下发。真实手机与墨水屏端到端验证待接入后进行。
