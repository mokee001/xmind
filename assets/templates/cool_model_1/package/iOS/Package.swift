// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "CoolModelVision", platforms: [.iOS(.v17)],
    products: [.library(name: "CoolModelVision", targets: ["CoolModelVision"])],
    targets: [.target(name: "CoolModelVision")])
