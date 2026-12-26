import Foundation
import Testing
@testable import VersaillesRuntime

/// Deterministic barge-in decisions (#29): explicit instants, synthetic levels, no audio.
///
/// Levels are microphone RMS (0…1). The defaults apply unless a test says otherwise:
/// `speechThreshold` 0.08, `echoSuppressionWindow` 300 ms, `bargeInMinimumSpeechDuration` 150 ms,
/// `bargeInEchoMargin` 2.
@Suite("BargeInGate · echo of the assistant's own voice")
struct BargeInGateTests {
    private let origin = ContinuousClock.now

    private func at(_ ms: Int) -> ContinuousClock.Instant { origin.advanced(by: .milliseconds(ms)) }

    /// Feeds one sample every `stepMs` from `fromMs` (inclusive) to `toMs` (exclusive), with the level
    /// `level(ms)`. Returns the time of the barge-in, or `nil`.
    private func feed(_ gate: GateBox, from fromMs: Int, to toMs: Int, stepMs: Int = 20,
                      level: (Int) -> Float) -> Int? {
        for ms in stride(from: fromMs, to: toMs, by: stepMs) where gate.note(level: level(ms), at: at(ms)) {
            return ms
        }
        return nil
    }

    /// Holds the value-type gate so `#expect` can call its mutating methods.
    final class GateBox {
        var gate: BargeInGate
        init(_ configuration: VoiceEndpointingConfiguration = .default) { gate = BargeInGate(configuration: configuration) }
        func begin(at instant: ContinuousClock.Instant) { gate.begin(at: instant) }
        func end() { gate.end() }
        func note(level: Float, at instant: ContinuousClock.Instant) -> Bool { gate.note(level: level, at: instant) }
        var isActive: Bool { gate.isActive }
        var configuration: VoiceEndpointingConfiguration { gate.configuration }
        func echoReference(at instant: ContinuousClock.Instant) -> Float { gate.echoReference(at: instant) }
        func threshold(at instant: ContinuousClock.Instant) -> Float { gate.threshold(at: instant) }
    }

    /// Echo of a reply heard without echo cancellation: syllables between 0.10 and 0.22 RMS, all
    /// above `speechThreshold`, with short pauses between words.
    private func uncancelledEcho(_ ms: Int) -> Float {
        let syllable = (ms / 60) % 5
        let inPause = (ms / 400) % 3 == 2 && ms % 400 < 120
        return inPause ? 0.01 : [0.10, 0.16, 0.22, 0.13, 0.19][syllable]
    }

    @Test func echoOfTheOwnVoiceDoesNotInterrupt() {
        let gate = GateBox()
        gate.begin(at: at(0))
        // Without the echo reference, 150 ms above 0.08 would have interrupted at once.
        #expect(feed(gate, from: 0, to: 6_000, level: uncancelledEcho) == nil)
        #expect(gate.isActive)
    }

    @Test func personTalkingOverTheEchoInterrupts() {
        let gate = GateBox()
        gate.begin(at: at(0))
        #expect(feed(gate, from: 0, to: 2_000, level: uncancelledEcho) == nil)
        // The person, close to the microphone, over the same echo.
        let fired = feed(gate, from: 2_000, to: 2_600) { _ in 0.55 }
        #expect(fired != nil)
        if let fired { #expect(fired - 2_000 >= 150 && fired - 2_000 <= 180, "fires once 150 ms are heard") }
        #expect(!gate.isActive, "a barge-in ends the utterance's gate")
    }

    @Test func withTheEchoCancelledAQuietPersonStillInterrupts() {
        // Voice processing with the voice as its reference leaves a small residual: the gate falls back
        // to `speechThreshold`, so the person needs no more voice than before the reference existed.
        let gate = GateBox()
        gate.begin(at: at(0))
        #expect(feed(gate, from: 0, to: 1_500) { ms in ms % 60 < 30 ? 0.02 : 0.01 } == nil)
        #expect(gate.threshold(at: at(1_500)) == gate.configuration.speechThreshold)
        #expect(feed(gate, from: 1_500, to: 2_000) { _ in 0.12 } != nil)
    }

    @Test func aLoudEchoPeakPastTheWindowDoesNotInterrupt() {
        // The reply gets louder after the suppression window: a peak above twice the seed lasting less
        // than 150 ms does not interrupt, and once below the gate it raises the reference.
        let gate = GateBox()
        gate.begin(at: at(0))
        #expect(feed(gate, from: 0, to: 300) { _ in 0.10 } == nil)
        #expect(feed(gate, from: 300, to: 420) { _ in 0.30 } == nil, "100 ms over the gate is not enough")
        #expect(feed(gate, from: 420, to: 2_000) { _ in 0.18 } == nil)
        #expect(gate.echoReference(at: at(2_000)) >= 0.17)
    }

    @Test func aBreakInTheRunStartsTheCountOver() {
        let gate = GateBox()
        gate.begin(at: at(0))
        #expect(feed(gate, from: 0, to: 400) { _ in 0.10 } == nil)
        // 140 ms loud, one sample back at the echo level, 140 ms loud: never 150 ms in a row.
        #expect(feed(gate, from: 400, to: 1_000) { ms in (ms - 400) % 160 == 140 ? 0.10 : 0.6 } == nil)
    }

    @Test func nothingInterruptsInsideTheSuppressionWindow() {
        let gate = GateBox()
        gate.begin(at: at(0))
        #expect(feed(gate, from: 0, to: 300) { _ in 0.9 } == nil)
        // The window's levels are the echo reference: 0.9 at the end of it, so 0.6 right after is echo.
        #expect(feed(gate, from: 300, to: 600) { _ in 0.6 } == nil)
    }

    @Test func theReferenceFadesByHalfEveryTwoSeconds() {
        let gate = GateBox()
        gate.begin(at: at(0))
        _ = gate.note(level: 0.2, at: at(0))
        #expect(abs(gate.echoReference(at: at(2_000)) - 0.1) < 0.0001)
        #expect(abs(gate.echoReference(at: at(4_000)) - 0.05) < 0.0001)
        // After a long pause the echo bar is back near `speechThreshold`.
        #expect(gate.threshold(at: at(8_000)) == gate.configuration.speechThreshold)
    }

    @Test func eachUtteranceStartsWithAFreshReference() {
        let gate = GateBox()
        gate.begin(at: at(0))
        #expect(feed(gate, from: 0, to: 300) { _ in 0.5 } == nil)
        gate.end()
        #expect(!gate.note(level: 0.9, at: at(400)), "no utterance, no barge-in")
        gate.begin(at: at(1_000))
        #expect(gate.echoReference(at: at(1_000)) == 0)
        #expect(feed(gate, from: 1_300, to: 1_600) { _ in 0.2 } != nil)
    }

    @Test func marginZeroRestoresThePlainThreshold() {
        let gate = GateBox(VoiceEndpointingConfiguration(bargeInEchoMargin: 0))
        gate.begin(at: at(0))
        // What happened before the reference: the echo itself interrupts.
        #expect(feed(gate, from: 0, to: 2_000, level: uncancelledEcho) != nil)
    }

    @Test func zeroDurationFiresOnTheFirstCountingSample() {
        let gate = GateBox(VoiceEndpointingConfiguration(
            echoSuppressionWindow: .zero, bargeInMinimumSpeechDuration: .zero))
        gate.begin(at: at(0))
        #expect(gate.note(level: 0.5, at: at(0)))
    }

    @Test func oddLevelsNeitherCrashNorRaiseTheReference() {
        let gate = GateBox()
        gate.begin(at: at(0))
        for (index, level) in [Float.nan, -1, .infinity, 0].enumerated() {
            _ = gate.note(level: level, at: at(index * 20))
        }
        #expect(gate.echoReference(at: at(100)) == 0)
    }
}

@Suite("VoiceEndpointingConfiguration · measurement overrides (#28)")
final class VoiceEndpointingConfigurationOverrideTests {
    private let name = "barge-in-tests-\(UUID().uuidString)"

    /// On Windows the settings are a file in the profile of who runs the tests.
    deinit { UserDefaults.standard.removePersistentDomain(forName: name) }

    private func defaults() -> UserDefaults { UserDefaults(suiteName: name)! }

    @Test func nothingSavedIsTheDefault() {
        #expect(VoiceEndpointingConfiguration.load(from: defaults()) == .default)
        #expect(VoiceEndpointingConfiguration.default.minimumSpeechDuration == .milliseconds(150))
        #expect(VoiceEndpointingConfiguration.default.bargeInMinimumSpeechDuration == .milliseconds(150))
        #expect(VoiceEndpointingConfiguration.default.bargeInEchoMargin == 2)
        #expect(VoiceEndpointingConfiguration.default.adaptiveNoiseFloorEnabled)
    }

    @Test func savedValuesInRangeApply() {
        let store = defaults()
        store.set(125, forKey: VoiceEndpointingConfiguration.minimumSpeechMillisecondsKey)
        store.set("200", forKey: VoiceEndpointingConfiguration.bargeInMinimumSpeechMillisecondsKey)
        store.set(3.0, forKey: VoiceEndpointingConfiguration.bargeInEchoMarginKey)
        store.set(false, forKey: VoiceEndpointingConfiguration.adaptiveNoiseFloorKey)
        let configuration = VoiceEndpointingConfiguration.load(from: store)
        #expect(configuration.minimumSpeechDuration == .milliseconds(125))
        #expect(configuration.bargeInMinimumSpeechDuration == .milliseconds(200))
        #expect(configuration.bargeInEchoMargin == 3)
        #expect(configuration.adaptiveNoiseFloorEnabled == false)
        #expect(configuration.silenceDuration == .milliseconds(700), "everything else stays the default")
    }

    @Test func valuesOutOfRangeOrOfTheWrongKindAreIgnored() {
        let store = defaults()
        store.set(10, forKey: VoiceEndpointingConfiguration.minimumSpeechMillisecondsKey)
        store.set(12.5, forKey: VoiceEndpointingConfiguration.bargeInMinimumSpeechMillisecondsKey)
        store.set(0.5, forKey: VoiceEndpointingConfiguration.bargeInEchoMarginKey)
        #expect(VoiceEndpointingConfiguration.load(from: store) == .default)
        store.set("fast", forKey: VoiceEndpointingConfiguration.minimumSpeechMillisecondsKey)
        store.set(["150"], forKey: VoiceEndpointingConfiguration.bargeInMinimumSpeechMillisecondsKey)
        store.set(Double.nan, forKey: VoiceEndpointingConfiguration.bargeInEchoMarginKey)
        store.set("yes", forKey: VoiceEndpointingConfiguration.adaptiveNoiseFloorKey)
        store.set(2, forKey: VoiceEndpointingConfiguration.adaptiveNoiseFloorKey)
        #expect(VoiceEndpointingConfiguration.load(from: store) == .default)
    }

    @Test func marginZeroIsAcceptedToTurnTheReferenceOff() {
        let store = defaults()
        store.set(0, forKey: VoiceEndpointingConfiguration.bargeInEchoMarginKey)
        #expect(VoiceEndpointingConfiguration.load(from: store).bargeInEchoMargin == 0)
    }

    @Test func adaptiveFloorCanBeTurnedOnAndOff() {
        let store = defaults()
        store.set(false, forKey: VoiceEndpointingConfiguration.adaptiveNoiseFloorKey)
        #expect(VoiceEndpointingConfiguration.load(from: store).adaptiveNoiseFloorEnabled == false)
        store.set(true, forKey: VoiceEndpointingConfiguration.adaptiveNoiseFloorKey)
        #expect(VoiceEndpointingConfiguration.load(from: store).adaptiveNoiseFloorEnabled)
        store.set(0, forKey: VoiceEndpointingConfiguration.adaptiveNoiseFloorKey)
        #expect(VoiceEndpointingConfiguration.load(from: store).adaptiveNoiseFloorEnabled == false)
        store.set(1, forKey: VoiceEndpointingConfiguration.adaptiveNoiseFloorKey)
        #expect(VoiceEndpointingConfiguration.load(from: store).adaptiveNoiseFloorEnabled)
    }
}
