// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HomeBarCLI",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../Packages/HomeBarKit")
    ],
    targets: [
        .executableTarget(name: "homebar", dependencies: ["HomeBarKit"])
    ]
)
