// swift-tools-version: 6.0
import PackageDescription

// NoiseBench — portable endpointing measurements with generated audio.
// Depends on the Versailles package by relative path, like LoopLatency.
let package = Package(
    name: "NoiseBench",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "noise-bench", targets: ["NoiseBench"])
    ],
    dependencies: [
        .package(name: "Versailles", path: "../..")
    ],
    targets: [
        .executableTarget(
            name: "NoiseBench",
            dependencies: [
                .product(name: "VersaillesCore", package: "Versailles"),
                .product(name: "VersaillesRuntime", package: "Versailles"),
            ],
            path: "Sources/NoiseBench"
        )
    ]
)
