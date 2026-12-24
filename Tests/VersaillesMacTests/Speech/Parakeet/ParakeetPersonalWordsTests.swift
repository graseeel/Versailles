import Foundation
import Testing
import VersaillesCore
@testable import VersaillesMac

/// A small vocabulary: the letters, with and without the space before them, then the merges, oldest first.
private func tokenizer(_ merges: [String]) throws -> ParakeetTokenizer {
    let letters = "abcdefghijklmnopqrstuvwxyzGHTY.".map(String.init)
    let pieces = ["<unk>"] + letters + letters.map { " " + $0 } + merges
    let table = Dictionary(uniqueKeysWithValues: pieces.enumerated().map { ("\($0.offset)", $0.element) })
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try JSONEncoder().encode(table).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    return try ParakeetTokenizer(url: url)
}

@Suite("How a word sounds")
struct SoundKeyTests {
    @Test func theSameSoundsWrittenInTwoWaysAreTheSame() {
        #expect(SoundKey("Raycast").similarity(to: SoundKey("raicast")) == 1)
        #expect(SoundKey("Trello") == SoundKey("trelo"))
        #expect(SoundKey("Photoshop").similarity(to: SoundKey("fotoxop")) == 1)
        #expect(SoundKey("TypeScript") == SoundKey("type script"))
    }

    @Test func aMishearingIsCloserThanAnotherWord() {
        let name = SoundKey("GitHub")
        #expect(name.similarity(to: SoundKey("GTube")) > 0.6)
        for other in ["guitarra", "o tubo", "suíte", "clima", ""] {
            #expect(name.similarity(to: SoundKey(other)) < 0.6)
        }
    }
}

@Suite("Spelling in the model's pieces")
struct ParakeetSpellingTests {
    @Test func theOldestMergeComesFirst() throws {
        let tokenizer = try tokenizer(["it", "ub", " G", " Git", "Hub"])
        let ids = tokenizer.idsByPiece()
        let spelled = try #require(ParakeetTokenizer.spell("GitHub", ids: ids))
        #expect(spelled.compactMap(tokenizer.piece) == [" Git", "Hub"])
        #expect(tokenizer.decode(spelled) == "GitHub")
    }

    @Test func aLetterTheModelDoesNotHaveLeavesTheWordOut() throws {
        let tokenizer = try tokenizer([])
        #expect(ParakeetTokenizer.spell("Gи", ids: tokenizer.idsByPiece()) == nil)
        #expect(ParakeetWordList(PersonalWords(["Gи", "GTH"]), tokenizer: tokenizer).entries.count == 1)
    }

    @Test func aShortWordMustSoundMoreAlike() throws {
        let list = ParakeetWordList(PersonalWords(["zoom", "GitHub", "kubernetes"]), tokenizer: try tokenizer([]))
        #expect(list.entries[0].leastSimilarity > 0.85)
        #expect(list.entries[2].leastSimilarity == 0.6)
    }
}

@Suite("The person's words in a reading")
struct ParakeetWordFixerTests {
    private let tokenizer: ParakeetTokenizer
    init() throws { tokenizer = try VersaillesMacTests.tokenizer([" abre", " o", " GTube", " GitHub", " YouTube", " guitarra", " Git", "Hub"]) }

    /// Reads `pieces`, five frames each. `logs`: how sure the model was of each one.
    private func fix(_ pieces: [String], logs: [Float], list words: [String], endsHere: Bool = true, calls: () -> Int = { 0 },
                     asked: (String) -> Void = { _ in }, scores: [String: Float]) throws -> String {
        let ids = tokenizer.idsByPiece()
        let tokens = try pieces.enumerated().map { ParakeetTimedToken(id: try #require(ids[$0.element]), frame: $0.offset * 5, probability: 0.9) }
        let steps = logs.enumerated().map { ParakeetWordFixer.Step(frame: $0.offset * 5, written: $0.offset, log: $0.element) }
        let fixed = ParakeetWordFixer.fix(
            tokens, steps: steps, frameCount: pieces.count * 5, endsHere: endsHere,
            list: ParakeetWordList(PersonalWords(words), tokenizer: tokenizer), piece: tokenizer.piece,
            score: { ids, _, _, floor in
                let text = tokenizer.decode(ids)
                asked(text)
                let score = scores[text] ?? -.infinity
                return score > floor ? score : -.infinity
            },
            calls: calls)
        #expect(zip(fixed, fixed.dropFirst()).allSatisfy { $0.frame <= $1.frame })
        return tokenizer.decode(fixed.map(\.id))
    }

    @Test func aWordHeardWrongIsPutRight() throws {
        #expect(try fix([" abre", " o", " GTube"], logs: [0, 0, -1.1], list: ["GitHub"], scores: ["GitHub": -4]) == "abre o GitHub")
    }

    @Test func theFullStopStaysAndIsScoredWithTheWord() throws {
        let text = try fix([" abre", " o", " GTube", "."], logs: [0, 0, -1.1, -0.1], list: ["GitHub"], scores: ["GitHub.": -4])
        #expect(text == "abre o GitHub.")
    }

    @Test func whatTheModelFindsUnlikelyIsNotWritten() throws {
        #expect(try fix([" abre", " o", " GTube"], logs: [0, 0, -1.1], list: ["GitHub"], scores: ["GitHub": -15]) == "abre o GTube")
    }

    @Test func aWordTheModelIsSureOfIsNeverAskedAbout() throws {
        var asked: [String] = []
        let text = try fix([" abre", " o", " GTube"], logs: [0, 0, -0.05], list: ["GitHub"], asked: { asked.append($0) }, scores: ["GitHub": -0.1])
        #expect(text == "abre o GTube")
        #expect(asked.isEmpty)
    }

    @Test func aWordThatSoundsLikeNothingOnTheListIsNeverAskedAbout() throws {
        var asked: [String] = []
        let text = try fix([" abre", " o", " guitarra"], logs: [0, 0, -2], list: ["YouTube"], asked: { asked.append($0) }, scores: ["YouTube": 0])
        #expect(text == "abre o guitarra")
        #expect(asked.isEmpty)
    }

    @Test func aWordOfTheListIsNotTradedForAnother() throws {
        #expect(try fix([" abre", " o", " YouTube"], logs: [0, 0, -2], list: ["YouTube", "GitHub", "GTube"],
                        scores: ["GitHub": -0.1, "GTube": -0.1]) == "abre o YouTube")
    }

    @Test func twoWordsThatFitEquallyWellLeaveTheTextAlone() throws {
        // The same sounds, so only the model could tell them apart, and it does not.
        #expect(try fix([" abre", " o", " GTube"], logs: [0, 0, -1.1], list: ["gitub", "gittub"],
                        scores: ["gitub": -3, "gittub": -3.5]) == "abre o GTube")
    }

    @Test func aRivalNobodyHadTimeToAskAboutLeavesTheTextAlone() throws {
        var calls = 0
        let text = try fix([" abre", " o", " GTube"], logs: [0, 0, -1.1], list: ["gitub", "gittub"], calls: { calls },
                           asked: { _ in calls = ParakeetWordFixer.mostCalls }, scores: ["gitub": -3])
        #expect(text == "abre o GTube")
    }

    @Test func theLastWordWaitsWhenTheAudioGoesOn() throws {
        #expect(try fix([" abre", " o", " GTube"], logs: [0, 0, -1.1], list: ["GitHub"], endsHere: false, scores: ["GitHub": -4]) == "abre o GTube")
    }
}

@Suite("Scoring a text over the audio")
struct ParakeetBranchTests {
    /// The state is the text so far. Piece 7 is likely at frame 1 and only there; waiting costs 0.5 a frame.
    private func ask(_ frame: Int, _ text: [Int]) -> ParakeetBranch<[Int]>.Answer {
        .init(durationBin: 1, blank: -0.5, log: { $0 == 7 && frame == 1 ? -0.1 : -9 })
    }

    @Test func takesTheBestMomentForEachPiece() throws {
        let score = try ParakeetBranch<[Int]>([]).score(
            [7], frames: 0..<3, floor: -100, durations: [0, 1, 2, 3, 4], ask: ask, extend: { $0 + [$1] })
        #expect(abs(score - -1.1) < 0.001)
    }

    @Test func givesUpBelowTheFloor() throws {
        let score = try ParakeetBranch<[Int]>([]).score(
            [7], frames: 0..<3, floor: -1, durations: [0, 1, 2, 3, 4], ask: ask, extend: { $0 + [$1] })
        #expect(score == -.infinity)
    }

    @Test func wordsThatBeginAlikeShareTheCalls() throws {
        let root = ParakeetBranch<[Int]>([])
        var extended = 0, asked = 0
        for ids in [[7, 1], [7, 2], [7, 1]] {
            _ = try root.score(ids, frames: 0..<3, floor: -100, durations: [0, 1, 2, 3, 4],
                               ask: { asked += 1; return ask($0, $1) }, extend: { extended += 1; return $0 + [$1] })
        }
        #expect(extended == 3)
        #expect(asked <= 12)
    }
}

/// Says which words came with each reading.
private actor ListeningTranscriber: ParakeetTranscribing {
    private(set) var lists: [PersonalWords?] = []
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        lists.append(nil)
        return ("abre o GTube", 0.9)
    }
    func read(_ samples: [Float], words: PersonalWords) async throws -> ParakeetReading {
        lists.append(words)
        return ParakeetReading(text: "abre o GitHub", confidence: 0.9)
    }
}

@Suite("The person's words in a listening")
struct ParakeetSessionWordsTests {
    private let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

    private func final(_ words: PersonalWords, _ transcriber: ListeningTranscriber) async throws -> String? {
        let session = ParakeetSpeechSession(locale: "pt-BR", format: format, providerID: "parakeet-local", inference: transcriber, words: words)
        try await session.append(AudioChunk(format: format, data: Data(count: 3_200), hostTimeNanos: 0))
        try await session.finishInput()
        await session.cancel()
        var text: String?
        for try await transcript in session.transcripts where transcript.isFinal { text = transcript.text }
        return text
    }

    @Test(.timeLimit(.minutes(5))) func theListGoesWithTheAudio() async throws {
        let transcriber = ListeningTranscriber()
        #expect(try await final(PersonalWords(["GitHub"]), transcriber) == "abre o GitHub")
        #expect(await transcriber.lists == [PersonalWords(["GitHub"])])
    }

    @Test(.timeLimit(.minutes(5))) func anEmptyListTakesTheUsualPath() async throws {
        let transcriber = ListeningTranscriber()
        #expect(try await final(PersonalWords(), transcriber) == "abre o GTube")
        #expect(await transcriber.lists == [nil])
    }
}
