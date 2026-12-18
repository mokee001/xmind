// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "EchooEngine",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "EchooCore", targets: ["EchooCore"]),
        .library(name: "EchooApple", targets: ["EchooApple"])
    ],
    targets: [
        .target(name: "EchooCore"),
        .target(name: "EchooApple", dependencies: ["EchooCore"], resources: [.copy("Resources/FivePet")])
    ]
)
