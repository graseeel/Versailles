// swift-tools-version: 6.0
import PackageDescription

// WriterSpeedBench — a fair speed comparison of the planner's text model.
// Ten fixed requests, each with a fixed synthetic screen, sent with the real PlannerPromptBuilder (default
// configuration) through the app's own provider code (ProviderFactory, URLSessionTransport, StreamingPlanParser).
// Depends on the Versailles package by relative path; the main package tree is not touched.
let package = Package(
    name: "WriterSpeedBench",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "writer-speed-bench", targets: ["WriterSpeedBench"]),
    ],
    dependencies: [
        .package(name: "Versailles", path: "../.."),
    ],
    targets: [
        .executableTarget(
            name: "WriterSpeedBench",
            dependencies: [
                .product(name: "VersaillesCore", package: "Versailles"),
                .product(name: "VersaillesPlatform", package: "Versailles"),
                .product(name: "VersaillesProviders", package: "Versailles"),
                .product(name: "VersaillesRuntime", package: "Versailles"),
            ],
            path: "Sources/WriterSpeedBench"
        ),
    ]
)
