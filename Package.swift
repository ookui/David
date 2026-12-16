// swift-tools-version: 5.10
import PackageDescription
let package = Package(
    name: "David",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "David", targets: ["David"])],
    targets: [
        .executableTarget(name: "David"),
        .testTarget(name: "DavidTests", dependencies: ["David"])
    ]
)
