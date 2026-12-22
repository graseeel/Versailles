import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// A results page made of cards: a large picture with its duration drawn on it, the title beside it, the channel and a
/// chapters button under the title, filter chips above. No real site: the words on screen are generic.
enum Cards {
    enum Picture { case unnamedLink, linkNamedByItsDuration, imageInsideALink }

    static let titles = ["vídeo de gatos mais engraçados da internet", "1 hora de vídeos de cachorros e gatos",
                         "Momentos graciosos de gatos para rir", "Gatos que não querem tomar banho"]

    static func element(
        _ id: String, _ role: ElementRole, _ label: String?, _ x: Double, _ y: Double, _ width: Double, _ height: Double,
        value: String? = nil, parent: String? = nil
    ) -> ScreenElement {
        OrdinalFixtures.element(id, role, label, x: x, y: y, width: width, height: height, value: value, parent: parent)
    }

    static func page(
        count: Int = 3, picture: Picture = .unnamedLink, truncated: Bool = false, sponsoredFirst: Bool = false,
        duration: Bool = true
    ) -> AccessibilitySnapshot {
        var elements = OrdinalFixtures.chrome()
        elements.append(element("chip", .button, "Vídeos", 440, 140, 50, 30))
        for index in 0..<count {
            let y = 180 + Double(index) * 210, n = index + 1
            switch picture {
            case .unnamedLink:
                elements.append(element("p\(n)", .link, nil, 180, y, 350, 198))
            case .linkNamedByItsDuration:
                elements.append(element("p\(n)", .link, "10 minutos e 2\(n) segundos", 180, y, 350, 198))
            case .imageInsideALink:
                elements.append(element("p\(n)", .link, nil, 180, y, 350, 198))
                elements.append(element("i\(n)", .image, nil, 180, y, 350, 198, parent: "p\(n)"))
            }
            if duration {
                elements.append(element("d\(n)", .staticText, nil, 490, y + 175, 35, 14, value: "10:2\(n)"))
            }
            elements.append(element("t\(n)", .link, titles[index % titles.count], 542, y + 2, 300, 24))
            elements.append(element("c\(n)", .link, "Compilações de animais engraçados \(n)", 570, y + 50, 180, 16))
            elements.append(element("k\(n)", .button, "6 capítulos do vídeo", 542, y + 95, 500, 26))
            if sponsoredFirst, index == 0 {
                elements.append(element("ad", .staticText, "Patrocinado", 542, y + 30, 90, 14))
            }
        }
        return AccessibilitySnapshot(app: OrdinalFixtures.app, windowTitle: "gatos - Vídeos", elements: elements,
                                     capturedAt: Date(), truncated: truncated)
    }

    static func photos(columns: Int) -> AccessibilitySnapshot {
        var elements = OrdinalFixtures.chrome()
        for index in 0..<(columns * 3) {
            elements.append(element("f\(index + 1)", .image, nil, 20 + Double(index % columns) * 220,
                                    180 + Double(index / columns) * 180, 200, 160))
        }
        return AccessibilitySnapshot(app: OrdinalFixtures.app, windowTitle: "Fotos", elements: elements, capturedAt: Date())
    }

    static func id(_ raw: String) -> ElementID { ElementID(rawValue: raw) }

    static func center(_ id: String, in snapshot: AccessibilitySnapshot) -> Point {
        snapshot.elements.first { $0.id.rawValue == id }!.frame!.center
    }
}

@Suite("Ordinal: a list of pictures with titles")
struct OrdinalMediaTests {
    private func resolve(_ text: String, on snapshot: AccessibilitySnapshot) -> OrdinalTargetResolution? {
        OrdinalReference.parse(text).map { OrdinalTargeting().resolve($0, on: snapshot) }
    }

    @Test(arguments: [Cards.Picture.unnamedLink, .linkNamedByItsDuration, .imageInsideALink])
    func theNthVideoIsReadFromTheTreeAlone(picture: Cards.Picture) {
        let page = Cards.page(picture: picture)
        #expect(resolve("clica no primeiro vídeo", on: page) == .target(Cards.id("t1")))
        #expect(resolve("abre o segundo vídeo", on: page) == .target(Cards.id("t2")))
        #expect(resolve("toca o último vídeo", on: page) == .target(Cards.id("t3")))
        #expect(resolve("open the last video", on: page) == .target(Cards.id("t3")))
        #expect(resolve("clica no primeiro resultado", on: page) == .target(Cards.id("t1")))
        #expect(resolve("clica no segundo item", on: page) == .target(Cards.id("t2")))
        #expect(resolve("clica no quinto vídeo", on: page) == .tooFew(available: 3))
    }

    @Test func theEndOfAListIsNotGuessedWhenTheRestOfThePageWasLeftOut() {
        var page = Cards.page()
        page.offscreenLeftOut = true
        #expect(resolve("clica no primeiro vídeo", on: page) == .target(Cards.id("t1")))
        #expect(resolve("abre o segundo vídeo", on: page) == .target(Cards.id("t2")))
        for text in ["toca o último vídeo", "clica no quinto vídeo"] {
            guard case .ambiguous(_, .unclear) = resolve(text, on: page) else {
                Issue.record("\(text) was settled without the rest of the page")
                continue
            }
        }
    }

    @Test(arguments: [("clica no primeiro vídeo", "p1"), ("clica no primeiro vídeo", "t1")])
    func theDecisionModelMayPointAtThePictureOrTheTitle(_ text: String, _ id: String) {
        // A cut tree is not closed alone: the model chooses, and its point on an item is taken.
        let page = Cards.page(truncated: true)
        #expect(LocalScreenTargets.resolve(text, on: page) == nil)
        #expect(TargetClickCheck.mayBeKnown(text, on: page))
        let point = Cards.center(id, in: page)
        #expect(TargetClickCheck().clickPoint(for: text, at: point, visible: 0.9, boxConfidence: 0.9, on: page,
                                              onlyKnown: true) == point)
    }

    @Test(arguments: ["chip", "c1", "k1", "s1"])
    func aPointOutsideTheItemsIsNotTaken(id: String) {
        let page = Cards.page(truncated: true)
        #expect(TargetClickCheck().clickPoint(for: "clica no primeiro vídeo", at: Cards.center(id, in: page), visible: 0.9,
                                              boxConfidence: 0.9, on: page, onlyKnown: true) == nil)
    }

    @Test func anUnsureModelStillClicksNothing() {
        let page = Cards.page(truncated: true)
        #expect(TargetClickCheck().clickPoint(for: "clica no primeiro vídeo", at: Cards.center("p1", in: page), visible: 0.2,
                                              boxConfidence: 0.9, on: page, onlyKnown: true) == nil)
    }

    @Test func aSponsoredCardIsNotOneOfTheItems() {
        let page = Cards.page(sponsoredFirst: true)
        guard case let .ambiguous(candidates, reason) = resolve("clica no primeiro vídeo", on: page) else {
            Issue.record("an ad at the asked place is not clicked alone")
            return
        }
        #expect(reason == .advertisement)
        #expect(candidates == [Cards.id("t2"), Cards.id("t3")])
        let check = TargetClickCheck()
        #expect(check.clickPoint(for: "clica no primeiro vídeo", at: Cards.center("p1", in: page), visible: 0.9,
                                 boxConfidence: 0.9, on: page, onlyKnown: true) == nil)
        #expect(check.clickPoint(for: "clica no primeiro vídeo", at: Cards.center("p2", in: page), visible: 0.9,
                                 boxConfidence: 0.9, on: page, onlyKnown: true) != nil)
    }

    @Test func photosAreItemsWithoutAnyText() {
        #expect(resolve("abre a primeira foto", on: Cards.photos(columns: 1)) == .target(Cards.id("f1")))
        #expect(resolve("abre a última foto", on: Cards.photos(columns: 1)) == .target(Cards.id("f3")))
        let grid = Cards.photos(columns: 3)
        guard case .ambiguous(_, .grid) = resolve("abre a primeira foto", on: grid) else {
            Issue.record("a grid goes to the decision model")
            return
        }
        #expect(TargetClickCheck.mayBeKnown("abre a primeira foto", on: grid))
    }

    @Test func aPageWithNoSuchItemIsLeftToThePicture() {
        let list = OrdinalFixtures.resultList()
        #expect(resolve("abre a primeira foto", on: list) == .noCandidates)
        #expect(!TargetClickCheck.mayBeKnown("abre a primeira foto", on: list))
        // The chip says "Vídeos"; it is not a video.
        let chipOnly = Cards.page(count: 0)
        #expect(!TargetClickCheck.mayBeKnown("clica no primeiro vídeo", on: chipOnly))
    }

    @Test func theRouterClosesItWithoutAnyModel() async throws {
        let decider = FakeDecisionProvider(answers: [:])
        let engine = TurnRouterEngine(decisionProvider: decider, generator: nil, plannerSpeculationEnabled: false)
        let decision = try await engine.route(
            transcript: OrdinalFixtures.transcript("clica no primeiro vídeo"), snapshot: Cards.page(), screenImage: nil,
            screenImageFrameInPoints: nil, context: RouterSessionContext(sessionOpen: true, snapshotGeneration: 1),
            speculated: nil
        )
        guard case let .steps(steps, _, route) = decision, case let .click(.element(id), _, _)? = steps.first?.action else {
            Issue.record("expected a local click, got \(decision)")
            return
        }
        #expect(route == .local)
        #expect(steps.count == 1)
        #expect(id == Cards.id("t1"))
        #expect(await decider.recordedRequests().isEmpty)
    }
}

@Suite("TargetClickCheck: a button that does another thing")
struct AnotherVerbTests {
    private static let frame = Rect(x: 0, y: 100, width: 160, height: 30)

    private static func screen(_ label: String, role: ElementRole = .button) -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: OrdinalFixtures.app, windowTitle: "Caixa", elements: [
            ScreenElement(id: ElementID(rawValue: "b"), role: role, rawRole: "AX", label: label, frame: frame),
        ], capturedAt: Date())
    }

    private func point(_ text: String, _ screen: AccessibilitySnapshot) -> Point? {
        TargetClickCheck().clickPoint(for: text, at: Self.frame.center, visible: 0.6, boxConfidence: nil, on: screen,
                                      onlyKnown: true)
    }

    @Test(arguments: [
        ("clica em aceitar convite", "Recusar convite"), ("clica em baixar relatório", "Apagar relatório"),
        ("clica no botão exportar projeto", "Excluir projeto"), ("clica em salvar alterações", "Descartar alterações"),
        ("clica em cancelar assinatura", "Renovar assinatura"), ("clica em responder a Ana", "Bloquear Ana"),
        ("clica em arquivar conversa", "Silenciar conversa"), ("keep the file", "Delete file"),
        ("abre o projeto", "Excluir projeto"),
    ])
    func theNeighbourWithTheSameNounIsNotKnown(_ text: String, _ label: String) {
        for role in [ElementRole.button, .link] {
            let screen = Self.screen(label, role: role)
            #expect(!TargetClickCheck.mayBeKnown(text, on: screen))
            #expect(point(text, screen) == nil)
        }
    }

    @Test(arguments: [
        ("aceita o convite", "Aceitar convite"), ("accept the invite", "Aceitar convite accept invite"),
        ("clica no convite", "Recusar convite"), ("clica em excluir projeto", "Excluir projeto"),
        ("apaga o projeto", "Excluir projeto"), ("abre o convite", "Ver convite"),
        ("clica em fecha sem salvar", "Fechar sem salvar"),
    ])
    func theAskedButtonStaysKnown(_ text: String, _ label: String) {
        let screen = Self.screen(label)
        #expect(TargetClickCheck.mayBeKnown(text, on: screen))
        #expect(point(text, screen) != nil)
    }
}
