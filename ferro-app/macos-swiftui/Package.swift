// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FerroDisk",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "FerroDisk", targets: ["FerroDisk"]),
        .library(name: "FerroDiskScanner", targets: ["FerroDiskScanner"]),
    ],
    targets: [
        .target(
            name: "FerroDiskScanner"
        ),
        .executableTarget(
            name: "FerroDisk",
            dependencies: ["FerroDiskScanner"],
            resources: [
                .process("Resources"),
            ]
        ),
        .testTarget(
            name: "FerroDiskScannerTests",
            dependencies: ["FerroDiskScanner"]
        ),
    ]
)
