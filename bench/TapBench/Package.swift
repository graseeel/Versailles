// swift-tools-version: 6.0
import PackageDescription

// TapBench — what the Core Audio tap gives on a real Mac: how fast, in what pieces, with what holes.
// Sources/TapBench/FromTheApp links to the app's own files, so the bench measures the code of the app.
let package = Package(
    name: "TapBench",
    platforms: [.macOS("14.2")],
    products: [.executable(name: "tap-bench", targets: ["TapBench"])],
    targets: [.executableTarget(name: "TapBench", path: "Sources/TapBench")]
)
