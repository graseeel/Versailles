// swift-tools-version: 6.0
import PackageDescription

// WeightBench: what the app weighs while nobody asks for anything. VERSAILLES_TREE points to another checkout, to measure
// an older version with the same bench.
let package = Package(
    name: "WeightBench",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "weight-bench", targets: ["WeightBench"])],
    dependencies: [.package(name: "Versailles", path: Context.environment["VERSAILLES_TREE"] ?? "../..")],
    targets: [
        .executableTarget(
            name: "WeightBench",
            dependencies: [
                .product(name: "VersaillesCore", package: "Versailles"),
                .product(name: "VersaillesProviders", package: "Versailles"),
                .product(name: "VersaillesRuntime", package: "Versailles"),
                .product(name: "VersaillesMac", package: "Versailles"),
            ],
            path: "Sources/WeightBench"
        )
    ]
)
