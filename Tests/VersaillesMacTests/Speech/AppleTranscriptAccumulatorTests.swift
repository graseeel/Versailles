import Testing
@testable import VersaillesMac

/// Raw `SpeechTranscriber` results for "abre as notas … crie uma nova nota … e escreva …" with 2.5 s and 3 s
/// pauses, as the real transcriber published them on 20/12/2026:
/// over each pause it finalized a range, and the next results carried only the new range, with a leading space.
@Suite("Apple transcript accumulation")
struct AppleTranscriptAccumulatorTests {
    static let longPauseResults: [(text: String, isFinal: Bool)] = [
        ("Abre", false), ("Abre as", false), ("Abre as notas", false),
        ("Abre as notas", true),
        (" cri", false), (" crie", false), (" crie uma", false), (" crie uma nova", false), (" crie uma nova nota", false),
        (" crie uma nova nota", true),
        (" e", false), (" e escreva", false), (" e escreva uma lista de compras", false),
        (" e escreva uma lista de compras.", false),
        (" e escreva uma lista de compras.", true),
    ]

    /// Before the fix every result was published as is: the range finalized over the pause looked like the end
    /// of the speech ("Abre as notas" as the final), and the partials after it held only " crie …".
    @Test func eachResultIsAPartialOfTheWholeUtterance() {
        var accumulator = AppleTranscriptAccumulator()
        let published = Self.longPauseResults.map { accumulator.ingest($0.text, isFinal: $0.isFinal) }
        #expect(published[3] == "Abre as notas")
        #expect(published[5] == "Abre as notas crie")
        #expect(published[9] == "Abre as notas crie uma nova nota")
        #expect(published[12] == "Abre as notas crie uma nova nota e escreva uma lista de compras")
        #expect(accumulator.current == "Abre as notas crie uma nova nota e escreva uma lista de compras.")
        // Every published text extends the previous one: the live segmenter never sees words vanish.
        for (previous, next) in zip(published, published.dropFirst()) {
            #expect(next.hasPrefix(String(previous.prefix(previous.count - 3))), "\(previous) → \(next)")
        }
        accumulator.reset()
        #expect(accumulator.current.isEmpty)
    }

    @Test func aRangeWithoutItsOwnSpaceStillGetsOne() {
        var accumulator = AppleTranscriptAccumulator()
        _ = accumulator.ingest("Abre as notas", isFinal: true)
        #expect(accumulator.ingest("crie", isFinal: false) == "Abre as notas crie")
    }

    @Test func aVolatileRangeIsReplacedNotAppended() {
        var accumulator = AppleTranscriptAccumulator()
        _ = accumulator.ingest("Abre o Not", isFinal: false)
        #expect(accumulator.ingest("Abre as notas", isFinal: false) == "Abre as notas")
    }
}
