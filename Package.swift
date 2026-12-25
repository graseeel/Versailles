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

// CI only. A kept build must look at the content of the files, not at their dates: a checkout gives every file a new date.
if Context.environment["VERSAILLES_KEPT_BUILD"] == "1" {
    for target in targets {
        target.swiftSettings = (target.swiftSettings ?? []) + [.unsafeFlags(["-enable-incremental-file-hashing"])]
    }
}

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

#if os(macOS)
package.products += [
    .library(name: "VersaillesMac", targets: ["VersaillesMac"]),
    .executable(name: "VersaillesApp", targets: ["VersaillesApp"]),
]
#endif
