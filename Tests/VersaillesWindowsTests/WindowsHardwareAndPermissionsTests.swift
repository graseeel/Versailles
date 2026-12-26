import CWinNative
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import WinSDK
@testable import VersaillesWindows

@Suite("WindowsHardwareProfileProvider")
struct WindowsHardwareProfileTests {
    @Test("uses the native machine architecture rather than the emulated process architecture")
    func nativeArchitecture() async {
        let arm = await WindowsHardwareProfileProvider(nativeArchitecture: { USHORT(IMAGE_FILE_MACHINE_ARM64) }).current()
        #expect(arm.architecture == "arm64")
        let intel = await WindowsHardwareProfileProvider(nativeArchitecture: { USHORT(IMAGE_FILE_MACHINE_AMD64) }).current()
        #expect(intel.architecture == "x86_64")
        let x86 = await WindowsHardwareProfileProvider(nativeArchitecture: { USHORT(IMAGE_FILE_MACHINE_I386) }).current()
        #expect(x86.architecture == "x86")
        let fallback = await WindowsHardwareProfileProvider(nativeArchitecture: { nil }).current()
        #expect(["x86_64", "arm64", "x86"].contains(fallback.architecture))
    }

    @Test("reports a plausible Windows hardware profile")
    func hardwareProfile() async {
        let info = await WindowsHardwareProfileProvider().current()
        #expect(info.osName == "Windows")
        #expect(info.physicalMemoryBytes > 0)
        #expect(!info.chip.isEmpty)
        #expect(info.chip != "Unknown CPU")
        #expect(["x86_64", "arm64", "x86"].contains(info.architecture))
        #expect(info.osVersion.major >= 10)
        #expect(info.hasNeuralEngine == false)
    }
}

@Suite("WindowsPermissionsProvider")
struct WindowsPermissionsTests {
    /// Swift runs this on any of its threads, and some already use COM for something else.
    @Test func whetherThereIsAMicrophoneDoesNotDependOnTheThread() async {
        func answer(after preparing: @escaping @Sendable () -> Void) async -> Int32 {
            await withCheckedContinuation { asked in
                Thread {
                    preparing()
                    asked.resume(returning: versailles_win_has_microphone())
                }.start()
            }
        }
        let fresh = await answer {}, used = await answer { _ = CoInitializeEx(nil, DWORD(COINIT_MULTITHREADED.rawValue)) }
        #expect(fresh == used)
    }

    /// Collects the URIs `openSystemSettings` would open.
    private final class URIOpenerBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String] = []

        var opened: [String] {
            lock.withLock { storage }
        }

        func record(_ uri: String) {
            lock.withLock { storage.append(uri) }
        }
    }

    @Test("settingsURI returns an ms-settings URI for every permission")
    func settingsURIs() {
        for permission in Permission.allCases {
            #expect(WindowsPermissionsProvider.settingsURI(for: permission).hasPrefix("ms-settings:"))
        }
    }

    @Test("openSystemSettings invokes the opener with the matching URI")
    func openSystemSettings() async {
        let box = URIOpenerBox()
        let provider = WindowsPermissionsProvider(urlOpener: { uri in box.record(uri) })
        for permission in Permission.allCases {
            await provider.openSystemSettings(for: permission)
        }
        #expect(box.opened == Permission.allCases.map { WindowsPermissionsProvider.settingsURI(for: $0) })
    }

    @Test("desktop permissions report granted")
    func grantedPermissions() async {
        let provider = WindowsPermissionsProvider()
        for permission in [Permission.accessibility, .screenRecording, .inputMonitoring] {
            #expect(await provider.status(permission) == .granted)
        }
    }
}
