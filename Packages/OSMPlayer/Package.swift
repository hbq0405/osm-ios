// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OSMPlayer",
    platforms: [
        .iOS("17.4"),
        .macOS("14.4")
    ],
    products: [
        .library(
            name: "OSMPlayer",
            targets: ["OSMPlayer"]
        )
    ],
    dependencies: [
        .package(path: "../OSMCore"),
        .package(url: "https://github.com/superuser404notfound/AetherEngine", from: "7.84.0"),
        .package(url: "https://github.com/qyz777/DanmakuKit", exact: "1.6.0")
    ],
    targets: [
        .target(
            name: "OSMPlayer",
            dependencies: [
                .product(name: "OSMCore", package: "OSMCore"),
                .product(name: "AetherEngine", package: "AetherEngine"),
                .product(name: "DanmakuKit", package: "DanmakuKit", condition: .when(platforms: [.iOS]))
            ],
            path: "Sources/OSMPlayer"
        )
    ]
)
