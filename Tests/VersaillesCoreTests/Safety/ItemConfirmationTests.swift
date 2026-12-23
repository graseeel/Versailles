import Foundation
import Testing
@testable import VersaillesCore

@Suite("Acting on an item: what counts as asked, and what the question says")
struct ItemConfirmationTests {
    private func question(_ request: ItemRequest, _ name: String, isPerson: Bool = true, opens: Bool = false, _ language: String = "pt-BR") -> String {
        ConfirmationQuestion.text(for: request, named: name, isPerson: isPerson, opens: opens, preferredLanguages: [language])
    }

    @Test func theQuestionSaysWhoseItIsAndTheWholeText() {
        let comment = ItemRequest(action: .comment, text: "Eu estou usando o Versailles")
        #expect(question(comment, "Débora Lima") == "Responder a Débora Lima com “Eu estou usando o Versailles”?")
        #expect(question(comment, "Débora Lima", "en") == "Reply to Débora Lima with “Eu estou usando o Versailles”?")
        #expect(question(comment, "Débora Lima", opens: true) == "Abrir a resposta ao post de Débora Lima?")
        #expect(question(ItemRequest(action: .repost), "Davi Rocha") == "Repostar o post de Davi Rocha?")
        #expect(question(ItemRequest(action: .follow, thing: .account), "Davi Rocha") == "Seguir Davi Rocha?")
        #expect(question(ItemRequest(action: .save, thing: .product), "Caneca azul", isPerson: false) == "Salvar “Caneca azul”?")
        let long = String(repeating: "palavra ", count: 25).trimmingCharacters(in: .whitespaces)
        #expect(question(ItemRequest(action: .comment, text: long), "Davi Rocha").contains(long))
    }

    @Test func theQuestionHidesPrivateData() {
        #expect(!question(ItemRequest(action: .comment, text: "Meu CPF é 529.982.247-25"), "Davi Rocha").contains("529.982"))
    }

    @Test(arguments: ["Dá RT nesse post", "Dá um retweet no post do Davi", "Reposta esse post", "Retuíta esse tweet", "Republica esse post", "Retweet this",
                      "Comenta nesse post: oi", "Comente nesse post. Hoje foi lindo.", "Retweita esse post", "Deixa um comentário nesse post dizendo oi", "Reply to this post saying hi"])
    func theWordsAskToPublish(_ said: String) {
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: said).contains(.sendOrPublish))
    }

    /// The open microphone asks before a click that commits, and following somebody does.
    @Test(arguments: ["Seguir @debora", "Follow @debora"])
    func followingCommits(_ label: String) {
        let button = ScreenElement(id: ElementID(rawValue: "e1"), role: .button, rawRole: "AXButton", label: label, app: AppRef(name: "Browser", pid: 3))
        #expect(ActionVerbs.opens(button, with: .commit))
    }

    @Test(arguments: ["Não dá RT nesse post", "Dá uma olhada nesse post", "Curte esse post", "Salva esse post", "Lê os comentários desse post",
                      "Deixa o comentário pra lá", "Me dá o retweet mais recente", "Escreve um comentário no código"])
    func theseDoNot(_ said: String) {
        #expect(!ConfirmationCategoryPolicy.requestedCategories(in: said).contains(.sendOrPublish))
    }
}
