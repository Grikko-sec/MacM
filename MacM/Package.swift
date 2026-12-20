// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacM",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MacM", targets: ["MacM"])],
    targets: [
        .target(name: "MacMCore"),
        .executableTarget(name: "MacM", dependencies: ["MacMCore"]),
        .testTarget(name: "MacMCoreTests", dependencies: ["MacMCore"]),
    ]
)
