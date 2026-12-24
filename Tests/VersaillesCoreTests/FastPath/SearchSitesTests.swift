import Foundation
import Testing
@testable import VersaillesCore

private struct Browsers: FastPathApplicationResolving {
    let apps: [String: FastPathApplication] = [
        "safari": FastPathApplication(displayName: "Safari", bundleID: "com.apple.Safari"),
        "notas": FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes"),
    ]

    func resolveApplication(named name: String) -> FastPathApplication? { apps[TextNormalizer.normalize(name)] }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
}

/// "Entra no <site> e pesquisa X", "pesquisa X no <site>" and the same after "abre o <navegador>" for any site
/// of the table (product owner's rule, 20/12/2026: no site is a special case in the code). A site is one row of
/// `SearchSites.standard`: its spoken names, its home page and how its search page takes the text.
@Suite("Search sites (table driven)")
struct SearchSitesTests {
    private let engine = FastPathEngine(appResolver: Browsers())

    private func evaluate(_ text: String) -> FastPathDecision {
        let now = Date()
        return engine.evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                   startedAt: now, updatedAt: now, providerID: "keyboard"),
            sessionOpen: true, snapshot: nil, lastActionLine: nil
        )
    }

    private func url(_ text: String) -> Action { .openURL(URL(string: text)!) }

    /// Spoken name, the preposition that goes before it, a query, and the page that must open.
    private static let sites: [(spoken: String, preposition: String, query: String, page: String)] = [
        ("YouTube", "no", "lo-fi para estudar", "https://www.youtube.com/results?search_query=lo-fi%20para%20estudar"),
        ("Google", "no", "clima de amanhã", "https://www.google.com/search?q=clima%20de%20amanh%C3%A3"),
        ("Wikipédia", "na", "Claude Debussy", "https://pt.wikipedia.org/w/index.php?search=Claude%20Debussy"),
        ("Mercado Livre", "no", "fone de ouvido", "https://lista.mercadolivre.com.br/fone-de-ouvido"),
        ("Amazon", "na", "livro de Swift", "https://www.amazon.com.br/s?k=livro%20de%20Swift"),
        ("GitHub", "no", "swift testing", "https://github.com/search?q=swift%20testing"),
    ]

    @Test func theTableHoldsTheOwnersSites() {
        let names = Set(SearchSites.standard.flatMap(\.names).map(TextNormalizer.normalize))
        for name in ["youtube", "google", "wikipedia", "mercado livre", "amazon", "github"] {
            #expect(names.contains(name), "\(name)")
        }
    }

    @Test(arguments: sites)
    func searchingOnASiteOpensItsResultsPage(_ site: (spoken: String, preposition: String, query: String, page: String)) {
        for text in [
            "pesquisa \(site.query) \(site.preposition) \(site.spoken)",
            "Pesquisa \(site.query) \(site.preposition) \(site.spoken).",
            "procura \(site.query) \(site.preposition) \(site.spoken)",
            "pesquisa \(site.preposition) \(site.spoken) \(site.query)",
        ] {
            let decision = evaluate(text)
            #expect(decision.route == .local, "\(text)")
            #expect(decision.actions == [url(site.page)], "\(text)")
            #expect(decision.remainder == nil, "\(text)")
        }
    }

    @Test(arguments: sites)
    func enteringTheSiteAndSearchingOpensItsResultsPage(_ site: (spoken: String, preposition: String, query: String, page: String)) {
        let decision = evaluate("entra \(site.preposition) \(site.spoken) e pesquisa \(site.query)")
        #expect(decision.route == .local)
        #expect(decision.actions == [url(site.page)])
        #expect(decision.remainder == nil)
    }

    @Test(arguments: sites)
    func afterOpeningABrowserTheSearchOpensInIt(_ site: (spoken: String, preposition: String, query: String, page: String)) {
        for text in [
            "abre o Safari, entra \(site.preposition) \(site.spoken) e procura \(site.query)",
            "abre o Safari e pesquisa \(site.query) \(site.preposition) \(site.spoken)",
        ] {
            let decision = evaluate(text)
            #expect(decision.route == .local, "\(text)")
            #expect(decision.actions == [.openApplication(name: "Safari"), url(site.page)], "\(text)")
            #expect(decision.remainder == nil, "\(text)")
        }
    }

    @Test(arguments: sites)
    func putOrPlayOpensTheSearchAndLeavesTheChoiceToTheModel(_ site: (spoken: String, preposition: String, query: String, page: String)) {
        let entered = evaluate("entra \(site.preposition) \(site.spoken) e coloca \(site.query)")
        #expect(entered.route == .planner)
        #expect(entered.actions == [url(site.page)])
        #expect(entered.remainder == "coloca \(site.query)")

        let after = evaluate("abre o Safari, entra \(site.preposition) \(site.spoken) e coloca \(site.query)")
        #expect(after.route == .planner)
        #expect(after.actions == [.openApplication(name: "Safari"), url(site.page)])
        #expect(after.remainder == "coloca \(site.query)")

        let last = evaluate("coloca \(site.query) \(site.preposition) \(site.spoken)")
        #expect(last.route == .planner)
        #expect(last.actions == [url(site.page)])
        #expect(last.remainder == "coloca \(site.query) \(site.preposition) \(site.spoken)")
    }

    @Test func enteringASiteOnlyOpensItsHomePage() {
        let homes = [
            ("entra no YouTube", "https://www.youtube.com"), ("entra no Google", "https://www.google.com"),
            ("entra na Wikipédia", "https://pt.wikipedia.org"), ("entra no Mercado Livre", "https://www.mercadolivre.com.br"),
            ("entra na Amazon", "https://www.amazon.com.br"), ("entra no GitHub", "https://github.com"),
        ]
        for (text, home) in homes {
            let decision = evaluate(text)
            #expect(decision.route == .local && decision.actions == [url(home)] && decision.remainder == nil, "\(text)")
            let after = evaluate("abre o Safari e \(text)")
            #expect(after.route == .local && after.actions == [.openApplication(name: "Safari"), url(home)], "\(text)")
        }
    }

    @Test func aRecognizerMayWriteTheNameInTwoWords() {
        for (text, page) in [
            ("entra no You Tube e pesquisa jazz", "https://www.youtube.com/results?search_query=jazz"),
            ("pesquisa jazz no git hub", "https://github.com/search?q=jazz"),
            ("pesquisa jazz no mercadolivre", "https://lista.mercadolivre.com.br/jazz"),
        ] {
            let decision = evaluate(text)
            #expect(decision.actions == [url(page)], "\(text)")
        }
    }

    @Test func aPathSearchJoinsTheWordsWithHyphensAndEncodesTheRest() {
        let decision = evaluate("pesquisa tênis nike air no Mercado Livre")
        #expect(decision.actions == [url("https://lista.mercadolivre.com.br/t%C3%AAnis-nike-air")])
        // Nothing the person says can leave the path or start another part of the address.
        let odd = evaluate("pesquisa cabo usb/c? #1 no Mercado Livre")
        guard case let .openURL(page)? = odd.actions.first else {
            Issue.record("expected a page, got \(odd.actions)")
            return
        }
        #expect(page.host == "lista.mercadolivre.com.br")
        #expect(page.query == nil && page.fragment == nil)
        #expect(page.pathComponents.count == 2)
    }

    @Test func aPlusSignInTheQueryIsNotReadAsASpace() {
        let decision = evaluate("pesquisa c++ tutorial no GitHub")
        #expect(decision.actions == [url("https://github.com/search?q=c%2B%2B%20tutorial")])
    }

    @Test func aSiteThatIsNotInTheTableIsTheModels() {
        for text in ["entra no Reddit e pesquisa gatos", "pesquisa gatos no Reddit", "coloca gatos no Reddit"] {
            let decision = evaluate(text)
            #expect(!decision.actions.contains { if case .openURL = $0 { true } else { false } }, "\(text)")
            #expect(decision.route != .local || decision.actions.isEmpty, "\(text)")
        }
        let after = evaluate("abre o Safari, entra no Reddit e pesquisa gatos")
        #expect(after.actions == [.openApplication(name: "Safari")])
        #expect(after.remainder == "entra no Reddit e pesquisa gatos")
    }

    @Test func aSiteNameInsideWhatIsSearchedIsNotTheSite() {
        // No preposition before it: "Amazon" is part of the subject, not where to search.
        for text in ["pesquisa a história da Amazon", "pesquisa o fundador do GitHub e do Google"] {
            let decision = evaluate(text)
            #expect(!decision.actions.contains { if case .openURL = $0 { true } else { false } }, "\(text)")
        }
    }

    @Test func moreToDoAfterTheSearchStaysWithTheModel() {
        for text in [
            "pesquisa jazz no YouTube e abre o primeiro",
            "entra na Amazon e pesquisa fone, depois abre o mais barato",
            "pesquisa Debussy na Wikipédia depois lê o resumo",
        ] {
            let decision = evaluate(text)
            #expect(!decision.actions.contains { if case .openURL = $0 { true } else { false } }, "\(text)")
            #expect(decision.route == .planner, "\(text)")
        }
    }
}

@Suite("A web search that names no site")
struct WebSearchPageTests {
    @Test(arguments: [
        ("pesquisa lançamento do Skydive da OpenAI", "lan%C3%A7amento%20do%20Skydive%20da%20OpenAI"),
        ("Busca por receita de pão e queijo", "receita%20de%20p%C3%A3o%20e%20queijo"),
        ("pesquise sobre café.", "caf%C3%A9"),
    ])
    func aClearSearchGetsTheSearchPage(_ example: (text: String, encoded: String)) {
        #expect(SearchSites.webSearchPage(forUtterance: example.text)?.absoluteString
            == "https://www.google.com/search?q=\(example.encoded)")
    }

    @Test(arguments: [
        "pesquisa", "abre o youtube", "clica no botão", "pesquisa receita e depois abre o primeiro",
        "pesquisa receita e abre o primeiro", "pesquisa receita no youtube", "pesquisa no youtube receita", "bom dia",
        "procura por voos na página", "pesquisa aqui na tela",
    ])
    func anythingElseIsNotASearchWithNoSite(_ text: String) {
        #expect(SearchSites.webSearchPage(forUtterance: text) == nil)
    }
}

@Suite("Which page is a site's, and which search is")
struct SiteInFrontTests {
    private func site(_ name: String) -> SearchSite {
        SearchSites.standard.first { $0.names.first == name }!
    }

    @Test(arguments: [
        ("Wikipédia, a enciclopédia livre", "Wikipédia"), ("Santos Dumont – Wikipédia, a enciclopédia livre", "Wikipédia"),
        ("Wikipedia, the free encyclopedia", "Wikipédia"), ("Mercado Livre Brasil - Frete grátis", "Mercado Livre"),
        ("Amazon.com. Spend less. Smile more.", "Amazon"),
        ("GitHub · Build and ship software on a single, collaborative platform · GitHub", "GitHub"),
    ])
    func aPageIsKnownByWhatItCallsItself(title: String, name: String) {
        #expect(SearchSites.site(ofPageTitled: title) == site(name), "\(title)")
    }

    @Test(arguments: ["A enciclopédia livre", "Como a Wikipédia funciona", "Receitas da Amazônia", "Spend less. Smile more."])
    func anotherTitleIsNobodys(title: String) {
        #expect(SearchSites.site(ofPageTitled: title) == nil, "\(title)")
    }

    @Test(arguments: [
        ("https://pt.wikipedia.org/wiki/X", true), ("https://wikipedia.org", true), ("https://wikipedia.org.example.com", false),
        ("https://notwikipedia.org", false),
    ])
    func addressesOfASite(address: String, isOfIt: Bool) throws {
        #expect(site("Wikipédia").isAt(try #require(URL(string: address))) == isOfIt, "\(address)")
    }

    @Test(arguments: [
        "previsão do tempo para sábado", "vai chover hoje", "a farmácia mais próxima", "nearest ATM", "Receita Federal endereço",
        "opening hours of the library", "onde fica Bariloche",
    ])
    func noSiteHasIt(query: String) {
        #expect(SearchSites.isOfTheWeb(query), "\(query)")
    }

    @Test(arguments: [
        "o planeta mais próximo do Sol", "o clima da Amazônia", "Gettysburg Address", "endereço IP", "em busca do tempo perdido",
        "closest star to the Sun", "história do mercado",
    ])
    func aSiteMayHaveIt(query: String) {
        #expect(!SearchSites.isOfTheWeb(query), "\(query)")
    }

    @Test(arguments: [
        ("o repositório do versailles", "versailles"), ("the repo called left-pad", "left-pad"), ("repositório de receitas", "receitas"),
        ("código de conduta", "código de conduta"), ("o código do Doom", "Doom"), ("code review tools", "code review tools"),
        ("projeto", "projeto"), ("repositório swift-testing", "swift-testing"), ("project management tool", "project management tool"),
    ])
    func whatIsTypedInASiteOfSomeThings(query: String, typed: String) {
        #expect(SearchSites.siteQuery(query, on: site("GitHub")) == typed, "\(query)")
        #expect(SearchSites.siteQuery(query, on: site("Wikipédia")) == query)
    }
}
