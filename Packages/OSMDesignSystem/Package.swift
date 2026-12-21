// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OSMDesignSystem",
    platforms: [
        .iOS("17.4"),
        .macOS("14.4")
    ],
    products: [
        .library(
            name: "OSMDesignSystem",
            targets: ["OSMDesignSystem"]
        )
    ],
    dependencies: [
        .package(path: "../OSMCore")
    ],
    targets: [
        .target(
            name: "OSMDesignSystem",
            dependencies: [
                .product(name: "OSMCore", package: "OSMCore")
            ],
            path: "Sources/OSMDesignSystem"
        )
    ]
)
