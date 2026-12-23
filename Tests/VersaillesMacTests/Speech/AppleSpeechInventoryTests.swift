import CoreAudio
import Foundation
import Testing
import VersaillesRuntime
@testable import VersaillesMac

@Suite("Apple's speech model: on this Mac, reserved, missing")
struct AppleSpeechInventoryTests {
    /// The system as measured: a language nobody reserved reads as missing, though its model is there.
    private final class System: @unchecked Sendable {
        let log = Locked<[String]>([]), reserved: Locked<[String]>
        let installed: [String], limit: Int, isBroken: Bool
        init(installed: [String], reserved: [String] = [], limit: Int = 5, isBroken: Bool = false) {
            self.installed = installed
            self.reserved = Locked(reserved)
            self.limit = limit
            self.isBroken = isBroken
        }
        var inventory: AppleSpeechInventory {
            AppleSpeechInventory(
                isSupported: { $0 != "xx_XX" },
                status: { [self] in installed.contains($0) && reserved.value.contains($0) ? .installed : .needsDownload },
                installed: { [self] in installed }, reserved: { [self] in reserved.value },
                reserve: { [self] identifier in
                    log.update { $0.append("reserve \(identifier)") }
                    guard !isBroken, reserved.value.count < limit else { throw CocoaError(.featureUnsupported) }
                    reserved.update { $0.append(identifier) }
                },
                release: { [self] identifier in
                    log.update { $0.append("release \(identifier)") }
                    reserved.update { $0.removeAll { $0 == identifier } }
                })
        }
    }

    @Test func aModelOnThisMacIsReservedAndReady() async {
        let system = System(installed: ["pt_BR", "en_US"])
        #expect(await system.inventory.reported(ofBCP47: "pt-BR") == .ready)
        #expect(system.log.value.isEmpty, "a report only reads")
        #expect(await system.inventory.state(ofBCP47: "pt-BR") == .installed)
        #expect(system.log.value == ["reserve pt_BR"])
        #expect(await system.inventory.reported(ofBCP47: "pt-BR") == .reserved)
        #expect(await system.inventory.state(ofBCP47: "pt-BR") == .installed)
        #expect(system.log.value.count == 1, "once is enough")
    }

    @Test func aMissingModelIsNotReserved() async {
        let system = System(installed: ["en_US"])
        #expect(await system.inventory.state(ofBCP47: "pt-BR") == .needsDownload)
        #expect(await system.inventory.state(ofBCP47: "xx-XX") == .unsupported)
        #expect(await system.inventory.reported(ofBCP47: "pt-BR") == .missing)
        #expect(system.log.value.isEmpty)
    }

    @Test func withNoRoomTheOthersGoAndWithoutAReservationItStillListens() async {
        let full = System(installed: ["pt_BR"], reserved: ["en_US", "fr_FR"], limit: 2)
        #expect(await full.inventory.state(ofBCP47: "pt-BR") == .installed)
        #expect(full.reserved.value == ["pt_BR"])
        let broken = System(installed: ["pt_BR"], isBroken: true)
        #expect(await broken.inventory.state(ofBCP47: "pt-BR") == .installed)
        #expect(broken.log.value == ["reserve pt_BR", "reserve pt_BR"], "tried twice, not forever")
    }
}

@Suite("The voice each microphone hears")
struct MicrophoneVoiceMemoryTests {
    @Test func eachMicrophoneKeepsItsOwnNumber() throws {
        let name = "versailles.tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let inUse = Locked<String?>("one")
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
        #expect(MicrophoneInUse.kind(of: kAudioDeviceTransportTypeBuiltIn) == .builtIn)
        #expect(MicrophoneInUse.kind(of: kAudioDeviceTransportTypeBluetoothLE) == .bluetooth)
        #expect(MicrophoneInUse.kind(of: kAudioDeviceTransportTypeUSB) == .usb)
        #expect(MicrophoneInUse.kind(of: kAudioDeviceTransportTypeVirtual) == .other)
        let key = MicrophoneInUse.key(of: "AA-BB-CC-DD-EE-FF:input")
        #expect(key.count == 12 && key.allSatisfy(\.isHexDigit) && !"AA-BB-CC-DD-EE-FF:input".lowercased().contains(key))
    }
}
