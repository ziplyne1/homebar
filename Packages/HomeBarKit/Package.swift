// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HomeBarKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "HomeBarKit", targets: ["HomeBarKit"])
    ],
    targets: [
        .target(name: "HomeBarKit")
    ]
)
