import CoreAudio
import Foundation
import os
import Testing
@testable import VersaillesMac

/// Outputs that remember every volume they were given.
private final class FakeOutputs: SoundOutput {
    struct State {
        var current: String? = "speakers"
        var volumes: [String: Float] = ["speakers": 0.5]
        var history: [Float] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func outputToLower() -> String? { state.withLock { $0.current } }
    func volume(of output: String) -> Float? { state.withLock { $0.volumes[output] } }
    func setVolume(_ volume: Float, of output: String) -> Bool {
        state.withLock {
            guard $0.volumes[output] != nil else { return false }
            $0.volumes[output] = volume
            $0.history.append(volume)
            return true
        }
    }
    /// The person, or the Mac, does something.
    func change(_ body: @Sendable (inout State) -> Void) { state.withLock { body(&$0) } }
    var speakers: Float? { volume(of: "speakers") }
    var history: [Float] { state.withLock { $0.history } }
}

@Suite struct ListeningVolumeTests {
    private let outputs = FakeOutputs()
    private let written = OSAllocatedUnfairLock(initialState: [String: ListeningVolume.Lowered]())
    private let waits = OSAllocatedUnfairLock(initialState: [Duration]())

    /// `during`: what happens in each wait, by its number from 1.
    private func make(audible: Bool? = true, enabled: Bool = true,
                      during: @escaping @Sendable (Int, Duration) async -> Void = { _, _ in }) -> ListeningVolume {
        ListeningVolume(output: outputs, anotherAppIsAudible: { audible }, isEnabled: { enabled },
                        record: .init(load: { [written] in written.withLock { $0 } },
                                      save: { [written] all in written.withLock { $0 = all } }),
                        sleep: { [waits] time in
                            let count = waits.withLock { $0.append(time); return $0.count }
                            await during(count, time)
                        })
    }

    private func near(_ value: Float?, _ expected: Float) -> Bool { value.map { abs($0 - expected) < 0.001 } ?? false }

    /// A volume that asks the rule of the app, with the choice and the permission of the test.
    private func ruled(by defaults: UserDefaults, separatesVoice: @escaping @Sendable () -> Bool) -> ListeningVolume {
        ListeningVolume(output: outputs, anotherAppIsAudible: { true },
                        isEnabled: ListeningVolume.rule(defaults: defaults, separatesVoice: separatesVoice),
                        record: .init(load: { [written] in written.withLock { $0 } },
                                      save: { [written] all in written.withLock { $0 = all } }),
                        sleep: { _ in })
    }

    /// Whether a listening lowered the sound; it is given back before this returns.
    private func lowersOnce(_ volume: ListeningVolume) async -> Bool {
        let before = outputs.history.count
        volume.listeningBegan()
        await volume.settled()
        let lowered = outputs.history.count > before
        volume.listeningEnded()
        await volume.settled()
        return lowered
    }

    @Test(arguments: [true, false, nil] as [Bool?], [true, false])
    func theChoiceRulesAndWithoutOneThePermissionDoes(choice: Bool?, separatesVoice: Bool) async throws {
        let suite = "Versailles.ListeningVolumeTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        if let choice { defaults.set(choice, forKey: ListeningVolume.enabledKey) }
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let volume = ruled(by: defaults) { asked.withLock { $0 += 1 }; return separatesVoice }

        #expect(await lowersOnce(volume) == (choice ?? !separatesVoice))
        #expect(outputs.speakers == 0.5)
        #expect(asked.withLock { $0 } == (choice == nil ? 1 : 0), "asked as the listening begins, and only if needed")
    }

    @Test func thePermissionIsAskedAgainAtEachListening() async throws {
        let suite = "Versailles.ListeningVolumeTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let allowed = OSAllocatedUnfairLock(initialState: false)
        let volume = ruled(by: defaults) { allowed.withLock { $0 } }

        #expect(await lowersOnce(volume))
        allowed.withLock { $0 = true }
        #expect(await !lowersOnce(volume))
        allowed.withLock { $0 = false }
        #expect(await lowersOnce(volume))
    }

    @Test func goesDownToAFifthInSmallStepsAndBack() async {
        let volume = make()
        volume.listeningBegan()
        await volume.settled()
        #expect(near(outputs.speakers, 0.1))
        #expect(written.withLock { $0["speakers"] } == .init(before: 0.5, put: 0.1, moving: false))
        let down = outputs.history
        #expect(down.count == 5 && down == down.sorted(by: >))

        volume.listeningEnded()
        await volume.settled()
        #expect(outputs.speakers == 0.5)
        let up = Array(outputs.history.dropFirst(down.count))
        #expect(up.count == 15 && up == up.sorted())
        #expect(written.withLock { $0.isEmpty })
        #expect(waits.withLock { $0.allSatisfy { $0 == ListeningVolume.step } })
    }

    @Test(arguments: [false, nil] as [Bool?]) func doesNothingWithNoOtherAppHeard(audible: Bool?) async {
        let volume = make(audible: audible)
        volume.listeningBegan()
        await volume.settled()
        #expect(outputs.history.isEmpty)
    }

    @Test func doesNothingTurnedOffOrWithAnOutputThatIsNotToBeLowered() async {
        let off = make(enabled: false)
        off.listeningBegan()
        await off.settled()
        outputs.change { $0.current = nil }
        let worn = make()
        worn.listeningBegan()
        await worn.settled()
        #expect(outputs.history.isEmpty)
        #expect(written.withLock { $0.isEmpty })
    }

    /// A tap ends before the wait does.
    @Test func aTapNeverTouchesTheVolume() async {
        let box = OSAllocatedUnfairLock<ListeningVolume?>(initialState: nil)
        let volume = make { _, time in
            #expect(time == ShortcutHold.tapLimit)
            let volume = box.withLock { $0 }
            volume?.listeningEnded()
            // Until it was heard.
            await withCheckedContinuation { heard in volume?.queue.async { heard.resume() } }
        }
        box.withLock { $0 = volume }
        volume.listeningBegan(after: ShortcutHold.tapLimit)
        await volume.settled()
        #expect(waits.withLock { $0.count } == 1)
        #expect(outputs.history.isEmpty)
        box.withLock { $0 = nil }
    }

    @Test func aVolumeThePersonChoseStays() async {
        let volume = make()
        volume.listeningBegan()
        await volume.settled()
        outputs.change { $0.volumes["speakers"] = 0.3 }
        volume.listeningEnded()
        await volume.settled()
        #expect(outputs.speakers == 0.3)
        #expect(written.withLock { $0.isEmpty })
    }

    @Test func aVolumeChosenWhileItComesBackStays() async {
        let outputs = outputs
        let volume = make { count, _ in
            if count == 10 { outputs.change { $0.volumes["speakers"] = 0.9 } }
        }
        volume.listeningBegan()
        await volume.settled()
        volume.listeningEnded()
        await volume.settled()
        #expect(outputs.speakers == 0.9)
        #expect(written.withLock { $0.isEmpty })
    }

    @Test func theOutputThatWasLoweredGetsItsVolumeBackNotTheNewOne() async {
        let volume = make()
        volume.listeningBegan()
        await volume.settled()
        outputs.change { $0.current = "display"; $0.volumes["display"] = 0.8 }
        volume.listeningEnded()
        await volume.settled()
        #expect(outputs.speakers == 0.5)
        #expect(outputs.volume(of: "display") == 0.8)
    }

    @Test func anOutputUnpluggedMeanwhileGetsItsVolumeBackWhenItReturns() async {
        let volume = make()
        volume.listeningBegan()
        await volume.settled()
        outputs.change { $0.current = "display"; $0.volumes = ["display": 0.8] }
        volume.listeningEnded()
        await volume.settled()
        #expect(written.withLock { $0["speakers"] } != nil)
        outputs.change { $0.volumes["speakers"] = 0.1 }
        volume.recover()
        await volume.settled()
        #expect(outputs.speakers == 0.5)
        #expect(written.withLock { $0.isEmpty })
    }

    /// The next request comes before the volume was all the way back: the volume of before is still the first one.
    @Test func speakingAgainBeforeItIsBackKeepsTheFirstVolume() async {
        let box = OSAllocatedUnfairLock<ListeningVolume?>(initialState: nil)
        let volume = make { count, _ in
            // The fourth wait ends the way down; the tenth is on the way up.
            if count == 10 { box.withLock { $0 }?.listeningBegan() }
        }
        box.withLock { $0 = volume }
        volume.listeningBegan()
        await volume.settled()
        volume.listeningEnded()
        // The way up, then what it was replaced by.
        for _ in 0..<3 { await volume.settled() }
        #expect(near(outputs.speakers, 0.1))
        volume.listeningEnded()
        await volume.settled()
        #expect(outputs.speakers == 0.5)
        box.withLock { $0 = nil }
    }

    @Test func beingToldTwiceThatItEndedDoesNotStartOver() async {
        let volume = make()
        volume.listeningBegan()
        await volume.settled()
        volume.listeningEnded()
        volume.listeningEnded()
        await volume.settled()
        #expect(outputs.history.count == 5 + 15)
        #expect(outputs.speakers == 0.5)
    }

    @Test func aRequestAboutTheVolumeStartsFromTheOneOfBefore() async throws {
        let volume = make()
        volume.listeningBegan()
        await volume.settled()
        let seen = OSAllocatedUnfairLock<[Float?]>(initialState: [])
        let driver = CGEventInputDriver(canPost: { true }, modifierState: { [] },
                                        sink: { [outputs] _ in seen.withLock { $0.append(outputs.speakers) } },
                                        beforeVolumeKey: { await volume.giveBackNow() })
        try await driver.execute(.press(.init(key: "volume-down")))
        #expect(seen.withLock { !$0.isEmpty && $0.allSatisfy { $0 == 0.5 } })
        #expect(written.withLock { $0.isEmpty })
        // The key's own change is not undone when the listening ends.
        outputs.change { $0.volumes["speakers"] = 0.44 }
        volume.listeningEnded()
        await volume.settled()
        #expect(outputs.speakers == 0.44)
    }

    @Test func quittingReturnsWithTheVolumeBack() async {
        let volume = make()
        volume.listeningBegan()
        await volume.settled()
        volume.giveBackBeforeQuitting()
        #expect(outputs.speakers == 0.5)
        #expect(written.withLock { $0.isEmpty })
    }

    // MARK: The launch after a crash

    @Test(arguments: [
        // Still where it was put; changed since by the person; stopped halfway; raised above since.
        (ListeningVolume.Lowered(before: 0.5, put: 0.1, moving: false), Float(0.1), Float(0.5)),
        (.init(before: 0.5, put: 0.1, moving: false), 0.3, 0.3),
        (.init(before: 0.5, put: 0.1, moving: true), 0.3, 0.5),
        (.init(before: 0.5, put: 0.1, moving: true), 0.7, 0.7),
    ])
    func theNextLaunchGivesBackOnlyWhatWasLeftLow(left: ListeningVolume.Lowered, now: Float, expected: Float) async {
        written.withLock { $0 = ["speakers": left] }
        outputs.change { $0.volumes["speakers"] = now }
        let volume = make()
        volume.recover()
        await volume.settled()
        #expect(outputs.speakers == expected)
        #expect(written.withLock { $0.isEmpty })
    }

    @Test func whatWasLoweredIsWrittenDownBeforeItIsTouched() async {
        let outputs = outputs, written = written
        let volume = make { count, _ in
            if count == 1 {
                #expect((outputs.speakers ?? 0) < 0.5)
                #expect(written.withLock { $0["speakers"] }?.before == 0.5)
            }
        }
        volume.listeningBegan()
        await volume.settled()
        #expect(near(outputs.speakers, 0.1))
    }

    // MARK: What is worn

    @Test func headphonesAreToldFromLoudspeakers() {
        let builtIn = kAudioDeviceTransportTypeBuiltIn, bluetooth = kAudioDeviceTransportTypeBluetooth
        let usb = kAudioDeviceTransportTypeUSB, hdmi = kAudioDeviceTransportTypeHDMI
        let internalSpeakers = SystemSoundOutput.fourCharacters("ispk"), jack = SystemSoundOutput.fourCharacters("hdpn")
        #expect(!SystemSoundOutput.isWorn(transport: builtIn, source: internalSpeakers, terminals: [0x0301]))
        #expect(SystemSoundOutput.isWorn(transport: builtIn, source: jack, terminals: [0x0301]))
        #expect(SystemSoundOutput.isWorn(transport: builtIn, source: nil, terminals: [0x0302]))
        #expect(SystemSoundOutput.isWorn(transport: usb, source: nil, terminals: [0x0402]))
        #expect(SystemSoundOutput.isWorn(transport: bluetooth, source: nil, terminals: []))
        #expect(SystemSoundOutput.isWorn(transport: bluetooth, source: nil, terminals: [kAudioStreamTerminalTypeHeadphones]))
        #expect(!SystemSoundOutput.isWorn(transport: bluetooth, source: nil, terminals: [kAudioStreamTerminalTypeSpeaker]))
        #expect(!SystemSoundOutput.isWorn(transport: hdmi, source: nil, terminals: []))
    }

    /// Reads only: whatever this Mac plays through, the readings agree with each other.
    @Test func theOutputOfThisMacIsReadable() {
        let system = SystemSoundOutput()
        #expect(system.volume(of: "no such output") == nil)
        #expect(!system.setVolume(0.5, of: "no such output"))
        guard let output = system.outputToLower() else { return }
        #expect(system.volume(of: output).map { (0...1).contains($0) } == true)
    }
}
