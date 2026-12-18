// swift-tools-version:5.9
import PackageDescription

// 纯逻辑放这里，CI 里先跑 `swift test` 再编 App。
let package = Package(
    name: "SJCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "SJCore", targets: ["SJCore"])],
    targets: [
        .target(name: "SJCore"),
        .testTarget(name: "SJCoreTests", dependencies: ["SJCore"]),
    ]
)
