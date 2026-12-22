import Foundation
import Testing
@testable import VersaillesCore

@Suite("A search that names no site, and an opening the recognizer misheard")
struct WebSearchRequestTests {
    private func query(_ text: String) -> String? {
        FastPathEngine().webSearchQuery(in: spoken(text))
    }

    private func spoken(_ text: String, origin: RequestOrigin = .shortcut) -> Transcript {
        Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(),
                   providerID: "test", origin: origin)
    }

    @Test(arguments: [
        ("Pesquisa receita de bolo de cenoura com cobertura de chocolate.", "receita de bolo de cenoura com cobertura de chocolate"),
        ("Versailles, pesquisa a história da Amazon", "a história da Amazon"), ("por favor, pesquisa voos para o Rio", "voos para o Rio"),
        ("procura por o melhor café de Curitiba", "o melhor café de Curitiba"), ("busca voos para Lisboa", "voos para Lisboa"),
        ("search for the best pizza in Chicago", "the best pizza in Chicago"), ("look up flights to Lisbon", "flights to Lisbon"),
        ("search the web for quiet keyboards", "quiet keyboards"), ("pesquisa na internet preço do dólar", "preço do dólar"),
        ("pesquisa pra mim capital do Acre, por favor", "capital do Acre"), ("pesquisa rock e roll", "rock e roll"),
        ("pesquisa nota fiscal eletrônica", "nota fiscal eletrônica"), ("procura preço do iPhone 17", "preço do iPhone 17"),
        ("pesquisa Romeu e Julieta", "Romeu e Julieta"), ("procura curso de violão online", "curso de violão online"), ("Can you look up AC/DC tour dates?", "AC/DC tour dates"),
    ])
    func theWordsToSearch(_ example: (text: String, query: String)) {
        #expect(query(example.text) == example.query)
    }

    @Test(arguments: [
        "procura preço nesta página", "acha o contrato na pasta", "procura o contrato na pasta", "procura o contrato",
        "procura a palavra lucro no documento", "busca o botão salvar", "procura contrato na pasta Clientes", "pesquisa isso",
        "pesquisa", "pesquisa de satisfação", "search this page for refunds", "search the page for refunds", "find the contract",
        "find the word profit in the document", "look up", "look at this", "pesquisa bolo e abre o primeiro",
        "pesquisa bolo, abre o primeiro", "pesquisa bolo. Abre o primeiro", "pesquisa bolo e me diz o tempo de forno",
        "pesquisa bolo de cenoura, não, de fubá", "pesquisa bolo no YouTube", "pesquisa no YouTube bolo", "pesquisa aqui bolo",
        "procura a mensagem da Ana", "procura mensagem da Ana", "busca meus arquivos", "search my inbox for invoices",
        "pesquisa receita e manda pra Ana", "abre o Safari", "procura contrato no e-mail", "encontra o relatório",
        "busca no Finder o contrato", "pesquisa o nome dele",
    ])
    func anythingElseIsNotOne(_ text: String) {
        #expect(query(text) == nil)
    }

    private struct Apps: FastPathApplicationResolving {
        func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            ["safari": "Safari", "slack": "Slack", "loja": "Loja"][TextNormalizer.normalize(name)]
                .map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0.lowercased())") }
        }
        func hasApplicationAlias(_ normalizedName: String) -> Bool { false }
        func knownSite(named name: String) -> URL? { name == "x" ? URL(string: "https://x.com") : nil }
        /// By ear, everything sounds like one of them.
        func similarApplications(to name: String) -> [FastPathApplication] { resolveExactApplication(named: "Loja").map { [$0] } ?? [] }
    }

    @Test func anInstalledAppAtTheEndIsWhereToSearch() {
        let engine = FastPathEngine(appResolver: Apps())
        #expect(engine.webSearchQuery(in: spoken("pesquisa reunião de sexta no Slack")) == nil)
        #expect(engine.webSearchQuery(in: spoken("pesquisa hotel no centro")) == "hotel no centro")
    }

    @Test(arguments: [
        ("Abriu example.com", "https://example.com"), ("Abri o example.com.", "https://example.com"),
        ("abriu o site example.com", "https://example.com"), ("Por favor, abriu example.com", "https://example.com"),
        ("Abriu o YouTube", "https://www.youtube.com"), ("abril example.com", "https://example.com"),
        // Field recordings of 21/12/2026: "abre o X" and "abre o Google".
        ("Abriu um X.", "https://x.com"), ("Abreu o Google.", "https://www.google.com"),
        ("abri X", "https://x.com"), ("Abro uma X, por favor", "https://x.com"), ("Versailles, abreu o X pra mim", "https://x.com"),
    ])
    func aMisheardVerbStillOpensAnAddress(_ example: (text: String, page: String)) throws {
        let decision = FastPathEngine(appResolver: Apps()).evaluate(
            transcript: spoken(example.text), sessionOpen: false, snapshot: nil, lastActionLine: nil)
        #expect(decision.route == .local)
        #expect(decision.actions == [.openURL(try #require(URL(string: example.page)))])
    }

    @Test func aMisheardVerbOpensAnInstalledApp() {
        let decision = FastPathEngine(appResolver: Apps()).evaluate(
            transcript: spoken("Abriu o Safari"), sessionOpen: false, snapshot: nil, lastActionLine: nil)
        #expect(decision.actions == [.openApplication(name: "Safari")])
    }

    @Test(arguments: [
        "Abriu a loja ontem", "Abriu a loja ontem.", "abriu a conta no banco", "Abriu o Safari?", "abriu example.com?",
        "abriu o X ontem", "abreu o example.com ontem", "Abreu ligou", "abraço", "abrigo Safari", "abriu um Safári novo",
        "Abriu o Lojão", "abri o Safari e não aconteceu nada", "Abril foi um mês bom", "abriu uma padaria nova", "abriu",
    ])
    func aSentenceAboutThePastOpensNothing(_ text: String) {
        let decision = FastPathEngine(appResolver: Apps()).evaluate(
            transcript: spoken(text), sessionOpen: false, snapshot: nil, lastActionLine: nil)
        #expect(decision.actions.isEmpty, "\(decision.actions)")
    }

    /// The history's first reading ends while the request waits: only a name nothing else knows waits for it.
    private final class LateSites: FastPathApplicationResolving, @unchecked Sendable {
        private let lock = NSLock()
        private var arrived = false
        private(set) var waits = 0
        func resolveApplication(named name: String) -> FastPathApplication? { Apps().resolveApplication(named: name) }
        func resolveExactApplication(named name: String) -> FastPathApplication? { Apps().resolveExactApplication(named: name) }
        func knownSite(named name: String) -> URL? { lock.withLock { arrived } ? Apps().knownSite(named: name) : nil }
        func firstKnownSitesArrived() async -> Bool {
            lock.withLock { waits += 1; arrived = true }
            return true
        }
    }

    @Test(arguments: ["abre o X", "Abriu um X.", "abre o site do X", "open X"])
    func anUnknownNameWaitsForTheHistory(_ text: String) async throws {
        let sites = LateSites()
        let decision = await FastPathEngine(appResolver: sites).evaluateKnowingSites(
            transcript: spoken(text), sessionOpen: false, snapshot: nil, lastActionLine: nil)
        #expect(decision.actions == [.openURL(try #require(URL(string: "https://x.com")))])
        #expect(sites.waits == 1)
    }

    @Test(arguments: [
        "abre o Safari", "Abriu o Safari", "abre o YouTube", "Abreu o Google.", "abre example.com", "abre a nota X", "abre o primeiro",
        "pesquisa bolo de fubá", "fecha a janela", "para", "abre a planilha de vendas do mês",
    ])
    func anythingElseIsAnsweredAtOnce(_ text: String) async {
        let sites = LateSites()
        _ = await FastPathEngine(appResolver: sites).evaluateKnowingSites(
            transcript: spoken(text), sessionOpen: false, snapshot: nil, lastActionLine: nil)
        #expect(sites.waits == 0)
    }

    @Test func overheardSpeechOpensNothing() {
        let decision = FastPathEngine(appResolver: Apps()).evaluate(
            transcript: spoken("abriu example.com", origin: .openMicrophone), sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(decision.actions.isEmpty)
    }

    @Test func thePageInFrontIsKnownByItsTitle() {
        for title in ["Jazz - YouTube", "YouTube", "(3) jazz ao vivo - YouTube - Navegador", "Amazon.com.br: fones", "GitHub - a/b: c"] {
            #expect(SearchSites.site(ofPageTitled: title) != nil, "\(title)")
        }
        for title in ["Como baixar vídeos do YouTube - Blog", "Receita - Google Chrome", "Receitas Caseiras", ""] {
            #expect(SearchSites.site(ofPageTitled: title) == nil, "\(title)")
        }
    }
}
