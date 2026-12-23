# GO 原生回归

在 Apple 芯片 Mac 上从项目根目录运行，需 macOS 14 或更新版本及 Swift 6。测试只构造几何蒙版，不读取个人图库，不访问服务。检查八份内置资源、空图库、原片不可读、篡改素材、常规和紧凑轮廓、相邻人脸误入、印刷、遮挡和重复渲染。

```sh
testdir=$(mktemp -d)
swiftc -O -swift-version 6 photo-wall-app/modules/local-photo-curation/ios/Go*.swift tests/go_native/main.swift -o "$testdir/go-test"
"$testdir/go-test"
```

这项测试不覆盖真实人物的 Vision 识别、手机相册权限或 E590 硬件回执。上线验收见[实屏检查说明](../../deploy/verify_daily_displays.md)。
