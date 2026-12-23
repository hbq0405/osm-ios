// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OSMPhotoAI",
    platforms: [
        .iOS("17.4")
    ],
    products: [
        .library(
            name: "OSMPhotoAI",
            targets: ["OSMPhotoAI"]
        )
    ],
    dependencies: [
        .package(path: "../OSMCore")
    ],
    targets: [
        // Not in the repository, `scripts/fetch-onnxruntime.sh` gets it.
        .binaryTarget(
            name: "onnxruntime",
            path: "Frameworks/onnxruntime.xcframework"
        ),
        .target(
            name: "OSMOnnxRuntime",
            dependencies: ["onnxruntime"],
            path: "Sources/OSMOnnxRuntime",
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("sqlite3"),
                .linkedLibrary("z"),
                .linkedFramework("CoreML"),
                .linkedFramework("Network")
            ]
        ),
        .target(
            name: "OSMPhotoAI",
            dependencies: ["OSMCore", "OSMOnnxRuntime"],
            path: "Sources/OSMPhotoAI"
        )
    ]
)
