import Foundation
import Testing
@testable import VersaillesCore

// People say "crie uma nova nota" and "criar uma nota"; with the session open, both are
// requests to the agent, like "cria".
struct CreateVerbAddressingTests {
    private func evaluate(_ text: String) -> FastPathDecision {
        let now = Date()
        return FastPathEngine().evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                   startedAt: now, updatedAt: now, providerID: "apple"),
            sessionOpen: true, snapshot: nil, lastActionLine: nil
        )
    }

    @Test func everyFormOfCreateIsCommandShaped() {
        for words in [["cria", "uma", "nova", "nota"], ["crie", "uma", "nova", "nota"], ["criar", "uma", "nota"],
                      ["crie", "nova", "janela"]] {
            #expect(Addressing.isCommandShaped(words: words), "\(words)")
        }
    }

    @Test func crieUmaNovaNotaIsTheLocalNewNoteShortcut() throws {
        let decision = evaluate("Crie uma nova nota.")
        #expect(decision.addressed)
        #expect(decision.route == .local)
        #expect(decision.actions == [.press(try KeyCombo(key: "n", modifiers: [.command]))])
    }

    @Test func criarUmaNotaIsAddressed() {
        let decision = evaluate("criar uma nota com a lista de compras")
        #expect(decision.addressed)
        #expect(decision.route != .ignore)
    }
}
