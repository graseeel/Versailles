// swift-tools-version: 6.0
import PackageDescription

// PlannerQualityBench — how often the text model writes the right plan, on invented screens.
// Depends on the Versailles package by relative path, like LoopLatency.
let package = Package(
    name: "PlannerQualityBench",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "planner-quality", targets: ["PlannerQualityBench"])
    ],
    dependencies: [
        .package(name: "Versailles", path: "../..")
    ],
    targets: [
        .executableTarget(
            name: "PlannerQualityBench",
            dependencies: [
                .product(name: "VersaillesCore", package: "Versailles"),
                .product(name: "VersaillesPlatform", package: "Versailles"),
                .product(name: "VersaillesProviders", package: "Versailles"),
                .product(name: "VersaillesRuntime", package: "Versailles"),
            ],
            path: "Sources/PlannerQualityBench"
        )
    ]
)
