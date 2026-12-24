import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// Screens for the ordinal and search-field tests: a browser window with its own address bar, a site's search
/// field and a list of results. No real site: the words on screen are generic.
enum OrdinalFixtures {
    static let app = AppRef(bundleID: "dev.test.browser", name: "Navegador", pid: 77)

    static func element(
        _ id: String, _ role: ElementRole, _ label: String?, x: Double, y: Double, width: Double = 520, height: Double = 28,
        rawRole: String? = nil, subrole: String? = nil, placeholder: String? = nil, value: String? = nil,
        parent: String? = nil
    ) -> ScreenElement {
        let raw = rawRole ?? "AX\(role.rawValue.prefix(1).uppercased())\(role.rawValue.dropFirst())"
        return ScreenElement(
            id: ElementID(rawValue: id), role: role, rawRole: raw, subrole: subrole, title: nil, label: label,
            value: value, placeholder: placeholder, frame: Rect(x: x, y: y, width: width, height: height),
            isEnabled: true, isFocused: false, actions: role == .link || role == .button ? ["AXPress"] : [],
            parent: parent.map { ElementID(rawValue: $0) }, app: app
        )
    }

    static let titles = [
        "Bolo de cenoura fofinho com cobertura de chocolate",
        "Bolo simples de liquidificador para o café da tarde",
        "Bolo de fubá cremoso da vovó, passo a passo",
        "Bolo de laranja com calda, receita fácil",
        "Bolo de banana sem açúcar e sem farinha",
    ]

    /// The browser chrome and the page header every page shares.
    static func chrome(siteSearchPlaceholder: String? = "Pesquisar receitas") -> [ScreenElement] {
        var elements = [
            element("a1", .textField, "Endereço e barra de pesquisa", x: 120, y: 40, width: 700,
                    placeholder: "Pesquisar ou digitar endereço"),
            element("n1", .link, "Início", x: 20, y: 100, width: 60, height: 20),
            element("n2", .link, "Categorias", x: 90, y: 100, width: 90, height: 20),
            element("n3", .link, "Entrar", x: 900, y: 100, width: 60, height: 20),
        ]
        if let siteSearchPlaceholder {
            elements.append(element("s1", .textField, nil, x: 300, y: 100, width: 400, placeholder: siteSearchPlaceholder))
        }
        return elements
    }

    /// The same screen in an app that is no browser: a search that names no site belongs to its own field.
    static func inAnApp(_ snapshot: AccessibilitySnapshot) -> AccessibilitySnapshot {
        var snapshot = snapshot
        snapshot.app = AppRef(bundleID: "dev.test.recipes", name: "Receitas", pid: 78)
        return snapshot
    }

    /// A plain list of results: a big title link, a small source link under it, and a sidebar of related links.
    static func resultList(
        count: Int = 5, adFirst: Bool = false, adMarker: AdMarker = .staticText, siteSearch: Bool = true
    ) -> AccessibilitySnapshot {
        var elements = chrome(siteSearchPlaceholder: siteSearch ? "Pesquisar receitas" : nil)
        var y = 160.0
        if adFirst {
            switch adMarker {
            case .staticText:
                elements.append(element("ad0", .staticText, "Patrocinado", x: 20, y: y - 18, width: 90, height: 16))
                elements.append(element("ad1", .link, "Forma de bolo antiaderente com 30% de desconto", x: 20, y: y))
            case .insideLink:
                elements.append(element("ad1", .link, "Anúncio · Forma de bolo antiaderente com desconto", x: 20, y: y))
            case .parent:
                elements.append(element("adg", .group, "Sponsored", x: 0, y: y - 4, width: 600, height: 80))
                elements.append(element("ad1", .link, "Forma de bolo antiaderente com desconto", x: 20, y: y, parent: "adg"))
            }
            elements.append(element("ad2", .link, "loja.exemplo.com › formas", x: 20, y: y + 32, width: 300, height: 18))
            y += 110
        }
        for index in 0..<count {
            elements.append(element("r\(index + 1)", .link, titles[index % titles.count], x: 20, y: y))
            elements.append(element("u\(index + 1)", .link, "receitas.exemplo.com.br › bolo › \(index + 1)",
                                    x: 20, y: y + 32, width: 300, height: 18))
            y += 110
        }
        elements.append(element("side1", .link, "Pesquisas relacionadas: bolo de chocolate", x: 700, y: 200, width: 280, height: 18))
        elements.append(element("side2", .link, "Pesquisas relacionadas: bolo de pote", x: 700, y: 230, width: 280, height: 18))
        return AccessibilitySnapshot(app: app, windowTitle: "bolo - Receitas Caseiras", elements: elements, capturedAt: Date())
    }

    enum AdMarker { case staticText, insideLink, parent }

    /// Videos in a grid of three columns: no single reading order the person surely means.
    static func grid() -> AccessibilitySnapshot {
        var elements = chrome()
        var index = 0
        for row in 0..<3 {
            for column in 0..<3 {
                index += 1
                elements.append(element(
                    "g\(index)", .link, "Vídeo de receita número \(index) para o fim de semana",
                    x: 20 + Double(column) * 320, y: 160 + Double(row) * 260, width: 300, height: 40
                ))
            }
        }
        return AccessibilitySnapshot(app: app, windowTitle: "Vídeos", elements: elements, capturedAt: Date())
    }

    /// Two lists of the same weight side by side: which one is "the" list is not clear.
    static func twoLists() -> AccessibilitySnapshot {
        var elements = chrome()
        for index in 0..<4 {
            elements.append(element("l\(index + 1)", .link, "Receita da lista da esquerda número \(index + 1)",
                                    x: 20, y: 160 + Double(index) * 90, width: 400))
            elements.append(element("m\(index + 1)", .link, "Receita da lista da direita número \(index + 1)",
                                    x: 560, y: 200 + Double(index) * 90, width: 400))
        }
        return AccessibilitySnapshot(app: app, windowTitle: "Receitas", elements: elements, capturedAt: Date())
    }

    static func page(_ fields: [ScreenElement], windowTitle: String = "Receitas Caseiras") -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: app, windowTitle: windowTitle, elements: chrome(siteSearchPlaceholder: nil) + fields,
                              capturedAt: Date())
    }

    static func transcript(_ text: String, locale: String = "pt-BR") -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: true, locale: locale, startedAt: now, updatedAt: now,
                          providerID: FastPathEngine.typedProviderID)
    }

    static func id(_ raw: String) -> ElementID { ElementID(rawValue: raw) }
}

// MARK: - Parsing the request

@Suite("Ordinal: which words ask for the Nth item")
struct OrdinalReferenceParsingTests {
    @Test(arguments: [
        ("clica no primeiro resultado", 1, OrdinalReference.Noun.result),
        ("clique no segundo resultado", 2, .result),
        ("abre o terceiro link", 3, .link),
        ("toca o primeiro vídeo", 1, .video),
        ("primeiro resultado", 1, .result),
        ("clica no 2º resultado, por favor", 2, .result),
        ("click the first result", 1, .result),
        ("click on the second video", 2, .video),
        ("open the third link please", 3, .link),
        ("play the 1st video", 1, .video),
    ])
    func ordinalsInPortugueseAndEnglish(text: String, position: Int, noun: OrdinalReference.Noun) {
        #expect(OrdinalReference.parse(text) == OrdinalReference(position: position, noun: noun))
    }

    @Test(arguments: [
        "clica no botão enviar",
        "clica no resultado",
        "primeiro abre o site e depois clica no resultado",
        "clica no primeiro resultado e depois no segundo",
        "fecha o primeiro vídeo",
        "click the first button",
        "",
    ])
    func otherRequestsAreNotOrdinal(text: String) {
        #expect(OrdinalReference.parse(text) == nil)
    }
}

// MARK: - Choosing the target

@Suite("Ordinal: a local click only without ambiguity")
struct OrdinalTargetingTests {
    private let targeting = OrdinalTargeting()

    @Test func aPlainListClicksTheNthTitleNotTheSourceLinkUnderIt() {
        let snapshot = OrdinalFixtures.resultList()
        #expect(targeting.resolve(OrdinalReference(position: 1, noun: .result), on: snapshot) == .target(OrdinalFixtures.id("r1")))
        #expect(targeting.resolve(OrdinalReference(position: 2, noun: .result), on: snapshot) == .target(OrdinalFixtures.id("r2")))
        #expect(targeting.resolve(OrdinalReference(position: 3, noun: .link), on: snapshot) == .target(OrdinalFixtures.id("r3")))
    }

    @Test func anAdThatSaysSoInItsOwnTitleIsNotCounted() {
        let snapshot = OrdinalFixtures.resultList(adFirst: true, adMarker: .insideLink)
        #expect(targeting.resolve(OrdinalReference(position: 1, noun: .result), on: snapshot) == .target(OrdinalFixtures.id("r1")))
    }

    /// A mark above an item may head a block whose other ads say nothing: nothing is counted alone.
    @Test(arguments: [OrdinalFixtures.AdMarker.staticText, .parent])
    func anAdvertisementAtOrAboveTheTargetGoesToTheJev(marker: OrdinalFixtures.AdMarker) {
        let snapshot = OrdinalFixtures.resultList(adFirst: true, adMarker: marker)
        guard case let .ambiguous(candidates, reason) = targeting.resolve(OrdinalReference(position: 1, noun: .result), on: snapshot) else {
            Issue.record("an ad above the first result must not be clicked locally")
            return
        }
        #expect(reason == .advertisement)
        // The Jev reads a clean list: the ad is not in it.
        #expect(!candidates.contains(OrdinalFixtures.id("ad1")))
        #expect(candidates.contains(OrdinalFixtures.id("r1")))
        #expect(candidates.count < snapshot.elements.count)
    }

    @Test func aGridGoesToTheJevWithOnlyItsItems() {
        let snapshot = OrdinalFixtures.grid()
        guard case let .ambiguous(candidates, reason) = targeting.resolve(OrdinalReference(position: 1, noun: .video), on: snapshot) else {
            Issue.record("a grid has no single reading order")
            return
        }
        #expect(reason == .grid)
        #expect(Set(candidates) == Set((1...9).map { OrdinalFixtures.id("g\($0)") }))
        #expect(candidates.first == OrdinalFixtures.id("g1"))
    }

    @Test func twoListsOfTheSameWeightGoToTheJev() {
        let snapshot = OrdinalFixtures.twoLists()
        guard case let .ambiguous(candidates, reason) = targeting.resolve(OrdinalReference(position: 1, noun: .result), on: snapshot) else {
            Issue.record("two lists alike: the person may mean either")
            return
        }
        #expect(reason == .competingLists)
        #expect(candidates.count == 8)
    }

    @Test func askingPastTheEndOfTheListIsSaid() {
        let snapshot = OrdinalFixtures.resultList(count: 2)
        #expect(targeting.resolve(OrdinalReference(position: 4, noun: .result), on: snapshot) == .tooFew(available: 2))
    }

    @Test func aScreenWithNoListHasNoCandidates() {
        let snapshot = OrdinalFixtures.page([])
        #expect(targeting.resolve(OrdinalReference(position: 1, noun: .result), on: snapshot) == .noCandidates)
    }
}

// MARK: - The search field of the page in front

@Suite("Search: the page's own search field, without a model")
struct SearchFieldTargetingTests {
    private let targeting = SearchFieldTargeting()

    private func expectTypeAndReturn(_ actions: [Action]?, field: String, query: String) {
        guard let actions, actions.count == 2,
              case let .typeText(text, .element(id)?) = actions[0], case let .press(combo) = actions[1] else {
            Issue.record("expected type into the field, then return; got \(String(describing: actions))")
            return
        }
        #expect(text == query)
        #expect(id.rawValue == field)
        #expect(combo.key == "return" && combo.modifiers.isEmpty)
    }

    @Test("An order to search that goes on after which one says what to type", arguments: [
        ("pesquisa algo pra dor de cabeça", "algo pra dor de cabeça"), ("pesquisa maior de idade", "maior de idade"), ("search for bigger than us", "bigger than us"),
        ("pesquisa alguma coisa pra tosse", "alguma coisa pra tosse"),
    ])
    func whichOnesOfWhat(_ said: String, _ query: String) {
        let snapshot = OrdinalFixtures.page([OrdinalFixtures.element("s1", .textField, "Pesquisar", x: 300, y: 60, width: 300, rawRole: "AXSearchField")])
        expectTypeAndReturn(targeting.actions(for: said, on: snapshot), field: "s1", query: query)
        for alone in ["pesquisa algo mais barato", "search for something cheaper", "procura algo pra dor de cabeça"] {
            #expect(targeting.actions(for: alone, on: snapshot) == nil, "\(alone)")
        }
    }

    @Test func aPortugueseFieldReceivesTheQueryInThePersonsOwnSpelling() {
        let snapshot = OrdinalFixtures.page([
            OrdinalFixtures.element("f1", .textField, nil, x: 300, y: 100, placeholder: "Pesquisar receitas"),
        ])
        expectTypeAndReturn(targeting.actions(for: "pesquisa Receita de Bolo", on: snapshot), field: "f1", query: "Receita de Bolo")
        expectTypeAndReturn(targeting.actions(for: "busca por bolo de fubá", on: snapshot), field: "f1", query: "bolo de fubá")
    }

    @Test func anEnglishFieldWorksTheSameWay() {
        let snapshot = OrdinalFixtures.page([
            OrdinalFixtures.element("f1", .textField, "Search", x: 300, y: 100),
        ])
        expectTypeAndReturn(targeting.actions(for: "search for cake recipes", on: snapshot), field: "f1", query: "cake recipes")
    }

    @Test func aSearchFieldSubroleNeedsNoLabel() {
        let snapshot = OrdinalFixtures.page([
            OrdinalFixtures.element("f1", .textField, nil, x: 300, y: 100, rawRole: "AXTextField", subrole: "AXSearchField"),
        ])
        expectTypeAndReturn(targeting.actions(for: "procura bolo de pote", on: snapshot), field: "f1", query: "bolo de pote")
    }

    @Test func aFieldWithoutASearchLabelIsNeverTypedInto() {
        let snapshot = OrdinalFixtures.page([
            OrdinalFixtures.element("f1", .textField, "Nome", x: 300, y: 100),
            OrdinalFixtures.element("f2", .textField, nil, x: 300, y: 140, placeholder: "Escreva uma mensagem"),
            OrdinalFixtures.element("f3", .textArea, "Pesquisa de satisfação", x: 300, y: 180),
        ])
        #expect(targeting.actions(for: "pesquisa receita de bolo", on: snapshot) == nil)
    }

    @Test func theBrowsersAddressBarIsNotTheSitesSearchField() {
        // The chrome has only the address bar ("Pesquisar ou digitar endereço"): typing there leaves the site.
        let snapshot = OrdinalFixtures.page([])
        #expect(targeting.actions(for: "pesquisa receita de bolo", on: snapshot) == nil)
    }

    @Test func twoSearchFieldsAreNotGuessedBetween() {
        let snapshot = OrdinalFixtures.page([
            OrdinalFixtures.element("f1", .textField, nil, x: 300, y: 100, placeholder: "Pesquisar receitas"),
            OrdinalFixtures.element("f2", .textField, nil, x: 300, y: 600, placeholder: "Pesquisar na comunidade"),
        ])
        #expect(targeting.actions(for: "pesquisa receita de bolo", on: snapshot) == nil)
    }

    @Test func aFieldThatAlreadyHoldsTextIsLeftToTheNormalRoute() {
        // Typing would add to the old words, not replace them.
        let snapshot = OrdinalFixtures.page([
            OrdinalFixtures.element("f1", .textField, "Pesquisar", x: 300, y: 100, value: "bolo de cenoura"),
        ])
        #expect(targeting.actions(for: "pesquisa receita de pão", on: snapshot) == nil)
    }

    @Test func aSiteNamedThatIsNotTheOneInFrontIsNotSearchedHere() {
        let snapshot = OrdinalFixtures.page([
            OrdinalFixtures.element("f1", .textField, nil, x: 300, y: 100, placeholder: "Pesquisar receitas"),
        ], windowTitle: "Receitas Caseiras")
        #expect(targeting.actions(for: "pesquisa receita de bolo no Sabores do Sul", on: snapshot) == nil)
        #expect(targeting.actions(for: "search cake recipes on Example.com", on: snapshot) == nil)
        // The site in front, named: its name is not part of the query.
        expectTypeAndReturn(targeting.actions(for: "pesquisa receita de bolo no Receitas Caseiras", on: snapshot),
                            field: "f1", query: "receita de bolo")
        // Words after "no" that are not the page's own name: not guessed here (another site, or a word of the query).
        #expect(targeting.actions(for: "pesquisa bolo no pote", on: snapshot) == nil)
    }

    @Test func otherRequestsAreNotSearches() {
        let snapshot = OrdinalFixtures.page([
            OrdinalFixtures.element("f1", .textField, nil, x: 300, y: 100, placeholder: "Pesquisar receitas"),
        ])
        #expect(targeting.actions(for: "clica em pesquisar", on: snapshot) == nil)
        #expect(targeting.actions(for: "pesquisa", on: snapshot) == nil)
        #expect(targeting.actions(for: "pesquisa receita de bolo e clica no primeiro resultado", on: snapshot) == nil)
    }
}

// MARK: - Wiring: the decision batch and the Jev-only options

@Suite("Ordinal and search: what the router and the Jev get")
struct LocalScreenTargetWiringTests {
    @Test func theBatchBuilderClosesAClearOrdinalLocallyWithAScreenChosenStep() throws {
        let snapshot = OrdinalFixtures.resultList()
        let steps = try #require(DecisionBatchBuilder().localSteps(
            transcript: OrdinalFixtures.transcript("clica no segundo resultado"), snapshot: snapshot, snapshotGeneration: 9
        ))
        #expect(steps.count == 1)
        #expect(steps[0].action == .click(target: .element(OrdinalFixtures.id("r2")), button: .left, count: 1))
        // Picked by place on the page, not named by the person: the gate checks it against the request.
        #expect(steps[0].origin == .planner)
        #expect(steps[0].provenance?.referencedElementIDs == [OrdinalFixtures.id("r2")])
        #expect(steps[0].provenance?.snapshotGeneration == 9)
    }

    @Test func theBatchBuilderTypesASearchLocally() throws {
        let snapshot = OrdinalFixtures.resultList()
        let steps = try #require(DecisionBatchBuilder().localSteps(
            transcript: OrdinalFixtures.transcript("pesquisa bolo de milho"), snapshot: snapshot, snapshotGeneration: 3
        ))
        #expect(steps.map(\.action).first == .typeText(text: "bolo de milho", into: .element(OrdinalFixtures.id("s1"))))
        #expect(steps.allSatisfy { $0.origin == .fastPath })
        #expect(steps.first?.provenance?.textFromScreen == false)
    }

    @Test func anAmbiguousOrdinalIsNotLocalAndItsDecisionSeesOnlyTheCandidates() throws {
        let snapshot = OrdinalFixtures.resultList(adFirst: true)
        let builder = DecisionBatchBuilder()
        let transcript = OrdinalFixtures.transcript("clica no primeiro resultado")
        #expect(builder.localSteps(transcript: transcript, snapshot: snapshot, snapshotGeneration: 1) == nil)
        let request = builder.makeRequest(
            transcript: transcript, snapshot: snapshot, fastPathReason: .noMatch,
            needsAddressedCheck: false, needsTargetBox: false
        )
        guard case let .text(text)? = request.evidence.first(where: { $0.key == DecisionBatchBuilder.EvidenceKey.snapshot })?.value else {
            Issue.record("the snapshot evidence is missing")
            return
        }
        let lines = text.split(separator: "\n")
        #expect(text.contains("@r1") && !text.contains("@ad1"), "the Jev reads a list without the ad")
        #expect(!text.contains("@a1"), "the address bar is not a result")
        #expect(!text.contains("@side1"), "the sidebar is not the list")
        #expect(lines.count < snapshot.elements.count)
    }

    @Test func aRequestThatIsNeitherKeepsTheWholeSnapshotEvidence() {
        let snapshot = OrdinalFixtures.resultList()
        let request = DecisionBatchBuilder().makeRequest(
            transcript: OrdinalFixtures.transcript("clica em categorias"), snapshot: snapshot, fastPathReason: .noMatch,
            needsAddressedCheck: false, needsTargetBox: false
        )
        guard case let .text(text)? = request.evidence.first(where: { $0.key == DecisionBatchBuilder.EvidenceKey.snapshot })?.value else {
            Issue.record("the snapshot evidence is missing")
            return
        }
        #expect(text.contains("@a1") && text.contains("@side1"))
    }

    @Test func theJevOnlyOptionsForAnAmbiguousOrdinalAreTheFilteredCandidates() {
        let snapshot = OrdinalFixtures.grid()
        let options = JevOnlyOptionBuilder().build(
            clause: "clica no primeiro vídeo", snapshot: snapshot, metadata: nil, typedText: nil, fieldsOnly: false
        )
        #expect(options.count == 9)
        #expect(options.allSatisfy { $0.label.hasPrefix("link ") })
        #expect(options.first?.action == .click(target: .element(OrdinalFixtures.id("g1")), button: .left, count: 1))
    }

    /// As a browser shows them before its whole tree is built.
    @Test func buttonsAndLinksWithNoPressAreOfferedToBeClicked() {
        let snapshot = AccessibilitySnapshot(
            app: AppRef(bundleID: "org.example.browser", name: "Browser", pid: 1),
            elements: [ScreenElement(id: ElementID(rawValue: "b"), role: .button, rawRole: "AXButton", title: "Continue"),
                       ScreenElement(id: ElementID(rawValue: "l"), role: .link, rawRole: "AXLink", title: "Details"),
                       ScreenElement(id: ElementID(rawValue: "t"), role: .staticText, rawRole: "AXStaticText", title: "Words")],
            capturedAt: Date(timeIntervalSince1970: 1))
        let options = JevOnlyOptionBuilder().build(
            clause: "click continue", snapshot: snapshot, metadata: nil, typedText: nil, fieldsOnly: false)
        #expect(options.map(\.action) == ["b", "l"].map {
            .click(target: .element(ElementID(rawValue: $0)), button: .left, count: 1)
        })
    }
}

// MARK: - The Jev-only planner

@Suite("Ordinal and search in the Jev-only planner")
struct LocalScreenTargetJevOnlyTests {
    private func round(_ planner: JevOnlyPlanner, _ text: String, _ snapshot: AccessibilitySnapshot) async -> [PlannedStep] {
        await planner.nextSteps(
            transcript: OrdinalFixtures.transcript(text), snapshot: snapshot, metadata: nil, generation: 5,
            replanReason: nil, startsTurn: true, done: [], preferredLanguages: ["pt-BR"]
        )
    }

    @Test func aClearFirstResultIsClickedWithoutCallingTheJev() async {
        let jev = JevOnlyFixtures.jev(picks: "Bolo")
        let planned = await round(JevOnlyFixtures.planner(jev), "clica no primeiro resultado", OrdinalFixtures.resultList())
        let steps = JevOnlyFixtures.steps(planned)
        #expect(steps.map(\.action) == [.click(target: .element(OrdinalFixtures.id("r1")), button: .left, count: 1)])
        #expect(steps.first?.origin == .planner)
        #expect(JevOnlyFixtures.controls(planned) == [.done])
        #expect(await jev.recordedRequests().isEmpty)
    }

    @Test func aSearchWithoutASiteIsTypedWithoutCallingTheJev() async {
        let jev = JevOnlyFixtures.jev(picks: nil)
        let planned = await round(JevOnlyFixtures.planner(jev), "pesquisa receita de bolo", OrdinalFixtures.resultList())
        let steps = JevOnlyFixtures.steps(planned)
        #expect(steps.count == 2)
        #expect(steps.first?.action == .typeText(text: "receita de bolo", into: .element(OrdinalFixtures.id("s1"))))
        #expect(await jev.recordedRequests().isEmpty)
    }

    @Test func anAdvertisementSendsTheJevAShorterList() async {
        let jev = JevOnlyFixtures.jev(picks: "Bolo de cenoura")
        let snapshot = OrdinalFixtures.resultList(adFirst: true)
        let planned = await round(JevOnlyFixtures.planner(jev), "clica no primeiro resultado", snapshot)
        #expect(JevOnlyFixtures.steps(planned).map(\.action) == [.click(target: .element(OrdinalFixtures.id("r1")), button: .left, count: 1)])
        let requests = await jev.recordedRequests()
        #expect(requests.count == 1)
        guard case let .choice(options, _)? = requests.first?.questions["element"]?.kind else {
            Issue.record("the element question must be a choice")
            return
        }
        #expect(!options.contains { $0.label.contains("Forma de bolo") })
        #expect(!options.contains { $0.label.contains("Endereço") })
        #expect(options.count <= 8)
    }
}
