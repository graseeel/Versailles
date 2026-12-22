import Foundation
import Testing
@testable import VersaillesCore

private struct NotesCatalog: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        switch TextNormalizer.normalize(name) {
        case "notas": FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes")
        default: nil
        }
    }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
}

/// The local grammar after the voice test of 21/12/2026 (15h25 and 15h27): the words as the on-device recognizer
/// wrote them, not as a person would type them.
@Suite("Voice test 15h25/15h27: what the grammar reads")
struct VoiceTest1525FastPathTests {
    private let engine = FastPathEngine(appResolver: NotesCatalog())

    private func evaluate(_ text: String) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return engine.evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                   startedAt: now, updatedAt: now, providerID: "apple"),
            sessionOpen: true, snapshot: nil, lastActionLine: nil
        )
    }

    // MARK: - Continuous scroll as the recognizer heard it (15h27)

    @Test("'continue enrolando a tela até eu mudar para' is the continuous scroll down")
    func misheardContinuousScrollIsStillContinuous() {
        for text in [
            "continue enrolando a tela até eu mudar para",
            "Continue rolando a página até eu mandar parar.",
            "continua rolando a página até eu mandar parar",
            "continua rolando pra baixo até eu falar pare",
            "rola a tela até eu falar pare",
            "segue descendo até eu dizer chega",
            "keep scrolling down until I say stop",
        ] {
            let decision = evaluate(text)
            #expect(decision.route == .local, "\(text)")
            #expect(decision.intent == .scrollContinuously(up: false), "\(text): \(String(describing: decision.intent))")
        }
        #expect(evaluate("continua rolando pra cima até eu falar pare").intent == .scrollContinuously(up: true))
        #expect(evaluate("vai subindo a página sem parar").intent == .scrollContinuously(up: true))
    }

    @Test("a continuous scroll with another clause, or a one-off scroll, is not a loop")
    func notContinuous() {
        for text in ["rola pra baixo", "continua rolando e clica no primeiro", "continua rolando em tela cheia", "rola até o fim da página"] {
            #expect(evaluate(text).intent != .scrollContinuously(up: false), "\(text)")
            #expect(evaluate(text).intent != .scrollContinuously(up: true), "\(text)")
        }
    }

    // MARK: - The search term (15h25)

    private func searchQuery(_ text: String) -> String? {
        guard case let .openURL(url)? = evaluate(text).actions.first,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        return items.first?.value
    }

    @Test("only the name of what to play is searched, not the words around it")
    func searchTermIsTheNameOnly() {
        #expect(searchQuery("coloque a música Lua Clara que está ali no YouTube") == "Lua Clara")
        #expect(searchQuery("Coloca a música Lua Clara ali no YouTube.") == "Lua Clara")
        #expect(searchQuery("toca o vídeo chamado Lumière no YouTube") == "Lumière")
        #expect(searchQuery("entra no YouTube e coloca a música Lua Clara que tá aí") == "Lua Clara")
        #expect(searchQuery("pesquisa a música Lua Clara aqui no YouTube") == "Lua Clara")
        #expect(searchQuery("play the song Lua Clara on YouTube") == "Lua Clara")
    }

    @Test("names that only look like pointers or articles are kept")
    func namesAreKept() {
        #expect(searchQuery("coloca O Rappa no YouTube") == "O Rappa")
        #expect(searchQuery("pesquisa lo-fi para estudar no YouTube") == "lo-fi para estudar")
        #expect(searchQuery("coloca a música no YouTube") == "a música")
        #expect(searchQuery("pesquisa vídeos de gato no YouTube") == "vídeos de gato")
    }

    // MARK: - First-person verbs at a clause start (15h25)

    @Test("the recognizer's first-person verbs are read as the request at a clause start, and only there")
    func firstPersonVerbs() {
        #expect(SpokenImperatives.canonical("Abro as notas no meu Mac. Crio uma nova nota. E escrevo um resumo.")
            == "Abre as notas no meu Mac. Cria uma nova nota. E escreve um resumo.")
        #expect(SpokenImperatives.canonical("abro as notas e crio uma nova nota") == "abre as notas e cria uma nova nota")
        // Not at a clause start: the words stay.
        #expect(SpokenImperatives.canonical("eu abro as notas todo dia") == "eu abro as notas todo dia")
        #expect(SpokenImperatives.canonical("escreve que eu crio depois") == "escreve que eu crio depois")
        #expect(SpokenImperatives.canonical("") == "")
    }

    @Test("'Abro as notas no meu Mac' opens Notes once read as the request")
    func misheardOpenOpensNotes() {
        let decision = evaluate(SpokenImperatives.canonical("Abro as notas no meu Mac"))
        #expect(decision.addressed)
        #expect(decision.actions.first == .openApplication(name: "Notas"), "\(decision)")
    }
}
