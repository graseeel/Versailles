import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime

// Only a recognizer that hears the pauses itself used to say where they were, so with the others nothing started before the end.
@Suite("What was said is read where the person pauses", .timeLimit(.minutes(5)))
struct WordsAtThePauseTests {
    static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
    static let room = Int16(20), voice = Int16(3_000)

    /// 100 ms, the `at`th of the microphone.
    static func chunk(_ level: Int16, at: UInt64) -> AudioChunk {
        let samples = (0..<1_600).map { $0.isMultiple(of: 2) ? level : -level }
        return AudioChunk(format: format, data: samples.withUnsafeBytes { Data($0) }, hostTimeNanos: at * 100_000_000)
    }

    /// Writes what the test says. `others`: what each session opened beside it writes in the end; nil writes nothing.
    /// `takes`: how long the end takes, on `time`.
    final class Session: SpeechToTextSession, @unchecked Sendable {
        let marksPauses: Bool
        private let pair = AsyncThrowingStream<Transcript, Error>.makeStream()
        private let lock = NSLock()
        private var kept = Data(), pieces = 0, pending: [String?], opened: [Session] = [], finished = 0, isCancelled = false
        private let final: String?, time: ManualTimeSource?, takes: Duration, othersTake: Duration
        /// Holds what it is given from then on.
        private var latch: LoopLatch?

        init(final: String? = "pronto", marksPauses: Bool = false, others: [String?] = [],
             time: ManualTimeSource? = nil, takes: Duration = .zero, othersTake: Duration = .zero) {
            (self.final, self.marksPauses, pending) = (final, marksPauses, others)
            (self.time, self.takes, self.othersTake) = (time, takes, othersTake)
        }

        var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }
        var sound: Data { lock.withLock { kept } }
        var chunks: Int { lock.withLock { pieces } }
        var others: [Session] { lock.withLock { opened } }
        var wasFinished: Bool { lock.withLock { finished > 0 } }
        var wasCancelled: Bool { lock.withLock { isCancelled } }

        func write(_ text: String, final: Bool = false) {
            pair.continuation.yield(Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: Date(), updatedAt: Date(),
                                               providerID: "test"))
        }

        func hold(on latch: LoopLatch) { lock.withLock { self.latch = latch } }
        func append(_ chunk: AudioChunk) async throws {
            let latch = lock.withLock { () -> LoopLatch? in
                kept.append(chunk.data)
                pieces += 1
                return self.latch
            }
            await latch?.enterAndWait()
        }
        func finishInput() async throws {
            let over = time?.source.now().advanced(by: takes)
            lock.withLock { finished += 1 }
            if let time, let over { try await time.source.sleep(over) }
            if let final { write(final, final: true) }
        }
        func cancel() async {
            lock.withLock { isCancelled = true }
            pair.continuation.finish()
        }
        func another() async throws -> (any SpeechToTextSession)? {
            lock.withLock {
                guard !pending.isEmpty else { return nil }
                let session = Session(final: pending.removeFirst(), time: time, takes: othersTake)
                opened.append(session)
                return session
            }
        }
    }

    struct Recognizer: SpeechToTextProvider {
        let session: Session
        let id = ProviderID(rawValue: "test"), kind = ProviderKind.speechToText, displayName = "test"
        let capabilities: Set<Capability> = [.speechToText]
        func supportedLocales() async -> [String] { ["pt-BR"] }
        func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession { session }
    }

    /// Gives what the test says, 100 ms at a time.
    final class Microphone: AudioInput, @unchecked Sendable {
        private let pair = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        private let lock = NSLock()
        private var given: UInt64 = 0
        var level: AsyncStream<Float> { AsyncStream { $0.finish() } }
        func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> { pair.stream }
        func stop() async { pair.continuation.finish() }
        func hear(_ level: Int16, _ chunks: Int) {
            for _ in 0..<chunks {
                let at = lock.withLock { given += 1; return given }
                pair.continuation.yield(WordsAtThePauseTests.chunk(level, at: at))
            }
        }
        var bytes: Int { lock.withLock { Int(given) * 3_200 } }
    }

    /// The words that came out: "marked|", when the person paused after them, and "final|".
    final class Published: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [String] = []
        var all: [String] { lock.withLock { kept } }
        func add(_ event: VoiceEvent) {
            guard case let .transcript(said) = event else { return }
            lock.withLock { kept.append((said.isFinal ? "final|" : said.endsSegment ? "marked|" : "") + said.text) }
        }
    }

    struct Listening {
        let session: Session, microphone = Microphone(), published = Published(), pipeline: VoicePipeline

        init(_ session: Session, held: Bool = false, configuration: VoiceEndpointingConfiguration = .default,
             heard: @escaping @Sendable (Transcript) async -> Void = { _ in }) async throws {
            self.session = session
            pipeline = VoicePipeline(dependencies: .init(audioInput: microphone, speechToText: Recognizer(session: session)),
                                     configuration: configuration)
            let events = await pipeline.events, published = published
            Task {
                for await event in events {
                    published.add(event)
                    if case let .transcript(said) = event { await heard(said) }
                }
            }
            await pipeline.setManualEndpointing(held)
            try await pipeline.start(locale: "pt-BR", format: WordsAtThePauseTests.format)
        }

        func hear(_ level: Int16, _ chunks: Int) async {
            microphone.hear(level, chunks)
            #expect(await waitUntil { session.sound.count == microphone.bytes })
        }

        /// What the recognizer wrote is only taken with a later chunk: as many of `level` as it needs. For a held shortcut, where no
        /// silence is the end.
        func hear(_ level: Int16, until said: [String]) async {
            #expect(await waitUntil {
                await hear(level, 1)
                return published.all.count >= said.count
            })
            #expect(published.all == said)
        }

        /// 0.6 s of room, 0.8 s of words and a stop.
        func say() async {
            await hear(WordsAtThePauseTests.room, 6)
            await hear(WordsAtThePauseTests.voice, 8)
            await hear(WordsAtThePauseTests.room, 3)
        }
    }

    @Test("all of them, from the beginning, with the shortcut held and without it", arguments: [false, true])
    func allOfThem(held: Bool) async throws {
        let session = Session(others: ["abre a nota da ana"]), listening = try await Listening(session, held: held)
        await listening.say()
        #expect(await waitUntil { listening.published.all == ["marked|abre a nota da ana"] })
        let other = try #require(session.others.first)
        #expect(session.sound.starts(with: other.sound) && other.sound.count >= 16 * 3_200)
        #expect(other.chunks <= 2, "in pieces of about a second")
        #expect(await waitUntil { other.wasCancelled }, "it is closed once it was read")
        #expect(!session.wasFinished, "the one that listens is left alone")
        await listening.pipeline.stop()
    }

    @Test("a recognizer that hears the pauses itself, or has no other like it, is only listened to", arguments: [false, true])
    func alone(marksPauses: Bool) async throws {
        let session = Session(marksPauses: marksPauses, others: marksPauses ? ["nada"] : []), listening = try await Listening(session, held: true)
        await listening.say()
        session.write("abre a nota")
        await listening.hear(Self.room, until: ["abre a nota"])
        #expect(session.others.isEmpty)
        await listening.pipeline.stop()
    }

    @Test("what the recognizer writes late does not undo it, and what it writes next does")
    func lateWords() async throws {
        let session = Session(others: ["abre a nota da ana"]), listening = try await Listening(session, held: true)
        await listening.say()
        #expect(await waitUntil { listening.published.all.count == 1 })
        session.write("abre a")
        await listening.hear(Self.room, 2)
        // The person goes on: the same words, with no mark, until there are more.
        await listening.hear(Self.voice, 4)
        session.write("abre a nota da")
        await listening.hear(Self.voice, 2)
        session.write("abre a nota da ana e apaga")
        await listening.hear(Self.voice, until: ["marked|abre a nota da ana", "abre a nota da ana", "abre a nota da ana e apaga"])
        await listening.pipeline.stop()
    }

    @Test("the recognizer's own last words still come out as the final, once, with nothing late before it")
    func theFinal() async throws {
        let session = Session(final: "Abre a nota da Ana.", others: ["abre a nota da ana"]), listening = try await Listening(session)
        await listening.say()
        #expect(await waitUntil { listening.published.all.count == 1 })
        session.write("abre a nota")
        await listening.hear(Self.room, 6)
        #expect(await waitUntil { listening.published.all == ["marked|abre a nota da ana", "final|Abre a nota da Ana."] })
        await listening.pipeline.stop()
    }

    @Test("each request is read from its own beginning")
    func anotherRequest() async throws {
        let session = Session(others: ["um", "dois"]), listening = try await Listening(session)
        await listening.say()
        #expect(await waitUntil { listening.published.all == ["marked|um"] })
        await listening.hear(Self.room, 7)
        #expect(await waitUntil { listening.published.all == ["marked|um", "final|pronto"] })
        await listening.say()
        #expect(await waitUntil { listening.published.all.last == "marked|dois" })
        let voice = session.others[1].sound.withUnsafeBytes { $0.bindMemory(to: Int16.self).filter { $0 == Self.voice }.count }
        #expect(voice == 8 * 800, "only its own words: half of each wave is above zero")
        await listening.pipeline.stop()
    }

    @Test("a pause that is over before it was read says nothing, and its reading is stopped at once",
          arguments: ["goes on", "lets go", "is silent", "gives up"])
    func tooLate(what: String) async throws {
        // Both are still busy when the reading has to stop: neither ends before the test moves the clock.
        let time = ManualTimeSource()
        let session = Session(others: ["um"], time: time, takes: .seconds(1), othersTake: .seconds(1))
        let listening = try await Listening(session, held: what != "is silent")
        await listening.say()
        #expect(await waitUntil { session.others.first?.wasFinished == true })
        let ending = Task {
            switch what {
            case "goes on": await listening.hear(Self.voice, 3)
            case "lets go": await listening.pipeline.finishUtterance()
            case "is silent": await listening.hear(Self.room, 4)
            default: await listening.pipeline.stop()
            }
        }
        let other = try #require(session.others.first)
        #expect(await waitUntil { other.wasCancelled })
        let ends = what == "lets go" || what == "is silent"
        if ends { #expect(await waitUntil { session.wasFinished }) }
        time.advance(by: .seconds(1))
        await ending.value
        if ends { #expect(await waitUntil { !listening.published.all.isEmpty }) }
        #expect(listening.published.all == (ends ? ["final|pronto"] : []))
        await listening.pipeline.stop()
    }

    @Test("a voice too low for the level that starts a speech is read from its beginning too")
    func aLowVoice() async throws {
        let session = Session(others: ["um"])
        let listening = try await Listening(session, held: true, configuration: .init(adaptiveNoiseFloorEnabled: false))
        await listening.hear(Self.room, 6)
        session.write("abre")
        await listening.hear(330, until: ["abre"])
        for _ in 0..<8 {
            await listening.hear(330, 7)
            await listening.hear(Self.room, 1)
        }
        await listening.hear(Self.room, 2)
        #expect(await waitUntil { listening.published.all == ["abre", "marked|um"] })
        let other = try #require(session.others.first)
        #expect(session.sound.starts(with: other.sound) && other.sound.count > 64 * 3_200)
        await listening.pipeline.stop()
    }

    @Test("a stop while the recognizer takes the last of a pause opens nothing after it")
    func stoppedInTheMiddle() async throws {
        let session = Session(others: ["um"]), listening = try await Listening(session, held: true), latch = LoopLatch()
        await listening.hear(Self.room, 6)
        await listening.hear(Self.voice, 8)
        await listening.hear(Self.room, 1)
        session.hold(on: latch)
        listening.microphone.hear(Self.room, 1)
        #expect(await latch.waitUntilEntered())
        let stopping = Task { await listening.pipeline.stop() }
        #expect(await waitUntil { session.wasCancelled })
        await latch.open()
        await stopping.value
        for _ in 0..<1_000 { await Task.yield() }
        #expect(session.others.isEmpty)
    }

    /// What the pipeline does with it, one chunk at a time.
    private struct Alone {
        let session: Session
        var atThePause = WordsAtThePause(), given: UInt64 = 0
        let readings = AsyncStream<(Transcript, UUID)>.makeStream()

        @discardableResult
        mutating func hear(_ level: Int16, _ chunks: Int) -> [Transcript] {
            (0..<chunks).compactMap { _ in
                given += 1
                return atThePause.hear(WordsAtThePauseTests.chunk(level, at: given), from: session, speaking: level > 100) { [readings] in
                    readings.continuation.yield(($0, $1))
                }
            }
        }

        mutating func say() {
            hear(WordsAtThePauseTests.room, 6)
            hear(WordsAtThePauseTests.voice, 8)
            hear(WordsAtThePauseTests.room, 3)
        }
    }

    @Test("words that were on their way when the person went on are of a pause that is over, and so are they at the next one")
    func onTheirWay() async throws {
        var alone = Alone(session: Session(others: ["um", "um dois"]))
        var readings = alone.readings.stream.makeAsyncIterator()
        alone.say()
        let first = try #require(await readings.next())
        #expect(alone.hear(Self.voice, 4).isEmpty)
        #expect(alone.atThePause.accept(first.0, of: first.1) == nil)
        alone.hear(Self.room, 3)
        let second = try #require(await readings.next())
        #expect(alone.atThePause.accept(first.0, of: first.1) == nil)
        #expect(alone.atThePause.accept(second.0, of: second.1)?.text == "um dois")
        // More words in the pause are still about the same sound.
        var more = second.0
        more.text = "um dois tres"
        let inThePause = alone.atThePause.isNews(more)
        #expect(!inThePause)
        let goingOn = alone.hear(Self.voice, 4), afterIt = alone.atThePause.isNews(more)
        #expect(goingOn.map(\.endsSegment) == [false] && afterIt)
    }

    @Test("at a pause that is not read, the recognizer's own fuller words come out")
    func theRecognizerSaysMore() async throws {
        var alone = Alone(session: Session(others: ["um", nil]))
        var readings = alone.readings.stream.makeAsyncIterator()
        alone.say()
        let first = try #require(await readings.next())
        let taken = alone.atThePause.accept(first.0, of: first.1)
        var fuller = try #require(taken)
        alone.hear(Self.voice, 4)
        alone.hear(Self.room, 3)
        fuller.text = "um dois tres"
        let isNews = alone.atThePause.isNews(fuller)
        #expect(isNews)
    }

    @Test("a reading with no word, or that lost some the recognizer already wrote, is not taken")
    func aShortReading() async throws {
        var alone = Alone(session: Session(others: ["?", "um dois", "um dois tres"]))
        var readings = alone.readings.stream.makeAsyncIterator()
        alone.say()
        let mark = try #require(await readings.next())
        #expect(alone.atThePause.accept(mark.0, of: mark.1) == nil)
        alone.hear(Self.voice, 4)
        alone.hear(Self.room, 3)
        let first = try #require(await readings.next())
        var written = first.0
        written.text = "um dois tres"
        let isNews = alone.atThePause.isNews(written)
        #expect(isNews && alone.atThePause.accept(first.0, of: first.1) == nil)
        alone.hear(Self.voice, 4)
        alone.hear(Self.room, 3)
        let second = try #require(await readings.next())
        #expect(alone.atThePause.accept(second.0, of: second.1)?.text == "um dois tres")
    }

    @Test("a dictation of more than half a minute is not read again and again, and the next request is")
    func aDictation() async throws {
        var alone = Alone(session: Session(others: ["um", "dois", "tres"]))
        var readings = alone.readings.stream.makeAsyncIterator()
        alone.say()
        _ = await readings.next()
        // With the short silences there are inside words: a sound with none is the room.
        for _ in 0..<37 { alone.hear(Self.voice, 7); alone.hear(Self.room, 1) }
        alone.hear(Self.room, 2)
        alone.atThePause.reset()
        alone.say()
        let next = try #require(await readings.next())
        #expect(next.0.text == "dois")
        #expect(alone.session.others.count == 2 && alone.session.others[1].sound.count <= 17 * 3_200)
    }

    @Test("of the silence before the speech only the last seconds are read")
    func aLongWait() async throws {
        var alone = Alone(session: Session(others: ["um"]))
        var readings = alone.readings.stream.makeAsyncIterator()
        alone.hear(Self.room, 200)
        alone.say()
        _ = await readings.next()
        let seconds = Double(alone.session.others[0].sound.count) / 32_000
        #expect((5...7.2).contains(seconds), "\(seconds) s")
    }
}
