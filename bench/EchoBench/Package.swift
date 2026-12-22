// swift-tools-version: 6.0
import PackageDescription

// EchoBench — what the on-device recognizer hears with music playing, without and with EchoCanceller.
// Sources/EchoBench/FromTheApp links to the app's own files, so the bench builds without the app's interface.
let package = Package(
    name: "EchoBench",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "echo-bench", targets: ["EchoBench"])],
    dependencies: [.package(name: "Versailles", path: "../..")],
    targets: [
        .executableTarget(
            name: "EchoBench",
            dependencies: [.product(name: "VersaillesCore", package: "Versailles")],
            path: "Sources/EchoBench"
        )
    ]
)
