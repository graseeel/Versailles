import Foundation
import Testing
@testable import VersaillesCore

/// "pare" as the recognizer writes it ("pari") stops, for the shortcut and for an open microphone.
@Suite("A 'pare' the recognizer misspells")
struct MisheardStopTests {
    private func decide(_ text: String, _ origin: RequestOrigin) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return FastPathEngine().evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now,
                                   updatedAt: now, providerID: "apple", origin: origin),
            sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    @Test("it stops, and is no task for the model", arguments: [
        "pari", "parem", "paro", "Pari!", "pari pari", "por favor, pari", "pari agora", "parem com isso",
        "pari de rolar",
    ])
    func stops(_ text: String) {
        #expect(decide(text, .shortcut).stop)
        #expect(decide(text, .openMicrophone).stop)
    }

    @Test("a sentence that only begins with such a word is no stop", arguments: [
        "paro de trabalhar às seis", "paro o carro na garagem", "pari o vídeo", "Paris amanhã",
    ])
    func sentences(_ text: String) {
        #expect(!decide(text, .shortcut).stop)
    }
}
