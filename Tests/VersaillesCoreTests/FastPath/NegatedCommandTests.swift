import Foundation
import Testing
@testable import VersaillesCore

/// "Não" before the verb asks for the opposite: nothing is to be done.
@Suite("An order that starts with no")
struct NegatedCommandTests {
    private func actions(_ text: String) -> [Action] {
        let heard = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: .distantPast, updatedAt: .distantPast, providerID: "")
        return FastPathEngine().evaluate(transcript: heard, sessionOpen: true, snapshot: nil, lastActionLine: nil).actions
    }

    @Test(arguments: ["não rola pra baixo", "não rola pra cima"])
    func aScrollIsNotDone(_ text: String) {
        withKnownIssue("The scroll is read without the word that denies it.") { #expect(actions(text).isEmpty) }
    }

    @Test(arguments: ["não abre o site exemplo.com", "não aumenta o volume", "não fecha a aba", "não aperta enter", "não rola a página"])
    func othersAreNotDone(_ text: String) { #expect(actions(text).isEmpty) }
}
