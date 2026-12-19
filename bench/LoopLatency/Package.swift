// swift-tools-version: 6.0
import PackageDescription

// LoopLatency — end-to-end latency bench for the agent cycle (ciclo.md §5).
// Depends on the Versailles package by relative path; builds its products
// without touching the main package tree.
let package = Package(
    name: "LoopLatency",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "loop-latency", targets: ["LoopLatency"])
    ],
    dependencies: [
        .package(name: "Versailles", path: "../..")
    ],
    targets: [
        .executableTarget(
            name: "LoopLatency",
            dependencies: [
                .product(name: "VersaillesCore", package: "Versailles"),
                .product(name: "VersaillesProviders", package: "Versailles"),
                .product(name: "VersaillesRuntime", package: "Versailles"),
            ],
            path: "Sources/LoopLatency"
        )
    ]
)
