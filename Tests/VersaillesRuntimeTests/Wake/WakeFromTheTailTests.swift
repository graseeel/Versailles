import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

private let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

/// A microphone that opens with what the one before it heard.
private final class JoinedAudio: WakeAudioSource, @unchecked Sendable {
    let log = Box<[String]>([])
    private let output = Box<AsyncStream<WakeAudioFrame>.Continuation?>(nil)

    func startWakeListening() async throws -> AsyncStream<WakeAudioFrame> {
        log.update { $0.append("start") }
        let (stream, output) = AsyncStream<WakeAudioFrame>.makeStream()
        self.output.value = output
        return stream
    }
    func stopWakeListening() async { log.update { $0.append("stop") } }
    func yieldWakeMicrophone() { log.update { $0.append("yield") } }

    /// 20 ms at a time, each with its place in the sound (`marks`) and how long ago it was.
    func hear(_ levels: [Float], from mark: Int, endingAgo: Int = 0, live: Bool = false) {
        for (index, level) in levels.enumerated() {
            let place = mark + index
            let chunk = AudioChunk(format: format, data: Data(repeating: UInt8(place % 256), count: 640),
                                   hostTimeNanos: UInt64(place + 1) * 20_000_000)
            let age = live ? 0 : (levels.count - 1 - index) * 20 + endingAgo
            output.value?.yield(WakeAudioFrame(chunk: chunk, level: level, age: .milliseconds(age)))
        }
    }
}

private func eventually(_ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + SignalWait.limit
    while ContinuousClock.now < deadline, !Task.isCancelled {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return await condition()
}

@Suite("Wake: the next request, said before its microphone opened")
struct WakeFromTheTailTests {
    private let audio = JoinedAudio()
    private let recognizer = FakeWakeRecognizer()
    private let handler = FakeWakeHandler()
    private let playing = Box<Bool?>(false)
    private let tail: MicrophoneTail
    private let quiet = [Float](repeating: 0.001, count: 20), voice = [Float](repeating: 0.2, count: 30)

    init() {
        tail = MicrophoneTail(now: { 0 }, soundPlaying: { [playing] in playing.value })
        tail.keep(true)
    }

    private static let atOnce: @Sendable () async -> Void = {}

    private func inTheWindow(_ language: String = "pt-BR", handingOver: Bool = false, gate: WakeVoiceGateConfiguration = .init()) async -> WakeListener {
        let listener = WakeListener(
            settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 60,
                                   preferredLanguages: [language]),
            audio: audio, recognizer: recognizer, handler: handler, locale: language,
            configuration: WakeListenerConfiguration(gate: gate, tickInterval: nil), clock: ManualWakeClock(),
            soundPlaying: { false }, tail: tail, handingOver: { _ in handingOver ? Self.atOnce : nil })
        await listener.start()
        await listener.requestStarted()
        await listener.requestFinished()
        await listener.settle()
        return listener
    }

    @Test("the whole sentence reaches the recognizer, in order", arguments: [("pt-BR", "Abre o YouTube."), ("en-US", "Open YouTube.")])
    func theWholeSentence(language: String, request: String) async throws {
        _ = tail.take(AudioChunk(format: format, data: Data(count: 640), hostTimeNanos: 20_000_000), level: 0, from: .request, keeps: true)
        #expect(await eventually { !tail.mayHaveSounded(since: 0) })
        let listener = await inTheWindow(language)
        audio.hear(quiet + voice + quiet + quiet, from: 0)
        #expect(await eventually { recognizer.sessions.value.first?.finished.value == true })
        let session = try #require(recognizer.sessions.value.first)
        let marks = session.appended.value.compactMap { $0.data.first.map(Int.init) }
        #expect(marks == Array(try #require(marks.first)..<(try #require(marks.first) + marks.count)), "none lost, none twice")
        #expect(try #require(marks.first) < 20, "from before the first word")
        session.say(request, isFinal: true)
        #expect(await eventually { !handler.activations.value.isEmpty })
        let call = try #require(handler.activations.value.first)
        #expect(call.request == request || call.request == String(request.dropLast()))
        #expect(call.soundWhileSaid == false)
        await listener.shutdown()
    }

    /// "…e depois abre o Mail" with nobody listening to "não": half a sentence is another one.
    @Test func theEndOfASentenceNobodyHeardIsLeftOut() async throws {
        let listener = await inTheWindow()
        audio.hear(voice, from: 0, endingAgo: 1_800)
        audio.hear(quiet + voice + quiet + quiet, from: 30)
        #expect(await eventually { recognizer.sessions.value.first?.finished.value == true })
        let marks = try #require(recognizer.sessions.value.first).appended.value.compactMap { $0.data.first.map(Int.init) }
        #expect(recognizer.sessions.value.count == 1)
        #expect(try #require(marks.first) >= 30)
        await listener.shutdown()
    }

    /// Only the last seconds are kept: a longer sentence is cut anywhere, also in the silence between two of its words.
    @Test func aSentenceCutBetweenTwoWordsIsLeftOutToo() async throws {
        let listener = await inTheWindow()
        audio.hear(Array(quiet.prefix(3)) + voice, from: 0, endingAgo: Int(MicrophoneTail.seconds * 1000) - 33 * 20)
        audio.hear(quiet + voice + quiet + quiet, from: 33)
        #expect(await eventually { recognizer.sessions.value.first?.finished.value == true })
        let marks = try #require(recognizer.sessions.value.first).appended.value.compactMap { $0.data.first.map(Int.init) }
        #expect(recognizer.sessions.value.count == 1)
        #expect(try #require(marks.first) >= 33)
        await listener.shutdown()
    }

    /// From the moment this microphone opened, all is heard, as always.
    @Test func whatIsSaidNowIsNeverLeftOut() async throws {
        let listener = await inTheWindow(gate: WakeVoiceGateConfiguration(minimumVoiceDuration: .zero))
        audio.hear(voice, from: 0, endingAgo: 20)
        audio.hear(voice, from: 30, live: true)
        #expect(await eventually { recognizer.sessions.value.first?.appended.value.count == 30 })
        #expect(recognizer.sessions.value.first?.appended.value.first?.data.first == 30)
        await listener.shutdown()
    }

    @Test("a sentence said over this Mac's sound says so", arguments: [true, nil] as [Bool?])
    func saidOverSound(reading: Bool?) async throws {
        playing.value = reading
        _ = tail.take(AudioChunk(format: format, data: Data(count: 640), hostTimeNanos: 20_000_000), level: 0, from: .request, keeps: true)
        let listener = await inTheWindow()
        audio.hear(quiet + voice + quiet + quiet, from: 0)
        #expect(await eventually { recognizer.sessions.value.first?.finished.value == true })
        recognizer.sessions.value.first?.say("Abre o YouTube.", isFinal: true)
        #expect(await eventually { !handler.activations.value.isEmpty })
        #expect(handler.activations.value.first?.soundWhileSaid == true)
        await listener.shutdown()
    }

    /// The words of a call are its own; what comes after them is for who listens next.
    @Test("the call that was heard does not come back", arguments: ["Versailles, abre o Mail.", "Versailles, open Mail."])
    func theCallIsNotHeardAgain(words: String) async throws {
        let listener = await inTheWindow(handingOver: true)
        audio.hear(quiet + voice + quiet + quiet, from: 0)
        #expect(await eventually { recognizer.sessions.value.first?.finished.value == true })
        let session = try #require(recognizer.sessions.value.first)
        let last = try #require(session.appended.value.last)
        session.say(words, isFinal: true)
        #expect(await eventually { !handler.activations.value.isEmpty })
        #expect(audio.log.value.contains("yield"), "its microphone waits for the next one")
        // All of the sound so far, and a little more.
        _ = tail.take(AudioChunk(format: format, data: Data(count: 90 * 640), hostTimeNanos: 90 * 20_000_000), level: 0.1, from: .request, keeps: true)
        tail.opening(.wake)
        let next = tail.take(AudioChunk(format: format, data: Data(count: 640), hostTimeNanos: 91 * 20_000_000), level: 0.1, from: .wake, keeps: true)
        #expect(try #require(next.first).start >= last.hostTimeNanos - 1_000)
        await listener.shutdown()
    }

    @Test func aRequestOverBeforeItsMicrophoneCameKeepsTheSameOne() async {
        let listener = await inTheWindow()
        audio.log.value = []
        let (waiting, release) = AsyncStream<Void>.makeStream()
        await listener.requestStarted(closingAfter: { for await _ in waiting {} })
        await listener.requestFinished()
        release.finish()
        await listener.settle()
        #expect(audio.log.value == ["yield", "start"], "never closed in between")
        await listener.shutdown()
        #expect(audio.log.value.last == "stop")
    }
}
