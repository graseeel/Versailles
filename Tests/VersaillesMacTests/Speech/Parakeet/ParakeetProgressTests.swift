import Foundation
import Testing
import VersaillesCore
import VersaillesTestSupport
@testable import VersaillesMac

@Suite("Parakeet reads each window once", .timeLimit(.minutes(5)))
struct ParakeetProgressTests {
    private static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmFloat32)
    private static let window = ParakeetWindowing.windowSamples, stride = ParakeetWindowing.strideSamples
    private static let second = 16_000

    /// Partials up to `limit` of audio, and windows ahead of the final up to `aheadLimit`.
    private func session(_ reader: WindowedReader, partialsUpTo limit: Duration? = .zero, aheadUpTo aheadLimit: Duration? = nil,
                         words: PersonalWords = PersonalWords(), clock: RecordingClock = RecordingClock()) -> ParakeetSpeechSession {
        var policy = ParakeetPartialPolicy.standard
        if let limit { policy.maximumAudio = limit }
        if let aheadLimit { policy.maximumAhead = aheadLimit }
        return ParakeetSpeechSession(locale: "pt-BR", format: Self.format, providerID: "parakeet-local", inference: reader,
                                     partials: policy, words: words, clock: clock)
    }

    /// One second at a time, each stamped when it ended. `after` runs with the audio said so far.
    private func say(_ audio: [Float], to session: ParakeetSpeechSession, after: (Int) async throws -> Void = { _ in }) async throws {
        for start in Swift.stride(from: 0, to: audio.count, by: Self.second) {
            let end = min(audio.count, start + Self.second)
            let data = audio[start..<end].withUnsafeBytes { Data($0) }
            try await session.append(AudioChunk(format: Self.format, data: data, hostTimeNanos: UInt64(end) * 62_500))
            try await after(end)
        }
    }

    /// A chunk with nothing in it: the session looks again at what is due.
    private func nudge(_ session: ParakeetSpeechSession) async throws {
        try await session.append(AudioChunk(format: Self.format, data: Data(), hostTimeNanos: 0))
    }

    private func wait(for ended: Int, _ reader: WindowedReader, _ session: ParakeetSpeechSession,
                      sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitUntil("\(ended) windows read to their end", sourceLocation: sourceLocation) { reader.ended >= ended } trying: {
            try await nudge(session)
        }
    }

    /// Time for a reading that should not be there to begin. One that should be there is waited for instead.
    private func settle(_ session: ParakeetSpeechSession) async throws {
        for _ in 0..<5 {
            try await nudge(session)
            for _ in 0..<50 { await Task.yield() }
        }
    }

    private func finals(_ session: ParakeetSpeechSession) async throws -> [Transcript] {
        await session.cancel()
        var all: [Transcript] = []
        for try await item in session.transcripts where item.isFinal { all.append(item) }
        return all
    }

    /// The final with nothing read before the release.
    private func whole(_ audio: [Float], words: PersonalWords = PersonalWords()) async throws -> Transcript {
        let session = ParakeetSpeechSession(locale: "pt-BR", format: Self.format, providerID: "parakeet-local",
                                            inference: WindowedReader(), words: words)
        try await say(audio, to: session)
        try await session.finishInput()
        return try #require(try await finals(session).first)
    }

    private func ended(_ samples: Int) -> Int { ParakeetWindowing.windows(totalSamples: samples).count - 1 }

    @Test(arguments: [window - 1, window, window + 1, window + stride - 1, window + stride, window + stride + 1, 60 * second],
          [PersonalWords(), PersonalWords(["GitHub"])])
    func theFinalReadsOnlyWhatWasNotReadAndSaysTheSame(samples: Int, words: PersonalWords) async throws {
        let reader = WindowedReader(), session = session(reader, words: words), audio = WindowedReader.voice(samples)
        try await say(audio, to: session) { try await wait(for: ended($0), reader, session) }
        let before = reader.started.count
        try await session.finishInput()
        let final = try #require(try await finals(session).first), whole = try await whole(audio, words: words)
        #expect(final.text == whole.text)
        #expect(final.confidence == whole.confidence)
        #expect(final.wordTimes == whole.wordTimes)
        #expect(before == ended(samples))
        #expect(reader.started == ParakeetWindowing.windows(totalSamples: samples), "every sample, and no window twice")
        #expect(reader.mostAtOnce == 1)
    }

    @Test func partialsSayTheSameAtTheSameMomentsWithoutReadingAWindowAgain() async throws {
        let reader = WindowedReader(), session = session(reader, partialsUpTo: nil), audio = WindowedReader.voice(29 * Self.second)
        var published = session.transcripts.makeAsyncIterator(), expected: [Range<Int>] = [], read = 0
        try await say(audio, to: session) { said in
            let partial = try #require(try await published.next())
            #expect(try await partial.text == WindowedReader().read(Array(audio[..<said])).text, "\(said / Self.second) s")
            expected += ParakeetWindowing.windows(totalSamples: said).dropFirst(read)
            read = ended(said)
        }
        #expect(reader.started == expected)
        try await session.finishInput()
        let final = try #require(try await published.next())
        #expect(try await final.text == whole(audio).text)
        #expect(reader.started.count == expected.count + 1)
        await session.cancel()
    }

    @Test func partialsThenWindowsAheadThenTheFinal() async throws {
        let reader = WindowedReader(), session = session(reader, partialsUpTo: nil), audio = WindowedReader.voice(45 * Self.second)
        var published = session.transcripts.makeAsyncIterator()
        try await say(audio, to: session) { said in
            if said <= 30 * Self.second { _ = try await published.next() } else {
                // 30 partials, two of them with a window that ended before their last one.
                try await wait(for: 32 + ended(said) - 2, reader, session)
            }
        }
        try await session.finishInput()
        let final = try #require(try await published.next())
        #expect(final.isFinal, "a window read ahead publishes nothing")
        #expect(try await final.text == whole(audio).text)
        for finished in ParakeetWindowing.windows(totalSamples: audio.count).dropLast() {
            #expect(reader.started.count { $0 == finished } == 1)
        }
        await session.cancel()
    }

    @Test func aWindowThatFailsIsReadByTheFinalAndNotTriedAgainMeanwhile() async throws {
        let reader = WindowedReader(failing: [0]), session = session(reader), audio = WindowedReader.voice(20 * Self.second)
        try await say(audio, to: session) { said in
            if said > Self.window { try await waitUntil("a window begins") { !reader.started.isEmpty } }
            try await settle(session)
        }
        #expect(reader.started.count == 1)
        try await session.finishInput()
        #expect(try await finals(session).map(\.text) == [whole(audio).text])
        #expect(Array(reader.started.dropFirst()) == ParakeetWindowing.windows(totalSamples: audio.count))
    }

    @Test func afterAFailureTheNextWindowThatEndsBringsBoth() async throws {
        let reader = WindowedReader(failing: [0]), session = session(reader), audio = WindowedReader.voice(30 * Self.second)
        try await say(audio, to: session) { if $0 > 29 * Self.second { try await wait(for: 2, reader, session) } else { try await settle(session) } }
        #expect(reader.started.count == 3)
        try await session.finishInput()
        #expect(try await finals(session).map(\.text) == [whole(audio).text])
        #expect(reader.started.count == 4)
    }

    /// How many windows were begun by the end of each second: from `counts[n].0` seconds on, `counts[n].1`. One more than
    /// that, or one sooner, and it fails.
    private func say(_ audio: [Float], to session: ParakeetSpeechSession, _ reader: WindowedReader, counts: [(Int, Int)],
                     after: (Int) -> Void = { _ in }) async throws {
        try await say(audio, to: session) { said in
            let begun = counts.last { $0.0 * Self.second <= said }?.1 ?? 0
            try await waitUntil("\(begun) windows begin by \(said / Self.second) s") { reader.started.count >= begun } trying: {
                try await nudge(session)
            }
            try await settle(session)
            #expect(reader.started.count == begun, "\(said / Self.second) s")
            after(said / Self.second)
        }
    }

    /// The model left during a long silence, three times. Each time the one that comes back lets go of what the other read
    /// and reads it at once: it is not a failure.
    @Test func aModelLoadedAgainStartsOverAtOnceHoweverManyTimes() async throws {
        let reader = WindowedReader(), session = session(reader), audio = WindowedReader.voice(60 * Self.second)
        // The second window ends at 27.8 s, the third at 40.6 s and the fourth at 53.5 s.
        try await say(audio, to: session, reader, counts: [(15, 1), (28, 3), (41, 6), (54, 10)]) {
            if [16, 29, 42].contains($0) { reader.loadAgain() }
        }
        try await session.finishInput()
        #expect(try await finals(session).map(\.text) == [whole(audio).text])
        let windows = ParakeetWindowing.windows(totalSamples: audio.count)
        #expect(reader.started == Array(windows[..<1] + windows[..<2] + windows[..<3] + windows))
    }

    /// A failure costs the model, and what it read: 14.9 s later the next one starts over and catches up.
    @Test func afterAFailureWithWindowsReadTheNextModelReadsThemAgain() async throws {
        let reader = WindowedReader(failing: [1]), session = session(reader), audio = WindowedReader.voice(60 * Self.second)
        try await say(audio, to: session, reader, counts: [(15, 1), (28, 2), (43, 5), (54, 6)])
        try await session.finishInput()
        #expect(try await finals(session).map(\.text) == [whole(audio).text])
        #expect(Array(reader.started.dropFirst(2)) == ParakeetWindowing.windows(totalSamples: audio.count))
    }

    /// Nothing is read again and again when nobody can go on from what was read: a state that is not kept is tried twice,
    /// and one that nothing can be made from is not read a second time.
    @Test(arguments: [false, true]) func whatNobodyCanGoOnFromIsLeftToTheFinal(isKept: Bool) async throws {
        let reader = WindowedReader(keepsState: isKept), session = session(reader), audio = WindowedReader.voice(60 * Self.second)
        try await say(audio, to: session, reader, counts: isKept ? [(15, 1)] : [(15, 1), (30, 2)]) {
            if $0 == 16 { reader.stopRebuilding() }
        }
        try await session.finishInput()
        #expect(try await finals(session).map(\.text) == [whole(audio).text])
        #expect(Array(reader.started.dropFirst(isKept ? 1 : 2)) == ParakeetWindowing.windows(totalSamples: audio.count))
    }

    /// Each failure loads the model again: after two, all that is missing is left to the final.
    @Test func afterTwoFailuresNothingMoreIsReadAhead() async throws {
        let reader = WindowedReader(failing: [0, 1]), session = session(reader), audio = WindowedReader.voice(60 * Self.second)
        try await say(audio, to: session, reader, counts: [(15, 1), (30, 2)])
        try await session.finishInput()
        #expect(try await finals(session).map(\.text) == [whole(audio).text])
        #expect(Array(reader.started.dropFirst(2)) == ParakeetWindowing.windows(totalSamples: audio.count))
    }

    /// A microphone forgotten open does not keep the model reading for as long as it stays so.
    @Test func pastItsLimitTheRestIsLeftToTheFinal() async throws {
        let reader = WindowedReader(), session = session(reader, aheadUpTo: .seconds(40)), audio = WindowedReader.voice(60 * Self.second)
        try await say(audio, to: session) { said in
            try await wait(for: min(2, ended(said)), reader, session)
            try await settle(session)
        }
        #expect(reader.started.count == 2)
        try await session.finishInput()
        #expect(try await finals(session).map(\.text) == [whole(audio).text])
        #expect(reader.started == ParakeetWindowing.windows(totalSamples: audio.count))
    }

    @Test func aReleaseDuringAWindowWaitsForItAndDoesNotReadItAgain() async throws {
        let reader = WindowedReader(held: [0]), session = session(reader), audio = WindowedReader.voice(20 * Self.second)
        try await say(audio, to: session)
        try await waitUntil("a window begins") { reader.isHeld(0) }
        let ending = Task { try await session.finishInput() }
        for _ in 0..<200 { await Task.yield() }
        #expect(reader.started.count == 1, "the final does not run beside it")
        reader.release(0)
        try await ending.value
        #expect(try await finals(session).map(\.text) == [whole(audio).text])
        #expect(reader.started == ParakeetWindowing.windows(totalSamples: audio.count))
        #expect(reader.mostAtOnce == 1)
    }

    @Test(arguments: [false, true]) func nothingIsReadAfterACancellation(releasing: Bool) async throws {
        let reader = WindowedReader(held: [0]), session = session(reader)
        try await say(WindowedReader.voice(60 * Self.second), to: session)
        try await waitUntil("a window begins") { reader.isHeld(0) }
        let ending = releasing ? Task { try await session.finishInput() } : nil
        for _ in 0..<200 { await Task.yield() }
        await session.cancel()
        reader.release(0)
        try await ending?.value
        for _ in 0..<200 { await Task.yield() }
        #expect(try await finals(session).isEmpty)
        #expect(reader.started.count == 1)
        #expect(reader.ended == 0)
    }

    /// They are what the person said: they go with the audio, not only when the session does.
    @Test func aCancellationLetsGoOfTheWordsAlreadyRead() async throws {
        let reader = WindowedReader(), session = session(reader)
        try await say(WindowedReader.voice(20 * Self.second), to: session)
        try await wait(for: 1, reader, session)
        #expect(reader.isKept)
        await session.cancel()
        try await waitUntil("nobody has them") { !reader.isKept }
        withExtendedLifetime(session) {}
    }

    @Test func theNextUtteranceStartsFromItsOwnBeginning() async throws {
        let reader = WindowedReader(), session = session(reader)
        let said = [WindowedReader.voice(45 * Self.second, seed: 1), WindowedReader.voice(35 * Self.second, seed: 2)]
        var read = 0
        for audio in said {
            try await say(audio, to: session) { try await wait(for: read + ended($0), reader, session) }
            try await session.finishInput()
            #expect(Array(reader.started.dropFirst(read)) == ParakeetWindowing.windows(totalSamples: audio.count))
            read = reader.started.count
        }
        #expect(try await finals(session).map(\.text) == [whole(said[0]).text, whole(said[1]).text])
    }

    @Test(arguments: [false, true]) func silenceIsOnlyReadWhenAVoiceComesAfterIt(comes: Bool) async throws {
        let reader = WindowedReader(), session = session(reader)
        let silence = [Float](repeating: 0, count: 60 * Self.second), audio = silence + (comes ? WindowedReader.voice(Self.second) : [])
        try await say(silence, to: session) { _ in try await settle(session) }
        #expect(reader.started.isEmpty)
        if comes {
            try await say(Array(audio.dropFirst(silence.count)), to: session)
            try await wait(for: ended(audio.count), reader, session)
        }
        try await session.finishInput()
        #expect(try await finals(session).map(\.text) == [whole(audio).text], "the silence too")
        #expect(reader.started == ParakeetWindowing.windows(totalSamples: audio.count))
    }

    /// Each window takes 6 s: the next one waits for 18 s of new audio, though it ended 12.9 s after the first.
    @Test func aSlowMacRestsBetweenTwoWindows() async throws {
        let clock = RecordingClock()
        let reader = WindowedReader(cost: .seconds(6), clock: clock), session = session(reader, clock: clock)
        let due = [15, 33, 51]
        try await say(WindowedReader.voice(52 * Self.second), to: session) { said in
            let read = due.count { $0 <= said / Self.second }
            try await wait(for: read, reader, session)
            try await settle(session)
            #expect(reader.started.count == read, "\(said / Self.second) s")
        }
        #expect(reader.mostAtOnce == 1)
        await session.cancel()
    }

    @Test func noWindowIsReadBesideAPartial() async throws {
        // Fourteen partials of one window each; the last one takes long.
        let reader = WindowedReader(held: [13]), session = session(reader, partialsUpTo: .seconds(14))
        var published = session.transcripts.makeAsyncIterator()
        try await say(WindowedReader.voice(17 * Self.second), to: session) { said in
            if said < 14 * Self.second { _ = try await published.next() } else {
                try await waitUntil("the last partial begins") { reader.isHeld(13) }
                try await settle(session)
            }
        }
        #expect(reader.started.count == 14)
        reader.release(13)
        try await wait(for: 15, reader, session)
        #expect(reader.started.last == ParakeetWindowing.window(0))
        #expect(reader.mostAtOnce == 1)
        await session.cancel()
    }

    @Test func withoutPartialsNothingIsReadBeforeTheRelease() async throws {
        let reader = WindowedReader()
        let session = ParakeetSpeechSession(locale: "pt-BR", format: Self.format, providerID: "parakeet-local", inference: reader)
        try await say(WindowedReader.voice(45 * Self.second), to: session) { _ in try await settle(session) }
        #expect(reader.started.isEmpty)
        await session.cancel()
    }
}
