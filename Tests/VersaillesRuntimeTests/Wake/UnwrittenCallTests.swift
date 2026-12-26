import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

private let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
private let step: UInt64 = 20_000_000

/// The microphone of the name, whose sound also goes to the line that the next one starts from.
private final class TailedAudio: WakeAudioSource, @unchecked Sendable {
    let tail: MicrophoneTail
    private let output = Box<WatchedStream<WakeAudioFrame>?>(nil)
    private let place = Box(UInt64(50))

    init(_ tail: MicrophoneTail) { self.tail = tail }

    var now: UInt64 { place.value * step }

    func startWakeListening() async throws -> AsyncStream<WakeAudioFrame> {
        let output = WatchedStream<WakeAudioFrame>()
        self.output.value = output
        return AsyncStream(unfolding: { await output.next() })
    }
    func stopWakeListening() async {}
    func yieldWakeMicrophone() {}

    static func chunk(_ level: Float, endingAt moment: UInt64) -> AudioChunk {
        let sample = Int16(level * 32_767)
        return AudioChunk(format: format, data: [Int16](repeating: sample, count: 320).withUnsafeBytes { Data($0) }, hostTimeNanos: moment)
    }

    /// `seconds` of sound; `isHeard`: the listening for the name still reads it.
    func hear(_ seconds: Double, _ level: Float) {
        for _ in 0..<Int((seconds / 0.02).rounded()) {
            place.update { $0 += 1 }
            for heard in tail.take(Self.chunk(level, endingAt: now), level: level, from: .wake, keeps: true) {
                output.value?.give(WakeAudioFrame(chunk: heard.chunk, level: level))
            }
        }
    }

    func allTaken() async { await output.value?.allTaken() }
}

private func eventually(_ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + SignalWait.limit
    while ContinuousClock.now < deadline, !Task.isCancelled {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return await condition()
}

@Suite("Wake: only the name was written of the call")
struct UnwrittenCallTests {
    private static let quiet: Float = 0.002, voice: Float = 0.1
    private let tail = MicrophoneTail(now: { 0 })
    private let recognizer = FakeWakeRecognizer(), handler = FakeWakeHandler()
    private let audio: TailedAudio

    init() {
        tail.keep(true)
        audio = TailedAudio(tail)
    }

    private func listening() async -> WakeListener {
        let listener = WakeListener(
            settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: false, preferredLanguages: ["pt-BR"]),
            audio: audio, recognizer: recognizer, handler: handler, locale: "pt-BR",
            configuration: WakeListenerConfiguration(tickInterval: nil), clock: AudioClock(audio), tail: tail,
            handingOver: { _ in {} })
        await listener.start()
        await listener.settle()
        return listener
    }

    /// The time the gate goes by is the one of the sound.
    private final class AudioClock: WakeClock, @unchecked Sendable {
        private let audio: TailedAudio, zero = ContinuousClock.now
        init(_ audio: TailedAudio) { self.audio = audio }
        var now: ContinuousClock.Instant { zero + .nanoseconds(Int64(audio.now)) }
        func sleep(for duration: Duration) async throws { try await Task.sleep(for: .seconds(3_600)) }
    }

    /// Hears `sounds` (seconds, level) a frame at a time, so each is read when it is heard.
    private func hear(_ sounds: [(Double, Float)]) async {
        for (seconds, level) in sounds {
            for _ in 0..<Int((seconds / 0.02).rounded()) {
                audio.hear(0.02, level)
                await audio.allTaken()
            }
        }
    }

    /// "Versailles" as said: two syllables with less than 80 ms between them.
    private static let name: [(Double, Float)] = [(0.22, voice), (0.06, quiet), (0.34, voice)]
    private static let after: [(Double, Float)] = [(0.8, quiet)]
    /// The call is over after half a second of that.
    private static let sinceTheEnd: UInt64 = 320_000_000

    /// The call, up to what the app gets of it. The recognizer gives its one word all it heard.
    private func call(_ sounds: [(Double, Float)], written: String, partial: String? = nil, _ listener: WakeListener) async throws -> WakeActivation {
        await hear([(0.6, Self.quiet)] + sounds + Self.after)
        #expect(await eventually { recognizer.sessions.value.last?.finished.value == true })
        let session = try #require(recognizer.sessions.value.last)
        let times = [audio.now - 2_000_000_000, audio.now]
        if let partial { session.say(partial, isFinal: false, wordTimes: Array(repeating: 7, count: 5)) }
        session.say(written, isFinal: true, wordTimes: times)
        #expect(await eventually { !handler.activations.value.isEmpty })
        return try #require(handler.activations.value.last)
    }

    /// What the microphone of the request gives first, once it opens now.
    private func requestHears() -> [MicrophoneTail.Heard] {
        tail.opening(.request)
        return tail.take(TailedAudio.chunk(Self.quiet, endingAt: audio.now + step), level: 0, from: .request, keeps: false)
    }

    @Test func theRestOfTheSentenceIsHeardByWhoWritesTheRequest() async throws {
        let listener = await listening()
        let nameAt = audio.now + 600_000_000
        let call = try await call(Self.name + [(0.18, Self.quiet), (1.5, Self.voice)], written: "Versalhes.", listener)
        #expect(call.request == nil)
        #expect(call.isUnfinished)
        #expect(tail.offersACall)
        tail.hearTheCallAgain()
        let heard = requestHears()
        let first = try #require(heard.first)
        #expect(first.start <= nameAt && first.start >= nameAt - 400_000_000, "from just before the name")
        #expect(zip(heard, heard.dropFirst()).allSatisfy { $0.end == $1.start }, "none lost, none twice")
        await listener.shutdown()
    }

    /// Said over music, nothing says where the name ends.
    @Test func withNoPauseItIsHeardAgainToo() async throws {
        let listener = await listening()
        let call = try await call([(2, Self.voice)], written: "Versalhes.", listener)
        #expect(call.isUnfinished)
        #expect(tail.offersACall)
        await listener.shutdown()
    }

    @Test("only the name, and nothing that is a voice after it", arguments: [
        ("Versalhes.", []), ("Versalhes.", [(0.3, quiet), (0.06, voice)]),
        ("Versalhes.", [(0.2, quiet), (0.1, voice), (0.1, quiet), (0.1, voice), (0.1, quiet), (0.1, voice)]),
    ] as [(String, [(Double, Float)])])
    func onlyTheName(written: String, after: [(Double, Float)]) async throws {
        let listener = await listening()
        let call = try await call(Self.name + after, written: written, listener)
        #expect(call.request == nil)
        #expect(!call.isUnfinished)
        tail.hearTheCallAgain()
        #expect(try #require(requestHears().first).start >= audio.now - Self.sinceTheEnd, "nothing of the call comes back")
        await listener.shutdown()
    }

    @Test func theNameTwiceAndThenTheRequest() async throws {
        let listener = await listening()
        let call = try await call(Self.name + [(0.2, Self.quiet)] + Self.name + [(0.18, Self.quiet), (0.5, Self.voice)],
                                  written: "Versailles, Versailles.", listener)
        #expect(call.isUnfinished)
        await listener.shutdown()
    }

    @Test func aRequestThatCameWithTheNameIsAsAlways() async throws {
        let listener = await listening()
        let call = try await call(Self.name + [(0.18, Self.quiet), (1, Self.voice)], written: "Versailles, abre o Mail.", listener)
        #expect(call.request == "abre o Mail.")
        #expect(!call.isUnfinished)
        #expect(!tail.offersACall)
        await listener.shutdown()
    }

    /// A shortcut pressed meanwhile opens its own microphone, and nobody asked it to hear the call.
    @Test func anotherRequestInTheMiddleHearsNothingOfTheCall() async throws {
        let listener = await listening()
        let call = try await call(Self.name + [(0.18, Self.quiet), (1.5, Self.voice)], written: "Versalhes.", listener)
        #expect(call.isUnfinished)
        #expect(try #require(requestHears().first).start >= audio.now - Self.sinceTheEnd)
        await listener.shutdown()
    }

    /// Esc, an app that could not open, or a request typed instead: the listening for the name does not take the call for a new one.
    @Test(arguments: [false, true]) func aCallGivenUpBeforeItsMicrophoneIsNotHeardAgain(isTyped: Bool) async throws {
        let listener = await listening()
        _ = try await call(Self.name + [(0.18, Self.quiet), (1.5, Self.voice)], written: "Versalhes.", listener)
        tail.hearTheCallAgain()
        if isTyped { await listener.requestIsTyped() } else { await listener.requestDismissed() }
        tail.opening(.wake)
        // The first sound of the microphone brings all that is still to be heard.
        let next = tail.take(TailedAudio.chunk(Self.quiet, endingAt: audio.now + step), level: 0, from: .wake, keeps: true)
        #expect(try #require(next.first).start >= audio.now - Self.sinceTheEnd)
        await listener.shutdown()
    }

    /// The final text may take most of a second, and the request's microphone as much: longer than the line keeps.
    @Test func aLongRequestDoesNotLoseItsStart() async throws {
        let listener = await listening()
        let nameAt = audio.now + 600_000_000
        await hear([(0.6, Self.quiet)] + Self.name + [(0.18, Self.quiet), (2.2, Self.voice)] + Self.after)
        #expect(await eventually { recognizer.sessions.value.last?.finished.value == true })
        await hear([(0.8, Self.quiet)])
        recognizer.sessions.value.last?.say("Versalhes.", isFinal: true)
        #expect(await eventually { !handler.activations.value.isEmpty })
        #expect(handler.activations.value.last?.isUnfinished == true)
        tail.hearTheCallAgain()
        audio.hear(0.8, Self.quiet)
        #expect(try #require(requestHears().first).start <= nameAt)
        await listener.shutdown()
    }

    @Test("a final that is the start of what was written before it", arguments: [
        ("Versailles, abre o Safari", "Versailles, abre", "abre o Safari"),
        ("Versailles abre o Safari", "Versailles.", "abre o Safari"),
        ("Versailles, abre o Safári", "Versailles, abra o Mail", "abra o Mail"),
        ("Versailles, abre o", "Versailles, abre o Mail", "abre o Mail"),
    ])
    func aShorterFinal(partial: String, final: String, request: String) async throws {
        let listener = await listening()
        let call = try await call(Self.name + [(0.18, Self.quiet), (1, Self.voice)], written: final, partial: partial, listener)
        #expect(call.request == request)
        #expect(!call.isUnfinished)
        #expect((call.wordTimes == Array(repeating: 7, count: 5)) == partial.contains(request), "the times are of the same words")
        await listener.shutdown()
    }

    @Test("what the recognizer took back is not done, nor an end it did not keep that nobody may do in doubt", arguments: [
        (["Versailles, abre o Safari e fecha a aba", "Versailles, abre o Safari"], "Versailles, abre o Safari.", "abre o Safari"),
        (["Versailles, abre o Safari e lê a página", "Versailles, abre o Safari"], "Versailles, abre o Safari.", "abre o Safari"),
        (["Versailles, pausa o vídeo e apaga tudo"], "Versailles, pausa o vídeo.", "pausa o vídeo"),
        (["Versailles, abre o Mail e envia"], "Versailles, abre o Mail.", "abre o Mail"),
        (["Versailles, abre o Safari e lê a página"], "Versailles, abre o Safari.", "abre o Safari e lê a página"),
    ])
    func whatWasTakenBack(partials: [String], final: String, request: String) async throws {
        let listener = await listening()
        await hear([(0.6, Self.quiet)] + Self.name + [(0.18, Self.quiet), (1, Self.voice)] + Self.after)
        #expect(await eventually { recognizer.sessions.value.last?.finished.value == true })
        let session = try #require(recognizer.sessions.value.last)
        for partial in partials { session.say(partial, isFinal: false) }
        session.say(final, isFinal: true)
        #expect(await eventually { !handler.activations.value.isEmpty })
        #expect(handler.activations.value.last?.request?.trimmingCharacters(in: .punctuationCharacters) == request)
        await listener.shutdown()
    }
}
