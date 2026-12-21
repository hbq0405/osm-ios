// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OSMCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "OSMCore",
            targets: ["OSMCore"]
        )
    ],
    targets: [
        .target(
            name: "OSMCore",
            path: "Sources/OSMCore"
        ),
        .testTarget(
            name: "OSMCoreTests",
            dependencies: ["OSMCore"],
            path: "Tests/OSMCoreTests"
        )
    ]
)
