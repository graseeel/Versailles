import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Around "Responder" and "Compartilhar" much is pressed, ticked or selected that goes with neither. Beside each case is the one that
/// looks alike and does go.
@Suite("What is ticked, selected or taken out around a button that may only open")
struct WhatGoesWithTheButtonTests {
    private typealias Node = StepScreen.Node

    private static let press = Action.on("go")
    private static let writing = ["Responder", "Comentar", "Reply", "Comment"]

    private static func tick(_ name: String, subrole: String? = nil, value: String = "1", at x: Double = 100, _ y: Double = 250) -> Node {
        Node(id: "tick", role: .checkbox, raw: "AXCheckBox", name: name, value: value, subrole: subrole, frame: Rect(x: x, y: y, width: 80, height: 30))
    }

    private static func post(_ kids: [Node], at y: Double = 100, height: Double = 200) -> Node {
        StepScreen.group("post", subrole: "AXDocumentArticle", frame: Rect(x: 0, y: y, width: 600, height: height),
                         [StepScreen.text("words", "Um texto inventado", at: 0, y)] + kids)
    }

    // MARK: Pressed, and nothing of an answer

    @Test("a post already liked, saved or starred still only opens", arguments: writing)
    func pressedOnThePost(name: String) async {
        let button = StepScreen.button("go", name, at: 0, 250)
        for tick in [
            Self.tick("Curtir", subrole: "AXToggle"), Self.tick("Gostei deste comentário, com outras 12 pessoas", subrole: "AXToggle"), Self.tick("Com estrela"),
            Self.tick("Starred"), Self.tick("Curtir"), Self.tick("Importante", subrole: "AXSwitch"), Self.tick("Seguir a conversa", value: "0"),
        ] { await StepScreen.page([Self.post([button, tick])]).expectOnlyNear(Self.press) }
        await StepScreen.page([Self.post([button, Self.tick("Avisar os inscritos")])]).expectQuestion(Self.press, "a box of the answer")
    }

    @Test("nor is what a bar keeps pressed, or the tab in front")
    func pressedOnABar() async {
        let button = StepScreen.button("go", "Responder", at: 0, 250)
        let tab = Node(id: "tab", role: .radio, raw: "AXRadioButton", name: "Comentários", value: "1", frame: Rect(x: 0, y: 200, width: 80, height: 30))
        func holder(_ raw: String, _ role: ElementRole, _ kid: Node) -> Node {
            StepScreen.group("bar", raw, frame: Rect(x: 0, y: 200, width: 600, height: 30), [kid]).with { $0.role = role }
        }
        await StepScreen.page([Self.post([holder("AXToolbar", .toolbar, Self.tick("Negrito")), button])]).expectOnlyNear(Self.press)
        await StepScreen.page([Self.post([holder("AXTabGroup", .other, tab), button])]).expectOnlyNear(Self.press)
        await StepScreen.page([Self.post([holder("AXRadioGroup", .other, tab), button])]).expectQuestion(Self.press, "an option")
    }

    @Test("a list says what was chosen, and not what it asks for or how the page is sorted", arguments: [
        ("Turma", "Terceiro ano", true), (nil, "Terceiro ano", true), ("Turma", "Selecione…", false), ("Turma", "Choose one", false), ("Turma", "", false),
        ("Ordenar por", "Mais relevantes", false), ("Sort by", "Newest", false),
    ] as [(String?, String, Bool)])
    func list(name: String?, value: String, isChosen: Bool) async {
        let list = Node(id: "list", role: .popUpButton, raw: "AXPopUpButton", name: name, value: value, frame: Rect(x: 0, y: 200, width: 200, height: 30))
        let screen = StepScreen.page([Self.post([list, StepScreen.button("go", "Responder", at: 0, 250)])])
        if isChosen { await screen.expectQuestion(Self.press) } else { await screen.expectOnlyNear(Self.press) }
    }

    @Test("an option selected in a list right over the button is an answer, and the message open beside it is not", arguments: writing)
    func optionSelected(name: String) async {
        func screen(_ raw: String, _ role: ElementRole, at x: Double) -> StepScreen {
            let option = StepScreen.group("option", raw, frame: Rect(x: x, y: 200, width: 180, height: 30), []).with { ($0.role, $0.name, $0.isSelected) = (role, "Uma opção", true) }
            let list = StepScreen.group("list", "AXList", frame: Rect(x: x, y: 150, width: 180, height: 80), [option])
            return StepScreen.page([StepScreen.text("t", "Uma pergunta", at: 300, 100), list, StepScreen.button("go", name, at: 300, 250)])
        }
        await screen("AXStaticText", .staticText, at: 280).expectQuestion(Self.press)
        await screen("AXStaticText", .staticText, at: 90).expectOnlyNear(Self.press)
        await screen("AXRow", .row, at: 280).expectOnlyNear(Self.press)
    }

    // MARK: Taken out, and nothing of an answer

    @Test("what an answer has none of", arguments: ["Remover dos salvos", "Trocar foto do perfil", "Excluir", "Adicionar foto", "Remove from saved", "Delete", "Add photo"])
    func notAttached(other: String) async {
        let kids = [StepScreen.button("other", other, at: 200, 250), StepScreen.button("go", "Responder", at: 0, 250)]
        await StepScreen.page([Self.post(kids)]).expectOnlyNear(Self.press)
        await StepScreen.page([Self.post(kids.map { kid in kid.with { $0.name = $0.id == "go" ? "Compartilhar" : $0.name } })]).expectOnlyNear(Self.press)
    }

    @Test("in the form of the answer, any button that takes something out is a sign")
    func bareInAForm() async {
        func form(_ more: [Node]) -> StepScreen {
            StepScreen.page([
                StepScreen.group("form", frame: Rect(x: 0, y: 100, width: 600, height: 560),
                                 [StepScreen.box("box", "Escreva sua resposta", "", at: 0, 110)] + more + [StepScreen.button("go", "Responder", at: 500, 620)]),
            ])
        }
        await form([]).expectOnlyNear(Self.press)
        await form([StepScreen.button("cancel", "Descartar", at: 400, 620)]).expectOnlyNear(Self.press)
        for name in ["Excluir", "Delete", "Remover mídia"] { await form([StepScreen.button("out", name, at: 0, 160)]).expectQuestion(Self.press, "\(name), far from the button") }
        // A picture or an emoji in the box itself.
        let written = StepScreen.box("box", "Escreva sua resposta", "", at: 0, 110).with { $0.kids = [Node(id: "emoji", role: .image, raw: "AXImage", name: "Coração")] }
        await StepScreen.page([Self.post([written, StepScreen.button("go", "Responder", at: 0, 250)])]).expectQuestion(Self.press)
    }

    @Test("what was attached to another answer, far from here, is not of this one")
    func attachedElsewhere() async {
        await StepScreen.page([
            StepScreen.box("new", "No que você está pensando?", "", at: 0, 90), StepScreen.button("out", "Remover foto", at: 0, 140),
            Self.post([StepScreen.button("go", "Responder", at: 0, 600)], at: 450),
        ]).expectOnlyNear(Self.press)
    }

    /// "Comenta no post da Ana: …" opens the reply with no question and asks when it sends. What was left attached there would go with
    /// the first press.
    @Test("a request about a post opens its reply with no question only when nothing waits there", arguments: [
        ("Responder", "Remover foto", "comenta no post da Ana: que dia bonito"), ("Reply", "Remove photo", "comment on the post by Ana: nice day"),
    ])
    func openedForAPost(name: String, remove: String, said: String) async {
        func decision(_ more: [Node]) async -> StepGateDecision {
            let screen = StepScreen.page([Self.post([StepScreen.button("go", name, at: 0, 250)] + more)])
            var step = ActionStep(id: UUID(), action: Self.press, origin: .fastPath)
            step.opensAReply = true
            return await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(step: step, context: StepGateContext(
                snapshot: screen.snapshot, focusedApp: screen.app, screenTextInPrompt: false, url: URL(string: "https://site.example/inicio"),
                userRequestText: said, speaker: .caller, isWebPage: true))
        }
        #expect(await decision([]) == .allow)
        for more in [StepScreen.button("out", remove, at: 200, 250), Self.tick("Avisar os inscritos")] {
            guard case .confirm = await decision([more]) else { Issue.record("no question beside \(more.name ?? "")"); continue }
        }
    }

    // MARK: Whom it goes to

    /// A list on the left or over it all, what is open in it on the right, and the button at `x`, `y`.
    private static func panes(_ name: String, list: Rect, row: String = "AXRow", ticked: Bool = false, at x: Double, _ y: Double, app: AppRef? = nil) -> StepScreen {
        let item = StepScreen.group("item", row, frame: Rect(x: list.origin.x, y: list.origin.y + 40, width: list.size.width, height: 40),
                                    [StepScreen.text("title", "Orçamento", at: list.origin.x + 40, list.origin.y + 40)] + (ticked ? [Self.tick("Orçamento", at: list.origin.x, list.origin.y + 40)] : []))
            .with { $0.isSelected = !ticked }
        let all = StepScreen.group("all", frame: Rect(x: 0, y: 80, width: 1_000, height: 620), [
            StepScreen.group("list", "AXTable", frame: list, [item]), StepScreen.text("open", "Um texto inventado", at: 500, 300), StepScreen.button("go", name, at: x, y),
        ])
        return app.map { StepScreen(app: $0, title: "Entrada", nodes: [StepScreen.line("search", "Buscar", at: 500, 10), all]) } ?? StepScreen.page([all])
    }

    @Test("a message open beside its list, or a file selected under the bar, was not chosen to receive anything",
          arguments: ["Responder", "Encaminhar", "Compartilhar", "Reply", "Forward", "Share"])
    func openOrSelected(name: String) async {
        let beside = Rect(x: 0, y: 90, width: 300, height: 600), under = Rect(x: 0, y: 150, width: 1_000, height: 500)
        for ticked in [false, true] {
            await Self.panes(name, list: under, ticked: ticked, at: 300, 90).expectOnlyNear(Self.press)
            guard !ticked else { continue }
            await Self.panes(name, list: beside, at: 700, 100).expectOnlyNear(Self.press)
            await Self.panes(name, list: beside, at: 700, 100, app: StepScreen.other).expectOnlyNear(Self.press)
        }
    }

    @Test("with no box around them, the button right under the list goes to whoever is chosen in it", arguments: ["Encaminhar", "Compartilhar", "Forward", "Share"])
    func underTheList(name: String) async {
        let list = Rect(x: 0, y: 90, width: 1_000, height: 500)
        for ticked in [false, true] { await Self.panes(name, list: list, ticked: ticked, at: 800, 620).expectQuestion(Self.press, "ticked: \(ticked)") }
        // With the list over the message, the same place in Mail is the message that is open.
        await Self.panes(name, list: list, at: 800, 620, app: StepScreen.mail).expectOnlyNear(Self.press)
    }

    @Test("the row that holds the button is what it shares")
    func itsOwnRow() async {
        let row = StepScreen.group("row", "AXRow", frame: Rect(x: 0, y: 200, width: 600, height: 40),
                                   [StepScreen.text("name", "Orçamento", at: 40, 200), StepScreen.button("go", "Compartilhar", at: 500, 200)]).with { $0.isSelected = true }
        await StepScreen.page([StepScreen.group("files", "AXTable", frame: Rect(x: 0, y: 160, width: 600, height: 300), [row])]).expectOnlyNear(Self.press)
    }

    // MARK: What the question says of the rest

    private static let withFields = localizedText("e mais campos", "and more fields"), withFile = localizedText("com um anexo", "with an attachment")

    /// What the pill draws about sending "Já chego" beside `more`, by the button and by the key that sends it from the box.
    private func questions(beside more: [Node], sourceLocation: SourceLocation = #_sourceLocation) async -> [String] {
        let screen = StepScreen.page([Self.post([StepScreen.box("box", "Mensagem", "Já chego", at: 0, 180).with { $0.isFocused = true }] + more
            + [StepScreen.button("go", localizedText("Enviar", "Send"), at: 400, 250)])])
        var drawn: [String] = []
        for step in [Self.press, .pressing("cmd+return")] {
            guard case let .asks(_, shown) = await screen.answer(step) else { Issue.record("no question", sourceLocation: sourceLocation); continue }
            drawn.append(shown)
        }
        return drawn
    }

    @Test("another field with something in it is told, and the subject or whom it is for is not")
    func moreFields() async {
        for (name, value, isTold) in [
            ("Título", "Festa", true), ("Title", "Party", true), ("Título", "", false), ("Assunto", "Festa", false), ("Subject", "Party", false),
            ("Para", "Ana Lima", false), ("Cc", "ana@site.example", false), ("Buscar", "Festa", false),
        ] {
            let drawn = await questions(beside: [StepScreen.line("line", name, value, at: 0, 140)])
            #expect(drawn.count == 2 && drawn.allSatisfy { $0.contains(Self.withFields) == isTold && !$0.contains(Self.withFile) }, "\(name) \(value): \(drawn)")
        }
    }

    @Test("a file with a name and a way to take it out is told, and a button that adds one is not", arguments: [
        ("Remover foto", true), ("Remove photo", true), ("Remover orcamento.pdf", true), ("Adicionar foto", false), ("Add photo", false), ("Remover dos salvos", false),
    ])
    func moreFiles(name: String, isTold: Bool) async {
        let drawn = await questions(beside: [StepScreen.button("other", name, at: 200, 250)])
        #expect(drawn.count == 2 && drawn.allSatisfy { $0.contains(Self.withFile) == isTold && !$0.contains(Self.withFields) }, "\(drawn)")
    }
}
