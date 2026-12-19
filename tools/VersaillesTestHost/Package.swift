// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VersaillesTestHost",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TestHostProtocol", targets: ["TestHostProtocol"]),
        .executable(name: "VersaillesTestHost", targets: ["VersaillesTestHost"]),
        .executable(name: "versailles-testhost", targets: ["versailles-testhost"]),
    ],
    targets: [
        .target(
            name: "TestHostProtocol",
            path: "Sources/TestHostProtocol",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
            ]
        ),
        .executableTarget(
            name: "VersaillesTestHost",
            dependencies: ["TestHostProtocol"],
            path: "Sources/VersaillesTestHost",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
            ]
        ),
        .executableTarget(
            name: "versailles-testhost",
            dependencies: ["TestHostProtocol"],
            path: "Sources/CLI"
        ),
        .testTarget(
            name: "TestHostProtocolTests",
            dependencies: ["TestHostProtocol"],
            path: "Tests/TestHostProtocolTests"
        ),
    ]
)
