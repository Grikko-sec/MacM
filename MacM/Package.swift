// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacM",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MacM", targets: ["MacM"])],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0")],
    targets: [
        .target(name: "MacMCore"),
        .executableTarget(name: "MacM", dependencies: ["MacMCore", .product(name: "Sparkle", package: "Sparkle")]),
        .testTarget(name: "MacMCoreTests", dependencies: ["MacMCore", .product(name: "Sparkle", package: "Sparkle")]),
    ]
)
