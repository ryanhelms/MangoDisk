// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FerroDisk",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "FerroDisk", targets: ["FerroDisk"]),
        .executable(name: "ferrodisk-mcp", targets: ["FerroDiskMcp"]),
        .library(name: "FerroDiskScanner", targets: ["FerroDiskScanner"]),
        .library(name: "FerroDiskAcp", targets: ["FerroDiskAcp"]),
    ],
    targets: [
        .target(
            name: "FerroDiskScanner"
        ),
        .target(
            name: "FerroDiskAcp"
        ),
        .executableTarget(
            name: "FerroDiskMcp",
            dependencies: ["FerroDiskScanner", "FerroDiskAcp"]
        ),
        .executableTarget(
            name: "FerroDisk",
            dependencies: ["FerroDiskScanner", "FerroDiskAcp"],
            resources: [
                .process("Resources"),
            ]
        ),
        .testTarget(
            name: "FerroDiskScannerTests",
            dependencies: ["FerroDiskScanner"]
        ),
        .testTarget(
            name: "FerroDiskAcpTests",
            dependencies: ["FerroDiskAcp", "FerroDiskScanner"]
        ),
    ]
)
