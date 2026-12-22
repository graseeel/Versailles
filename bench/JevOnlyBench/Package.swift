// swift-tools-version: 6.0
import PackageDescription

// JevOnlyBench — measurements of the "Jev only" step loop, where Jev picks each step with no text model.
// - fm-bench: on-device Apple model (FoundationModels): first token, a 10-item list, guided choice.
// - jev-only-bench: the "Jev only" step loop against the real Jev (paid calls via scripts/with-keys.sh).
// - ax-bench: read-only cost of the real accessibility read; textgen-bench: first word and cost of text providers.
// Depends on the Versailles package by relative path; the main package tree is not touched.
let package = Package(
    name: "JevOnlyBench",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "fm-bench", targets: ["FMBench"]),
        .executable(name: "jev-only-bench", targets: ["JevOnlyBench"]),
        .executable(name: "ax-bench", targets: ["AXBench"]),
        .executable(name: "textgen-bench", targets: ["TextGenBench"]),
    ],
    dependencies: [
        .package(name: "Versailles", path: "../.."),
    ],
    targets: [
        .executableTarget(name: "FMBench", path: "Sources/FMBench"),
        // Foundation only: time to the first word and cost of short-text generation over HTTP (no Versailles code).
        .executableTarget(name: "TextGenBench", path: "Sources/TextGenBench"),
        .executableTarget(
            name: "JevOnlyBench",
            dependencies: [
                .product(name: "VersaillesCore", package: "Versailles"),
                .product(name: "VersaillesPlatform", package: "Versailles"),
                .product(name: "VersaillesProviders", package: "Versailles"),
                .product(name: "VersaillesRuntime", package: "Versailles"),
                .product(name: "VersaillesMac", package: "Versailles"),
            ],
            path: "Sources/JevOnlyBench"
        ),
        .executableTarget(
            name: "AXBench",
            dependencies: [
                .product(name: "VersaillesCore", package: "Versailles"),
                .product(name: "VersaillesPlatform", package: "Versailles"),
                .product(name: "VersaillesRuntime", package: "Versailles"),
                .product(name: "VersaillesMac", package: "Versailles"),
            ],
            path: "Sources/AXBench"
        ),
    ]
)
