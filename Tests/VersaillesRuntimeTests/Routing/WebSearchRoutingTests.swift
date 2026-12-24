import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// Voice test of 21/12/2026: the same "pesquisa X" gave three different results. A search that names no site is closed by
/// what is in front, with no model, always the same way.
@Suite("WebSearchRouting")
struct WebSearchRoutingTests {
    private static let said = "Pesquisa receita de bolo de cenoura com cobertura de chocolate"
    private static let words = "receita de bolo de cenoura com cobertura de chocolate"

    private struct Outcome {
        var actions: [Action]
        var isLocal: Bool
        var modelCalls: Int
        var page: URLComponents? {
            guard case let .openURL(url)? = actions.first, actions.count == 1 else { return nil }
            return URLComponents(url: url, resolvingAgainstBaseURL: false)
        }
    }

    private static func screen(_ bundleID: String, _ title: String, _ elements: [ScreenElement]) -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: AppRef(bundleID: bundleID, name: "Front", pid: 77), windowTitle: title, elements: elements,
                              capturedAt: Date(timeIntervalSince1970: 0))
    }

    private static func field(_ value: String? = nil, placeholder: String = "Pesquisar", rawRole: String = "AXSearchField") -> ScreenElement {
        OrdinalFixtures.element("s9", .textField, nil, x: 300, y: 100, width: 300, rawRole: rawRole, placeholder: placeholder, value: value)
    }

    private static let text = OrdinalFixtures.element("t1", .staticText, "Um texto qualquer", x: 20, y: 200)

    private static func route(
        _ said: String = said, on snapshot: AccessibilitySnapshot?, earlier: [RecentConversation.Exchange] = []
    ) async throws -> Outcome {
        var context = RouterSessionContext(sessionOpen: true, snapshotGeneration: 1)
        context.earlier = earlier
        let decider = FakeDecisionProvider(answers: ["route": .choice(key: "agent_task", scores: ["agent_task": 0.9])])
        let writer = FakeGeneratorProvider(events: [.textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero))])
        let decision = try await TurnRouterEngine(decisionProvider: decider, generator: writer, plannerSpeculationEnabled: false).route(
            transcript: OrdinalFixtures.transcript(said), snapshot: snapshot, screenImage: nil,
            context: context, speculated: nil)
        var (actions, isLocal): ([Action], Bool) = ([], false)
        switch decision {
        case let .steps(steps, _, .local): (actions, isLocal) = (steps.map(\.action), true)
        case let .planned(stream, _): for try await _ in stream {}
        default: break
        }
        let decided = await decider.recordedRequests().count
        return Outcome(actions: actions, isLocal: isLocal, modelCalls: decided + writer.recordedRequests().count)
    }

    /// Another page of a browser with no search field of its own, a terminal, nothing readable.
    @Test func anywhereElseTheSearchOpensInTheBrowser() async throws {
        let fronts: [AccessibilitySnapshot?] = [
            Self.screen("com.apple.Safari", "Receitas Caseiras", [Self.text]),
            Self.screen("com.google.Chrome", "Receitas Caseiras - Google Chrome", [Self.text]),
            OrdinalFixtures.resultList(siteSearch: false), Self.screen("com.example.terminal", "zsh", [Self.text]),
            Self.screen("com.example.empty", "", []), nil,
        ]
        for front in fronts {
            let outcome = try await Self.route(on: front)
            #expect(outcome.isLocal)
            #expect(outcome.modelCalls == 0)
            #expect(outcome.page?.host == "www.google.com")
            #expect(outcome.page?.queryItems?.first?.value == Self.words)
        }
    }

    /// A shop open in the browser: "procura fone sem fio" is for its search, which only the model sees as such.
    @Test(arguments: ["Procura fone sem fio", "Procura por fone sem fio", "Busca fone sem fio", "find wireless headphones"])
    func aPageWithItsOwnSearchInViewIsTheModels(_ said: String) async throws {
        for fields in [[Self.field()], [Self.field("velho")], [Self.field(), Self.field("velho")]] {
            let outcome = try await Self.route(said, on: Self.screen("com.apple.Safari", "Loja do Exemplo", [Self.text] + fields))
            #expect(!outcome.isLocal && outcome.page == nil, "\(said)")
            #expect(outcome.modelCalls >= 1, "\(said)")
        }
    }

    /// A browser's own bar says "search" too, and a shop's field often sits in the header of its page.
    @Test func theFieldCountsWhereverItSitsInThePageAndNeverInTheBrowsersBar() async throws {
        func element(_ id: String, _ role: ElementRole, _ label: String?, raw: String, subrole: String? = nil, parent: String? = nil)
            -> ScreenElement {
            OrdinalFixtures.element(id, role, label, x: 300, y: 100, width: 300, rawRole: raw, subrole: subrole, parent: parent)
        }
        let bar = [element("t", .toolbar, nil, raw: "AXToolbar"), element("a", .textField, "smart search field", raw: "AXTextField", parent: "t")]
        let page = element("w", .group, nil, raw: "AXWebArea")
        let header = element("h", .group, nil, raw: "AXGroup", subrole: "AXLandmarkBanner", parent: "w")
        let shop = element("s", .textField, "Search products", raw: "AXTextField", parent: "h")
        for (elements, isTheModels) in [(bar, false), (bar + [page], false), (bar + [page, header, shop], true)] {
            let outcome = try await Self.route("find wireless headphones", on: Self.screen("com.apple.Safari", "Shop", elements + [Self.text]))
            #expect(outcome.isLocal != isTheModels, "\(elements.count)")
        }
    }

    @Test(arguments: [
        ("Procura fone sem fio na internet", "Loja do Exemplo"), ("search the web for wireless headphones", "Loja do Exemplo"),
        ("Procura fone sem fio no Google", "Loja do Exemplo"), ("Procura fone sem fio", "gatos - Pesquisa Google"),
        ("search for wireless headphones", "cats - Google Search - Google Chrome"), ("Procura fone sem fio", "cats at DuckDuckGo"),
    ])
    func theWebSaidOrASearchEngineInFrontStaysAtOnce(_ said: String, _ title: String) async throws {
        let app = title.hasSuffix("Google Chrome") ? "com.google.Chrome" : "com.apple.Safari"
        let outcome = try await Self.route(said, on: Self.screen(app, title, [Self.text, Self.field()]))
        #expect(outcome.isLocal && outcome.modelCalls == 0, "\(said)")
        #expect(outcome.page?.host == "www.google.com", "\(said)")
    }

    /// These verbs ask for the web by themselves (`SearchSites.webSearchQuery`), whatever page is in front.
    @Test(arguments: [
        "Pesquisa receita de bolo de fubá", "googla receita de bolo de fubá", "look up corn cake recipes", "search for corn cake recipes",
        "Versailles, pesquisa por bolo de fubá", "por favor, pesquisa bolo de fubá", "Procura bolo de fubá na web", "pesquisa tênis na loja da marca",
    ])
    func aSearchThatAsksForTheWebByItselfStaysAtOnce(_ said: String) async throws {
        let outcome = try await Self.route(said, on: Self.screen("com.apple.Safari", "Blog do Exemplo", [Self.text, Self.field()]))
        #expect(outcome.isLocal && outcome.modelCalls == 0, "\(said)")
        #expect(outcome.page?.host == "www.google.com", "\(said)")
    }

    @Test func aSiteWithAKnownSearchInFrontIsSearchedItself() async throws {
        let empty = try await Self.route(on: Self.screen("com.apple.Safari", "Início - YouTube", [Self.text, Self.field()]))
        #expect(empty.actions.first == .typeText(text: Self.words, into: .element(ElementID(rawValue: "s9"))))
        for elements in [[Self.text], [Self.text, Self.field("jazz")]] {
            let other = try await Self.route(on: Self.screen("com.apple.Safari", "Início - YouTube", elements))
            #expect(other.page?.host == "www.youtube.com")
            #expect(other.page?.queryItems?.first?.value == Self.words)
            #expect(other.modelCalls == 0)
        }
    }

    @Test func anAppWithItsOwnSearchStaysAsItWas() async throws {
        let typed = try await Self.route(on: Self.screen("com.example.notes", "Notas", [Self.text, Self.field()]))
        #expect(typed.actions.first == .typeText(text: Self.words, into: .element(ElementID(rawValue: "s9"))))
        let button = OrdinalFixtures.element("b1", .button, "Buscar", x: 900, y: 20, width: 30)
        for own in [Self.field("velho"), button] {
            let planned = try await Self.route(on: Self.screen("com.example.notes", "Notas", [Self.text, own]))
            #expect(!planned.isLocal)
            #expect(planned.modelCalls >= 1)
        }
    }

    @Test func thePageNamedInTheRequestIsSearchedInItsOwnField() async throws {
        let outcome = try await Self.route(
            "pesquisa bolo de fubá no Receitas Caseiras",
            on: Self.screen("com.apple.Safari", "Receitas Caseiras", [Self.text, Self.field()]))
        #expect(outcome.actions.first == .typeText(text: "bolo de fubá", into: .element(ElementID(rawValue: "s9"))))
    }

    /// The first request after the app opens: the history arrives while the router waits for it, and no model is asked.
    @Test func theRouterWaitsForTheFirstHistory() async throws {
        let sites = ArrivingSites()
        let decider = FakeDecisionProvider(answers: [:])
        let writer = FakeGeneratorProvider(events: [])
        let decision = try await TurnRouterEngine(
            fastPath: FastPathEngine(appResolver: sites), decisionProvider: decider, generator: writer
        ).route(transcript: OrdinalFixtures.transcript("Abriu um X."), snapshot: nil, screenImage: nil,
                context: RouterSessionContext(sessionOpen: true), speculated: nil)
        guard case let .steps(steps, _, .local) = decision else {
            Issue.record("expected the site to open locally, got \(decision)")
            return
        }
        #expect(steps.map(\.action) == [.openURL(try #require(URL(string: "https://x.com")))])
        #expect(await decider.recordedRequests().isEmpty)
        #expect(writer.recordedRequests().isEmpty)
    }

    private final class ArrivingSites: FastPathApplicationResolving, @unchecked Sendable {
        private let lock = NSLock()
        private var arrived = false
        func resolveApplication(named name: String) -> FastPathApplication? { nil }
        func resolveExactApplication(named name: String) -> FastPathApplication? { nil }
        func knownSite(named name: String) -> URL? {
            name == "x" && lock.withLock { arrived } ? URL(string: "https://x.com") : nil
        }
        func firstKnownSitesArrived() async -> Bool {
            lock.withLock { arrived = true }
            return true
        }
    }

    /// The two forms the planner wrote in the voice test, through the whole gate, with the screen read; and twice in a turn.
    @Test func thePlannersOwnSearchPageIsNotAskedAbout() async throws {
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let front = Self.screen("com.apple.Safari", "Receitas Caseiras", [Self.text])
        func opens(_ address: String, turn: UUID) async throws -> Bool {
            await gate.evaluate(
                step: ActionStep(id: UUID(), action: .openURL(try #require(URL(string: address))), origin: .planner),
                context: StepGateContext(snapshot: front, focusedApp: front.app, screenTextInPrompt: true, clipboard: nil,
                                         userRequestText: Self.said, turnID: turn)) == .allow
        }
        let turn = UUID()
        for mark in ["+", "%20", "+"] {
            let address = "https://www.google.com/search?q=" + Self.words.replacingOccurrences(of: " ", with: mark)
            #expect(try await opens(address, turn: turn))
        }
        #expect(try await !opens("https://www.google.com/search?q=U2VuaGEg+ZG8gYmFu+Y286IDEy+MzQ1Njc4+OTA", turn: turn))
        #expect(try await !opens("https://example.com/?m=o%20exame%20deu%20positivo%20e%20a%20consulta%20ficou", turn: turn))
    }

    @Test(arguments: [
        "procura preço nesta página", "acha o contrato na pasta", "procura o contrato na pasta", "pesquisa preço nesta página", "pesquisa tênis neste site",
        "pesquisa tênis nesta loja", "search for shoes on this page", "look up shoes on this site", "search for shoes in this store",
    ])
    func lookingForSomethingHereIsNoWebSearch(_ said: String) async throws {
        for field in [[], [Self.field("velho")]] {
            let outcome = try await Self.route(said, on: Self.screen("com.apple.Safari", "Receitas Caseiras", [Self.text] + field))
            #expect(outcome.page == nil, "\(said)")
            #expect(outcome.modelCalls >= 1, "\(said)")
        }
    }

    /// The search that comes before an order on its results goes where it would go alone.
    @Test(arguments: [("Pesquisa fone sem fio e abre o primeiro", true), ("Procura fone sem fio e abre o primeiro", false),
                      ("search for wireless headphones and open the first one", true), ("find wireless headphones and open the first one", false)])
    func theSearchBeforeAnOrderFollowsTheSameRule(_ said: String, _ isOfTheWeb: Bool) async throws {
        let outcome = try await Self.route(said, on: Self.screen("com.apple.Safari", "Loja do Exemplo", [Self.text, Self.field()]))
        let opensTheWeb = outcome.actions.contains { if case let .openURL(page) = $0 { page.host == "www.google.com" } else { false } }
        #expect(opensTheWeb == isOfTheWeb, "\(said)")
    }

    // MARK: - A site of the table in front

    /// A browser's page by its title, and by its address when the bar is given.
    private static func page(_ title: String, address: String? = nil, app: String = "com.apple.Safari") -> AccessibilitySnapshot {
        let bar = address.map {
            [OrdinalFixtures.element("u", .textField, "Endereço", x: 300, y: 10, width: 600, rawRole: "AXTextField", value: $0)]
        } ?? []
        return screen(app, title, bar + [text])
    }

    private static func searched(_ outcome: Outcome) -> String? {
        outcome.page?.queryItems?.first?.value
    }

    /// The home page of Wikipedia is not titled by its name alone, and nor are its articles.
    @Test(arguments: [
        "Pesquisa sobre a história do rádio", "Pesquisa a história do rádio", "pesquise sobre vulcões", "procura vulcões", "busca sobre vulcões",
        "procura a Revolução Francesa", "busca o Santos Dumont", "procura um artigo sobre baleias", "Versailles, pesquisa sobre vulcões",
        "search for volcanoes", "search the French Revolution", "find the French Revolution", "find a documentary about volcanoes",
        "look up volcanoes",
    ])
    func wikipediaInFrontIsSearchedItself(_ said: String) async throws {
        let pages = [
            Self.page("Wikipédia, a enciclopédia livre"), Self.page("Vulcão – Wikipédia, a enciclopédia livre"),
            Self.page("Wikipedia, the free encyclopedia - Google Chrome", app: "com.google.Chrome"), Self.page("Volcano - Wikipedia"),
            // Its tree not read: the title says where.
            Self.screen("com.apple.Safari", "Wikipédia, a enciclopédia livre", []),
        ]
        for front in pages {
            let outcome = try await Self.route(said, on: front)
            #expect(outcome.isLocal && outcome.modelCalls == 0, "\(said) \(front.windowTitle ?? "")")
            #expect(outcome.page?.host == "pt.wikipedia.org", "\(said) \(front.windowTitle ?? "") \(outcome.actions)")
        }
    }

    @Test func itsEmptyFieldIsTypedInWhenItIsThere() async throws {
        let front = Self.screen("com.apple.Safari", "Wikipédia, a enciclopédia livre", [Self.text, Self.field()])
        let outcome = try await Self.route("Pesquisa sobre o Santos Dumont", on: front)
        #expect(outcome.actions.first == .typeText(text: "o Santos Dumont", into: .element(ElementID(rawValue: "s9"))))
    }

    @Test(arguments: [
        ("Amazon.com.br | Tudo pra você, de A a Z.", nil, "www.amazon.com.br"),
        ("Amazon.com. Spend less. Smile more.", nil, "www.amazon.com.br"),
        ("Fone de ouvido em oferta", "amazon.com.br/dp/X1", "www.amazon.com.br"),
        ("Mercado Livre Brasil - Frete grátis", nil, "lista.mercadolivre.com.br"),
        ("Mercado Libre", "www.mercadolivre.com.br", "lista.mercadolivre.com.br"),
        ("(3) YouTube", nil, "www.youtube.com"),
        ("Um vídeo qualquer", "https://www.youtube.com/watch?v=abc", "www.youtube.com"),
        ("Vulcão", "pt.wikipedia.org", "pt.wikipedia.org"),
    ] as [(String, String?, String)])
    func everySiteOfTheTableByItsTitleOrItsAddress(title: String, address: String?, host: String) async throws {
        for said in ["pesquisa fone sem fio", "procura um fone sem fio", "search for wireless headphones"] {
            let outcome = try await Self.route(said, on: Self.page(title, address: address))
            #expect(outcome.modelCalls == 0 && outcome.page?.host == host, "\(title) \(said) \(outcome.actions)")
        }
    }

    @Test(arguments: [
        "pesquisa previsão do tempo em Recife", "pesquisa farmácia perto de mim", "procura uma farmácia perto de mim",
        "pesquisa o endereço do museu", "pesquisa como chegar no aeroporto", "pesquisa que horas abre o mercado",
        "search for restaurants near me", "search for the weather in Porto", "pesquisa vulcões na internet", "procura vulcões na web",
        "pesquisa vulcões no navegador", "search the web for volcanoes", "googla vulcões",
    ])
    func theWebSaidOrWhatNoSiteHasGoesToTheWeb(_ said: String) async throws {
        for title in ["Vulcão – Wikipédia, a enciclopédia livre", "Início - YouTube"] {
            let outcome = try await Self.route(said, on: Self.page(title))
            #expect(outcome.modelCalls == 0 && outcome.page?.host == "www.google.com", "\(title) \(said) \(outcome.actions)")
        }
    }

    /// "Procura" with an article is still of what is on the screen: a thing of it, and not a name.
    @Test(arguments: [
        "procura o contrato", "procura o botão de salvar", "busca o link de download", "procura a aba de história", "find the Subscribe button",
        "procura a chave ali", "procura um botão", "procura o nome dele",
    ])
    func aThingOfTheScreenIsNotSearchedInTheSite(_ said: String) async throws {
        let outcome = try await Self.route(said, on: Self.page("Vulcão – Wikipédia, a enciclopédia livre"))
        #expect(outcome.page == nil && outcome.modelCalls >= 1, "\(said) \(outcome.actions)")
    }

    /// A page that writes about a site is another page, when its address says so or its title is not the site's.
    @Test func aPageAboutASiteIsNotTheSite() async throws {
        for front in [Self.page("Wikipédia - Blog do Exemplo", address: "blog.example.com/wiki"), Self.page("Como usar a Wikipédia")] {
            let outcome = try await Self.route("pesquisa vulcões", on: front)
            #expect(outcome.page?.host == "www.google.com", "\(front.windowTitle ?? "")")
        }
    }

    @Test func gitHubTakesWhatIsSaidToBeItsOwn() async throws {
        let front = Self.page("GitHub", address: "github.com")
        for said in ["pesquisa receita de bolo", "procura vulcões", "search for volcanoes"] {
            let outcome = try await Self.route(said, on: front)
            #expect(outcome.page?.host == "www.google.com", "\(said) \(outcome.actions)")
        }
        for (said, words) in [
            ("pesquisa o repositório swift-testing", "swift-testing"), ("search for the swift-testing repository", "swift-testing"),
            ("procura o repositório de um compilador", "um compilador"), ("procura o código-fonte do parser", "parser"),
            ("search for JSON source code", "JSON"), ("search for the repo called left-pad", "left-pad"),
        ] {
            let outcome = try await Self.route(said, on: front)
            #expect(outcome.page?.host == "github.com" && Self.searched(outcome) == words, "\(said) \(outcome.actions)")
        }
        // With its field in view, the words that only say whose it is are still not typed.
        let withField = Self.screen("com.apple.Safari", "GitHub", [Self.text, Self.field()])
        let outcome = try await Self.route("pesquisa repositório swift-testing", on: withField)
        #expect(Self.searched(outcome) == "swift-testing", "\(outcome.actions)")
    }

    @Test func gitHubJustOpenedByRequestTakesAnySearch() async throws {
        let front = Self.page("GitHub")
        let opened = [RecentConversation.Exchange(said: "abre o GitHub", outcome: .did(["open-url https://github.com"]))]
        for (said, words) in [("pesquisa swift testing", "swift testing"), ("procura um compilador", "um compilador")] {
            let outcome = try await Self.route(said, on: front, earlier: opened)
            #expect(outcome.page?.host == "github.com" && Self.searched(outcome) == words, "\(said) \(outcome.actions)")
        }
        // Opened longer ago, with something else since: no.
        let later = opened + [RecentConversation.Exchange(said: "que horas são", outcome: .answered("10:00"))]
        let outcome = try await Self.route("pesquisa swift testing", on: front, earlier: later)
        #expect(outcome.page?.host == "www.google.com")
        #expect(try await Self.route("procura um compilador", on: front).page == nil)
    }
}
