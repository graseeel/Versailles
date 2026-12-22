import AVFoundation
import Foundation
import os
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesPlatform

// The voice-processing fallback: with the lid open, the engine with voice processing failed
// to start with -10875 on every press. The start now tries the plain engine once, and only if that fails too does
// the microphone fail. A fake engine driver stands in for the hardware: no microphone, no permission prompt, no
// voice processing unit.

/// Records which kind of engine each start tried, and fails the kinds it is told to.
private final class FakeEngineDriver: Sendable {
    struct Behaviour: Sendable {
        var voiceProcessingStarts = true
        var plainStarts = true
        var voiceProcessingEnables = true
    }

    private let state: OSAllocatedUnfairLock<(behaviour: Behaviour, starts: [Bool], enables: Int)>
    /// Weak, so the tests see when the input lets an engine go.
    nonisolated(unsafe) private weak var lastEngine: AVAudioEngine?
    nonisolated(unsafe) private weak var lastVoiceProcessingEngine: AVAudioEngine?
    private let lastLock = NSLock()

    init(_ behaviour: Behaviour) {
        state = OSAllocatedUnfairLock(initialState: (behaviour, [], 0))
    }

    /// The engine started last.
    var engine: AVAudioEngine? {
        lastLock.lock(); defer { lastLock.unlock() }
        return lastEngine
    }

    /// The engine that last turned voice processing on, while it exists.
    var voiceProcessingEngine: AVAudioEngine? {
        lastLock.lock(); defer { lastLock.unlock() }
        return lastVoiceProcessingEngine
    }

    func update(_ change: @Sendable (inout Behaviour) -> Void) {
        state.withLock { change(&$0.behaviour) }
    }

    /// The voice processing of every engine start tried, in order.
    var starts: [Bool] { state.withLock { $0.starts } }
    var enables: Int { state.withLock { $0.enables } }

    var driver: EngineAudioInput.EngineDriver {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        return EngineAudioInput.EngineDriver(
            enableVoiceProcessing: { [self] node in
                lastLock.lock(); lastVoiceProcessingEngine = node.engine; lastLock.unlock()
                let ok: Bool = state.withLock { state in
                    state.enables += 1
                    return state.behaviour.voiceProcessingEnables
                }
                if !ok { throw NSError(domain: NSOSStatusErrorDomain, code: -10875) }
            },
            inputFormat: { _ in format },
            installTap: { _, _, _ in },
            removeTap: { _ in },
            start: { [self] engine, voiceProcessing in
                lastLock.lock(); lastEngine = engine; lastLock.unlock()
                let ok: Bool = state.withLock { state in
                    state.starts.append(voiceProcessing)
                    return voiceProcessing ? state.behaviour.voiceProcessingStarts : state.behaviour.plainStarts
                }
                if !ok { throw NSError(domain: "com.apple.coreaudio.avfaudio", code: -10875) }
            }
        )
    }
}

private let authorized = EngineAudioInput.PermissionProbe(
    authorizationStatus: { .authorized },
    requestAccess: { $0(true) }
)

private let withVoiceProcessing = AudioInputConfiguration(
    format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
    voiceProcessing: true
)

@Suite struct EngineAudioInputFallbackTests {
    private func makeInput(_ fake: FakeEngineDriver) -> EngineAudioInput {
        EngineAudioInput(permissionProbe: authorized, sharesReplies: false, driver: fake.driver)
    }

    @Test func anEngineThatDoesNotStartWithVoiceProcessingListensWithoutIt() async throws {
        let fake = FakeEngineDriver(.init(voiceProcessingStarts: false))
        let input = makeInput(fake)
        _ = try await input.start(withVoiceProcessing)
        #expect(fake.starts == [true, false])
        await input.stop()
    }

    @Test func aKeptEngineThatFailsGetsTheNewEngineThenThePlainOne() async throws {
        let fake = FakeEngineDriver(.init(voiceProcessingStarts: false))
        let input = makeInput(fake)
        await input.prepare(voiceProcessing: true)
        _ = try await input.start(withVoiceProcessing)
        // The kept engine, one new engine with voice processing, then the plain one.
        #expect(fake.starts == [true, true, false])
        await input.stop()
    }

    @Test func voiceProcessingThatCannotBeTurnedOnFallsBackToo() async throws {
        let fake = FakeEngineDriver(.init(voiceProcessingEnables: false))
        let input = makeInput(fake)
        _ = try await input.start(withVoiceProcessing)
        #expect(fake.starts == [false])
        await input.stop()
    }

    @Test func theNextPressSkipsVoiceProcessingAfterAFallback() async throws {
        let fake = FakeEngineDriver(.init(voiceProcessingStarts: false))
        let input = makeInput(fake)
        _ = try await input.start(withVoiceProcessing)
        await input.stop()
        let enablesBefore = fake.enables
        _ = try await input.start(withVoiceProcessing)
        await input.stop()
        // The second press reuses the plain engine kept by the first: no second of voice processing, no failure.
        #expect(fake.starts.dropFirst(2).allSatisfy { !$0 })
        #expect(fake.enables == enablesBefore)
    }

    @Test func whenBothFailTheMicrophoneFailsWithBothStatuses() async {
        let fake = FakeEngineDriver(.init(voiceProcessingStarts: false, plainStarts: false))
        let input = makeInput(fake)
        do {
            _ = try await input.start(withVoiceProcessing)
            Issue.record("start should fail when the plain engine fails too")
        } catch let error as VersaillesError {
            guard case .providerUnavailable(let message) = error else {
                Issue.record("unexpected error \(error)")
                return
            }
            #expect(message.contains("-10875, then -10875"))
        } catch {
            Issue.record("unexpected error \(error)")
        }
        // Exactly one try without voice processing.
        #expect(fake.starts == [true, false])
        // The slot is free again: the next press reaches the engine.
        _ = try? await input.start(withVoiceProcessing)
        #expect(fake.starts.count > 2)
        await input.stop()
    }

    @Test func aConfigurationChangeAfterTheFallbackStillSkipsVoiceProcessing() async throws {
        let fake = FakeEngineDriver(.init(voiceProcessingStarts: false))
        let input = makeInput(fake)
        _ = try await input.start(withVoiceProcessing)
        let engine = try #require(fake.engine)
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
        await input.stop()
        _ = try await input.start(withVoiceProcessing)
        await input.stop()
        // The change that releasing the failed engine causes must not bring back a second of voice processing.
        #expect(fake.starts.dropFirst(2).allSatisfy { !$0 })
    }

    @Test func aConfigurationChangeWhileListeningRestartsTheEngineOnTheSameStream() async throws {
        let fake = FakeEngineDriver(.init(voiceProcessingStarts: false))
        let input = makeInput(fake)
        let stream = try await input.start(withVoiceProcessing)
        let first = try #require(fake.engine)
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first)
        try await waitUntil { fake.starts.count == 3 }
        // A new plain engine, same kind as the one that changed.
        #expect(fake.starts == [true, false, false])
        #expect(fake.engine !== first)
        // The stream is still open: stop ends it without an error.
        await input.stop()
        var iterator = stream.makeAsyncIterator()
        await #expect(throws: Never.self) { _ = try await iterator.next() }
    }

    @Test func aSecondConfigurationChangeEndsTheCaptureWithAnError() async throws {
        let fake = FakeEngineDriver(.init())
        let input = makeInput(fake)
        let stream = try await input.start(withVoiceProcessing)
        let first = try #require(fake.engine)
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first)
        try await waitUntil { fake.starts.count == 2 }
        #expect(fake.starts == [true, true])
        let second = try #require(fake.engine)
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: second)
        var iterator = stream.makeAsyncIterator()
        await #expect(throws: VersaillesError.self) { _ = try await iterator.next() }
        await input.stop()
    }

    @Test func aRestartThatCannotStartEndsTheCaptureWithAnError() async throws {
        let fake = FakeEngineDriver(.init(voiceProcessingStarts: false))
        let input = makeInput(fake)
        let stream = try await input.start(withVoiceProcessing)
        let first = try #require(fake.engine)
        fake.update { $0.plainStarts = false }
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first)
        var iterator = stream.makeAsyncIterator()
        await #expect(throws: VersaillesError.self) { _ = try await iterator.next() }
        await input.stop()
        // The slot is free: the next press reaches the engine again.
        fake.update { $0.plainStarts = true }
        _ = try await input.start(withVoiceProcessing)
        await input.stop()
    }

    // "Reduzir ruído" changed in Ajustes. While an engine with voice processing exists, the other apps get a much
    // quieter microphone, so turning it off has to let that engine go.

    @Test func turningNoiseReductionOffLetsTheKeptEngineGoAtOnce() async throws {
        let fake = FakeEngineDriver(.init())
        let input = makeInput(fake)
        await input.prepare(voiceProcessing: true)
        #expect(autoreleasepool { fake.voiceProcessingEngine != nil })
        await input.prepare(voiceProcessing: false)
        #expect(autoreleasepool { fake.voiceProcessingEngine == nil })
        // The next press runs the plain engine.
        _ = try await input.start(AudioInputConfiguration(format: nil, voiceProcessing: false))
        #expect(fake.starts == [false])
        #expect(fake.enables == 1)
        await input.stop()
    }

    @Test func turningNoiseReductionOffWhileListeningLetsTheEngineGoWhenListeningEnds() async throws {
        let fake = FakeEngineDriver(.init())
        let input = makeInput(fake)
        _ = try await input.start(withVoiceProcessing)
        await input.prepare(voiceProcessing: false)
        #expect(autoreleasepool { fake.voiceProcessingEngine != nil }, "the capture goes on")
        await input.stop()
        try await waitUntil { autoreleasepool { fake.voiceProcessingEngine == nil } }
    }

    @Test func turningNoiseReductionOnPreparesItForTheNextPress() async throws {
        let fake = FakeEngineDriver(.init())
        let input = makeInput(fake)
        await input.prepare(voiceProcessing: false)
        await input.prepare(voiceProcessing: true)
        #expect(fake.enables == 1)
        _ = try await input.start(withVoiceProcessing)
        #expect(fake.starts == [true])
        #expect(fake.enables == 1, "the press reuses the engine already prepared")
        await input.stop()
        #expect(autoreleasepool { fake.voiceProcessingEngine != nil }, "kept for the next press")
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        await pollWhile { !condition() }
        #expect(condition())
    }

    @Test func repliesStayOnTheirOwnEngineByDefault() {
        #expect(EngineAudioInput.repliesThroughCaptureEngineByDefault == false)
    }

    @Test func theReplyMixerTakesTheVoiceInputFormat() throws {
        let layout = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 9))
        let nine = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false, channelLayout: layout)
        #expect(EngineAudioInput.replyMixerFormat(voiceInput: nine) == nine)
        let none = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        #expect(EngineAudioInput.replyMixerFormat(voiceInput: none) == none)
    }

    @Test func withRepliesSharedTheOutputNodeGetsTheVoiceInputFormat() async throws {
        let fake = FakeEngineDriver(.init())
        let input = EngineAudioInput(permissionProbe: authorized, sharesReplies: true, driver: fake.driver)
        _ = try await input.start(withVoiceProcessing)
        let engine = try #require(fake.engine)
        let output = engine.outputNode.inputFormat(forBus: 0)
        // The fake voice input: 48 kHz mono.
        #expect(output.sampleRate == 48_000)
        #expect(output.channelCount == 1)
        await input.stop()
    }

    @Test func aStartWithoutVoiceProcessingNeverTriesIt() async throws {
        let fake = FakeEngineDriver(.init(voiceProcessingStarts: false))
        let input = makeInput(fake)
        _ = try await input.start(AudioInputConfiguration(format: nil, voiceProcessing: false))
        #expect(fake.starts == [false])
        #expect(fake.enables == 0)
        await input.stop()
    }
}
