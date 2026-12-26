// swift-tools-version: 6.0
import PackageDescription
#if os(Windows) || os(Linux)
import Foundation
#endif

var providerDependencies: [Target.Dependency] = ["VersaillesCore"]
#if os(Windows)
providerDependencies.append("CWinNative")
#endif

var targets: [Target] = [
    .target(name: "VersaillesCore", path: "Sources/VersaillesCore"),
    .target(name: "VersaillesProviders", dependencies: providerDependencies, path: "Sources/VersaillesProviders"),
    .target(name: "VersaillesPlatform", dependencies: ["VersaillesCore"], path: "Sources/VersaillesPlatform"),
    // Stands in for Accelerate where there is none. On a Mac only the tests use it, side by side with the original.
    .target(name: "PortableAccelerate", path: "Sources/PortableAccelerate"),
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
    // A loopback HTTP server for the tests. It opens sockets of the system, so it stays out of the portable targets.
    .target(name: "VersaillesTestServer", path: "Sources/VersaillesTestServer"),
    .testTarget(
        name: "VersaillesCoreTests",
        dependencies: ["VersaillesCore", "VersaillesTestSupport"],
        path: "Tests/VersaillesCoreTests"
    ),
    .testTarget(
        name: "VersaillesProvidersTests",
        dependencies: ["VersaillesProviders", "VersaillesTestSupport", "VersaillesTestServer"],
        path: "Tests/VersaillesProvidersTests"
    ),
    .testTarget(
        name: "VersaillesPlatformTests",
        dependencies: ["VersaillesPlatform", "VersaillesTestSupport", "PortableAccelerate"],
        path: "Tests/VersaillesPlatformTests"
    ),
    .testTarget(
        name: "VersaillesRuntimeTests",
        dependencies: ["VersaillesRuntime", "VersaillesTestSupport"],
        path: "Tests/VersaillesRuntimeTests"
    ),
]

#if os(Windows) || os(Linux)
// Everything else under Sources or Tests, folder by folder, so that SwiftPM does not warn about each file.
func allBut(_ own: String, _ files: [String], in root: String) -> [String] {
    func inside(_ folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: Context.packageDirectory + "/" + root + "/" + folder)) ?? [])
            .map { folder.isEmpty ? $0 : folder + "/" + $0 }
    }
    // The folder of each shared file, and the ones above it.
    let folders = Set(files.flatMap { file in
        let parts = file.split(separator: "/").dropLast()
        return parts.indices.map { parts[...$0].joined(separator: "/") }
    })
    return (inside("") + folders.sorted().flatMap(inside)).filter { $0 != own && !folders.contains($0) && !files.contains($0) }
}
#endif

#if os(Windows)
// The parts of the Mac layer that touch no Apple framework, or guard the ones that do: one copy of each rule.
// One file a line, in alphabetical order.
let sharedVoice: [String] = [
    "VersaillesMac/AppShell/HeardVoice.swift",
    "VersaillesMac/AppShell/HeldAnswer.swift",
    "VersaillesMac/AppShell/InvocationGate.swift",
    "VersaillesMac/AppShell/InvocationLiveSpeech.swift",
    "VersaillesMac/AppShell/InvocationTurns.swift",
    "VersaillesMac/AppShell/InvocationVoice.swift",
    "VersaillesMac/AppShell/SecondReader.swift",
    "VersaillesMac/AppShell/ShortcutHold.swift",
    "VersaillesMac/AppShell/TurnCompletion.swift",
    "VersaillesMac/AppShell/UnwrittenCall.swift",
    "VersaillesMac/AppShell/WakeController.swift",
    "VersaillesMac/AppShell/WordsInDoubt.swift",
    "VersaillesMac/Audio/CleanSpeech.swift",
    "VersaillesMac/Audio/EchoCanceller.swift",
    "VersaillesMac/Audio/ListeningVolume.swift",
    "VersaillesMac/Audio/MicrophoneCircumstances.swift",
    "VersaillesMac/Audio/MicrophoneInUse.swift",
    "VersaillesMac/Audio/MicrophoneLane.swift",
    "VersaillesMac/Audio/MusicFilter.swift",
    "VersaillesMac/Audio/NearbyVoice.swift",
    "VersaillesMac/Audio/PCMBufferAccess.swift",
    "VersaillesMac/Audio/PlayedSilence.swift",
    "VersaillesMac/Audio/PlayedSpeech.swift",
    "VersaillesMac/Audio/SoundOfTheName.swift",
    "VersaillesMac/Audio/SystemAudioReference.swift",
    "VersaillesMac/Audio/SystemOutput.swift",
    "VersaillesMac/Audio/VoiceEvidence.swift",
    "VersaillesMac/Audio/VoiceInTheRoom.swift",
    "VersaillesMac/Screen/MacLockedState.swift",
    "VersaillesMac/Speech/HeardLanguage.swift",
    "VersaillesMac/Speech/Parakeet/ParakeetPersonalWords.swift",
    "VersaillesMac/Speech/Parakeet/ParakeetSpeechLevels.swift",
    "VersaillesMac/Speech/Parakeet/ParakeetSpeechProvider.swift",
    "VersaillesMac/Speech/Parakeet/VoiceModelResidency.swift",
    "VersaillesMac/Speech/PersonalWords.swift",
    "VersaillesMac/Speech/UtteranceClock.swift",
]
let sharedScreen: [String] = [
    "VersaillesMac/Accessibility/AccessibilityAncestry.swift",
    "VersaillesMac/Accessibility/AccessibilityNeighborhoodWalk.swift",
    "VersaillesMac/Accessibility/TextPlacing.swift",
    "VersaillesMac/AppShell/SessionGateEnrichment.swift",
    "VersaillesMac/AppShell/WebPageContext.swift",
    "VersaillesMac/Input/ClickPacing.swift",
    "VersaillesMac/Input/UnicodeTypingChunker.swift",
    "VersaillesMac/System/BrowserHistorySites.swift",
]
let sharedShell: [String] = [
    "VersaillesMac/AppShell/CalculatorDemoResult.swift",
    "VersaillesMac/AppShell/ChatGPTSignInModel.swift",
    "VersaillesMac/AppShell/ConfirmationSettingsModel.swift",
    "VersaillesMac/AppShell/DemoFailurePresentation.swift",
    "VersaillesMac/AppShell/HumanOverlay.swift",
    "VersaillesMac/AppShell/TurnCompletion.swift",
    "VersaillesMac/Overlay/AnswerReadingTime.swift",
    "VersaillesMac/Overlay/ConfirmationGate.swift",
    "VersaillesMac/Overlay/PillReadingTime.swift",
    "VersaillesMac/Overlay/StateTitles.swift",
    "VersaillesMac/System/SessionPresence.swift",
]
let sharedUpdates: [String] = [
    "VersaillesMac/Updates/UpdateModel.swift",
    "VersaillesMac/Updates/UpdateReleaseSignature.swift",
    "VersaillesMac/Updates/UpdateSchedule.swift",
    "VersaillesMac/Updates/UpdateText.swift",
    "VersaillesMac/Updates/UpdateTransfer.swift",
]
let shared = sharedVoice + sharedScreen + sharedShell + sharedUpdates
// The Mac's tests of those files, which run here too: one copy of each test.
let sharedTests: [String] = [
    "VersaillesMacTests/AppShell/ChatGPTSignInTests.swift",
    "VersaillesMacTests/AppShell/ConfirmationSettingsTests.swift",
    "VersaillesMacTests/AppShell/HoldToTalkTests.swift",
    "VersaillesMacTests/AppShell/InvocationLiveSpeechTests.swift",
    "VersaillesMacTests/AppShell/UnwrittenCallCuttingTests.swift",
    "VersaillesMacTests/Audio/CleanSpeechTests.swift",
    "VersaillesMacTests/Audio/EchoCancellerTests.swift",
    "VersaillesMacTests/Audio/MeasuredSilenceTests.swift",
    "VersaillesMacTests/Audio/MicrophoneCircumstancesTests.swift",
    "VersaillesMacTests/Audio/MicrophoneVoiceMemoryTests.swift",
    "VersaillesMacTests/Audio/MusicFilterFakes.swift",
    "VersaillesMacTests/Audio/MusicFilterTests.swift",
    "VersaillesMacTests/Audio/NearbyVoiceTests.swift",
    "VersaillesMacTests/Audio/PlayedSilenceTests.swift",
    "VersaillesMacTests/Audio/PlayedSpeechTests.swift",
    "VersaillesMacTests/Audio/SoundOfTheNameTests.swift",
    "VersaillesMacTests/Audio/VoiceEvidenceTests.swift",
    "VersaillesMacTests/Overlay/ConfirmationGateTests.swift",
    "VersaillesMacTests/Overlay/ReadingTimeTests.swift",
    "VersaillesMacTests/Speech/Parakeet/LowLastWordTests.swift",
    "VersaillesMacTests/Speech/Parakeet/ParakeetPartialTests.swift",
    "VersaillesMacTests/Speech/Parakeet/ParakeetPauseTests.swift",
    "VersaillesMacTests/Speech/UtteranceClockTests.swift",
    "VersaillesMacTests/Support/Locked.swift",
    "VersaillesMacTests/Support/SignalPolling.swift",
    "VersaillesMacTests/Support/TestEnvironment.swift",
    "VersaillesMacTests/System/SessionPresenceTests.swift",
    "VersaillesMacTests/Updates/UpdateModelTests.swift",
    "VersaillesMacTests/Updates/UpdateTransferTests.swift",
    "VersaillesMacTests/Wake/CallDuringTheDoubtTests.swift",
    "VersaillesMacTests/Wake/MentionOfTheVoiceTestTests.swift",
    "VersaillesMacTests/Wake/NameInTheSoundCallTests.swift",
    "VersaillesMacTests/Wake/OrderWithItsTargetTests.swift",
    "VersaillesMacTests/Wake/SecondReaderTests.swift",
    "VersaillesMacTests/Wake/VideoInTheOpenWindowTests.swift",
    "VersaillesMacTests/Wake/WakeControllerTests.swift",
    "VersaillesMacTests/Wake/WakeFakes.swift",
    "VersaillesMacTests/Wake/WhichOneInTheWindowTests.swift",
]
let foundationICUFlags = ProcessInfo.processInfo.environment["SDKROOT"].map { sdk in
    (
        include: ["-I", sdk + "/usr/include"],
        library: ["-L", sdk + "/usr/lib/swift/windows/x86_64"]
    )
}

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
        cxxSettings: foundationICUFlags.map { [.unsafeFlags($0.include)] } ?? [],
        linkerSettings: (foundationICUFlags.map { [.unsafeFlags($0.library)] } ?? [])
            + [.linkedLibrary("_FoundationICU"),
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
            .linkedLibrary("winhttp"),
            .linkedLibrary("wtsapi32"),
            .linkedLibrary("elscore"),
            .linkedLibrary("d3d11"),
            .linkedLibrary("dxgi"),
            .linkedLibrary("windowsapp"),
            .linkedLibrary("runtimeobject"),
            .linkedLibrary("wintrust"),
            .linkedLibrary("crypt32"),
        ]
    ),
    .target(name: "VersaillesWindows", dependencies: ["VersaillesCore", "VersaillesPlatform", "VersaillesProviders", "VersaillesRuntime", "PortableAccelerate", "CWinUIA", "CWinNative"], path: "Sources", exclude: allBut("VersaillesWindows", shared, in: "Sources"), sources: ["VersaillesWindows"] + shared),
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
            "VersaillesTestServer",
        ],
        path: "Tests",
        exclude: allBut("VersaillesWindowsTests", sharedTests, in: "Tests"),
        sources: ["VersaillesWindowsTests"] + sharedTests
    ),
]
#endif

#if os(Linux)
// The desktop part needs the libraries of the desktop (`docs/arquitetura/linux.md`). A computer without them, such as the
// container of the CI, still builds and tests everything portable.
let hasDesktopLibraries = ["glib-2.0/gio/gio.h", "libsecret-1/libsecret/secret.h", "png.h", "turbojpeg.h", "pulse/simple.h", "sqlite3.h"].allSatisfy {
    FileManager.default.fileExists(atPath: "/usr/include/" + $0)
}
// The parts of the Mac layer that touch no Apple framework, or guard the ones that do: one copy of each rule.
// One file a line, in alphabetical order.
let sharedWithMac: [String] = [
    "VersaillesMac/Accessibility/SettledHitTest.swift",
    "VersaillesMac/AppShell/HeardVoice.swift",
    "VersaillesMac/AppShell/HumanOverlay.swift",
    "VersaillesMac/AppShell/SessionGateEnrichment.swift",
    "VersaillesMac/AppShell/WebPageContext.swift",
    "VersaillesMac/Audio/CleanSpeech.swift",
    "VersaillesMac/Audio/EchoCanceller.swift",
    "VersaillesMac/Audio/ListeningVolume.swift",
    "VersaillesMac/Audio/NearbyVoice.swift",
    "VersaillesMac/Audio/PlayedSilence.swift",
    "VersaillesMac/Audio/SystemAudioReference.swift",
    "VersaillesMac/Audio/VoiceEvidence.swift",
    "VersaillesMac/Speech/Parakeet/ParakeetSpeechLevels.swift",
    "VersaillesMac/Speech/Parakeet/ParakeetSpeechProvider.swift",
    "VersaillesMac/Speech/Parakeet/VoiceModelResidency.swift",
    "VersaillesMac/Speech/PersonalWords.swift",
    "VersaillesMac/Speech/UtteranceClock.swift",
    "VersaillesMac/System/BrowserHistorySites.swift",
]
// The Mac's tests of those files, which run here too: one copy of each test.
let sharedTests: [String] = [
    "VersaillesMacTests/Accessibility/SettledHitTestTests.swift",
    "VersaillesMacTests/AppShell/HumanOverlayTests.swift",
    "VersaillesMacTests/Audio/CleanSpeechTests.swift",
    "VersaillesMacTests/Audio/EchoCancellerTests.swift",
    "VersaillesMacTests/Audio/NearbyVoiceTests.swift",
    "VersaillesMacTests/Audio/VoiceEvidenceTests.swift",
]
if hasDesktopLibraries {
    targets += [
        .systemLibrary(name: "CLinux", path: "Sources/CLinux", pkgConfig: "libsecret-1"),
        // Some of the calls of the target with this name on Windows, with what they do here behind them.
        .target(
            name: "CWinNative",
            dependencies: ["CLinux"],
            path: "Sources/CWinNative/linux",
            linkerSettings: [.linkedLibrary("pulse"), .linkedLibrary("pulse-simple"), .linkedLibrary("sqlite3")]
        ),
        .target(name: "VersaillesLinux", dependencies: ["VersaillesCore", "VersaillesPlatform", "VersaillesProviders", "VersaillesRuntime", "PortableAccelerate", "CLinux", "CWinNative"], path: "Sources", exclude: allBut("VersaillesLinux", sharedWithMac, in: "Sources"), sources: ["VersaillesLinux"] + sharedWithMac),
        .executableTarget(name: "versailles-linux", dependencies: ["VersaillesCore", "VersaillesPlatform", "VersaillesProviders", "VersaillesRuntime", "VersaillesLinux"], path: "Sources/versailles-linux"),
        .executableTarget(name: "VersaillesLinuxApp", dependencies: ["VersaillesCore", "VersaillesPlatform", "VersaillesRuntime", "VersaillesLinux"], path: "Sources/VersaillesLinuxApp"),
        .testTarget(
            name: "VersaillesLinuxTests",
            dependencies: ["VersaillesLinux", "VersaillesCore", "VersaillesPlatform", "VersaillesProviders", "VersaillesRuntime", "VersaillesTestSupport"],
            path: "Tests",
            exclude: allBut("VersaillesLinuxTests", sharedTests, in: "Tests"),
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
        dependencies: ["VersaillesMac", "VersaillesTestSupport", "VersaillesTestServer", "VersaillesRuntime"],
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

#if os(Windows)
package.cxxLanguageStandard = .cxx17
package.products += [
    .executable(name: "versailles-win", targets: ["versailles-win"]),
    .executable(name: "VersaillesWinApp", targets: ["VersaillesWinApp"]),
]
#endif

#if os(Linux)
if hasDesktopLibraries {
    package.cxxLanguageStandard = .cxx17
    package.products += [
        .executable(name: "versailles-linux", targets: ["versailles-linux"]),
        .executable(name: "VersaillesLinuxApp", targets: ["VersaillesLinuxApp"]),
    ]
}
#endif
