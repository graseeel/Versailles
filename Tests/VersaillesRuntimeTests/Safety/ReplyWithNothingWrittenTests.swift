import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// "Responder" only opens where to write while there is nothing to send. A picture, a recording, the answer picked in a question
/// and the people already chosen are something to send, and none of them is in a text box.
@Suite("What is sent may be in no text box")
struct ReplyWithNothingWrittenTests {
    private typealias Node = StepScreen.Node

    private static let press = Action.on("go")

    // MARK: A picture or a recording

    /// The empty box of an answer and its button, with `more` between them.
    private static func answer(_ button: String, _ more: [Node] = []) -> [Node] {
        [StepScreen.box("box", "Adicione um comentário", "", at: 0, 280)] + more + [StepScreen.button("go", button, at: 400, 450)]
    }

    /// The same answer in the places a page or an application has for it.
    private static func places(_ kids: [Node]) -> [StepScreen] {
        let post = [StepScreen.text("words", "Um texto inventado", at: 0, 100)]
        return [
            StepScreen.page([StepScreen.group("dialog", subrole: "AXApplicationDialog", kids)]),
            StepScreen.page([StepScreen.group("post", subrole: "AXDocumentArticle", frame: Rect(x: 0, y: 100, width: 600, height: 400), post + kids)]),
            StepScreen.page(post + kids),
            StepScreen(app: StepScreen.other, title: "Mural", nodes: kids),
        ]
    }

    /// What was attached, and the button that takes it out.
    private static func attachment(_ remove: String) -> [Node] {
        [Node(id: "chosen", role: .image, raw: "AXImage", name: "Prévia", frame: Rect(x: 0, y: 330, width: 200, height: 100)),
         StepScreen.button("remove", remove, at: 210, 330)]
    }

    @Test("what was attached goes with the button", arguments: ["Responder", "Comentar", "Reply", "Comment"], [
        "Remover foto", "Remover mídia", "Remover GIF", "Remover anexo", "Descartar gravação",
        "Remove photo", "Remove media", "Remove GIF", "Remove attachment", "Discard recording",
    ])
    func attached(button: String, remove: String) async {
        for screen in Self.places(Self.answer(button, Self.attachment(remove))) { await screen.expectQuestion(Self.press, "\(remove)") }
    }

    /// Whoever says yes to a question that draws only the words is not told that a picture goes with them.
    @Test("beside words, what was attached is in the question", arguments: [("Enviar", "Remover foto"), ("Send", "Remove photo")])
    func attachedBesideWords(button: String, remove: String) async {
        func question(_ more: [Node]) async -> StepScreen.Answer {
            await StepScreen.page([StepScreen.box("box", "Mensagem", "Já chego", at: 0, 280)] + more + [StepScreen.button("go", button, at: 400, 450)])
                .answer(Self.press)
        }
        let words = await question([]), both = await question(Self.attachment(remove))
        #expect(words.asks && both.asks)
        #expect(both != words)
    }

    /// The picture of the post, or of who wrote it, is no attachment.
    @Test("a picture that is not of the answer changes nothing", arguments: ["Responder", "Comentar", "Reply", "Comment"])
    func pictureOfThePost(button: String) async {
        let shown = Node(id: "shown", role: .image, raw: "AXImage", name: "Uma praia", frame: Rect(x: 0, y: 130, width: 400, height: 140))
        for screen in Self.places([shown] + Self.answer(button)) { await screen.expectOnlyNear(Self.press) }
    }

    // MARK: The answer of a question

    private static func option(_ index: Int, _ kind: (role: ElementRole, raw: String), isChosen: Bool, at y: Double) -> Node {
        Node(id: "option\(index)", role: kind.role, raw: kind.raw, name: "Alternativa \(index)", value: isChosen ? "1" : "0",
             frame: Rect(x: 0, y: y, width: 300, height: 20))
    }

    @Test("an answer already picked goes with the button", arguments: ["Responder", "Reply"])
    func picked(button: String) async {
        for kind in [(ElementRole.radio, "AXRadioButton"), (.checkbox, "AXCheckBox")] {
            let question = [
                StepScreen.text("question", "Uma pergunta inventada", at: 0, 150), Self.option(1, kind, isChosen: false, at: 180),
                Self.option(2, kind, isChosen: true, at: 210), StepScreen.button("go", button, at: 0, 250),
            ]
            await StepScreen.page(question).expectQuestion(Self.press, "\(kind.1)")
            await StepScreen.page([StepScreen.group("dialog", subrole: "AXApplicationDialog", question)]).expectQuestion(Self.press, "\(kind.1), in a dialog")
        }
    }

    /// What is ticked at the top of the page to filter the posts is the answer of none of them.
    @Test("a box ticked somewhere else is no answer", arguments: ["Responder", "Reply"])
    func tickedElsewhere(button: String) async {
        let filter = Self.option(1, (.checkbox, "AXCheckBox"), isChosen: true, at: 90)
        let post = StepScreen.group("post", subrole: "AXDocumentArticle", frame: Rect(x: 0, y: 500, width: 600, height: 150), [
            StepScreen.text("words", "Um texto inventado", at: 0, 500), StepScreen.button("go", button, at: 0, 600),
        ])
        await StepScreen.page([filter, post]).expectOnlyNear(Self.press)
    }

    // MARK: The people already chosen

    @Test("with somebody already chosen, forwarding and sharing send", arguments: ["Encaminhar", "Compartilhar", "Forward", "Share"])
    func receiversChosen(button: String) async {
        // Many pages draw this box over the conversation and do not say that it is a dialog.
        func panel(_ people: [Node]) -> StepScreen {
            StepScreen.page([
                StepScreen.text("message", "Uma mensagem inventada", at: 0, 100),
                StepScreen.group("panel", frame: Rect(x: 0, y: 150, width: 400, height: 400), [
                    StepScreen.line("search", "Buscar", "", at: 0, 160), StepScreen.group("people", "AXList", people), StepScreen.button("go", button, at: 300, 500),
                ]),
            ])
        }
        let ana = StepScreen.group("ana", "AXRow", frame: Rect(x: 0, y: 420, width: 400, height: 40), [StepScreen.text("name", "Ana Lima", at: 50, 420)])
        await panel([ana.with { $0.isSelected = true }]).expectQuestion(Self.press, "her row is selected")
        let tick = Node(id: "tick", role: .checkbox, raw: "AXCheckBox", name: "Ana Lima", value: "1", frame: Rect(x: 0, y: 420, width: 30, height: 30))
        await panel([ana.with { $0.kids.append(tick) }]).expectQuestion(Self.press, "her box is ticked")
    }

    /// In a list of messages the selected one is what will be forwarded, and nobody was chosen to receive it.
    @Test("the message open in Mail is not somebody chosen", arguments: ["Encaminhar", "Responder", "Forward", "Reply"])
    func messageOpen(button: String) async {
        let message = StepScreen.group("message", "AXRow", frame: Rect(x: 0, y: 100, width: 300, height: 50), [StepScreen.text("title", "Orçamento", at: 10, 100)])
            .with { $0.isSelected = true }
        await StepScreen(app: StepScreen.mail, title: "Entrada", nodes: [
            StepScreen.button("go", button, at: 400, 10), StepScreen.group("messages", "AXTable", [message]),
        ]).expectOnlyNear(Self.press)
    }
}
