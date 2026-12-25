import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore

/// Three answers of the fast path found by the tester on the installed app (21/12/2026, report 1.5, 2.5, 1.7):
/// an app that is not installed is said so (issue #90) instead of being clicked for; a web address opens in the
/// browser with no model; a name that fits two apps equally well is asked about, not guessed.
@Suite("MissingAppAddressAndTie")
struct MissingAppAddressAndTieTests {
    /// A Mac in Portuguese, the way the test Mac was: system apps carry the English name as an alternate name.
    private let catalog = InstalledAppsCatalog(initialApps: [
        InstalledApp(displayName: "Editor de Texto", bundleID: "com.apple.TextEdit", path: "/System/Applications/TextEdit.app",
                     alternateNames: ["TextEdit"]),
        InstalledApp(displayName: "Dicionário", bundleID: "com.apple.Dictionary", path: "/System/Applications/Dictionary.app",
                     alternateNames: ["Dictionary"]),
        InstalledApp(displayName: "Calculadora", bundleID: "com.apple.calculator", path: "/System/Applications/Calculator.app",
                     alternateNames: ["Calculator"]),
        InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app",
                     alternateNames: ["Notes"]),
        InstalledApp(displayName: "Ajustes do Sistema", bundleID: "com.apple.systempreferences",
                     path: "/System/Applications/System Settings.app", alternateNames: ["System Settings"]),
        InstalledApp(displayName: "Informações do Sistema", bundleID: "com.apple.SystemProfiler",
                     path: "/System/Applications/Utilities/System Information.app", alternateNames: ["System Information"]),
        InstalledApp(displayName: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
        InstalledApp(displayName: "Ardia", bundleID: "dev.test.ardia", path: "/Applications/Ardia.app"),
        InstalledApp(displayName: "Ardea", bundleID: "dev.test.ardea", path: "/Applications/Ardea.app"),
    ])

    private func decide(_ text: String, typed: Bool = true) -> FastPathDecision {
        let now = Date()
        let transcript = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now,
                                    updatedAt: now, providerID: typed ? FastPathEngine.typedProviderID : "apple-speech")
        return FastPathEngine(appResolver: catalog)
            .evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    private func isOpenURL(_ action: Action) -> Bool {
        if case .openURL = action { true } else { false }
    }

    // MARK: 1. An app that does not exist

    @Test(arguments: [
        ("abre o Photoshop Mágico", "Photoshop Mágico"),
        ("Abre o Photoshop Mágico.", "Photoshop Mágico"),
        ("abre o app Zenith Quasar", "Zenith Quasar"),
        ("Pode abrir o aplicativo Frobnitz pra mim?", "Frobnitz"),
        ("open Quantum Notepad", "Quantum Notepad"),
        ("abre o Gerador de Memes 3000", "Gerador de Memes 3000"),
    ])
    func anUnknownAppIsSaidNotFoundWithItsName(_ text: String, _ name: String) {
        for typed in [true, false] {
            let decision = decide(text, typed: typed)
            #expect(decision.route == .local, "\(text)")
            #expect(decision.actions.isEmpty, "\(text)")
            #expect(decision.clarification == .applicationNotFound(name: name), "\(text) typed=\(typed)")
        }
    }

    @Test func theRouterSaysSoWithoutAModelOrAClick() async throws {
        // No decision provider and no text model are given: anything but the local answer would fail.
        let router = TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog))
        let route = try await router.route(
            transcript: RoutingFixtures.transcript("abre o Photoshop Mágico"),
            snapshot: nil, screenImage: nil,
            context: RouterSessionContext(sessionOpen: true), speculated: nil
        )
        guard case let .unableToDecide(message, _) = route else {
            Issue.record("expected the not-found answer, got \(route)")
            return
        }
        #expect(message == "Não achei o app “Photoshop Mágico”."
            || message == "I could not find the app “Photoshop Mágico”.")
    }

    @Test func theMessageNamesTheAppInQuotesInBothLanguages() {
        #expect(SpokenMessages.applicationNotFound(name: "Photoshop Mágico", preferredLanguages: ["pt-BR"])
            == "Não achei o app “Photoshop Mágico”.")
        #expect(SpokenMessages.applicationNotFound(name: "Photoshop Mágico", preferredLanguages: ["en-US"])
            == "I could not find the app “Photoshop Mágico”.")
    }

    /// Requests that are not "open the app called X" must go on as before: to the model or to their own path.
    @Test(arguments: [
        "abre o site do banco", "abre a nota Compras", "abre o arquivo relatório", "abre o arquivo relatorio.pdf",
        "abre a pasta Downloads", "abre o primeiro e-mail", "abre o último", "abre o navegador",
        "abre o aplicativo que eu uso para editar vídeo", "abre isso", "abre a janela de ontem",
        "abre o YouTube", "abre 192.168.0.1", "abre ~/Documentos/ata", "abre a conversa com a Maria",
    ])
    func requestsThatAreNotAnAppAreNotSwallowed(_ text: String) {
        let decision = decide(text)
        #expect(decision.clarification == nil, "\(text)")
        #expect(decision.route != .ignore, "\(text)")
    }

    @Test func aNewTabStillOpensLocally() {
        for text in ["abre uma aba nova", "abre aba nova", "open a new tab"] {
            let decision = decide(text)
            #expect(decision.route == .local && decision.clarification == nil && decision.actions.count == 1, "\(text)")
        }
    }

    // MARK: Apps that do exist keep opening, spelled as people spell them

    @Test(arguments: [
        ("abre o TextEdit", "Editor de Texto"), ("abre o Dicionaro", "Dicionário"),
        ("abre a Calculadora", "Calculadora"), ("open Calculator", "Calculadora"),
        ("abre o Safari", "Safari"), ("abre o Dicionário", "Dicionário"), ("abre as notas", "Notas"),
        ("open Notes", "Notas"), ("abre o Ajustes do Sistema", "Ajustes do Sistema"),
        ("abre o System Settings", "Ajustes do Sistema"), ("abre o System Information", "Informações do Sistema"),
        ("abre o Informações", "Informações do Sistema"), ("abre o Ajustes", "Ajustes do Sistema"),
    ])
    func installedAppsStillOpen(_ text: String, _ app: String) {
        for typed in [true, false] {
            let decision = decide(text, typed: typed)
            #expect(decision.actions == [.openApplication(name: app)], "\(text) typed=\(typed)")
            #expect(decision.clarification == nil, "\(text)")
        }
    }

    @Test func aMisheardAppStillOpensTheClosestOne() {
        // Near misses tie between spellings, not between names: the likeliest opens, as before.
        let decision = decide("abre o Ardeia")
        #expect(decision.actions == [.openApplication(name: "Ardea")])
        #expect(decision.clarification == nil)
    }

    @Test("what is only pointed at goes to the model, never said to be a missing app", arguments: [
        "abre ele", "Abre o mais recente", "Abre a mais nova", "abre o maior", "abre a Wikipédia sobre isso",
        "open it", "Open the biggest one", "open the latest", "Open the Wikipedia page", "open wikipedia about this",
    ])
    func whatIsPointedAtIsTheModels(_ text: String) {
        for typed in [true, false] {
            let decision = decide(text, typed: typed)
            #expect(decision.route == .decision, "\(text) typed=\(typed)")
            #expect(decision.actions.isEmpty && decision.clarification == nil, "\(text) typed=\(typed)")
        }
    }

    /// The normalizer writes "one" as "1".
    @Test func theOneOfAColorIsPointedAtToo() {
        for typed in [true, false] {
            let decision = decide("open the red one", typed: typed)
            #expect(decision.route == .decision && decision.clarification == nil, "typed=\(typed)")
        }
    }

    @Test func anAppReallyCalledSoStillOpens() {
        let named = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Mais Agora", bundleID: "dev.test.maisagora", path: "/Applications/Mais Agora.app"),
            InstalledApp(displayName: "Home Page", bundleID: "dev.test.homepage", path: "/Applications/Home Page.app"),
            InstalledApp(displayName: "Ele", bundleID: "dev.test.ele", path: "/Applications/Ele.app"),
        ])
        let now = Date()
        for (text, app) in [("abre o Mais Agora", "Mais Agora"), ("open Home Page", "Home Page"), ("abre ele", "Ele")] {
            let transcript = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now,
                                        updatedAt: now, providerID: FastPathEngine.typedProviderID)
            let decision = FastPathEngine(appResolver: named)
                .evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
            #expect(decision.actions == [.openApplication(name: app)], "\(text)")
        }
        // A superlative is pointed at only after "the": this one is a name.
        #expect(decide("open Best Buy").clarification == .applicationNotFound(name: "Best Buy"))
    }

    @Test func searchesOnSitesAreUntouched() {
        let youtube = decide("pesquisa palácio de Versalhes no YouTube")
        #expect(youtube.route == .local && youtube.clarification == nil)
        #expect(youtube.actions.count == 1 && isOpenURL(youtube.actions[0]))
        let google = decide("pesquisa clima em Curitiba no Google")
        #expect(google.actions.count == 1 && isOpenURL(google.actions[0]))
    }

    // MARK: 2. An address

    @Test(arguments: [
        ("abre o site example.com", "https://example.com"),
        ("abre example.com", "https://example.com"),
        ("abre o site example.com.", "https://example.com"),
        ("Abre o site Example.com, por favor", "https://example.com"),
        ("open example.com", "https://example.com"),
        ("abre o site exemplo.com.br", "https://exemplo.com.br"),
        ("abre https://example.com/noticias?id=3", "https://example.com/noticias?id=3"),
        ("abre http://example.org", "http://example.org"),
        ("abre o site notas.md", "https://notas.md"),
    ])
    func anAddressOpensInTheBrowser(_ text: String, _ url: String) {
        for typed in [true, false] {
            let decision = decide(text, typed: typed)
            #expect(decision.route == .local, "\(text)")
            #expect(decision.clarification == nil, "\(text)")
            #expect(decision.actions == [.openURL(URL(string: url)!)], "\(text) typed=\(typed)")
        }
    }

    @Test func aFileNameIsNotAnAddress() {
        for text in ["abre notas.md", "abre script.py", "abre relatorio.pdf", "abre backup.zip", "abre foto.jpg"] {
            let decision = decide(text)
            #expect(!decision.actions.contains(where: isOpenURL), "\(text)")
            #expect(decision.clarification == nil, "\(text)")
        }
    }

    @Test(arguments: [
        "abre javascript:alert(1)", "abre o site javascript:alert(document.cookie)", "abre file:///etc/passwd",
        "abre o site file:///Users/x/.ssh/id_rsa", "abre data:text/html,<script>alert(1)</script>",
        "abre vbscript:msgbox(1)", "abre ftp://example.com/a", "abre ssh://host", "open JavaScript:alert(1)",
    ])
    func dangerousSchemesAreRefused(_ text: String) {
        let decision = decide(text)
        #expect(decision.route == .local, "\(text)")
        #expect(decision.actions.isEmpty, "\(text)")
        guard case .unsupportedAddress? = decision.clarification else {
            Issue.record("expected the address to be refused: \(text) -> \(String(describing: decision.clarification))")
            return
        }
    }

    @Test func aHostWithCredentialsIsNotTheSiteItSaysFirst() {
        for text in ["abre paypal.com@evil.com", "abre o site https://paypal.com@evil.com", "abre https://user:pw@example.com"] {
            let decision = decide(text)
            #expect(!decision.actions.contains(where: isOpenURL), "\(text)")
        }
    }

    @Test func aWordWithoutAValidTopLevelDomainIsNotAnAddress() {
        for text in ["abre o site example.invalidtld", "abre exemplo.naoexiste", "abre 192.168.0.1", "abre example."] {
            let decision = decide(text)
            #expect(!decision.actions.contains(where: isOpenURL), "\(text)")
        }
    }

    @Test func theAddressGoesThroughTheSafetyGate() async throws {
        let router = TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog))
        let route = try await router.route(
            transcript: RoutingFixtures.transcript("abre o site example.com"),
            snapshot: nil, screenImage: nil,
            context: RouterSessionContext(sessionOpen: true), speculated: nil
        )
        guard case let .steps(steps, _, kind) = route, let step = steps.first else {
            Issue.record("expected one step to run, got \(route)")
            return
        }
        #expect(kind == .local)
        #expect(steps.map(\.action) == [.openURL(URL(string: "https://example.com")!)])
        #expect(step.origin == .fastPath)
        let evaluation = SafetyGate().evaluate(
            step: step, context: SafetyContext(target: TargetContext(), now: Date()), taint: .clean,
            bundleIdentifier: nil, applicationDisplayName: nil, applicationNameFromUserRequest: false
        )
        #expect(evaluation.verdict == .allow)
    }

    @Test func aSecretInTheAddressIsStillBlockedByTheGate() async throws {
        let router = TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog))
        let route = try await router.route(
            transcript: RoutingFixtures.transcript("abre https://example.com/?api_key=sk-live-4eC39HqLyjWDarjtT1zdp7dc"),
            snapshot: nil, screenImage: nil,
            context: RouterSessionContext(sessionOpen: true), speculated: nil
        )
        guard case let .steps(steps, _, _) = route, let step = steps.first else { return }
        let evaluation = SafetyGate().evaluate(
            step: step, context: SafetyContext(target: TargetContext(), now: Date()), taint: .clean,
            bundleIdentifier: nil, applicationDisplayName: nil, applicationNameFromUserRequest: false
        )
        #expect(evaluation.verdict != .allow)
    }

    // MARK: 3. A name that fits two apps

    @Test func twoAppsTiedOnTheNameAreAskedAbout() {
        for typed in [true, false] {
            let decision = decide("abre o System", typed: typed)
            #expect(decision.route == .local && decision.actions.isEmpty, "typed=\(typed)")
            guard case let .chooseApplication(heard, options)? = decision.clarification else {
                Issue.record("expected a question, got \(String(describing: decision.clarification))")
                return
            }
            #expect(heard == "system")
            #expect(options.map(\.displayName) == ["Ajustes do Sistema", "Informações do Sistema"])
        }
    }

    @Test func theQuestionIsShortAndNamesBothApps() {
        let options = [FastPathApplication(displayName: "Ajustes do Sistema", bundleID: "a"),
                       FastPathApplication(displayName: "Informações do Sistema", bundleID: "b")]
        #expect(SpokenMessages.chooseApplication(options: options, preferredLanguages: ["pt-BR"])
            == "Qual: Ajustes do Sistema ou Informações do Sistema?")
        #expect(SpokenMessages.chooseApplication(options: options, preferredLanguages: ["en-US"])
            == "Which one: Ajustes do Sistema or Informações do Sistema?")
    }

    @Test func theRouterAsksWithoutOpeningAnything() async throws {
        let router = TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog))
        let route = try await router.route(
            transcript: RoutingFixtures.transcript("abre o System"),
            snapshot: nil, screenImage: nil,
            context: RouterSessionContext(sessionOpen: true), speculated: nil
        )
        guard case let .unableToDecide(message, _) = route else {
            Issue.record("expected the question, got \(route)")
            return
        }
        #expect(message.contains("Ajustes do Sistema") && message.contains("Informações do Sistema"))
    }

    @Test func aClearlyBetterNameOpensWithoutAsking() {
        // "Ajustes" is the start of one app's name only; "Safari" is one app; a full name beats a longer one.
        for (text, app) in [("abre o Ajustes", "Ajustes do Sistema"), ("abre o Safari", "Safari"),
                            ("abre o Informações do Sistema", "Informações do Sistema")] {
            let decision = decide(text)
            #expect(decision.actions == [.openApplication(name: app)], "\(text)")
        }
    }
}
