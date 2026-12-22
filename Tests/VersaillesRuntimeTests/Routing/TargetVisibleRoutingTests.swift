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

    @Test func aBoxInTheGapBesideTheNamedRowIsPutOnIt() {
        let notifications = Point(x: 100, y: 160)
        #expect(Self.isNear(Self.click("abre as notificações", on: Self.settings, at: Point(x: 230, y: 160), visible: 0.96), notifications))
        // On the row above, which has a name of its own: never moved, the planner tells.
        #expect(Self.click("abre as notificações", on: Self.settings, at: Point(x: 100, y: 125), visible: 0.96) == nil)
        #expect(Self.click("abre as notificações", on: Self.settings, at: Point(x: 100, y: 7), visible: 0.96) == nil, "far")
    }

    @Test func twoThingsWithTheNameAreForThePlanner() {
        let gap = Point(x: 230, y: 160)
        let twins = Self.snapshot("Ajustes", [
            Self.element("a", .row, "Rede", y: 100), Self.element("b", .row, "Som", y: 140), Self.element("c", .row, "Som", y: 180),
        ])
        #expect(Self.click("abre o som", on: twins, at: gap, visible: 0.7) == nil)
        // A control and the caption inside it are one thing.
        let captioned = Self.snapshot("Ajustes", [
            Self.element("a", .row, "Rede", y: 100), Self.element("b", .row, "Som", y: 140),
            Self.element("t", .staticText, "Som", y: 150, x: 180, width: 20, height: 20),
        ])
        #expect(Self.isNear(Self.click("abre o som", on: captioned, at: Point(x: 220, y: 160), visible: 0.7), Point(x: 190, y: 160)))
        let off = Self.snapshot("Ajustes", [Self.element("a", .row, "Rede", y: 100), Self.element("b", .row, "Som", y: 140, enabled: false)])
        #expect(Self.click("abre o som", on: off, at: gap, visible: 0.7) == nil, "a disabled one is not clicked")
    }

    // MARK: - The opposite button

    /// Review of 21/12/2026: the model was right about "Descartar", and the words moved the click to "Salvar" beside it.
    private static func dialog(_ right: String, _ opposite: String, _ role: ElementRole = .button) -> AccessibilitySnapshot {
        snapshot("Página", [element("d", role, right, y: 300, x: 100, width: 96), element("s", .button, opposite, y: 300, x: 204, width: 80)])
    }

    @Test(arguments: [
        ("fecha sem salvar", "Descartar", "Salvar"), ("sai sem salvar nada", "Descartar", "Salvar"), ("não envia", "Voltar", "Enviar"),
        ("close without saving", "Discard", "Save"), ("don't send it", "Back", "Send"), ("apaga tudo que escrevi", "Limpar", "Tudo"),
    ])
    func aRightBoxIsNeverMovedToTheOppositeButton(said: String, right: String, opposite: String) {
        for role in [ElementRole.button, .image, .other] {
            let screen = Self.dialog(right, opposite, role)
            for visible in [0.6, 0.82, 0.95] {
                let place = Self.click(said, on: screen, at: Point(x: 148, y: 320), visible: visible)
                #expect(place == nil || Self.isNear(place, Point(x: 148, y: 320)), "\(said): \(String(describing: place))")
            }
        }
        // From the gap between the two either: a refused word pulls nothing.
        #expect(Self.click(said, on: Self.dialog(right, opposite), at: Point(x: 200, y: 320), visible: 0.75) == nil || said.hasPrefix("apaga"))
    }

    @Test(arguments: ["fecha sem salvar", "não salva", "sair sem salvar o texto"])
    func theRefusedButtonItselfIsNotClicked(said: String) {
        #expect(Self.click(said, on: Self.dialog("Descartar", "Salvar"), at: Point(x: 244, y: 320), visible: 0.97) == nil)
        #expect(Self.click("close without saving", on: Self.dialog("Discard", "Save"), at: Point(x: 244, y: 320), visible: 0.97) == nil)
    }

    @Test func aNegationInTheButtonsNameIsTheSameNegation() {
        let ask = Self.dialog("Não Salvar", "Salvar")
        let (refuse, save) = (Point(x: 148, y: 320), Point(x: 244, y: 320))
        for said in ["clica em não salvar", "fecha sem salvar"] {
            #expect(Self.isNear(Self.click(said, on: ask, at: refuse, visible: 0.6), refuse))
        }
        #expect(Self.isNear(Self.click("clica em salvar", on: ask, at: save, visible: 0.6), save))
        // The negation ends with its clause.
        #expect(Self.isNear(Self.click("não fecha, clica em salvar", on: ask, at: save, visible: 0.6), save))
        #expect(TargetClickCheck.namingWords(of: "clica no botão Rede no menu") == ["rede"], "\"no\" is not a negation in Portuguese")
    }

    // MARK: - Part of the name

    private static let chats = snapshot("Recados", [
        element("a", .row, "Marina", y: 100), element("b", .row, "Grupo da família", y: 140),
        element("c", .row, "Oficina do Zé", y: 180), element("d", .row, "Vizinhos do 302", y: 220),
    ])

    /// Field shape: "a conversa da oficina" for "Oficina do Zé", with the box on the row above or in the gap beside.
    @Test(arguments: ["abre a conversa da oficina", "abre a mensagem da oficina", "clica na oficina de carros"])
    func peopleSayMoreThanTheName(said: String) {
        #expect(Self.click(said, on: Self.chats, at: Point(x: 100, y: 160), visible: 0.93) == nil, "it is known to be elsewhere")
        #expect(Self.isNear(Self.click(said, on: Self.chats, at: Point(x: 230, y: 195), visible: 0.93), Point(x: 100, y: 200)))
    }

    @Test func aWordThatFitsManyThingsDecidesNothing() {
        let list = Self.snapshot("Recados", [
            Self.element("a", .row, "Marina", y: 100), Self.element("b", .button, "Nova conversa", y: 140), Self.element("c", .row, "New Game", y: 180),
        ])
        let above = Point(x: 100, y: 120)
        #expect(TargetClickCheck.elementPartlyNamed(in: "abre a conversa da oficina", on: list) == nil)
        #expect(TargetClickCheck.elementPartlyNamed(in: "abre as mensagens", on: list) == nil)
        #expect(TargetClickCheck.elementPartlyNamed(in: "click new round", on: list) == nil)
        #expect(Self.click("abre a conversa da oficina", on: list, at: above, visible: 0.7) == nil)
    }

    @Test func aTieCorrectsNothing() {
        let shops = Self.snapshot("Recados", [
            Self.element("a", .row, "Marina", y: 100), Self.element("b", .row, "Oficina do Zé", y: 140), Self.element("c", .row, "Oficina da Lu", y: 180),
        ])
        #expect(TargetClickCheck.elementPartlyNamed(in: "abre a conversa da oficina", on: shops) == nil)
        // Different words of the request, one each: nothing says which.
        #expect(TargetClickCheck.elementPartlyNamed(in: "abre a marina da oficina de lanchas", on: Self.chats) == nil)
        // The second word breaks the tie.
        #expect(TargetClickCheck.elementPartlyNamed(in: "abre a conversa da oficina da Lu de ontem", on: shops)?.frame.minY == 180)
        // A row and the caption inside it are one thing, not a tie.
        let captioned = Self.snapshot("Recados", [
            Self.element("a", .row, "Marina", y: 100), Self.element("b", .row, "Oficina do Zé", y: 140),
            Self.element("t", .staticText, "Oficina do Zé", y: 150, x: 110, width: 90, height: 20),
        ])
        #expect(Self.click("abre a conversa da oficina", on: captioned, at: Point(x: 220, y: 160), visible: 0.6) != nil)
    }

    @Test func aRowWithLessOfTheNameIsNotClicked() {
        let shop = Self.snapshot("Loja", [
            Self.element("a", .link, "Mochila azul 20 L", y: 100), Self.element("b", .link, "Mochila preta 30 L", y: 140),
            Self.element("c", .link, "Lanterna", y: 180),
        ])
        #expect(Self.click("abre a mochila preta", on: shop, at: Point(x: 100, y: 120), visible: 0.93) == nil)
        #expect(Self.isNear(Self.click("abre a mochila preta", on: shop, at: Point(x: 100, y: 160), visible: 0.6), Point(x: 100, y: 160)))
        #expect(Self.isNear(Self.click("abre a mochila azul", on: shop, at: Point(x: 100, y: 120), visible: 0.93), Point(x: 100, y: 120)))
        // Neither has more: the click stays where the model pointed.
        #expect(Self.isNear(Self.click("abre a mochila", on: shop, at: Point(x: 100, y: 120), visible: 0.93), Point(x: 100, y: 120)))
    }

    @Test func aPartOfTheNameFarFromTheBoxIsForThePlanner() {
        let far = Self.snapshot("Recados", [Self.element("a", .row, "Marina", y: 100), Self.element("c", .row, "Oficina do Zé", y: 800)])
        #expect(Self.click("abre a conversa da oficina", on: far, at: Point(x: 100, y: 120), visible: 0.95) == nil)
        #expect(Self.click("abre a conversa da oficina", on: Self.chats, at: Point(x: 100, y: 160), visible: 0.02) == nil, "not in view, whatever the words")
    }

    @Test func aRefusedWordIsNoPartOfTheName() {
        let list = Self.snapshot("Página", [Self.element("a", .button, "Salvar rascunho", y: 100), Self.element("b", .button, "Descartar", y: 140)])
        #expect(TargetClickCheck.elementPartlyNamed(in: "fecha a janela sem salvar", on: list) == nil)
        #expect(Self.isNear(Self.click("fecha a janela sem salvar", on: list, at: Point(x: 100, y: 160), visible: 0.95), Point(x: 100, y: 160)))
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
