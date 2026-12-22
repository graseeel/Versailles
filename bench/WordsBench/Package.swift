// swift-tools-version: 6.0
import PackageDescription

// WordsBench — how often the on-device recognizer gets the names a person uses right, and how often it hears one nobody said.
// Sources/WordsBench/FromTheApp links to the app's own files, so the bench builds without the app's interface.
let package = Package(
    name: "WordsBench",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "words-bench", targets: ["WordsBench"])],
    dependencies: [.package(name: "Versailles", path: "../..")],
    targets: [
        .executableTarget(
            name: "WordsBench",
            dependencies: [.product(name: "VersaillesCore", package: "Versailles")],
            path: "Sources/WordsBench"
        )
    ]
)
