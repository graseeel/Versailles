// swift-tools-version: 6.0
import PackageDescription

var targets: [Target] = [
    .target(name: "VersaillesCore", path: "Sources/VersaillesCore"),
    .target(name: "VersaillesProviders", dependencies: ["VersaillesCore"], path: "Sources/VersaillesProviders"),
    .target(name: "VersaillesPlatform", dependencies: ["VersaillesCore"], path: "Sources/VersaillesPlatform"),
    .target(
        name: "VersaillesRuntime",
        dependencies: ["VersaillesCore", "VersaillesPlatform", "VersaillesProviders"],
        path: "Sources/VersaillesRuntime"
    ),
    .target(
        name: "VersaillesTestSupport",
        dependencies: ["VersaillesCore", "VersaillesProviders", "VersaillesPlatform"],
        path: "Sources/VersaillesTestSupport"
    ),
    .executableTarget(name: "versailles-mcp", dependencies: ["VersaillesCore", "VersaillesProviders"], path: "Sources/versailles-mcp"),
    .testTarget(
        name: "VersaillesCoreTests",
        dependencies: ["VersaillesCore", "VersaillesTestSupport"],
        path: "Tests/VersaillesCoreTests"
    ),
    .testTarget(
        name: "VersaillesProvidersTests",
        dependencies: ["VersaillesProviders", "VersaillesTestSupport"],
        path: "Tests/VersaillesProvidersTests"
    ),
    .testTarget(
        name: "VersaillesPlatformTests",
        dependencies: ["VersaillesPlatform", "VersaillesTestSupport"],
        path: "Tests/VersaillesPlatformTests"
    ),
    .testTarget(
        name: "VersaillesRuntimeTests",
        dependencies: ["VersaillesRuntime", "VersaillesTestSupport"],
        path: "Tests/VersaillesRuntimeTests"
    ),
]

#if os(macOS)
targets += [
    .target(name: "VersaillesMac", dependencies: ["VersaillesPlatform", "VersaillesCore", "VersaillesProviders", "VersaillesRuntime"], path: "Sources/VersaillesMac", exclude: ["AppShell/Shaders/Mare.metal"]),
    .executableTarget(name: "VersaillesApp", dependencies: ["VersaillesMac", "VersaillesProviders", "VersaillesCore", "VersaillesRuntime", "VersaillesPlatform"], path: "Sources/VersaillesApp"),
    .testTarget(
        name: "VersaillesMacTests",
        dependencies: ["VersaillesMac", "VersaillesTestSupport", "VersaillesRuntime"],
        path: "Tests/VersaillesMacTests"
    ),
]
#endif

let package = Package(
    name: "Versailles",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "versailles-mcp", targets: ["versailles-mcp"]),
        .library(name: "VersaillesCore", targets: ["VersaillesCore"]),
        .library(name: "VersaillesProviders", targets: ["VersaillesProviders"]),
        .library(name: "VersaillesPlatform", targets: ["VersaillesPlatform"]),
        .library(name: "VersaillesRuntime", targets: ["VersaillesRuntime"]),
    ],
    targets: targets
)

// CI only. The tests spend most of their time inside VersaillesCore, and without optimization it is several times slower.
// The asserts stay on. The app and a local `swift test` never set this variable.
if Context.environment["VERSAILLES_FAST_TESTS"] == "1" {
    for target in package.targets where target.name == "VersaillesCore" {
        target.swiftSettings = (target.swiftSettings ?? []) + [.unsafeFlags(["-O", "-assert-config", "Debug"])]
    }
}

#if os(macOS)
package.products += [
    .library(name: "VersaillesMac", targets: ["VersaillesMac"]),
    .executable(name: "VersaillesApp", targets: ["VersaillesApp"]),
]
#endif
