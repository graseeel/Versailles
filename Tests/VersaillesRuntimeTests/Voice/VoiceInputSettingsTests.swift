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
    /// "Reduzir ruído" is on until a real-microphone comparison says otherwise
    /// (`docs/arquitetura/notas-2/lalande.md`). Changing the default is a product decision:
    /// update this test together with that note.
    @Test func reduceNoiseStartsOnWhenNothingWasChosen() {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }

        #expect(VoiceInputSettings.load(from: scratch.defaults).reduceNoise == true)
        #expect(VoiceInputSettings().reduceNoise == true)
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

    @Test func switchingItOffIsNotMistakenForNeverHavingChosen() {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }

        VoiceInputSettings(reduceNoise: false).save(to: scratch.defaults)

        // `false` is stored, so it must win over the default (`true`).
        #expect(scratch.defaults.object(forKey: VoiceInputSettings.reduceNoiseKey) as? Bool == false)
        #expect(VoiceInputSettings.load(from: scratch.defaults) == VoiceInputSettings(reduceNoise: false))
    }

    @Test func anUnreadableStoredValueFallsBackToTheDefault() {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }

        scratch.defaults.set("sim", forKey: VoiceInputSettings.reduceNoiseKey)

        #expect(VoiceInputSettings.load(from: scratch.defaults).reduceNoise == true)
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

    @Test(.timeLimit(.minutes(1)))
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

    @Test(.timeLimit(.minutes(1)))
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

#if canImport(Darwin)
/// The production default: a pipeline nobody gave an explicit choice follows what the person saved
/// in `UserDefaults.standard`, so Ajustes only has to write the key.
///
/// The saved value is put in the process's argument domain, which lives in memory only and is
/// searched before the persistent domains, so the test never writes to disk. It is Darwin-only on
/// purpose: swift-corelibs-foundation may not implement volatile domains (the Linux job could not be
/// run where this was written), and the default is one line that the macOS job covers.
@Suite("VoicePipeline saved microphone choice", .serialized)
struct VoicePipelineSavedChoiceTests {
    /// Runs `body` while `UserDefaults.standard` reads "Reduzir ruído" as `saved` (`nil`: nothing saved).
    private func withSaved<T>(reduceNoise saved: Bool?, _ body: () async throws -> T) async rethrows -> T {
        let defaults = UserDefaults.standard
        let previous = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var domain = previous
        domain[VoiceInputSettings.reduceNoiseKey] = saved
        defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(previous, forName: UserDefaults.argumentDomain) }
        return try await body()
    }

    /// Off, on, off again, then nothing saved (which means the default, on): the flag has to flip both
    /// ways, so a pipeline that ignored the saved value (always on, like the old hard-coded one) fails.
    @Test(.timeLimit(.minutes(1)))
    func aPipelineWithNoExplicitChoiceFollowsWhatIsSavedAtEveryStart() async throws {
        let input = FakeAudioInput(chunks: [])
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: FakeSpeechToText(script: []))
        )

        for saved in [false, true, false, nil] as [Bool?] {
            try await withSaved(reduceNoise: saved) {
                try await pipeline.start(locale: "pt-BR", format: testFormat)
                await pipeline.stop()
            }
        }

        #expect(input.recordedConfigurations().map(\.voiceProcessing) == [false, true, false, true])
    }
}
#endif
