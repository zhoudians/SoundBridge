// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BTMixCore",
    platforms: [.macOS(.v15), .iOS(.v17)],
    products: [.library(name: "BTMixCore", targets: ["BTMixCore"])],
    targets: [
        .target(name: "BTMixCore"),
        .executableTarget(name: "btmix-probe", dependencies: ["BTMixCore"]),
        .testTarget(name: "BTMixCoreTests", dependencies: ["BTMixCore"]),
    ],
    swiftLanguageModes: [.v5]
)
