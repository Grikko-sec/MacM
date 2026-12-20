// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Dukan",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Dukan", targets: ["Dukan"])],
    targets: [
        .target(name: "DukanCore"),
        .executableTarget(name: "Dukan", dependencies: ["DukanCore"]),
        .testTarget(name: "DukanCoreTests", dependencies: ["DukanCore"]),
    ]
)
