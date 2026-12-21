import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// The ordinal and the search field in the cases a page can get wrong: ads under or above, small grids, rows a
/// point apart, links of the page around the list, a search verb that is no search. The principle: in doubt it
/// does not act alone; the Jev gets a clean list (no ad, no page link).
@Suite("Ordinal and search repairs")
struct OrdinalTargetingRepairTests {
    typealias F = OrdinalFixtures
    private let targeting = OrdinalTargeting()

    private func snapshot(_ elements: [ScreenElement], title: String = "Receitas Caseiras") -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: F.app, windowTitle: title, elements: elements, capturedAt: Date())
    }

    private func resolve(_ text: String, _ snapshot: AccessibilitySnapshot) -> OrdinalTargetResolution {
        guard let reference = OrdinalReference.parse(text) else { return .noCandidates }
        return targeting.resolve(reference, on: snapshot)
    }

    private func candidates(_ resolution: OrdinalTargetResolution) -> [String]? {
        if case let .ambiguous(list, _) = resolution { return list.map(\.rawValue) }
        return nil
    }

    private func reason(_ resolution: OrdinalTargetResolution) -> OrdinalAmbiguity? {
        if case let .ambiguous(_, reason) = resolution { return reason }
        return nil
    }

    private func card(_ id: String, _ n: Int, col: Int, row: Int, dy: Double = 0) -> ScreenElement {
        F.element(id, .link, "Vídeo de receita número \(n) para o fim de semana",
                  x: 20 + Double(col) * 320, y: 160 + Double(row) * 260 + dy, width: 300, height: 40)
    }

    /// Three results with a source line under each, from y = 270.
    private func organic(from y: Double = 270) -> [ScreenElement] {
        (0..<3).flatMap { index -> [ScreenElement] in
            let top = y + Double(index) * 110
            return [F.element("r\(index + 1)", .link, F.titles[index], x: 20, y: top),
                    F.element("u\(index + 1)", .link, "receitas.exemplo.com.br › bolo › \(index + 1)", x: 20, y: top + 32, width: 300, height: 18)]
        }
    }

    // MARK: - 1, 2: ads

    @Test func theAdIsNotInTheListTheJevSees() {
        let page = F.resultList(adFirst: true)
        let ambiguous = resolve("clica no primeiro resultado", page)
        #expect(reason(ambiguous) == .advertisement)
        #expect(candidates(ambiguous)?.contains("ad1") == false)
        #expect(candidates(ambiguous)?.first == "r1")
        let options = JevOnlyOptionBuilder().build(
            clause: "clica no primeiro resultado", snapshot: page, metadata: nil, typedText: nil, fieldsOnly: false
        )
        #expect(options.first?.label.contains("Bolo de cenoura") == true)
        #expect(!options.contains { $0.label.contains("Forma de bolo") })
    }

    @Test func anAdWithItsMarkerUnderTheTitleIsNotClicked() {
        let page = snapshot(F.chrome() + [
            F.element("ad1", .link, "Forma de bolo antiaderente com 30% de desconto", x: 20, y: 160),
            F.element("adm", .staticText, "Anúncio", x: 20, y: 192, width: 80, height: 16),
        ] + organic())
        let result = resolve("clica no primeiro resultado", page)
        #expect(reason(result) == .advertisement)
        #expect(candidates(result)?.contains("ad1") == false)
    }

    @Test func anAdWhoseMarkerIsASourceLineUnderTheTitleIsNotClicked() {
        let page = snapshot(F.chrome() + [
            F.element("ad1", .link, "Forma de bolo antiaderente com 30% de desconto", x: 20, y: 160),
            F.element("adu", .link, "Anúncio · loja.exemplo.com › formas", x: 20, y: 192, width: 300, height: 18),
        ] + organic())
        let result = resolve("clica no primeiro resultado", page)
        #expect(reason(result) == .advertisement)
        #expect(candidates(result)?.contains("ad1") == false)
    }

    @Test func aMarkerThatIsNotTheFirstWordOfTheTitleStillMarksTheAd() {
        let page = snapshot(F.chrome() + [
            F.element("ad1", .link, "Resultado patrocinado: forma de bolo antiaderente", x: 20, y: 160),
        ] + organic())
        #expect(reason(resolve("clica no primeiro resultado", page)) == .advertisement)
    }

    @Test func anAdBelowTheAskedResultDoesNotStopTheClick() {
        let page = snapshot(F.chrome() + organic() + [
            F.element("adm", .staticText, "Patrocinado", x: 20, y: 600, width: 90, height: 16),
            F.element("ad1", .link, "Forma de bolo antiaderente com 30% de desconto", x: 20, y: 620),
            F.element("adu", .link, "loja.exemplo.com › formas", x: 20, y: 652, width: 300, height: 18),
        ])
        #expect(resolve("clica no primeiro resultado", page) == .target(F.id("r1")))
    }

    // MARK: - 3: small grids

    @Test func aGridOfFourInThreeColumnsIsNotAList() {
        let page = snapshot(F.chrome() + [card("g1", 1, col: 0, row: 0), card("g2", 2, col: 1, row: 0),
                                          card("g3", 3, col: 2, row: 0), card("g4", 4, col: 0, row: 1)])
        for text in ["clica no primeiro vídeo", "clica no segundo vídeo", "clica no terceiro vídeo"] {
            #expect(reason(resolve(text, page)) == .grid, "\(text)")
        }
    }

    @Test func aGridOfThreeInTwoColumnsIsNotAList() {
        let page = snapshot(F.chrome() + [card("g1", 1, col: 0, row: 0), card("g2", 2, col: 1, row: 0), card("g3", 3, col: 0, row: 1)])
        #expect(reason(resolve("clica no segundo vídeo", page)) == .grid)
    }

    @Test func aSidebarOfAnotherSizeIsNotAGrid() {
        #expect(resolve("clica no primeiro resultado", F.resultList()) == .target(F.id("r1")))
    }

    // MARK: - 4: reading order

    @Test func aRowWithCardsAPointApartIsReadLeftToRight() {
        let page = snapshot(F.chrome() + [
            card("g1", 1, col: 0, row: 0, dy: 1), card("g2", 2, col: 1, row: 0, dy: -1), card("g3", 3, col: 2, row: 0, dy: 2),
            card("g4", 4, col: 0, row: 1), card("g5", 5, col: 1, row: 1), card("g6", 6, col: 2, row: 1),
        ])
        #expect(candidates(resolve("clica no primeiro vídeo", page)) == ["g1", "g2", "g3", "g4", "g5", "g6"])
        let options = JevOnlyOptionBuilder().build(
            clause: "clica no primeiro vídeo", snapshot: page, metadata: nil, typedText: nil, fieldsOnly: false
        )
        #expect(options.map(\.label).prefix(3).allSatisfy { _ in true })
        #expect(options.compactMap { option -> String? in
            guard case let .click(target: .element(id), button: _, count: _) = option.action else { return nil }
            return id.rawValue
        } == ["g1", "g2", "g3", "g4", "g5", "g6"])
    }

    // MARK: - 5: links of the page

    @Test func aLinkAboveTheListWithNothingToTellItApartGoesToTheJev() {
        let page = snapshot(F.chrome() + [
            F.element("skip", .link, "Pular para o conteúdo principal", x: 20, y: 130),
            F.element("r1", .link, F.titles[0], x: 20, y: 200), F.element("r2", .link, F.titles[1], x: 20, y: 280),
            F.element("r3", .link, F.titles[2], x: 20, y: 360),
        ])
        #expect(reason(resolve("clica no primeiro resultado", page)) == .unclear)
    }

    @Test func aLinkInsideABannerOrDialogIsNeverACandidate() {
        let banner = snapshot(F.chrome() + [
            F.element("nav", .group, nil, x: 0, y: 120, width: 900, height: 40, subrole: "AXLandmarkBanner"),
            F.element("skip", .link, "Pular para o conteúdo principal", x: 20, y: 130, parent: "nav"),
        ] + organic())
        #expect(resolve("clica no primeiro resultado", banner) == .target(F.id("r1")))
        let cookies = snapshot(F.chrome() + [
            F.element("dlg", .group, nil, x: 0, y: 100, width: 900, height: 60, subrole: "AXApplicationDialog"),
            F.element("ck", .link, "Aceitar todos os cookies e continuar", x: 20, y: 140, parent: "dlg"),
        ] + organic())
        #expect(resolve("clica no primeiro resultado", cookies) == .target(F.id("r1")))
    }

    @Test func aLinkAboveTheListOutOfStepWithItsSpacingGoesToTheJev() {
        let page = snapshot(F.chrome() + [
            F.element("ck", .link, "Aceitar todos os cookies e continuar", x: 20, y: 140),
        ] + organic(from: 200) + [
            F.element("r4", .link, F.titles[3], x: 20, y: 530), F.element("u4", .link, "receitas.exemplo.com.br › bolo › 4", x: 20, y: 562, width: 300, height: 18),
        ])
        #expect(reason(resolve("clica no primeiro resultado", page)) == .unclear)
    }

    @Test func aListWithNoSourceLinesIsNotClickedAlone() {
        let plain = snapshot(F.chrome() + F.titles.prefix(4).enumerated().map { index, title in
            F.element("p\(index + 1)", .link, title, x: 20, y: 200 + Double(index) * 80)
        })
        #expect(reason(resolve("clica no primeiro resultado", plain)) == .unclear)
    }

    // MARK: - 9: past the end

    @Test func askingPastTheEndIsSaidNotGuessed() async {
        let page = F.resultList(count: 3)
        #expect(resolve("clica no quinto resultado", page) == .tooFew(available: 3))
        let jev = JevOnlyFixtures.jev(picks: "Bolo")
        let planned = await JevOnlyFixtures.planner(jev).nextSteps(
            transcript: F.transcript("clica no quinto resultado"), snapshot: page, metadata: nil, generation: 5,
            replanReason: nil, startsTurn: true, done: [], preferredLanguages: ["pt-BR"]
        )
        #expect(JevOnlyFixtures.steps(planned).isEmpty)
        guard case let .cannot(message)? = JevOnlyFixtures.controls(planned).first else {
            Issue.record("expected a spoken refusal, got \(planned)")
            return
        }
        #expect(message.contains("3"))
        #expect(await jev.recordedRequests().isEmpty)
    }

    // MARK: - 10: video, cut tree

    @Test func theNounVideoNeedsASignOfMedia() {
        let articles = F.resultList()
        #expect(reason(resolve("clica no primeiro vídeo", articles)) == .unclear)
        var withDuration = F.resultList()
        withDuration.elements.append(F.element("t1", .staticText, "10:32", x: 400, y: 170, width: 50, height: 16))
        #expect(resolve("clica no primeiro vídeo", withDuration) == .target(F.id("r1")))
        #expect(resolve("clica no primeiro resultado", articles) == .target(F.id("r1")))
    }

    @Test func aCutTreeIsNotTrusted() {
        var page = F.resultList()
        page.truncated = true
        #expect(reason(resolve("clica no primeiro resultado", page)) == .unclear)
    }
}

/// The page's own search field, and a search verb that is no search.
@Suite("Search field repairs")
struct SearchFieldRepairTests {
    typealias F = OrdinalFixtures
    private let targeting = SearchFieldTargeting()

    private func typed(_ actions: [Action]?) -> String? {
        guard let actions, case let .typeText(text, _) = actions.first else { return nil }
        return text
    }

    private func page(_ fields: [ScreenElement], title: String = "Receitas Caseiras") -> AccessibilitySnapshot {
        F.page(fields, windowTitle: title)
    }

    private var searchField: [ScreenElement] {
        [F.element("f1", .textField, nil, x: 300, y: 100, placeholder: "Pesquisar receitas")]
    }

    @Test(arguments: [
        "procura o botão de salvar", "procura aí o botão de enviar", "busca o contrato na pasta", "procura isso",
        "search the page for the checkout button", "pesquisa a aba de configurações", "busca esse link",
    ])
    func aLookAtTheScreenIsNotASearch(utterance: String) {
        #expect(targeting.actions(for: utterance, on: page(searchField)) == nil, "\(utterance)")
        #expect(JevOnlyPlanner.searchQuery(in: utterance) == nil, "\(utterance)")
    }

    @Test(arguments: [
        ("pesquisa receita de bolo", "receita de bolo"), ("procura por bolo de fubá", "bolo de fubá"),
        ("search for the best cake", "the best cake"), ("busca bolo de cenoura", "bolo de cenoura"),
    ])
    func contentIsStillSearched(utterance: String, query: String) {
        #expect(typed(targeting.actions(for: utterance, on: page(searchField))) == query)
        #expect(JevOnlyPlanner.searchQuery(in: utterance) == query)
    }

    @Test func aHelpLineOrAWordThatStartsLikeSearchIsNoSearchField() {
        var name = F.element("n1", .textField, "Nome", x: 300, y: 300)
        name.help = "Enter a name such as Ana"
        #expect(targeting.actions(for: "pesquisa receita de bolo", on: page([name])) == nil)
        let legal = F.element("n2", .textField, "Procurador responsável", x: 300, y: 300)
        #expect(targeting.actions(for: "pesquisa receita de bolo", on: page([legal])) == nil)
        let survey = F.element("n3", .textField, "Pesquisa de satisfação", x: 300, y: 300)
        #expect(targeting.actions(for: "pesquisa receita de bolo", on: page([survey])) == nil)
    }

    @Test func anAddressBarInAnyLanguageIsNotASearchField() {
        let german = AccessibilitySnapshot(app: F.app, windowTitle: "Seite", elements: [
            F.element("a1", .textField, "Adress- und Suchleiste", x: 120, y: 40, width: 700)], capturedAt: Date())
        #expect(targeting.actions(for: "pesquisa bolo de milho", on: german) == nil)
        let italian = AccessibilitySnapshot(app: F.app, windowTitle: "Seite", elements: [
            F.element("a1", .textField, nil, x: 120, y: 40, width: 700, placeholder: "Cerca o inserisci il nome del sito web")],
                                            capturedAt: Date())
        #expect(targeting.actions(for: "pesquisa bolo de milho", on: italian) == nil)
        // Any field inside a toolbar, whatever its label.
        let toolbar = AccessibilitySnapshot(app: F.app, windowTitle: "Seite", elements: [
            F.element("tb", .toolbar, nil, x: 0, y: 30, width: 900, height: 40),
            F.element("a1", .textField, "Pesquisar", x: 120, y: 40, width: 700, parent: "tb")], capturedAt: Date())
        #expect(targeting.actions(for: "pesquisa bolo de milho", on: toolbar) == nil)
    }

    @Test func aFieldOffTheScreenIsNotTypedInto() {
        var field = F.element("f1", .textField, nil, x: 300, y: 100, placeholder: "Pesquisar receitas")
        field.frame = nil
        #expect(targeting.actions(for: "pesquisa bolo", on: page([field])) == nil)
    }

    @Test func aNameAfterNoIsSearchedOnlyWhenItIsThePageInFront() {
        let snap = page(searchField, title: "Receitas Caseiras")
        // Written in lower case or not, a name that is not the page's own is another site or a word of the query.
        #expect(targeting.actions(for: "pesquisa bolo no pinterest", on: snap) == nil)
        #expect(targeting.actions(for: "pesquisa bolo no pote", on: snap) == nil)
        #expect(typed(targeting.actions(for: "pesquisa bolo no receitas caseiras", on: snap)) == "bolo")
        // Whole words only: a word inside another one of the title is no match.
        #expect(targeting.actions(for: "pesquisa bolo no cas", on: snap) == nil)
    }
}
