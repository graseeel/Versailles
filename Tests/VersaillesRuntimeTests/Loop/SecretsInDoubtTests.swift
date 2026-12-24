import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Nobody called: a code read aloud to somebody in the room, a moment after a request, is not shown to a model to know whom it is for.
@Suite("A code said in the room stays on this Mac")
struct SecretsInDoubtTests {
    private static let start = ContinuousClock.now

    private func leaves(_ said: String, _ locale: String = "pt-BR", after outcome: RecentConversation.Exchange.Outcome = .did(["open-url escola.example"])) -> Bool {
        let conversation = RecentConversation()
        conversation.note(.init(said: "abre o site da escola", outcome: outcome), at: Self.start)
        return conversation.mayGoOn(said, locale: locale, now: Self.start.advanced(by: .seconds(5)))
    }

    @Test(arguments: [
        "482913", "quatro oito dois nove um três", "é quatro oito dois nove um três", "o código que chegou é 482 913", "o token é 482913",
        "os três números de trás são 123", "a conta é 12345 dígito 6", "a combinação é 12 34 56", "é 482913, viu?",
    ])
    func aCodeIsAskedOfNoModel(_ said: String) { #expect(!leaves(said)) }

    @Test func norInEnglish() {
        for said in ["it's 482913", "four eight two nine one three"] { #expect(!leaves(said, "en-US"), "\(said)") }
    }

    /// A number that counts something is part of a request as any other word.
    @Test(arguments: ["aumenta pra 80", "abre a página 12", "o de 2024", "põe às 18h30", "mais 200 palavras", "e menos 200", "são 200 pessoas", "e se forem 200 pessoas?"])
    func aNumberOfSomethingGoesAsBefore(_ said: String) { #expect(leaves(said)) }

    /// "Para que ano?", and the answer is a number alone. Six digits are no year.
    @Test func aNumberThatAnswersAQuestionIsHeard() {
        let asked = RecentConversation.Exchange.Outcome.answered("Tem calendário de vários anos. De qual ano?")
        #expect(leaves("2026", after: asked) && !leaves("2026") && !leaves("482913", after: asked))
    }
}
