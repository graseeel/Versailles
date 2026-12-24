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

    /// People say "meia" for six and "um" for one, and put an "e" in the middle.
    @Test("nor is one read aloud in the middle of a longer sentence, whatever its digits", arguments: [
        "o código que chegou é quatro um oito meia, abre o site e coloca lá pra mim", "chegou agora aqui, um nove meia um sete meia, coloca lá no site pra mim",
        "o código é quarenta e um, vinte e oito, treze, abre o site e coloca lá", "o protocolo é meia um meia, abre o site e procura lá pra mim",
        "the code they sent is four one one seven, open the page and put it there", "chegou aqui agora, é 482 913, coloca lá no site pra mim",
        "chegou aqui agora, é 48, 29, 13, coloca lá no site pra mim",
    ])
    func inTheMiddleOfALongerOne(_ said: String) {
        #expect(said.split(separator: " ").count > 10)
        #expect(!leaves(said))
    }

    @Test("nor in the middle of a list that was asked for", arguments: [
        "código do portão, quatro oito dois um, conta de luz, ração do gato, remédio da vó", "pão, leite, código do alarme, um nove meia quatro, ração do gato e café",
    ])
    func inAList(_ said: String) {
        let listing = RecentConversation()
        listing.note(.init(said: "cria uma lista de compras", outcome: .did(["press cmd+n"])), at: Self.start)
        #expect(!listing.mayGoOn(said, locale: "pt-BR", now: Self.start.advanced(by: .seconds(5))))
        #expect(listing.mayGoOn("pão, leite, uma dúzia de ovos, dois sabonetes, ração do gato e café", locale: "pt-BR", now: Self.start.advanced(by: .seconds(5))))
    }

    @Test("a time, a date and an amount in a longer one go as any other word", arguments: [
        "tá ficando tarde, então muda o despertador pra tocar às sete e meia", "a festa mudou de dia, coloca ela no dia vinte e um de março às oito",
        "ficou caro demais esse aí, procura um de até cento e vinte reais pra mim", "ficou caro demais esse aí, procura um de até R$ 1.500,00 pra mim",
        "a festa mudou de dia, coloca ela no dia 24/12/2026 às 18:30 por favor",
    ])
    func numbersOfALongerOne(_ said: String) { #expect(leaves(said)) }

    /// A number that counts something is part of a request as any other word.
    @Test(arguments: ["aumenta pra 80", "abre a página 12", "o de 2024", "põe às 18h30", "mais 200 palavras", "e menos 200", "são 200 pessoas", "e se forem 200 pessoas?"])
    func aNumberOfSomethingGoesAsBefore(_ said: String) { #expect(leaves(said)) }

    /// "Para que ano?", and the answer is a number alone. Six digits are no year.
    @Test func aNumberThatAnswersAQuestionIsHeard() {
        let asked = RecentConversation.Exchange.Outcome.answered("Tem calendário de vários anos. De qual ano?")
        #expect(leaves("2026", after: asked) && !leaves("2026") && !leaves("482913", after: asked))
    }
}
