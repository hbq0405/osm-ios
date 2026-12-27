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
        .package(path: "../OSMCore"),
        .package(url: "https://github.com/kean/Nuke.git", exact: "13.0.6")
    ],
    targets: [
        .target(
            name: "OSMDesignSystem",
            dependencies: [
                .product(name: "OSMCore", package: "OSMCore"),
                .product(name: "Nuke", package: "Nuke"),
                .product(name: "NukeUI", package: "Nuke")
            ],
            path: "Sources/OSMDesignSystem",
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "OSMDesignSystemTests",
            dependencies: ["OSMDesignSystem"],
            path: "Tests/OSMDesignSystemTests"
        )
    ]
)
