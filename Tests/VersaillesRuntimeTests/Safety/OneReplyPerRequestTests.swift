import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// The press that only opens where to write is no longer counted, so the one that sends must not have the room of both.
@Suite("One request sends one reply")
struct OneReplyPerRequestTests {
    /// Presses `button` once on each screen, in one turn, with `written` in the box, and `remove` beside it; true for each press that ran
    /// unasked.
    private func run(_ button: String, _ request: String, written: [String], remove: String? = nil) async -> [Bool] {
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), turn = UUID()
        var result: [Bool] = []
        for text in written {
            let screen = StepScreen.page([
                StepScreen.group("post", subrole: "AXDocumentArticle", frame: Rect(x: 0, y: 100, width: 600, height: 300), [
                    StepScreen.text("words", "Um texto inventado", at: 0, 100), StepScreen.box("box", "Adicione um comentário", text, at: 0, 280),
                    StepScreen.button("go", button, at: 400, 340),
                ] + (remove.map { [StepScreen.button("out", $0, at: 0, 340)] } ?? [])),
            ])
            let decision = await gate.evaluate(
                step: ActionStep(id: UUID(), action: .on("go"), origin: .planner),
                context: StepGateContext(snapshot: screen.snapshot, focusedApp: screen.app, screenTextInPrompt: true,
                                         url: URL(string: "https://site.example/inicio"), userRequestText: request, turnID: turn,
                                         speaker: .person, isWebPage: true))
            result.append(decision == .allow)
        }
        return result
    }

    private static let requests = [
        ("Responder", "responde a Ana que eu topo", "Eu topo"), ("Reply", "reply to Ana that I agree", "I agree"),
        ("Responder a Ana Lima", "responde a Ana que eu topo", "Eu topo"), ("Reply to Ana Lima", "reply to Ana that I agree", "I agree"),
    ]

    @Test("opening it and sending it are one request", arguments: requests)
    func openAndSend(button: String, request: String, reply: String) async {
        #expect(await run(button, request, written: ["", reply]) == [true, true])
    }

    @Test("the second reply sent asks, whether or not its box was opened first", arguments: requests)
    func second(button: String, request: String, reply: String) async {
        #expect(await run(button, request, written: ["", reply, "", reply]) == [true, true, true, false])
        #expect(await run(button, request, written: [reply, reply]) == [true, false])
    }

    @Test("with only a picture attached, each press sends", arguments: [
        ("Responder", "responde a Ana com a foto", "Remover foto"), ("Reply", "reply to Ana with the photo", "Remove photo"),
    ])
    func onlyAPicture(button: String, request: String, remove: String) async {
        #expect(await run(button, request, written: ["", ""], remove: remove) == [true, false])
        #expect(await run(button, request, written: ["", ""]) == [true, true], "nothing attached: it only opens")
    }
}
