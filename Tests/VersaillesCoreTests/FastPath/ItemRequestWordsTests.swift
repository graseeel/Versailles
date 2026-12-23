import Foundation
import Testing
@testable import VersaillesCore

/// What must never be published as if it had been dictated, and what must go whole.
@Suite("Item request: only what was dictated is a comment")
struct ItemRequestWordsTests {
    @Test(arguments: [
        "Comenta nesse post rindo", "Comenta nesse post lendo a legenda", "Comenta nesse post não", "Comenta nesse post daqui a pouco",
        "Responde esse post amanhã de manhã", "Comenta nesse post outra vez", "Comenta nesse post assim que der", "Comenta nesse post parabéns por favor",
        "Comenta nesse post dizendo obrigado, por favor", "Comenta nesse post com certeza eu vou", "Comenta nesse post com três corações",
        "Reply to this post criticizing the photo", "Reply to this post explaining why", "Reply to this post disagreeing", "Reply to this post inviting her to lunch",
        "Reply to this post to win a prize", "Comment on this post tomorrow morning", "Reply to this post saying thanks please",
        "Comenta nesse post a opinião dele", "Comenta nesse post a mesma coisa", "Comenta nesse post tudo que você achou", "Comenta nesse post duas palavras gentis",
        "Comenta nesse post escrevendo em inglês", "Comenta nesse post dizendo sobre o preço", "Comenta nesse post dizendo minha opinião",
        "Comenta nesse post dizendo pra ela ter calma", "Comment on this post nice shot and like it", "Comment on this post your opinion",
    ])
    func howOrWhenIsNotTheText(_ said: String) { #expect(ItemRequest.read(said)?.text == nil) }

    @Test(arguments: [
        ("Comenta nesse post lindo demais", "Lindo demais"), ("Comenta nesse post amanhã eu vou", "Amanhã eu vou"), ("Comenta nesse post não concordo", "Não concordo"),
        ("Reply to this post amazing work", "Amazing work"), ("Reply to this post good morning", "Good morning"),
        ("Comenta nesse post com bom dia, gente", "Bom dia, gente"),
    ])
    func whatIsDictatedStillGoes(said: String, text: String) { #expect(ItemRequest.read(said)?.text == text) }

    @Test func theQuestionShowsAllOfALongComment() throws {
        let long = "Comenta nesse post: " + Array(repeating: "parabéns", count: 70).joined(separator: " ") + " fim"
        let request = try #require(ItemRequest.read(long)), text = try #require(request.text)
        let question = ConfirmationQuestion.text(for: request, named: "Débora Lima", isPerson: true, opens: false, preferredLanguages: ["pt"])
        #expect(question.contains(text) && question.contains("Débora Lima"))
    }
}
