import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

/// The end of an utterance where the level of the microphone does not tell it.
@Suite("The end of what is said, by its words", .timeLimit(.minutes(5)))
struct WordsEndpointTests {
    private static let step: Duration = .milliseconds(100)

    private func heard(_ text: String, pause: Bool = false) -> Transcript {
        Transcript(id: UUID(), text: text, isFinal: false, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "test",
                   endsSegment: pause)
    }

    /// Tenths of a second until it ends; nil when 5 s were not enough.
    private func tenths(_ words: inout WordsEndpoint, in background: WordsEndpoint.Background) -> Int? {
        for tenth in 1...50 where words.ends(after: Self.step, in: background) { return tenth }
        return nil
    }

    @Test("a marked pause ends it: soon over sound, a little later for a low voice", arguments: [
        (WordsEndpoint.Background.sound, "abre as notas", 4 as Int?), (.lowVoice, "abre as notas", 6), (.silence, "abre as notas", nil),
        (.sound, "manda um e-mail para", 12), (.lowVoice, "manda um e-mail para", 12),
    ])
    func marked(background: WordsEndpoint.Background, text: String, expected: Int?) {
        var words = WordsEndpoint(marksPauses: true)
        words.hear(heard(text))
        do { let ended = tenths(&words, in: background); #expect(ended == (background == .silence ? nil : SpokenSentence.isComplete(text) ? 15 : 25), "no pause was marked") }
        words.hear(heard(text, pause: true))
        do { let ended = tenths(&words, in: background); #expect(ended == expected) }
    }

    @Test func talkingAgainStartsTheCountOver() {
        var words = WordsEndpoint(marksPauses: true)
        words.hear(heard("abre as notas", pause: true))
        for _ in 0..<3 { do { let ended = words.ends(after: Self.step, in: .sound); #expect(!ended) } }
        words.hear(heard("abre as notas"))
        do { let ended = tenths(&words, in: .sound); #expect(ended == 15) }
        words.hear(heard("abre as notas e cria uma nota", pause: true))
        do { let ended = tenths(&words, in: .sound); #expect(ended == 4) }
    }

    /// A pause, and the first syllable after it: the time that passed in silence does not end the sentence there.
    @Test func whatStoodStillInSilenceDoesNotCountWhenTheVoiceIsBack() {
        var words = WordsEndpoint(marksPauses: true)
        words.hear(heard("coloca um alarme", pause: true))
        for _ in 0..<5 { do { let ended = words.ends(after: Self.step, in: .silence); #expect(!ended) } }
        do { let ended = words.ends(after: Self.step, in: .sound); #expect(!ended) }
    }

    @Test func aRecognizerThatMarksNothingIsGivenLonger() {
        var words = WordsEndpoint(marksPauses: false)
        do { let ended = tenths(&words, in: .sound); #expect(ended == nil, "no words, no end") }
        words.hear(heard("abre as notas"))
        do { let ended = tenths(&words, in: .sound); #expect(ended == 15) }
        words.hear(heard("manda um e-mail para"))
        do { let ended = tenths(&words, in: .sound); #expect(ended == 25) }
    }

    @Test("somebody typing, or a television with its pauses, does not hold the words back", arguments: [false, true])
    func soundThatComesAndGoes(marksPauses: Bool) {
        var words = WordsEndpoint(marksPauses: marksPauses)
        words.hear(heard("abre as notas"))
        var ended: Int?
        for tenth in 1...50 where ended == nil && words.ends(after: Self.step, in: tenth % 4 == 0 ? .silence : .sound) { ended = tenth }
        #expect(ended == 15)
    }

    @Test("the person who goes on after a pause has time for the next words", arguments: [false, true])
    func theFirstWordsAfterAPause(marksPauses: Bool) {
        var words = WordsEndpoint(marksPauses: marksPauses)
        words.hear(heard("abre as notas"))
        for _ in 0..<6 { do { let ended = words.ends(after: Self.step, in: .silence); #expect(!ended) } }
        do { let ended = tenths(&words, in: .sound); #expect(ended == 11) }
    }

    @Test("a silence that comes late is a pause only if the voice comes back", arguments: [false, true])
    func theVoiceAfterALatePause(marksPauses: Bool) {
        for (background, expected) in [(WordsEndpoint.Background.voiceAgain, 11), (.sound, 2)] {
            var words = WordsEndpoint(marksPauses: marksPauses)
            words.hear(heard("abre as notas"))
            for _ in 0..<11 { do { let ended = words.ends(after: Self.step, in: .sound); #expect(!ended) } }
            for _ in 0..<4 { do { let ended = words.ends(after: Self.step, in: .silence); #expect(!ended) } }
            do { let ended = words.ends(after: Self.step, in: .sound); #expect(!ended, "too soon to tell") }
            do { let ended = tenths(&words, in: background); #expect(ended == expected) }
        }
    }

    @Test func aSilenceInTheMiddleOfASentenceIsTakenBackOnce() {
        var words = WordsEndpoint(marksPauses: true)
        do { let coming = words.areStillComing(); #expect(!coming) }
        words.hear(heard("manda um e-mail para", pause: true))
        do { let coming = words.areStillComing(); #expect(coming) }
        do { let coming = words.areStillComing(); #expect(!coming) }
        words.hear(heard("manda um e-mail para a Paula", pause: true))
        do { let coming = words.areStillComing(); #expect(!coming) }
    }

    // MARK: In the pipeline

    private final class Box<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value
        init(_ value: Value) { stored = value }
        var value: Value { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
    }

    /// Says `text` from `firstWords` on, marked as a pause from `pause` on (chunks of 100 ms).
    private final class Session: SpeechToTextSession, @unchecked Sendable {
        let pair = AsyncThrowingStream<Transcript, Error>.makeStream()
        var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }
        let marksPauses = true
        let text: String, firstWords: Int, pause: Int
        private let counter = Box(0)
        var heard: Int { counter.value }
        init(text: String, firstWords: Int, pause: Int) { (self.text, self.firstWords, self.pause) = (text, firstWords, pause) }
        private func say(final: Bool, pause: Bool) {
            pair.continuation.yield(Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: Date(), updatedAt: Date(),
                                               providerID: "test", endsSegment: pause))
        }
        func append(_ chunk: AudioChunk) async throws {
            let count = counter.value + 1
            if count == firstWords { say(final: false, pause: false) }
            if count == pause { say(final: false, pause: true) }
            // The pipeline reads what was said before the next chunk.
            try await Task.sleep(for: .milliseconds(4))
            counter.value = count
        }
        func finishInput() async throws { say(final: true, pause: false) }
        func cancel() async { pair.continuation.finish() }
    }

    private struct Recognizer: SpeechToTextProvider {
        let session: Session
        let id = ProviderID(rawValue: "test"), kind = ProviderKind.speechToText, displayName = "test"
        let capabilities: Set<Capability> = [.speechToText]
        func supportedLocales() async -> [String] { ["pt-BR"] }
        func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession { session }
    }

    private struct Microphone: AudioInput {
        let amplitudes: [Int16]
        static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        var level: AsyncStream<Float> { AsyncStream { $0.finish() } }
        func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
            AsyncThrowingStream { continuation in
                for (index, amplitude) in amplitudes.enumerated() {
                    let samples = [Int16](repeating: amplitude, count: 1_600)
                    continuation.yield(AudioChunk(format: Self.format, data: samples.withUnsafeBytes { Data($0) },
                                                  hostTimeNanos: UInt64(index + 1) * 100_000_000))
                }
                continuation.finish()
            }
        }
        func stop() async {}
    }

    /// Every event of a listening that heard these levels, once the microphone ran out.
    private func events(_ amplitudes: [Int16], text: String, pause: Int, held: Bool = false) async throws -> [VoiceEvent] {
        let session = Session(text: text, firstWords: 5, pause: pause)
        let pipeline = VoicePipeline(dependencies: .init(audioInput: Microphone(amplitudes: amplitudes), speechToText: Recognizer(session: session)),
                                     configuration: .default)
        await pipeline.setManualEndpointing(held)
        let events = await pipeline.events
        let reader = Task { () -> [VoiceEvent] in
            var all: [VoiceEvent] = []
            for await event in events {
                // The mark this test puts after the last chunk: the assistant never speaks here.
                if event == .speechFinished { break }
                all.append(event)
            }
            return all
        }
        try await pipeline.start(locale: "pt-BR", format: Microphone.format)
        while session.heard < amplitudes.count { try await Task.sleep(for: .milliseconds(2)) }
        await pipeline.emitForInvocationTest(.speechFinished)
        let all = await reader.value
        await pipeline.cancel()
        return all
    }

    @Test("a voice under the floor starts and ends its own request")
    func aLowVoice() async throws {
        let all = try await events([Int16](repeating: 150, count: 8) + [Int16](repeating: 5, count: 20), text: "abre as notas", pause: 10)
        #expect(all.first == .userSpeechStarted)
        #expect(all.filter { $0 == .userSpeechStarted }.count == 1)
        #expect(all.contains(.endpointReached))
    }

    @Test("with sound that never falls, the pause in the words ends it, unless the shortcut is held", arguments: [false, true])
    func overSound(held: Bool) async throws {
        let all = try await events([Int16](repeating: 4_000, count: 30), text: "abre as notas", pause: 10, held: held)
        #expect(all.contains(.endpointReached) == !held)
        // What plays on after the end opens another utterance, with no words in it.
        #expect(all.prefix { $0 != .endpointReached }.filter { $0 == .userSpeechStarted }.count == 1)
    }

    @Test("a silence after 'para' is a pause, and a longer one still ends it", arguments: [(11, false), (25, true)])
    func thinkingInTheMiddle(silence: Int, ends: Bool) async throws {
        let all = try await events([Int16](repeating: 5, count: 4) + [Int16](repeating: 6_000, count: 8) + [Int16](repeating: 5, count: silence),
                                   text: "manda um e-mail para", pause: 14)
        #expect(all.contains(.endpointReached) == ends)
    }
}
