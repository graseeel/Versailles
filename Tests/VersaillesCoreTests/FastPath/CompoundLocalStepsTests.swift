import Foundation
import Testing
@testable import VersaillesCore

private struct NotesAndBrowser: FastPathApplicationResolving {
    let apps: [String: FastPathApplication] = [
        "notas": FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes"),
        "ardia": FastPathApplication(displayName: "Ardia", bundleID: "com.ardia.browser"),
        "safari": FastPathApplication(displayName: "Safari", bundleID: "com.apple.Safari"),
    ]

    func resolveApplication(named name: String) -> FastPathApplication? { apps[TextNormalizer.normalize(name)] }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
}

/// Every part the local path can do runs at once, in order; only the rest goes to a model.
@Suite("Compound request local steps")
struct CompoundLocalStepsTests {
    private let engine = FastPathEngine(appResolver: NotesAndBrowser())
    private let cmdN = try! KeyCombo(key: "n", modifiers: [.command])

    private func evaluate(_ text: String, providerID: String = "keyboard") -> FastPathDecision {
        let now = Date()
        return engine.evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                   startedAt: now, updatedAt: now, providerID: providerID),
            sessionOpen: true, snapshot: nil, lastActionLine: nil
        )
    }

    @Test func requestOpensNotesAndCreatesTheNoteLocallyAndOnlyTheWritingIsLeft() {
        let decision = evaluate("abre o Notas, cria uma nova nota e escreve uma lista de compras")
        #expect(decision.route == .planner)
        #expect(decision.actions == [.openApplication(name: "Notas"), .press(cmdN)])
        #expect(decision.remainder == "escreve uma lista de compras")
        #expect(DirectWriteRequest.instruction(fromRemainder: decision.remainder) == "escreve uma lista de compras")
    }

    @Test func spokenWithoutCommasItSplitsTheSame() {
        let decision = evaluate("abre o notas e crie uma nova nota e escreva uma lista de compras", providerID: "apple")
        #expect(decision.actions.dropFirst() == [.press(cmdN)], "\(decision.actions)")
        #expect(decision.remainder == "escreva uma lista de compras")
    }

    @Test func whenEveryPartIsLocalNoModelIsNeeded() {
        let decision = evaluate("abre o Notas e cria uma nova nota")
        #expect(decision.route == .local)
        #expect(decision.actions == [.openApplication(name: "Notas"), .press(cmdN)])
        #expect(decision.remainder == nil)
    }

    @Test func aNewTabInTheBrowserIsLocalToo() throws {
        let decision = evaluate("abre o Ardia, abre uma nova aba e entra no YouTube")
        #expect(decision.route == .local)
        #expect(decision.actions == [
            .openApplication(name: "Ardia"), .press(try KeyCombo(key: "t", modifiers: [.command])),
            .openURL(URL(string: "https://www.youtube.com")!),
        ])
        #expect(decision.remainder == nil)
    }

    @Test func nothingAfterANonLocalPartBecomesLocal() {
        // The order is kept: "escreve" comes first, so the new note after it is the model's.
        let decision = evaluate("abre o Notas, escreve oi e cria uma nova nota")
        #expect(decision.actions == [.openApplication(name: "Notas")])
        #expect(decision.remainder == "escreve oi e cria uma nova nota")
    }

    @Test func onlyPlainWritingIsDirectWriting() {
        #expect(DirectWriteRequest.instruction(fromRemainder: "anota as ideias da reunião") == "anota as ideias da reunião")
        #expect(DirectWriteRequest.instruction(fromRemainder: "escreve uma lista com arroz e feijão") != nil)
        #expect(DirectWriteRequest.instruction(fromRemainder: "escreve um email e envia para a Ana") == nil)
        #expect(DirectWriteRequest.instruction(fromRemainder: "escreve oi depois fecha") == nil)
        #expect(DirectWriteRequest.instruction(fromRemainder: "entra no YouTube e coloca jazz") == nil)
        #expect(DirectWriteRequest.instruction(fromRemainder: "escreve") == nil)
        #expect(DirectWriteRequest.instruction(fromRemainder: nil) == nil)
    }
}

/// Second slice: "abre o Ardia, entra no YouTube e coloca X". The opening and the search page run locally,
/// the page in the browser just opened; only the choice of the video is left to the model.
@Suite("YouTube search after opening a browser")
struct YouTubeLocalStepsTests {
    private let engine = FastPathEngine(appResolver: NotesAndBrowser())

    private func evaluate(_ text: String) -> FastPathDecision {
        let now = Date()
        return engine.evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                   startedAt: now, updatedAt: now, providerID: "keyboard"),
            sessionOpen: true, snapshot: nil, lastActionLine: nil
        )
    }

    private func search(_ query: String) -> Action {
        var components = URLComponents(string: "https://www.youtube.com/results")!
        components.queryItems = [URLQueryItem(name: "search_query", value: query)]
        return .openURL(components.url!)
    }

    @Test func theSearchPageOpensLocallyAndTheModelChoosesTheVideo() {
        let decision = evaluate("Abre o Ardia, entra no YouTube e coloca Clair de Lune do Debussy")
        #expect(decision.route == .planner)
        #expect(decision.actions == [.openApplication(name: "Ardia"), search("Clair de Lune do Debussy")])
        #expect(decision.remainder == "coloca Clair de Lune do Debussy")
    }

    @Test func aPlainSearchNeedsNoModel() {
        let decision = evaluate("abre o Ardia, entra no YouTube e pesquisa lo-fi para estudar")
        #expect(decision.route == .local)
        #expect(decision.actions == [.openApplication(name: "Ardia"), search("lo-fi para estudar")])
        #expect(decision.remainder == nil)
    }

    @Test func enteringTheSiteOnlyIsLocal() {
        let decision = evaluate("abre o Ardia e entra no YouTube")
        #expect(decision.route == .local)
        #expect(decision.actions == [.openApplication(name: "Ardia"), .openURL(URL(string: "https://www.youtube.com")!)])
    }

    @Test func playOnYouTubeWordOrder() {
        let decision = evaluate("por favor abre o Ardia e depois toca um jazz no YouTube")
        #expect(decision.actions == [.openApplication(name: "Ardia"), search("um jazz")])
        #expect(decision.remainder == "toca um jazz no YouTube")
    }

    @Test func anythingElseAfterTheSiteStaysWithTheModel() {
        for text in [
            "abre o Ardia, entra no YouTube e assina o canal do Debussy",
            "abre o Ardia, entra no YouTube, depois coloca jazz",
        ] {
            let decision = evaluate(text)
            // No local YouTube page: the rest is the model's (or, for "depois …", the decision model's).
            #expect(!decision.actions.contains { if case .openURL = $0 { true } else { false } }, "\(text)")
            #expect(decision.route != .local, "\(text)")
        }
    }

    @Test func withoutABrowserNamedTheSearchOpensLocallyInTheDefaultOne() {
        for (text, query, rest) in [
            ("entra no YouTube e coloca Clair de Lune", "Clair de Lune", "coloca Clair de Lune"),
            ("Versailles, entra no YouTube e coloca Clair de Lune", "Clair de Lune", "coloca Clair de Lune"),
            ("coloca Clair de Lune no YouTube", "Clair de Lune", "coloca Clair de Lune no YouTube"),
        ] {
            let decision = evaluate(text)
            #expect(decision.route == .planner, "\(text)")
            #expect(decision.actions == [search(query)], "\(text)")
            #expect(decision.remainder == rest, "\(text)")
        }
        let plain = evaluate("entra no YouTube e pesquisa jazz")
        #expect(plain.route == .local && plain.actions == [search("jazz")] && plain.remainder == nil)
        let site = evaluate("entra no YouTube")
        #expect(site.route == .local && site.actions == [.openURL(URL(string: "https://www.youtube.com")!)])
    }

    @Test func anyBrowserByNameWorksTheSame() {
        let decision = evaluate("abre o Safari, entra no YouTube e coloca Clair de Lune")
        #expect(decision.actions == [.openApplication(name: "Safari"), search("Clair de Lune")])
        #expect(decision.remainder == "coloca Clair de Lune")
    }
}
