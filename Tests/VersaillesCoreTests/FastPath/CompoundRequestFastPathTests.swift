import Foundation
import Testing
@testable import VersaillesCore

/// Installed apps for these tests: the person's browser and Notes, by its Portuguese name.
private struct CompoundCatalog: FastPathApplicationResolving {
    let apps: [String: FastPathApplication] = [
        "ardia": FastPathApplication(displayName: "Ardia", bundleID: "dev.test.ardia"),
        "notas": FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes"),
        "safari": FastPathApplication(displayName: "Safari", bundleID: "com.apple.Safari"),
    ]

    func resolveApplication(named name: String) -> FastPathApplication? {
        apps[TextNormalizer.normalize(name)]
    }

    func resolveExactApplication(named name: String) -> FastPathApplication? {
        resolveApplication(named: name)
    }
}

@Suite("CompoundRequestFastPath")
struct CompoundRequestFastPathTests {
    private let engine = FastPathEngine(appResolver: CompoundCatalog())

    private func transcript(_ text: String, providerID: String = "keyboard") -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(
            id: UUID(), text: text, isFinal: true, locale: "pt-BR",
            startedAt: now, updatedAt: now, providerID: providerID
        )
    }

    private func evaluate(_ text: String, providerID: String = "keyboard", sessionOpen: Bool = true) -> FastPathDecision {
        engine.evaluate(
            transcript: transcript(text, providerID: providerID),
            sessionOpen: sessionOpen, snapshot: nil, lastActionLine: nil
        )
    }

    // MARK: The request from the field log (build 17:27)

    @Test func openingTheBrowserRunsLocallyAndTheRestGoesToTheModel() {
        let decision = evaluate("Abre o Ardia, entra no YouTube e coloca Clair de Lune do Debussy")
        #expect(decision.addressed)
        #expect(decision.route == .planner)
        // The search page opens locally too, in the browser just opened.
        #expect(decision.actions == [
            .openApplication(name: "Ardia"),
            .openURL(URL(string: "https://www.youtube.com/results?search_query=Clair%20de%20Lune%20do%20Debussy")!),
        ])
        // The rest keeps the person's own words: accents, case and the song's name.
        #expect(decision.remainder == "coloca Clair de Lune do Debussy")
    }

    @Test func openingNotesKeepsTheTextToWrite() {
        let decision = evaluate("abre o Notas e escreve uma lista de compras")
        #expect(decision.route == .planner)
        #expect(decision.actions == [.openApplication(name: "Notas")])
        #expect(decision.remainder == "escreve uma lista de compras")
    }

    @Test func politeLeadInsAndConnectorsDoNotLoseTheRest() {
        let decision = evaluate("por favor abre o Ardia e depois toca um jazz no YouTube")
        #expect(decision.actions.first == .openApplication(name: "Ardia"))
        #expect(decision.remainder == "toca um jazz no YouTube")
    }

    @Test func anUnknownFirstAppLeavesTheWholeRequestToTheModel() {
        // Nothing local can be trusted: no step runs and the request is not cut.
        let decision = evaluate("abre o Figmento e cria um quadro novo")
        #expect(decision.route == .planner)
        #expect(decision.actions.isEmpty)
        #expect(decision.remainder == nil)
    }

    @Test func twoAppsInARowStayWithTheModel() {
        // "abre o Safari e o Ardia": the rest is not a task of its own; the planner sees it whole.
        let decision = evaluate("abre o Safari e o Ardia")
        #expect(decision.route == .planner)
        #expect(decision.actions == [.openApplication(name: "Safari")])
        #expect(decision.remainder == "o Ardia")
    }

    // MARK: Web searches on a named site

    @Test func aGoogleSearchOpensTheResultsPage() throws {
        let decision = evaluate("pesquisa no Google o clima de amanhã")
        #expect(decision.route == .local)
        let action = try #require(decision.actions.first)
        guard case let .openURL(url) = action else {
            Issue.record("expected open-url, got \(action)")
            return
        }
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.host == "www.google.com")
        #expect(components.path == "/search")
        #expect(components.queryItems?.first { $0.name == "q" }?.value == "o clima de amanhã")
    }

    @Test func theSiteMayComeAfterTheQuery() throws {
        let decision = evaluate("procura receita de bolo de cenoura no YouTube")
        guard case let .openURL(url)? = decision.actions.first else {
            Issue.record("expected open-url, got \(decision.actions)")
            return
        }
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.host == "www.youtube.com")
        #expect(components.queryItems?.first { $0.name == "search_query" }?.value == "receita de bolo de cenoura")
    }

    @Test func aPlusSignInTheQueryIsNotReadAsASpace() throws {
        let decision = evaluate("pesquisa no Google c++ tutorial")
        guard case let .openURL(url)? = decision.actions.first else {
            Issue.record("expected open-url")
            return
        }
        #expect(url.absoluteString.contains("c%2B%2B"))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.first?.value == "c++ tutorial")
    }

    @Test func openingTheBrowserAndSearchingNeedsNoModel() {
        let decision = evaluate("abre o Ardia e pesquisa no Google o clima de amanhã")
        #expect(decision.route == .local)
        #expect(decision.actions.count == 2)
        #expect(decision.actions.first == .openApplication(name: "Ardia"))
        if case .openURL = decision.actions.last {} else { Issue.record("expected open-url second") }
    }

    @Test func aSearchWithMoreToDoStaysWithTheModel() {
        let decision = evaluate("pesquisa no Google o clima e abre o primeiro resultado")
        #expect(decision.route == .planner)
        #expect(decision.actions.isEmpty)
    }

    @Test func aSearchWithoutASiteStaysWithTheModel() {
        let decision = evaluate("pesquisa o clima de amanhã")
        #expect(decision.route == .planner)
        #expect(decision.actions.isEmpty)
    }

    // MARK: Typed text is for the assistant

    @Test func typedRequestsAreAddressedWhateverTheirFirstWord() {
        let typed = evaluate("toca uma música calma", providerID: "keyboard", sessionOpen: false)
        #expect(typed.addressed)
        #expect(typed.route == .planner)
        // The microphone keeps its side-conversation filter outside a session.
        let heard = evaluate("toca uma música calma", providerID: "apple-speech", sessionOpen: false)
        #expect(!heard.addressed)
        #expect(heard.route == .ignore)
    }

    @Test func spokenTaskVerbsCountAsCommandsInASession() {
        for text in ["coloca uma música no YouTube", "entra no site do banco", "mostra minhas fotos de ontem"] {
            let decision = evaluate(text, providerID: "apple-speech", sessionOpen: true)
            #expect(decision.addressed, "\(text)")
            #expect(decision.route != .ignore, "\(text)")
        }
    }
}
