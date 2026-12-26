import Foundation
import Testing
import VersaillesCore
import VersaillesTestSupport
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

/// Records each transcription. Call `n` takes `delays[n]` (none past the list): on `clock` when given, which only
/// advances virtual time, or else in real time, cancellable, for a partial that must still be running when the
/// final comes.
private actor CountingTranscriber: ParakeetTranscribing {
    private(set) var calls: [Int] = []
    let delays: [Duration]
    let clock: RecordingClock?
    init(delays: [Duration] = [], clock: RecordingClock? = nil) {
        self.delays = delays
        self.clock = clock
    }
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        let delay = calls.count < delays.count ? delays[calls.count] : .zero
        calls.append(samples.count)
        if delay > .zero {
            if let clock { try await clock.sleep(for: delay) } else { try? await Task.sleep(for: delay) }
        }
        return ("texto de \(samples.count) amostras", 0.9)
    }
}

@Suite("Parakeet live partials")
struct ParakeetPartialTests {
    private let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

    /// 100 ms of a 220 Hz tone (speech-loud) or of silence.
    private func chunk(loud: Bool) -> AudioChunk {
        var data = Data(capacity: 3_200)
        for index in 0..<1_600 {
            let value = loud ? Int16(9_000 * sin(Double(index) * 2 * .pi * 220 / 16_000)) : 0
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        return AudioChunk(format: format, data: data, hostTimeNanos: 0)
    }

    /// 500 ms of a quiet room, so that the voice after it stands out from something.
    private func room(to session: ParakeetSpeechSession) async throws {
        var data = Data(capacity: 3_200)
        for index in 0..<1_600 {
            withUnsafeBytes(of: Int16(30 * sin(Double(index) * 2 * .pi * 220 / 16_000)).littleEndian) { data.append(contentsOf: $0) }
        }
        for _ in 0..<5 { try await session.append(AudioChunk(format: format, data: data, hostTimeNanos: 0)) }
    }

    private func session(_ transcriber: CountingTranscriber, clock: RecordingClock = RecordingClock()) -> ParakeetSpeechSession {
        ParakeetSpeechSession(locale: "pt-BR", format: format, providerID: "parakeet-local",
                              inference: transcriber, partials: .standard, clock: clock)
    }

    private func append(_ count: Int, loud: Bool = true, to session: ParakeetSpeechSession) async throws {
        for _ in 0..<count { try await session.append(chunk(loud: loud)) }
    }

    private func collect(_ session: ParakeetSpeechSession) -> Task<[Transcript], Error> {
        Task { var all: [Transcript] = []; for try await item in session.transcripts { all.append(item) }; return all }
    }

    private func waitForCalls(_ count: Int, _ transcriber: CountingTranscriber) async {
        await pollWhile(every: .milliseconds(5)) { await transcriber.calls.count < count }
    }

    /// Each wait is for the partial itself, published once its transcription ended: only then is the session free
    /// to start the next one. Waiting for the call to start raced the end of that transcription.
    @Test(.timeLimit(.minutes(5))) func speechGetsAPartialEverySecondAndTheFinalStillCoversEverything() async throws {
        let transcriber = CountingTranscriber()
        let session = session(transcriber)
        var published = session.transcripts.makeAsyncIterator()
        var all: [Transcript] = []
        try await room(to: session)
        try await append(5, to: session)
        all.append(try #require(try await published.next()))
        try await append(10, to: session)
        all.append(try #require(try await published.next()))
        try await append(5, to: session)
        try await session.finishInput()
        all.append(try #require(try await published.next()))
        await session.cancel()
        #expect(all.map(\.isFinal) == [false, false, true])
        #expect(all.map(\.text) == ["texto de 16000 amostras", "texto de 32000 amostras", "texto de 40000 amostras"])
        #expect(Set(all.map(\.id)).count == 1, "partials and final belong to one utterance")
        #expect(await transcriber.calls == [16_000, 32_000, 40_000])
    }

    @Test(.timeLimit(.minutes(5))) func silenceCostsNoTranscription() async throws {
        let transcriber = CountingTranscriber()
        let session = session(transcriber)
        let collected = collect(session)
        for _ in 0..<30 { try await session.append(chunk(loud: false)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await transcriber.calls.isEmpty)
        try await session.finishInput()
        await session.cancel()
        #expect(try await collected.value.map(\.isFinal) == [true])
    }

    /// The first partial takes 0.5 s on the session's clock, exactly: the next one waits for 1.5 s of new audio.
    /// The clock is virtual, so a loaded machine can neither stretch the measure (CI, 21/12/2026: past 0.8 s the
    /// interval outgrew all the audio the test sends, and the second partial never came) nor shrink it.
    @Test(.timeLimit(.minutes(5))) func aSlowMachineStretchesTheIntervalBetweenPartials() async throws {
        let clock = RecordingClock()
        let transcriber = CountingTranscriber(delays: [.milliseconds(500)], clock: clock)
        let session = session(transcriber, clock: clock)
        var published = session.transcripts.makeAsyncIterator()
        try await room(to: session)
        try await append(5, to: session)
        _ = try #require(try await published.next())  // the first partial ended; the interval is set
        #expect(clock.sleeps == [.milliseconds(500)])
        try await append(14, to: session)  // 1.4 s of new audio: short of 1.5 s
        for _ in 0..<50 { await Task.yield() }
        #expect(await transcriber.calls.count == 1)
        try await append(10, to: session)  // the 15th chunk of new audio makes 1.5 s: the next partial is due
        _ = try #require(try await published.next())
        #expect(await transcriber.calls == [16_000, 40_000], "the second starts at 1.5 s of new audio, not before")
        await session.cancel()
    }

    @Test(.timeLimit(.minutes(5))) func aPartialStillRunningAtTheReleaseIsNeverPublished() async throws {
        // The partial runs until the final cancels it (an hour otherwise): never finished before the release.
        let transcriber = CountingTranscriber(delays: [.seconds(3_600)])
        let session = session(transcriber)
        let collected = collect(session)
        try await append(10, to: session)
        await waitForCalls(1, transcriber)
        try await session.finishInput()  // the partial is in flight
        await session.cancel()
        let all = try await collected.value
        #expect(all.map(\.isFinal) == [true])
    }

    @Test func withoutThePolicyNothingChanges() async throws {
        let transcriber = CountingTranscriber()
        let session = ParakeetSpeechSession(locale: "pt-BR", format: format, providerID: "parakeet-local", inference: transcriber)
        for _ in 0..<25 { try await session.append(chunk(loud: true)) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(await transcriber.calls.isEmpty)
        await session.cancel()
    }

    /// A reader that keeps no windows gets what it always got: all the audio each time, and nothing past the partials.
    @Test(.timeLimit(.minutes(5))) func aReaderThatKeepsNothingIsGivenTheWholeAudioAndNothingAhead() async throws {
        let transcriber = CountingTranscriber()
        let session = session(transcriber)
        var published = session.transcripts.makeAsyncIterator()
        // A whole second in each append, so that each one starts one partial at most.
        let second = AudioChunk(format: format, data: Data((0..<10).flatMap { _ in chunk(loud: true).data }), hostTimeNanos: 0)
        for count in 1...30 {
            try await session.append(second)
            #expect(try await published.next()?.text == "texto de \(count * 16_000) amostras")
        }
        for _ in 31...45 {
            try await session.append(second)
            for _ in 0..<50 { await Task.yield() }
        }
        #expect(await transcriber.calls == (1...30).map { $0 * 16_000 })
        try await session.finishInput()
        #expect(try await published.next()?.isFinal == true)
        #expect(await transcriber.calls.dropFirst(30) == [45 * 16_000])
        await session.cancel()
    }
}
