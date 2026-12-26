import Foundation
import Testing
import VersaillesCore
import VersaillesTestSupport
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

/// Answers with how much audio it was given. A call listed in `held` waits for `release`; one in `failing` throws.
private actor PauseTranscriber: ParakeetTranscribing {
    private(set) var calls: [Int] = []
    private(set) var cancelledCalls = 0
    /// Set as soon as a held call is cancelled, before it is released.
    let heldCallCancelled = Locked(false)
    private let held: Set<Int>
    private let failing: Set<Int>
    private let empty: Set<Int>
    private let cost: Duration
    private let clock: RecordingClock
    private var gates: [Int: CheckedContinuation<Void, Never>] = [:]
    private var running = 0
    private(set) var mostAtOnce = 0

    init(held: Set<Int> = [], failing: Set<Int> = [], empty: Set<Int> = [], cost: Duration = .zero,
         clock: RecordingClock = RecordingClock()) {
        self.held = held
        self.failing = failing
        self.empty = empty
        self.cost = cost
        self.clock = clock
    }

    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        let index = calls.count
        calls.append(samples.count)
        running += 1
        mostAtOnce = max(mostAtOnce, running)
        defer { running -= 1 }
        if cost > .zero { try await clock.sleep(for: cost) }
        if held.contains(index) {
            await withTaskCancellationHandler {
                await withCheckedContinuation { gates[index] = $0 }
            } onCancel: { [heldCallCancelled] in heldCallCancelled.value = true }
        }
        if Task.isCancelled { cancelledCalls += 1; throw CancellationError() }
        if failing.contains(index) { throw VersaillesError.providerUnavailable("test") }
        return (empty.contains(index) ? "" : "texto de \(samples.count / 1_600)", 0.9)
    }

    func isHeld(_ index: Int) -> Bool { gates[index] != nil }
    func release(_ index: Int) { gates.removeValue(forKey: index)?.resume() }
}

/// Hears the same words from the first reading on, as when the person stopped and the music did not.
private actor FixedTranscriber: ParakeetTranscribing {
    let text: String
    private(set) var calls = 0
    init(text: String) { self.text = text }
    /// The confidence is how much audio it was given, so a partial says which reading it came from.
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        calls += 1
        return (text, Double(samples.count))
    }
}

/// Alive until the audio that carried it has no reading on the way: a `Task {}` takes the task-local values of whoever
/// makes it and lets them go when it ends, so the session's reading holds this, and so does one it starts right after.
private final class Unread: Sendable {
    @TaskLocal static var audio: Unread?
    private let over: Locked<Bool>
    init(_ over: Locked<Bool>) { self.over = over }
    deinit { over.value = true }
}

@Suite("Parakeet pause partials", .timeLimit(.minutes(5)))
struct ParakeetPauseTests {
    private static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmFloat32)

    /// A room, a fan or music behind a voice: the levels (RMS) of both. The voice is a tone, the background noise.
    private struct Sound {
        var voice: Float = 0.1
        var background: Float = 0.001
        private var state: UInt64 = 88_172_645_463_325_252

        init(voice: Float = 0.1, background: Float = 0.001) {
            self.voice = voice
            self.background = background
        }

        /// 100 ms with the voice at `level` (nil: only the background).
        mutating func chunk(_ level: Float?) -> AudioChunk {
            var samples: [Float] = []
            samples.reserveCapacity(1_600)
            for index in 0..<1_600 {
                state ^= state << 13
                state ^= state >> 7
                state ^= state << 17
                let noise = (Float(state % 2_001) / 1_000 - 1) * background * 3.0.squareRoot().asFloat
                let tone = (level ?? 0) * 2.0.squareRoot().asFloat * sin(Float(index) * 2 * .pi * 220 / 16_000)
                samples.append(noise + tone)
            }
            return AudioChunk(format: ParakeetPauseTests.format, data: samples.withUnsafeBytes { Data($0) }, hostTimeNanos: 0)
        }
    }

    private func session(_ transcriber: PauseTranscriber, clock: RecordingClock = RecordingClock()) -> ParakeetSpeechSession {
        ParakeetSpeechSession(locale: "pt-BR", format: Self.format, providerID: "parakeet-local",
                              inference: transcriber, partials: .standard, clock: clock)
    }

    private func speak(_ chunks: Int, _ sound: inout Sound, level: Float? = nil, to session: ParakeetSpeechSession) async throws {
        for _ in 0..<chunks { try await session.append(sound.chunk(level ?? sound.voice)) }
    }

    private func pause(_ chunks: Int, _ sound: inout Sound, to session: ParakeetSpeechSession) async throws {
        for _ in 0..<chunks { try await session.append(sound.chunk(nil)) }
    }

    /// The request is over: closes the session and returns everything it published.
    private func finish(_ session: ParakeetSpeechSession) async throws -> [Transcript] {
        try await session.finishInput()
        await session.cancel()
        var all: [Transcript] = []
        for try await item in session.transcripts { all.append(item) }
        return all
    }

    /// Appends, and waits until whatever that audio had read is back in the session, published or not.
    private func hear(_ chunk: AudioChunk, in session: ParakeetSpeechSession) async throws {
        let over = Locked(false)
        try await Unread.$audio.withValue(Unread(over)) { try await session.append(chunk) }
        await pollWhile(every: .milliseconds(1)) { !over.value }
    }

    private func waitForCalls(_ count: Int, _ transcriber: PauseTranscriber) async {
        await pollWhile(every: .milliseconds(2)) { await transcriber.calls.count < count }
    }

    @Test func aPauseIsReadAtOnceAndMarkedAndTheFinalReadsEverything() async throws {
        let transcriber = PauseTranscriber(), session = session(transcriber)
        var sound = Sound()
        var published = session.transcripts.makeAsyncIterator()
        try await pause(1, &sound, to: session)
        try await speak(5, &sound, to: session)
        try await pause(2, &sound, to: session)
        let partial = try #require(try await published.next())
        #expect(partial.text == "texto de 8", "0.8 s of audio: well before the one-second rhythm")
        #expect(partial.endsSegment)
        #expect(!partial.isFinal)
        try await pause(20, &sound, to: session)
        try await session.finishInput()
        let final = try #require(try await published.next())
        #expect(final.isFinal)
        #expect(!final.endsSegment)
        #expect(final.text == "texto de 28", "the whole recording, the silence included: a low word may be in it")
        #expect(final.id == partial.id)
        #expect(await transcriber.calls.count == 2, "one per pause, none for the silence, one for the final")
        await session.cancel()
    }

    @Test func speechAfterThePauseIsTranscribedWholeAtTheEnd() async throws {
        let transcriber = PauseTranscriber(), session = session(transcriber)
        var sound = Sound()
        try await pause(1, &sound, to: session)
        try await speak(5, &sound, to: session)
        try await pause(3, &sound, to: session)
        await waitForCalls(1, transcriber)
        try await speak(2, &sound, to: session)
        let all = try await finish(session)
        #expect(all.last?.isFinal == true)
        #expect(all.last?.text == "texto de 11")
    }

    /// "abre as notas… não", the last word under the breath: far below the voice, still above the pause.
    @Test func aWordUnderTheBreathAfterThePauseIsNotLost() async throws {
        let transcriber = PauseTranscriber(), session = session(transcriber)
        var sound = Sound()
        try await pause(1, &sound, to: session)
        try await speak(5, &sound, to: session)
        try await pause(3, &sound, to: session)
        await waitForCalls(1, transcriber)
        try await speak(2, &sound, level: 0.003, to: session)
        #expect(try await finish(session).last?.text == "texto de 11")
    }

    @Test func theSameWordsGoOutWithoutTheMarkWhenThePersonGoesOn() async throws {
        let transcriber = PauseTranscriber(), session = session(transcriber)
        var sound = Sound()
        var published = session.transcripts.makeAsyncIterator()
        try await pause(1, &sound, to: session)
        try await speak(5, &sound, to: session)
        try await pause(2, &sound, to: session)
        let paused = try #require(try await published.next())
        try await speak(2, &sound, to: session)
        let resumed = try #require(try await published.next())
        #expect(paused.endsSegment)
        #expect(resumed.text == paused.text)
        #expect(!resumed.endsSegment)
        #expect(await transcriber.calls.count == 1)
        try await pause(2, &sound, to: session)
        let second = try #require(try await published.next())
        #expect(second.endsSegment, "the next pause is read and marked too")
        #expect(second.text == "texto de 12")
        await session.cancel()
    }

    @Test func aPauseDuringAPartialIsReadWhenItEndsNeverBesideIt() async throws {
        let transcriber = PauseTranscriber(held: [0]), session = session(transcriber)
        var sound = Sound()
        var published = session.transcripts.makeAsyncIterator()
        try await pause(1, &sound, to: session)
        try await speak(10, &sound, to: session)
        await pollWhile(every: .milliseconds(2)) { await !transcriber.isHeld(0) }
        try await pause(3, &sound, to: session)
        #expect(await transcriber.calls.count == 1)
        await transcriber.release(0)
        let first = try #require(try await published.next()), second = try #require(try await published.next())
        #expect(!first.endsSegment)
        #expect(second.endsSegment)
        #expect(second.text == "texto de 14")
        #expect(await transcriber.mostAtOnce == 1)
        await session.cancel()
    }

    /// A partial that took 0.3 s asks for 0.9 s of new audio before the next one, a pause included.
    @Test func aSlowMachineWaitsBeforeReadingTheNextPause() async throws {
        let clock = RecordingClock()
        let transcriber = PauseTranscriber(cost: .milliseconds(300), clock: clock), session = session(transcriber, clock: clock)
        var sound = Sound()
        var published = session.transcripts.makeAsyncIterator()
        try await pause(1, &sound, to: session)
        try await speak(3, &sound, to: session)
        try await pause(2, &sound, to: session)
        _ = try #require(try await published.next())
        try await speak(3, &sound, to: session)
        _ = try #require(try await published.next())  // the same words, unmarked
        try await pause(5, &sound, to: session)
        for _ in 0..<50 { await Task.yield() }
        #expect(await transcriber.calls.count == 1, "0.8 s of new audio")
        try await pause(1, &sound, to: session)
        #expect(try #require(try await published.next()).endsSegment)
        #expect(await transcriber.calls == [9_600, 24_000])
        await session.cancel()
    }

    @Test func aReleaseWhileThePauseIsBeingReadDropsThatReading() async throws {
        let transcriber = PauseTranscriber(held: [0]), session = session(transcriber)
        var sound = Sound()
        try await pause(1, &sound, to: session)
        try await speak(5, &sound, to: session)
        try await pause(2, &sound, to: session)
        await pollWhile(every: .milliseconds(2)) { await !transcriber.isHeld(0) }
        let ending = Task { try await session.finishInput() }
        await pollWhile(every: .milliseconds(2)) { !transcriber.heldCallCancelled.value }
        await transcriber.release(0)
        try await ending.value
        await session.cancel()
        var all: [Transcript] = []
        for try await item in session.transcripts { all.append(item) }
        #expect(all.map(\.isFinal) == [true])
        #expect(all.map(\.text) == ["texto de 8"])
        #expect(await transcriber.calls.count == 2)
        #expect(await transcriber.cancelledCalls == 1)
        #expect(await transcriber.mostAtOnce == 1)
    }

    @Test(arguments: [true, false]) func aPauseThatWasNotReadLeavesTheFinalAsBefore(fails: Bool) async throws {
        let transcriber = PauseTranscriber(failing: fails ? [0] : [], empty: fails ? [] : [0]), session = session(transcriber)
        var sound = Sound()
        try await pause(1, &sound, to: session)
        try await speak(5, &sound, to: session)
        try await pause(3, &sound, to: session)
        await waitForCalls(1, transcriber)
        let all = try await finish(session)
        #expect(all.map(\.isFinal) == [true])
        #expect(all.first?.text == "texto de 9")
    }

    @Test func theNextUtteranceStartsClean() async throws {
        let transcriber = PauseTranscriber(), session = session(transcriber)
        var sound = Sound()
        var published = session.transcripts.makeAsyncIterator()
        for _ in 0..<2 {
            try await pause(1, &sound, to: session)
            try await speak(5, &sound, to: session)
            try await pause(2, &sound, to: session)
            #expect(try #require(try await published.next()).endsSegment)
            try await session.finishInput()
            let final = try #require(try await published.next())
            #expect(final.isFinal)
            #expect(final.text == "texto de 8")
        }
        await session.cancel()
    }

    /// Voice and background, as RMS: a quiet voice (below the old fixed 0.02), a fan as loud as that old level.
    @Test(arguments: [(Float(0.01), Float(0.0008)), (0.006, 0.0008), (0.12, 0.015), (0.2, 0.025)])
    func aPauseIsHeardAgainstTheRecordingsOwnBackground(voice: Float, background: Float) async throws {
        let transcriber = PauseTranscriber(), session = session(transcriber)
        var sound = Sound(voice: voice, background: background)
        var published = session.transcripts.makeAsyncIterator()
        try await pause(2, &sound, to: session)
        try await speak(5, &sound, to: session)
        try await pause(2, &sound, to: session)
        let partial = try #require(try await published.next())
        #expect(partial.endsSegment)
        #expect(partial.text == "texto de 9")
        await session.cancel()
    }

    @Test func withLoudMusicTheAudioIsReadTwiceASecondAndNothingIsMarkedWhileTheWordsChange() async throws {
        let transcriber = PauseTranscriber(), session = session(transcriber)
        var sound = Sound(voice: 0.12, background: 0.06)
        for tenth in 1...30 { try await hear(sound.chunk(tenth % 10 < 6 ? sound.voice : nil), in: session) }
        let all = try await finish(session)
        #expect(await transcriber.calls == [16_000, 24_000, 32_000, 40_000, 48_000, 48_000])
        #expect(all.allSatisfy { !$0.endsSegment })
    }

    /// The music goes on at the same level after the voice stops: only the words tell. First read at 1 s.
    @Test(arguments: [("Abre as notas.", 15...16), ("Manda um e-mail para", 25...28)])
    func withLoudMusicThePauseIsWhereTheWordsStandStill(_ text: String, markedAt: ClosedRange<Int>) async throws {
        let transcriber = FixedTranscriber(text: text)
        let session = ParakeetSpeechSession(locale: "pt-BR", format: Self.format, providerID: "parakeet-local", inference: transcriber,
                                            partials: .standard, clock: RecordingClock())
        var sound = Sound(voice: 0.12, background: 0.06)
        for _ in 1...50 { try await hear(sound.chunk(nil), in: session) }
        await session.cancel()
        var all: [Transcript] = []
        for try await item in session.transcripts { all.append(item) }
        #expect(all.map(\.endsSegment) == [false, true], "marked once, and music alone does not take it back")
        // The tenths of audio in the reading that marked the pause.
        let marks = all.filter(\.endsSegment).map { Int($0.confidence ?? 0) / 1_600 }
        #expect(marks.count == 1 && markedAt.contains(marks[0]), "\(marks)")
        #expect(await transcriber.calls <= 11, "words that stand still are read often for a moment, then once a second")
    }

    @Test func aQuietRoomCostsNothing() async throws {
        let transcriber = PauseTranscriber(), session = session(transcriber)
        var sound = Sound(background: 0.002)
        try await pause(50, &sound, to: session)
        for _ in 0..<50 { await Task.yield() }
        #expect(await transcriber.calls.isEmpty)
        await session.cancel()
    }
}

private extension Double { var asFloat: Float { Float(self) } }
