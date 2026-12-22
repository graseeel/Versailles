import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

private typealias F = OrdinalFixtures

private func page(_ elements: [ScreenElement], title: String = "Página") -> AccessibilitySnapshot {
    F.page(elements, windowTitle: title)
}

/// Titles with their source line under each, as a results list shows them.
private func links(_ count: Int, from y: Double = 200) -> [ScreenElement] {
    (0..<count).flatMap { index in
        let top = y + Double(index) * 90
        return [
            F.element("r\(index + 1)", .link, F.titles[index % F.titles.count], x: 20, y: top),
            F.element("u\(index + 1)", .link, "receitas.exemplo.com.br › bolo › \(index + 1)", x: 20, y: top + 32,
                      width: 300, height: 18),
        ]
    }
}

private func resolve(_ text: String, _ snapshot: AccessibilitySnapshot) -> OrdinalTargetResolution {
    guard let reference = OrdinalReference.parse(text) else { return .noCandidates }
    return OrdinalTargeting().resolve(reference, on: snapshot)
}

private func isClick(_ resolution: OrdinalTargetResolution) -> Bool {
    if case .target = resolution { true } else { false }
}

@Suite("Ordinal: the order said on the page in front")
struct OrdinalOnPageTests {
    @Test(arguments: [
        ("aperta no sexto resultado", 6, OrdinalReference.Noun.result),
        ("entra no décimo link", 10, .link),
        ("abre o resultado número 3", 3, .result),
        ("clica no vídeo número dois", 2, .video),
        ("toca a segunda música", 2, .item),
        ("abre a primeira notícia", 1, .result),
        ("abre o último e-mail", -1, .message),
        ("open the second one", 2, .item),
        ("click the seventh article", 7, .result),
        ("clica no 10º resultado", 10, .result),
    ])
    func theWordsThatAskForAPlace(text: String, position: Int, noun: OrdinalReference.Noun) {
        #expect(OrdinalReference.parse(text) == OrdinalReference(position: position, noun: noun))
    }

    @Test(arguments: ["clica no primeiro vídeo da Adele", "abre o segundo andar", "o número 3", "clica no primeiro"])
    func whatIsMoreOrLessThanAPlaceIsNotOne(text: String) {
        #expect(OrdinalReference.parse(text) == nil)
    }

    @Test(arguments: [("o segundo", 2), ("agora o terceiro", 3), ("abre o último", -1), ("the second", 2)])
    func aPlaceSaidAlone(text: String, position: Int) {
        #expect(OrdinalReference.position(alone: text) == position)
    }

    /// A title with its length is a video by itself; alone, it is still no list.
    @Test func oneItemAloneIsNoList() {
        let heading = F.element("h", .other, nil, x: 20, y: 200, rawRole: "AXHeading")
        let title = F.element("r1", .link, "Gatos dormindo no telhado 3 minutos", x: 20, y: 200, parent: "h")
        #expect(!isClick(resolve("clica no primeiro vídeo", page([heading, title]))))
    }

    /// Cut by the top of the page, an item counts while its middle shows.
    @Test func aListScrolledPartOfTheWayIsCountedFromTheFirstInSight() {
        let web = F.element("web", .other, nil, x: 0, y: 160, width: 1_200, height: 700, rawRole: "AXWebArea")
        #expect(resolve("clica no primeiro resultado", page([web] + links(4, from: 150))) == .target(F.id("r1")))
        #expect(resolve("clica no primeiro resultado", page([web] + links(4, from: 140))) == .target(F.id("r2")))
        #expect(resolve("clica no primeiro resultado", page([web] + links(4, from: 200))) == .target(F.id("r1")))
    }

    /// Scrolled down a long page, the items above were read only in part: the ones in sight are the ones counted, and
    /// past them nothing is known.
    @Test func aPageReadWithAGapAboveIsCountedByWhatIsInSight() {
        let web = F.element("web", .other, nil, x: 0, y: 160, width: 1_200, height: 700, rawRole: "AXWebArea")
        // The first two of the page, out of sight, then the ones on screen; what is between was left out.
        let above = links(2, from: -900).map { element in
            var element = element
            element.id = F.id("above-" + element.id.rawValue)
            return element
        }
        var snapshot = page([web] + above + links(4, from: 200))
        snapshot.offscreenLeftOut = true
        #expect(resolve("clica no primeiro resultado", snapshot) == .target(F.id("r1")))
        #expect(resolve("clica no terceiro resultado", snapshot) == .target(F.id("r3")))
        #expect(!isClick(resolve("clica no quinto resultado", snapshot)))
        #expect(!isClick(resolve("clica no último resultado", snapshot)))
    }

    @Test(arguments: ["As pessoas também perguntam", "People also ask", "Pesquisas relacionadas"])
    func aBlockOfRelatedQuestionsAboveTheItemLeavesItToTheModel(heading: String) {
        let aside = F.element("h", .staticText, heading, x: 20, y: 245, width: 300, height: 20)
        let snapshot = page(links(4, from: 200) + [aside])
        #expect(!isClick(resolve("clica no segundo resultado", snapshot)))
        #expect(resolve("clica no primeiro resultado", snapshot) == .target(F.id("r1")))
    }

    @Test func aVideoNeedsItsLength() {
        var articles = page(links(3))
        for (number, id) in ["r1", "r2", "r3"].enumerated() {
            guard let at = articles.elements.firstIndex(where: { $0.id == F.id(id) }) else { continue }
            articles.elements[at].label = "Vídeo de receita número \(number) para o fim de semana"
        }
        // The word alone is not a video: an article may be about one.
        #expect(!isClick(resolve("clica no primeiro vídeo", articles)))
        #expect(resolve("clica no primeiro resultado", articles) == .target(F.id("r1")))
    }

    /// The mail window of the fixtures: folders at one line a row, messages at two.
    @Test func theNthMessageIsARowOfTwoLines() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ax-mail.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let mail = try decoder.decode(AccessibilitySnapshot.self, from: Data(contentsOf: url))
        #expect(resolve("abre o segundo e-mail", mail) == .target(F.id("e32")))
        #expect(resolve("abre a última mensagem", mail) == .target(F.id("e37")))
    }

    // MARK: through the router

    private func route(
        _ text: String, _ engine: TurnRouterEngine, _ snapshot: AccessibilitySnapshot
    ) async throws -> [Action] {
        let decision = try await engine.route(
            transcript: LoopTestFixtures.transcript(text), snapshot: snapshot, screenImage: nil,
            screenImageFrameInPoints: nil, context: RouterSessionContext(sessionOpen: true), speculated: nil)
        guard case let .steps(steps, _, .local) = decision else { return [] }
        return steps.map(\.action)
    }

    private func click(_ id: String) -> Action { .click(target: .element(F.id(id)), button: .left, count: 1) }

    @Test(arguments: ["clica no primeiro resultado", "pesquisa bolo de cenoura"])
    func aPlaceSaidAloneFollowsASearchOrAList(before: String) async throws {
        let engine = TurnRouterEngine()
        let snapshot = F.resultList()
        _ = try await route(before, engine, snapshot)

        #expect(try await route("o segundo", engine, snapshot) == [click("r2")])
        #expect(try await route("agora o terceiro", engine, snapshot) == [click("r3")])
    }

    @Test func aPlaceSaidAloneMeansNothingAfterAnotherRequest() async throws {
        let engine = TurnRouterEngine()
        let snapshot = F.resultList()
        _ = try await route("clica no primeiro resultado", engine, snapshot)
        _ = try await route("aumenta o volume", engine, snapshot)

        #expect(try await route("o segundo", engine, snapshot) == [])
        #expect(try await route("o segundo", TurnRouterEngine(), snapshot) == [])
    }

    /// The click is one picked by its place: the gate judges the item's name as for a step of the model.
    @Test(arguments: ["Excluir permanentemente todas as fotos", "Enviar pagamento para a loja agora"])
    func theClickIsJudgedByTheNameOfWhatIsThere(name: String) async throws {
        var screen = page(links(3))
        let at = try #require(screen.elements.firstIndex { $0.id == F.id("r1") })
        screen.elements[at].label = name
        let decision = try await TurnRouterEngine().route(
            transcript: LoopTestFixtures.transcript("clica no primeiro resultado"), snapshot: screen, screenImage: nil,
            screenImageFrameInPoints: nil, context: RouterSessionContext(sessionOpen: true), speculated: nil)
        guard case let .steps(steps, _, .local) = decision, let step = steps.first else {
            Issue.record("expected a local click")
            return
        }
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore(
            ConfirmationPreferences(asksBefore: Set(ConfirmationCategory.allCases))))
        let context = StepGateContext(snapshot: screen, focusedApp: F.app, screenTextInPrompt: false,
                                      sensitiveFlows: [], userRequestText: "clica no primeiro resultado")
        guard case .confirm = await gate.evaluate(step: step, context: context) else {
            Issue.record("a click on \(name) asks first")
            return
        }
    }
}
