// swift-tools-version: 6.0
import PackageDescription

// TargetVisibleBench — does the decision model know when what was asked is not on the screen?
// Invented screens, the app's own request (`DecisionBatchBuilder`) and its own rule (`TargetClickCheck`).
let package = Package(
    name: "TargetVisibleBench",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "target-visible-bench", targets: ["TargetVisibleBench"])],
    dependencies: [.package(name: "Versailles", path: "../..")],
    targets: [
        .executableTarget(
            name: "TargetVisibleBench",
            dependencies: [
                .product(name: "VersaillesCore", package: "Versailles"),
                .product(name: "VersaillesPlatform", package: "Versailles"),
                .product(name: "VersaillesProviders", package: "Versailles"),
                .product(name: "VersaillesRuntime", package: "Versailles"),
            ],
            path: "Sources/TargetVisibleBench"
        ),
    ]
)
