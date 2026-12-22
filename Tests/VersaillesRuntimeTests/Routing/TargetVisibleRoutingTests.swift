import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// Field test of 21/12/2026, 21h: a request whose target was not on the screen became a click on something else.
/// The numbers of each answer are the ones Jev gave to the same kind of screen in `bench/TargetVisibleBench`.
@Suite("TargetVisibleRouting")
struct TargetVisibleRoutingTests {
    private static let screen = Rect(x: 0, y: 0, width: 1000, height: 1000)

    private static func element(_ id: String, _ role: ElementRole, _ name: String, y: Double, x: Double = 0,
                                width: Double = 200, height: Double = 40, enabled: Bool = true) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: "AX", label: name,
                      frame: Rect(x: x, y: y, width: width, height: height), isEnabled: enabled)
    }

    private static func snapshot(_ app: String, _ elements: [ScreenElement]) -> AccessibilitySnapshot {
        let window = ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", title: app, frame: screen)
        return AccessibilitySnapshot(app: AppRef(bundleID: "com.example.front", name: app, pid: 7),
                                     elements: [window] + elements, capturedAt: Date(timeIntervalSince1970: 0))
    }

    private static let notes = snapshot("Notas", [
        element("a", .row, "Notas", y: 100), element("b", .row, "Receitas", y: 140), element("c", .row, "Trabalho", y: 180),
    ])
    private static let browser = snapshot("Navegador", [
        element("a", .tab, "Painel (127.0.0.1)", y: 0), element("b", .tab, "Wikipédia, a enciclopédia livre", y: 0, x: 200),
        element("v", .image, "Player de vídeo", y: 200, width: 600, height: 400),
        element("p", .link, "Lista: mais músicas", y: 200, x: 700),
    ])
    private static let settings = snapshot("Ajustes", [
        element("close", .button, "Fechar", y: 0, width: 14, height: 14),
        element("a", .row, "Rede", y: 100), element("b", .row, "Notificações", y: 140), element("c", .row, "Som", y: 180),
    ])

    /// Where the click goes for an answer whose box has its middle at `point`; nil for the planner.
    private static func click(_ said: String, on snapshot: AccessibilitySnapshot?, at point: Point, visible: Double?,
                              box: Double? = 0.9, route: String = "local_command") -> Point? {
        var answers: [String: DecisionAnswer] = [
            "route": .choice(key: route, scores: [:]),
            "target_box": .box(Rect(x: point.x / 1000 - 0.01, y: point.y / 1000 - 0.01, width: 0.02, height: 0.02), confidence: box),
        ]
        if let visible { answers["target_visible"] = .noul(visible) }
        let outcome = DecisionBatchBuilder().steps(
            from: DecisionResponse(answers: answers, usage: DecisionUsage(model: "fake", latency: .zero)),
            requestText: said, snapshot: snapshot, screenImageFrameInPoints: screen
        )
        guard case let .local(steps) = outcome, case let .click(.point(place), .left, 1)? = steps.first?.action else {
            #expect(outcome == .planner, "a refused click is the planner's, never a question or silence")
            return nil
        }
        return place
    }

    private static func isNear(_ lhs: Point?, _ rhs: Point) -> Bool {
        lhs.map { abs($0.x - rhs.x) < 0.001 && abs($0.y - rhs.y) < 0.001 } ?? false
    }

    // MARK: - The table of the field test

    @Test("What is not on the screen is never clicked", arguments: [
        ("abre o site da wikipedia", "Notas", Point(x: 100, y: 120), 0.01, 0.20),
        ("fecha a calculadora", "Navegador", Point(x: 100, y: 20), 0.02, 0.75),
        ("fecha os ajustes", "Ajustes", Point(x: 40, y: 7), 0.81, 0.93),
        ("abre a pasta Downloads", "Navegador", Point(x: 300, y: 20), 0.02, 0.19),
        ("vai para o final da música", "Navegador", Point(x: 750, y: 220), 0.04, 0.67),
        ("fecha o Notas", "Notas", Point(x: 40, y: 7), 0.89, 0.95),
    ])
    func absent(_ said: String, _ front: String, _ point: Point, _ visible: Double, _ box: Double) {
        let snapshot = [Self.notes, Self.browser, Self.settings].first { $0.app.name == front }
        #expect(Self.click(said, on: snapshot, at: point, visible: visible, box: box) == nil)
    }

    @Test("What is on the screen is still clicked, in the one call", arguments: [
        ("clica na pasta Notas", "Notas", Point(x: 100, y: 120), 0.90, 0.97),
        ("vai para a aba da Wikipédia", "Navegador", Point(x: 300, y: 20), 0.97, 0.45),
        ("abre as notificações", "Ajustes", Point(x: 100, y: 160), 0.96, 0.84),
    ])
    func present(_ said: String, _ front: String, _ point: Point, _ visible: Double, _ box: Double) {
        let snapshot = [Self.notes, Self.browser, Self.settings].first { $0.app.name == front }
        #expect(Self.isNear(Self.click(said, on: snapshot, at: point, visible: visible, box: box), point))
    }

    // MARK: - The model's certainty

    @Test func theBoxAloneIsNoReasonToClick() {
        let place = Point(x: 100, y: 120)
        #expect(Self.click("clica na pasta Notas", on: Self.notes, at: place, visible: nil) == nil)
        #expect(Self.click("clica na pasta Notas", on: Self.notes, at: place, visible: .nan) == nil)
        #expect(Self.click("clica na pasta Notas", on: Self.notes, at: place, visible: 0.9, box: 0.1) == nil)
        #expect(Self.isNear(Self.click("clica na pasta Notas", on: Self.notes, at: place, visible: 0.9, box: nil), place),
                "a model that gives no confidence for its boxes")
        #expect(Self.click("clica na pasta Notas", on: Self.notes, at: place, visible: 0.9, route: "agent_task") == nil)
    }

    @Test func aPaintedTargetNeedsMoreCertainty() {
        // Nothing known under the point: a canvas, or the controls drawn inside a video.
        for (snapshot, point) in [(nil, Point(x: 500, y: 500)), (Self.browser, Point(x: 50, y: 580))] {
            #expect(Self.isNear(Self.click("clica no círculo vermelho", on: snapshot, at: point, visible: 0.88), point))
            #expect(Self.click("clica no círculo vermelho", on: snapshot, at: point, visible: 0.7) == nil)
        }
    }

    // MARK: - The words on the screen

    @Test func anotherLanguageIsNotARefusal() {
        let mail = Self.snapshot("Mail", [Self.element("s", .button, "Send", y: 0), Self.element("a", .button, "Attach", y: 0, x: 200)])
        let send = Point(x: 100, y: 20)
        #expect(Self.isNear(Self.click("clica em enviar", on: mail, at: send, visible: 0.88), send))
        #expect(Self.click("clica em enviar", on: mail, at: send, visible: 0.7) == nil)
    }

    @Test func aBoxOneRowOffIsPutOnTheNamedRow() {
        let notifications = Point(x: 100, y: 160)
        // On the row above, and in a gap where nothing is known.
        #expect(Self.isNear(Self.click("abre as notificações", on: Self.settings, at: Point(x: 100, y: 125), visible: 0.96), notifications))
        #expect(Self.isNear(Self.click("abre as notificações", on: Self.settings, at: Point(x: 230, y: 160), visible: 0.96), notifications))
        // Far from where the model looked, the two disagree: the planner tells.
        #expect(Self.click("abre as notificações", on: Self.settings, at: Point(x: 100, y: 7), visible: 0.96) == nil)
    }

    @Test func twoThingsWithTheNameAreForThePlanner() {
        let twins = Self.snapshot("Ajustes", [
            Self.element("a", .row, "Rede", y: 100), Self.element("b", .row, "Som", y: 140), Self.element("c", .row, "Som", y: 180),
        ])
        #expect(Self.click("abre o som", on: twins, at: Point(x: 100, y: 120), visible: 0.97) == nil)
        // A control and the caption inside it are one thing.
        let captioned = Self.snapshot("Ajustes", [
            Self.element("a", .row, "Rede", y: 100), Self.element("b", .row, "Som", y: 140),
            Self.element("t", .staticText, "Som", y: 150, x: 80, width: 40, height: 20),
        ])
        #expect(Self.isNear(Self.click("abre o som", on: captioned, at: Point(x: 100, y: 125), visible: 0.97), Point(x: 100, y: 160)))
        let off = Self.snapshot("Ajustes", [Self.element("a", .row, "Rede", y: 100), Self.element("b", .row, "Som", y: 140, enabled: false)])
        #expect(Self.click("abre o som", on: off, at: Point(x: 100, y: 125), visible: 0.6) == nil, "a disabled one is not clicked")
    }

    @Test func wordsAreComparedByMeaningfulForm() {
        #expect(TargetClickCheck.namingWords(of: "Clica no botão de Notificações, por favor") == ["notificacoes"])
        #expect(TargetClickCheck.namingWords(of: "clica aqui") == [])
        #expect(TargetClickCheck.isSameWord("receita", "receitas"))
        #expect(TargetClickCheck.isSameWord("arquivar", "arquive"))
        #expect(!TargetClickCheck.isSameWord("nota", "notificacoes"))
        #expect(!TargetClickCheck.isSameWord("som", "sobre"))
    }

    // MARK: - The request and the turn

    private func image() -> ImagePayload { ImagePayload(data: Data([1]), mimeType: "image/jpeg", pixelWidth: 768, pixelHeight: 480) }

    @Test func visibilityIsAskedWithTheBoxInTheSameCall() {
        func questions(box: Bool) -> [String: DecisionQuestion] {
            DecisionBatchBuilder().makeRequest(
                transcript: RoutingFixtures.transcript("clica em enviar"), snapshot: Self.notes, screenImage: image(),
                fastPathReason: .unresolvedTarget, needsAddressedCheck: false, needsTargetBox: box
            ).questions
        }
        #expect(questions(box: true)["target_visible"]?.kind == .noul)
        #expect(questions(box: false)["target_visible"] == nil)
    }

    @Test("An absent target goes to the planner with the screen, after one decision call and no click", arguments: [0.02, 0.97])
    func theWholeTurn(visible: Double) async throws {
        let decision = FakeDecisionProvider(
            capabilities: [.decisionNoul, .decisionChoice, .decisionBox, .imageInput],
            rules: [{ request in
                var answers: [String: DecisionAnswer] = [
                    "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
                    "target_box": .box(Rect(x: 0.05, y: 0.11, width: 0.1, height: 0.02), confidence: 0.9),
                    "target_visible": .noul(visible),
                ]
                if request.questions["addressed"] != nil { answers["addressed"] = .noul(0.99) }
                return DecisionResponse(answers: answers, usage: DecisionUsage(model: "fake", latency: .zero))
            }]
        )
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero))])
        let said = visible > 0.5 ? "clica em Notas" : "clica em Viagens"
        let routed = try await TurnRouterEngine(decisionProvider: decision, generator: generator).route(
            transcript: RoutingFixtures.transcript(said), snapshot: Self.notes, screenImage: image(),
            screenImageFrameInPoints: Self.screen, context: RouterSessionContext(sessionOpen: true), speculated: nil
        )
        #expect(routed.turnRoute == (visible > 0.5 ? .decision : .planner))
        #expect(await decision.recordedRequests().count == 1)
    }
}
