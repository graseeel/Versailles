import Foundation
import VersaillesCore
import VersaillesProviders

/// The recognizer the person chose with a second one behind it, which hears the same sound and helps when the first wrote
/// nothing to do at once (`SecondHearing.rescues`).
///
/// - **One microphone.** Each chunk goes to both; whoever listens sees one recognizer.
/// - **The first is never slowed down.** It gets each chunk without waiting for the second, which may still be opening, and
///   a final that stands alone goes out at once.
/// - **Only a final is chosen.** What is acted on while the person speaks are the first one's partials.
/// - **Nobody waits long.** Past ``limit`` from the first one's final, it stands.
/// - **They close together**, even when the second was still opening. One that fails is only not there.
public struct BackedSpeechToText: SpeechToTextProvider {
    /// What the wait may cost words that go to a model.
    public static let limit: Duration = .milliseconds(300)
    /// What a recognizer may take to hand over a final it already has.
    static let handOver: Duration = .milliseconds(500)

    public struct Rules: Sendable {
        /// The first words stand, and the second ones are not waited for.
        public var standsAlone: @Sendable (_ first: Transcript) async -> Bool
        /// The second words take their place. Asked when both are known.
        public var rescues: @Sendable (_ second: Transcript, _ first: Transcript) async -> Bool

        public init(standsAlone: @escaping @Sendable (_ first: Transcript) async -> Bool,
                    rescues: @escaping @Sendable (_ second: Transcript, _ first: Transcript) async -> Bool) {
            self.standsAlone = standsAlone
            self.rescues = rescues
        }
    }

    /// What was decided of one sentence. The words are for a test's own report, never for a log.
    public struct Outcome: Hashable, Sendable {
        public var stood: SecondHearing.Source
        public var first: String
        /// Nil: not waited for, not in time, or no second recognizer.
        public var second: String?
        /// How long the first words waited.
        public var waited: Duration
        /// The sound handed to the second recognizer since the microphone opened.
        public var secondSound: Duration
    }

    /// Nil: there is none for this language.
    public typealias OpenSecond = @Sendable (_ locale: String, _ format: AudioFormat) async throws -> (any SpeechToTextSession)?

    private let first: any SpeechToTextProvider
    private let openSecond: OpenSecond
    private let rules: Rules
    private let clock: any WakeClock
    private let decided: @Sendable (Outcome) -> Void

    public init(_ first: any SpeechToTextProvider, second: @escaping OpenSecond, rules: Rules,
                clock: any WakeClock = ContinuousWakeClock(), decided: @escaping @Sendable (Outcome) -> Void = { _ in }) {
        self.first = first
        openSecond = second
        self.rules = rules
        self.clock = clock
        self.decided = decided
    }

    public var id: ProviderID { first.id }
    public var kind: ProviderKind { first.kind }
    public var displayName: String { first.displayName }
    public var capabilities: Set<Capability> { first.capabilities }
    public func supportedLocales() async -> [String] { await first.supportedLocales() }

    public func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        let session = try await first.makeSession(locale: locale, format: format)
        let second = SecondEar()
        second.listen { [openSecond] in try await openSecond(locale, format) }
        let backed = BackedSpeechSession(session, second: second, rules: rules, clock: clock, decided: decided)
        await backed.begin()
        return backed
    }
}

private actor BackedSpeechSession: SpeechToTextSession {
    nonisolated let transcripts: AsyncThrowingStream<Transcript, Error>
    nonisolated let marksPauses: Bool
    private nonisolated let published: AsyncThrowingStream<Transcript, Error>.Continuation
    private let first: any SpeechToTextSession
    private let second: SecondEar
    private let rules: BackedSpeechToText.Rules
    private let clock: any WakeClock
    private let decided: @Sendable (BackedSpeechToText.Outcome) -> Void
    private var isClosed = false
    /// The utterance being said has sound, so a final comes of it.
    private var hasSound = false
    /// Utterances finished, and those whose final went out.
    private var finished = 0, publishedFinals = 0
    private var waitingForFinal: AsyncStream<Void>.Continuation?

    init(_ first: any SpeechToTextSession, second: SecondEar, rules: BackedSpeechToText.Rules, clock: any WakeClock,
         decided: @escaping @Sendable (BackedSpeechToText.Outcome) -> Void) {
        (transcripts, published) = AsyncThrowingStream.makeStream()
        marksPauses = first.marksPauses
        self.first = first
        self.second = second
        self.rules = rules
        self.clock = clock
        self.decided = decided
    }

    func begin() {
        Task { await self.follow() }
    }

    private func follow() async {
        do {
            for try await transcript in first.transcripts {
                guard transcript.isFinal else { published.yield(transcript); continue }
                let stands = await chosen(transcript)
                guard !isClosed else { break }
                published.yield(stands)
                publishedFinals = finished
                waitingForFinal?.finish()
            }
            published.finish()
        } catch {
            published.finish(throwing: error)
        }
        waitingForFinal?.finish()
        // The first one ended by itself: nobody is left to help.
        await second.close()
    }

    private func chosen(_ heard: Transcript) async -> Transcript {
        let number = finished
        if await rules.standsAlone(heard) {
            decided(.init(stood: .first, first: heard.text, second: nil, waited: .zero, secondSound: await second.sound))
            return heard
        }
        let since = clock.now
        let other = await second.words(of: number, within: BackedSpeechToText.limit, clock: clock)
        let waited = clock.now - since
        guard !isClosed else { return heard }
        var stands = heard
        if var other, await rules.rescues(other, heard) {
            // The same utterance, in other words.
            other.id = heard.id
            other.startedAt = heard.startedAt
            stands = other
        }
        decided(.init(stood: stands == heard ? .first : .second, first: heard.text, second: other?.text, waited: waited,
                      secondSound: await second.sound))
        return stands
    }

    func append(_ chunk: AudioChunk) async throws {
        hasSound = true
        second.hear(chunk)
        try await first.append(chunk)
    }

    /// The partials are the first one's.
    func another() async throws -> (any SpeechToTextSession)? { try await first.another() }

    /// As every recognizer, it returns with the final already out.
    func finishInput() async throws {
        finished += 1
        let number = finished, expectsFinal = hasSound
        hasSound = false
        second.end(number)
        try await first.finishInput()
        guard expectsFinal, !isClosed, publishedFinals < number else { return }
        let (out, end) = AsyncStream<Void>.makeStream()
        waitingForFinal = end
        let limit = Task { [clock] in
            try? await clock.sleep(for: BackedSpeechToText.limit + BackedSpeechToText.handOver)
            end.finish()
        }
        for await _ in out {}
        limit.cancel()
        waitingForFinal = nil
    }

    func cancel() async {
        guard !isClosed else { return }
        isClosed = true
        // Not waited for: closing it takes a while, and the request that ends here is on its way.
        Task { [second] in await second.close() }
        await first.cancel()
        published.finish()
        waitingForFinal?.finish()
    }
}

/// The second recognizer: gets the sound in order from the first chunk on, however long it takes to open.
private actor SecondEar {
    private enum Order: Sendable { case hear(AudioChunk), end(Int) }

    private nonisolated let orders: AsyncStream<Order>, send: AsyncStream<Order>.Continuation
    private var session: (any SpeechToTextSession)?
    private var isClosed = false
    /// The last utterance ended, and the last one it wrote.
    private var ended = 0
    private var last: (number: Int, words: Transcript)?
    private var waiting: (number: Int, answer: AsyncStream<Transcript>.Continuation)?
    private(set) var sound: Duration = .zero

    init() { (orders, send) = AsyncStream.makeStream() }

    nonisolated func hear(_ chunk: AudioChunk) { send.yield(.hear(chunk)) }
    nonisolated func end(_ number: Int) { send.yield(.end(number)) }

    nonisolated func listen(_ open: @escaping @Sendable () async throws -> (any SpeechToTextSession)?) {
        Task { await self.follow(open) }
    }

    private func follow(_ open: @Sendable () async throws -> (any SpeechToTextSession)?) async {
        guard let opened = try? await open() else { return await close() }
        guard !isClosed else { return await opened.cancel() }
        session = opened
        Task { await self.read(opened) }
        do {
            for await order in orders {
                if isClosed { break }
                switch order {
                case let .hear(chunk):
                    try await opened.append(chunk)
                    sound += ReplyHeldAudio.duration(of: chunk)
                case let .end(number):
                    ended = number
                    try await opened.finishInput()
                }
            }
        } catch {}
        await close()
    }

    private func read(_ opened: any SpeechToTextSession) async {
        do {
            for try await transcript in opened.transcripts where transcript.isFinal {
                last = (ended, transcript)
                if let waiting, waiting.number == ended { waiting.answer.yield(transcript) }
            }
        } catch {}
        await close()
    }

    /// What it wrote of that utterance; nil past `limit`, or when it is not there.
    func words(of number: Int, within limit: Duration, clock: any WakeClock) async -> Transcript? {
        if let last, last.number == number { return last.words }
        guard !isClosed else { return nil }
        let (answers, answer) = AsyncStream<Transcript>.makeStream(bufferingPolicy: .bufferingOldest(1))
        waiting = (number, answer)
        let patience = Task {
            try? await clock.sleep(for: limit)
            answer.finish()
        }
        defer {
            patience.cancel()
            waiting = nil
        }
        for await words in answers { return words }
        return nil
    }

    func close() async {
        isClosed = true
        send.finish()
        waiting?.answer.finish()
        guard let open = session else { return }
        session = nil
        await open.cancel()
    }
}
