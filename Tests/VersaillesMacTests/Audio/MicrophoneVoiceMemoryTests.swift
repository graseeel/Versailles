#if canImport(CoreAudio)
import CoreAudio
#endif
import Foundation
import Testing
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

@Suite("The voice each microphone hears")
struct MicrophoneVoiceMemoryTests {
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var current: String?
        init(_ value: String?) { current = value }
        var value: String? {
            get { lock.withLock { current } }
            set { lock.withLock { current = newValue } }
        }
    }

    @Test func eachMicrophoneKeepsItsOwnNumber() throws {
        let name = "versailles.tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let inUse = Box("one")
        let memory = MicrophoneVoiceMemory(defaults: defaults, microphone: { inUse.value })
        #expect(memory.level == nil)
        memory.learn(0.02)
        #expect(memory.level == 0.02)
        memory.learn(0.04)
        #expect(abs((memory.level ?? 0) - 0.026) < 0.0001, "one request does not decide alone")
        memory.learn(.nan)
        memory.learn(0)
        inUse.value = "two"
        #expect(memory.level == nil)
        inUse.value = nil
        memory.learn(0.5)
        #expect(memory.level == nil)
        #expect((defaults.dictionary(forKey: MicrophoneVoiceMemory.key) as? [String: Double])?.count == 1)
    }

    @Test func aMicrophoneIsToldByItsKindAndNeverByItsName() {
        #if canImport(CoreAudio)
        #expect(MicrophoneInUse.kind(of: kAudioDeviceTransportTypeBuiltIn) == .builtIn)
        #expect(MicrophoneInUse.kind(of: kAudioDeviceTransportTypeBluetoothLE) == .bluetooth)
        #expect(MicrophoneInUse.kind(of: kAudioDeviceTransportTypeUSB) == .usb)
        #expect(MicrophoneInUse.kind(of: kAudioDeviceTransportTypeVirtual) == .other)
        #elseif os(Windows)
        #expect(MicrophoneInUse.kind(ofWindowsKind: 1) == .builtIn)
        #expect(MicrophoneInUse.kind(ofWindowsKind: 2) == .bluetooth)
        #expect(MicrophoneInUse.kind(ofWindowsKind: 3) == .usb)
        #expect(MicrophoneInUse.kind(ofWindowsKind: 0) == .other)
        #endif
        let key = MicrophoneInUse.key(of: "AA-BB-CC-DD-EE-FF:input")
        #expect(key.count == 12 && key.allSatisfy(\.isHexDigit) && !"AA-BB-CC-DD-EE-FF:input".lowercased().contains(key))
    }
}
