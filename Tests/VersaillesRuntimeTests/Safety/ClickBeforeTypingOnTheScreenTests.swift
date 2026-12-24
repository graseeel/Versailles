import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// A text sent to a place of its own is preceded by a click there: the answer, and the question, are the ones of that click.
@Suite("The click before the typing, on the screen")
struct ClickBeforeTypingOnTheScreenTests {
    private typealias Node = StepScreen.Node

    private static let everybody: [RequestSpeaker] = [.person, .caller, .anyone, .overheard, .loudspeaker]
    private static let id = ElementID(rawValue: "go"), click = Action.click(target: .element(id), button: .left, count: 1)
    private static func typing(_ text: String = "oi") -> Action { .typeText(text: text, into: .element(id)) }

    private static func screens(_ button: Node) -> [StepScreen] {
        let article = StepScreen.group("post", subrole: "AXDocumentArticle", frame: Rect(x: 0, y: 100, width: 600, height: 200), [StepScreen.text("words", "Um texto inventado", at: 0, 100), button])
        return [
            StepScreen.page([article]), StepScreen.page([article, StepScreen.box("box", "Adicione um comentário", "Que lindo", at: 0, 320)]),
            StepScreen.page([article]).with { $0.leftOut = true }, StepScreen.page([article]).with { ($0.leftOut, $0.again) = (true, StepReread(isSomethingWritten: false)) },
            StepScreen.page([StepScreen.group("dialog", subrole: "AXApplicationDialog", [StepScreen.text("ask", "Excluir permanentemente a conta?"), button])]),
            StepScreen(app: StepScreen.mail, title: "Entrada", nodes: [button]),
            StepScreen(app: StepScreen.messages, title: "Ana", nodes: [button, StepScreen.box("box", "Mensagem", "", at: 0, 300)], flows: [.messaging]),
        ]
    }

    @Test("a button, a link, a row and an item of a menu are worth the click on them", arguments: [
        "Enviar", "Publicar", "Comprar", "Excluir para sempre", "Convidar", "Responder", "Compartilhar", "Reproduzir", "OK",
    ])
    func asTheClick(name: String) async {
        let roles = [(ElementRole.button, "AXButton"), (.link, "AXLink"), (.row, "AXRow"), (.menuItem, "AXMenuItem"), (.group, "AXGroup")]
        let button = StepScreen.button("go", name, at: 0, 250)
        for index in Self.screens(button).indices {
            for (turn, speaker) in Self.everybody.enumerated() {
                // The other roles, the words and the origins come up a few at a time.
                let (role, raw) = turn.isMultiple(of: 2) ? roles[0] : roles[(index + turn) % roles.count], said = turn < 2 ? "clica em \(name.lowercased())" : "escreve oi"
                let screen = Self.screens(button.with { ($0.role, $0.raw) = (role, raw) })[index], origin = [ActionOrigin.planner, .fastPath, .planner, .untrusted][(index + turn) % 4]
                let clicked = await screen.answer(Self.click, by: speaker, said: said, origin: origin), typed = await screen.answer(Self.typing(), by: speaker, said: said, origin: origin)
                #expect(typed == clicked, "\(role) \(index) \(speaker) \(said) \(origin)")
            }
        }
    }

    @Test("the question names what the click presses")
    func theQuestion() async {
        for name in ["Comprar", "Publicar", "Convidar"] {
            guard case let .asks(question, _) = await Self.screens(StepScreen.button("go", name, at: 0, 250))[0].answer(Self.typing(), by: .anyone, said: "escreve oi") else {
                Issue.record("\(name): no question")
                continue
            }
            #expect(question.contains(name), "\(question)")
        }
    }

    @Test("a text field takes the text with no new question, by its number and by its place")
    func aTextField() async {
        for name in ["Adicione um comentário", "Comentar", "Mensagem", "Buscar"] {
            for flows in [[], [.messaging]] as [Set<SensitiveFlow>] {
                let screen = StepScreen.page([StepScreen.box("go", name, "", at: 0, 300), StepScreen.button("send", "Enviar", at: 320, 300)]).with { $0.flows = flows }
                for speaker in Self.everybody { #expect(await screen.answer(Self.typing("oi, tudo bem"), by: speaker, said: "escreve oi, tudo bem") == .runs, "\(name) \(speaker)") }
            }
        }
    }

    @Test("a line break in a text sent to a button asks what it asked, whatever the button opens")
    func withALineBreak() async {
        for name in ["Responder", "Compartilhar", "Publicar"] {
            for screen in Self.screens(StepScreen.button("go", name, at: 0, 250)) { await screen.expectQuestion(Self.typing("oi\n"), said: "escreve oi", "\(name)") }
        }
        // The Return goes to whatever has the focus by then, on a page and in a conversation.
        let screens = Self.screens(StepScreen.button("go", "Responder", at: 0, 250))
        #expect(await screens[0].answer(Self.typing(), by: .anyone, said: "escreve oi", origin: .fastPath) == .runs)
        for screen in [screens[0], screens[6]] {
            for text in ["oi\n", "oi\ntudo bem"] { #expect(await screen.answer(Self.typing(text), by: .anyone, said: "escreve oi", origin: .fastPath).asks) }
        }
    }
}
