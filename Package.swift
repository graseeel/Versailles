// swift-tools-version: 6.0
import PackageDescription
#if os(Windows) || os(Linux)
import Foundation
#endif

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

#if os(Windows) || os(Linux)
// The parts of the Mac layer that touch no Apple framework, or guard the ones that do: one copy of each rule.
let shared = [
    "VersaillesMac/Accessibility/SettledHitTest.swift",
    "VersaillesMac/AppShell/HeardVoice.swift",
    "VersaillesMac/AppShell/HumanOverlay.swift",
    "VersaillesMac/AppShell/SessionGateEnrichment.swift",
    "VersaillesMac/AppShell/WebPageContext.swift",
    "VersaillesMac/Audio/ListeningVolume.swift",
    "VersaillesMac/Speech/Parakeet/ParakeetSpeechLevels.swift",
    "VersaillesMac/Speech/Parakeet/ParakeetSpeechProvider.swift",
    "VersaillesMac/Speech/Parakeet/VoiceModelResidency.swift",
    "VersaillesMac/Speech/PersonalWords.swift",
    "VersaillesMac/Speech/UtteranceClock.swift",
    "VersaillesMac/System/BrowserHistorySites.swift",
]
// Everything else under Sources, folder by folder, so that SwiftPM does not warn about each file.
func inside(_ folder: String, of root: String = "Sources") -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: Context.packageDirectory + "/\(root)/" + folder)) ?? [])
        .map { folder.isEmpty ? $0 : folder + "/" + $0 }
}
let sharedFolders = Set(shared.map { $0.split(separator: "/").dropLast().joined(separator: "/") })
func notShared(with layer: String, also more: [String] = []) -> [String] {
    (inside("") + inside("VersaillesMac") + sharedFolders.sorted().flatMap { inside($0) } + (more.isEmpty ? [] : inside("VersaillesWindows"))).filter {
        $0 != layer && $0 != "VersaillesMac" && !sharedFolders.contains($0) && !(shared + more).contains($0)
            && (more.isEmpty || $0 != "VersaillesWindows")
    }
}
#endif

#if os(Windows)
targets += [
    .target(
        name: "CWinUIA",
        dependencies: [],
        path: "Sources/CWinUIA",
        linkerSettings: [.linkedLibrary("ole32"), .linkedLibrary("oleaut32"), .linkedLibrary("uiautomationcore"), .linkedLibrary("user32")]
    ),
    .target(
        name: "CWinNative",
        dependencies: [],
        path: "Sources/CWinNative",
        exclude: ["linux"],
        linkerSettings: [
            .linkedLibrary("user32"),
            .linkedLibrary("gdi32"),
            .linkedLibrary("windowscodecs"),
            .linkedLibrary("ole32"),
            .linkedLibrary("oleaut32"),
            .linkedLibrary("advapi32"),
            .linkedLibrary("bcrypt"),
            .linkedLibrary("mmdevapi"),
            .linkedLibrary("uuid"),
            .linkedLibrary("gdiplus"),
            .linkedLibrary("shell32"),
            .linkedLibrary("dwmapi"),
            .linkedLibrary("comctl32"),
            .linkedLibrary("shlwapi"),
            .linkedLibrary("winsqlite3"),
            .linkedLibrary("wtsapi32"),
        ]
    ),
    .target(name: "VersaillesWindows", dependencies: ["VersaillesCore", "VersaillesPlatform", "VersaillesProviders", "VersaillesRuntime", "CWinUIA", "CWinNative"], path: "Sources", exclude: notShared(with: "VersaillesWindows"), sources: ["VersaillesWindows"] + shared),
    .executableTarget(name: "versailles-win", dependencies: ["VersaillesCore", "VersaillesPlatform", "VersaillesProviders", "VersaillesRuntime", "VersaillesWindows"], path: "Sources/versailles-win"),
    .executableTarget(name: "VersaillesWinApp", dependencies: ["VersaillesCore", "VersaillesPlatform", "VersaillesProviders", "VersaillesRuntime", "VersaillesWindows"], path: "Sources/VersaillesWinApp"),
    .testTarget(
        name: "VersaillesWindowsTests",
        dependencies: [
            "VersaillesWindows",
            "VersaillesCore",
            "VersaillesPlatform",
            "VersaillesProviders",
            "VersaillesRuntime",
            "VersaillesTestSupport",
        ],
        path: "Tests/VersaillesWindowsTests"
    ),
]
#endif

#if os(Linux)
// The desktop part needs the libraries of the desktop (`README.md`). A computer without them, such as the container of
// the CI, still builds and tests everything portable.
let hasDesktopLibraries = ["glib-2.0/gio/gio.h", "libsecret-1/libsecret/secret.h", "png.h", "turbojpeg.h", "pulse/simple.h", "sqlite3.h"].allSatisfy {
    FileManager.default.fileExists(atPath: "/usr/include/" + $0)
}
// The parts of the Windows layer that say nothing of Windows but its name (`LinuxSharedNames.swift`).
let sharedWithWindows = [
    "CalledVoiceIO", "NameListening", "OpenConversation", "SettingsPage", "SoundOfTheName", "WindowsAudio", "WindowsOverlay", "WindowsParakeet", "WindowsProviderForm",
    "WindowsSessionAssembly", "WindowsSettings", "WindowsSharedSupport", "WindowsTextInserter", "WindowsVoiceModels",
].map { "VersaillesWindows/\($0).swift" }
// And of the Mac layer, with the calls of Apple's Accelerate they make done by a small one of our own.
let sharedHere = sharedWithWindows + ["CleanSpeech", "EchoCanceller", "NearbyVoice", "PlayedSilence", "VoiceEvidence"].map { "VersaillesMac/Audio/\($0).swift" }
let sharedTests = ["CalledVoiceIO", "NameListening", "SoundOfTheName", "WindowsAudio", "WindowsInvokedRouter", "WindowsParakeet", "WindowsSettings", "WindowsVoiceModels"].map { "VersaillesWindowsTests/\($0)Tests.swift" }
    + ["CleanSpeech", "EchoCanceller", "NearbyVoice", "VoiceEvidence"].map { "VersaillesMacTests/Audio/\($0)Tests.swift" }
    + ["VersaillesMacTests/Accessibility/SettledHitTestTests.swift", "VersaillesMacTests/AppShell/HumanOverlayTests.swift"]
if hasDesktopLibraries {
    targets += [
        .systemLibrary(name: "CLinux", path: "Sources/CLinux", pkgConfig: "libsecret-1"),
        .target(name: "CLinuxAccelerate", path: "Sources/CLinuxAccelerate"),
        .target(name: "Accelerate", dependencies: ["CLinuxAccelerate"], path: "Sources/LinuxAccelerate"),
        // The same calls the Windows layer makes, for the Swift files the two share, with what they do here behind them.
        .target(
            name: "CWinNative",
            dependencies: ["CLinux"],
            path: "Sources/CWinNative",
            sources: ["linux", "name_sound.c", "parakeet.cpp"],
            linkerSettings: [.linkedLibrary("pulse"), .linkedLibrary("pulse-simple"), .linkedLibrary("sqlite3")]
        ),
        .target(name: "VersaillesLinux", dependencies: ["VersaillesCore", "VersaillesPlatform", "VersaillesProviders", "VersaillesRuntime", "Accelerate", "CLinux", "CWinNative"], path: "Sources", exclude: notShared(with: "VersaillesLinux", also: sharedHere), sources: ["VersaillesLinux"] + shared + sharedHere),
        .executableTarget(name: "versailles-linux", dependencies: ["VersaillesCore", "VersaillesPlatform", "VersaillesProviders", "VersaillesRuntime", "VersaillesLinux"], path: "Sources/versailles-linux"),
        .executableTarget(name: "VersaillesLinuxApp", dependencies: ["VersaillesCore", "VersaillesPlatform", "VersaillesRuntime", "VersaillesLinux"], path: "Sources/VersaillesLinuxApp"),
        .testTarget(
            name: "VersaillesLinuxTests",
            dependencies: ["VersaillesLinux", "VersaillesCore", "VersaillesPlatform", "VersaillesProviders", "VersaillesRuntime", "VersaillesTestSupport"],
            path: "Tests",
            exclude: ["", "VersaillesWindowsTests", "VersaillesMacTests", "VersaillesMacTests/Accessibility", "VersaillesMacTests/AppShell", "VersaillesMacTests/Audio"].flatMap { inside($0, of: "Tests") }.filter { path in
                path != "VersaillesLinuxTests" && !sharedTests.contains { $0.hasPrefix(path) }
            },
            // And the tests of what the two systems share.
            sources: ["VersaillesLinuxTests"] + sharedTests
        ),
    ]
}
#endif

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
    targets: targets,
    cxxLanguageStandard: .cxx17
)

#if os(macOS)
package.products += [
    .library(name: "VersaillesMac", targets: ["VersaillesMac"]),
    .executable(name: "VersaillesApp", targets: ["VersaillesApp"]),
]
#endif

#if os(Windows)
package.products += [
    .executable(name: "versailles-win", targets: ["versailles-win"]),
    .executable(name: "VersaillesWinApp", targets: ["VersaillesWinApp"]),
]
#endif

#if os(Linux)
if hasDesktopLibraries {
    package.products += [
        .executable(name: "versailles-linux", targets: ["versailles-linux"]),
        .executable(name: "VersaillesLinuxApp", targets: ["VersaillesLinuxApp"]),
    ]
}
#endif
