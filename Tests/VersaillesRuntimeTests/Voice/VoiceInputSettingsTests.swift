import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesTestSupport

private let testFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

/// A throwaway `UserDefaults` domain, so no test reads or writes the real preferences.
private struct ScratchDefaults {
    let name = "VoiceInputSettingsTests.\(UUID().uuidString)"

    /// A fresh handle on the same domain: what the next launch of the app would see.
    var defaults: UserDefaults { UserDefaults(suiteName: name)! }

    func remove() {
        #if canImport(Darwin)
        defaults.removePersistentDomain(forName: name)
        #else
        defaults.removeObject(forKey: VoiceInputSettings.reduceNoiseKey)
        #endif
    }
}

@Suite("VoiceInputSettings")
struct VoiceInputSettingsTests {
    /// On, "Reduzir ruído" lowers the microphone of the other apps while Versailles is open, so only the person
    /// turns it on (docs/arquitetura/notas/ruido-na-escuta.md). Changing the default is a product decision:
    /// update this test together with that note.
    @Test func reduceNoiseStartsOffWhenNothingWasChosen() {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }

        #expect(VoiceInputSettings.load(from: scratch.defaults).reduceNoise == false)
        #expect(VoiceInputSettings().reduceNoise == false)
    }

    /// Reads back through a second handle on the same domain, which is what the next launch would
    /// open. It stays in one process, so it does not prove that the value reached the disk.
    @Test func aChoiceIsRememberedByTheNextLaunch() {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }

        VoiceInputSettings(reduceNoise: false).save(to: scratch.defaults)
        #expect(VoiceInputSettings.load(from: scratch.defaults).reduceNoise == false)

        VoiceInputSettings(reduceNoise: true).save(to: scratch.defaults)
        #expect(VoiceInputSettings.load(from: scratch.defaults).reduceNoise == true)
    }

    @Test func switchingItOnIsNotMistakenForNeverHavingChosen() {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }

        VoiceInputSettings(reduceNoise: true).save(to: scratch.defaults)

        // `true` is stored, so it must win over the default (`false`).
        #expect(scratch.defaults.object(forKey: VoiceInputSettings.reduceNoiseKey) as? Bool == true)
        #expect(VoiceInputSettings.load(from: scratch.defaults) == VoiceInputSettings(reduceNoise: true))
    }

    @Test func anUnreadableStoredValueFallsBackToTheDefault() {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }

        scratch.defaults.set("sim", forKey: VoiceInputSettings.reduceNoiseKey)

        #expect(VoiceInputSettings.load(from: scratch.defaults).reduceNoise == false)
    }

    @Test func productionDefaultReadsTheStandardDomainWithoutChangingIt() {
        let stored = UserDefaults.standard.object(forKey: VoiceInputSettings.reduceNoiseKey)
        let expected = (stored as? Bool) ?? VoiceInputSettings.defaultReduceNoise
        #expect(VoiceInputSettings.load().reduceNoise == expected)
    }

    @Test func theChoiceBecomesTheMicrophoneProcessingFlag() {
        let on = VoiceInputSettings(reduceNoise: true).inputConfiguration(format: testFormat)
        let off = VoiceInputSettings(reduceNoise: false).inputConfiguration(format: testFormat)

        #expect(on.voiceProcessing == true)
        #expect(off.voiceProcessing == false)
        #expect(on.format == testFormat)
        #expect(off.format == testFormat)
    }
}

@Suite("VoicePipeline microphone processing")
struct VoicePipelineMicrophoneProcessingTests {
    private func microphoneFlags(
        _ input: FakeAudioInput
    ) -> [Bool] {
        input.recordedConfigurations().map(\.voiceProcessing)
    }

    @Test(.timeLimit(.minutes(5)))
    func followsTheSettingAtEveryStart() async throws {
        let choice = LockedState(true)
        let input = FakeAudioInput(chunks: [])
        let pipeline = VoicePipeline(
            dependencies: .init(
                audioInput: input,
                speechToText: FakeSpeechToText(script: []),
                voiceInput: { VoiceInputSettings(reduceNoise: choice.withValue { $0 }) }
            )
        )

        try await pipeline.start(locale: "pt-BR", format: testFormat)
        await pipeline.stop()

        choice.withValue { $0 = false }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        await pipeline.stop()

        choice.withValue { $0 = true }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        await pipeline.stop()

        #expect(microphoneFlags(input) == [true, false, true])
    }

    @Test(.timeLimit(.minutes(5)))
    func keepsTheRequestedFormatWhateverTheSetting() async throws {
        let input = FakeAudioInput(chunks: [])
        let pipeline = VoicePipeline(
            dependencies: .init(
                audioInput: input,
                speechToText: FakeSpeechToText(script: []),
                voiceInput: { VoiceInputSettings(reduceNoise: false) }
            )
        )

        try await pipeline.start(locale: "pt-BR", format: testFormat)
        await pipeline.stop()

        #expect(input.recordedConfigurations().map(\.format) == [testFormat])
    }
}

/// The production default: a pipeline nobody gave an explicit choice follows what the person saved
/// in a `UserDefaults` domain, so Ajustes only has to write the key.
///
/// The test uses its own domain and injects the read closure, so parallel tests cannot change the
/// value halfway through a start. The production initializer still uses `UserDefaults.standard`.
@Suite("VoicePipeline saved microphone choice")
struct VoicePipelineSavedChoiceTests {

    /// On, off, on again, then nothing saved (which means the default, off): the flag has to flip both
    /// ways, so a pipeline that ignored the saved value (always on or always off) fails.
    @Test(.timeLimit(.minutes(5)))
    func aPipelineWithNoExplicitChoiceFollowsWhatIsSavedAtEveryStart() async throws {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }
        let domainName = scratch.name
        let input = FakeAudioInput(chunks: [])
        let pipeline = VoicePipeline(
            dependencies: .init(
                audioInput: input,
                speechToText: FakeSpeechToText(script: []),
                voiceInput: {
                    VoiceInputSettings.load(from: UserDefaults(suiteName: domainName)!)
                }
            )
        )

        for saved in [true, false, true, nil] as [Bool?] {
            if let saved {
                scratch.defaults.set(saved, forKey: VoiceInputSettings.reduceNoiseKey)
            } else {
                scratch.defaults.removeObject(forKey: VoiceInputSettings.reduceNoiseKey)
            }
            try await pipeline.start(locale: "pt-BR", format: testFormat)
            await pipeline.stop()
        }

        #expect(input.recordedConfigurations().map(\.voiceProcessing) == [true, false, true, false])
    }
}
