import Testing
@testable import VersaillesCore

/// Whose item a request speaks of when it is more than one act on one item, or said in words that only a model reads.
@Suite struct ItemMentionTests {
    private func owners(_ text: String, _ action: ItemRequest.Action, isTyped: Bool = false) -> [String] {
        ItemRequest.mention(of: action, in: text, isTyped: isTyped).owners.map { $0.joined(separator: " ") }
    }

    @Test(arguments: [
        "Dá RT no último post da Joana", "Retweet Joana's last post", "Retweet the last post by Joana", "Reposta aquele post da Joana", "Procura o post da Joana e reposta",
        "Curte e reposta o post da Joana", "Reposta e curte o post da Joana", "Like and retweet the post by Joana", "Dá RT num post\nda Joana",
        "Reposta o vídeo que a Joana postou", "Repost what Joana posted", "Reposta o post da Joana que fala de bolo", "Dá RT no post da Joana e abre o Safari",
    ])
    func aRepost(_ text: String) { #expect(owners(text, .repost) == ["joana"], "\(text)") }

    @Test(arguments: [
        "Comenta que lindo no post da Joana", "Comenta parabéns no post da Joana", "Comment so nice on Joana's post", "Responde a Joana: que lindo",
        "Responde pra Joana que lindo", "Reply to Joana saying so nice",
    ])
    func aReply(_ text: String) { #expect(owners(text, .comment) == ["joana"], "\(text)") }

    @Test(arguments: ["Segue a Joana no Mural", "Follow Joana on the wall", "Começa a seguir a Joana", "Deixa de seguir a Joana no Mural", "Reposta esse post e segue a Joana"])
    func aFollow(_ text: String) { #expect(owners(text, .follow) == ["joana"], "\(text)") }

    @Test func aWholeName() {
        #expect(owners("Reposta o último post da Joana Prado", .repost) == ["joana prado"])
        #expect(owners("Repost Joana Prado's last post", .repost) == ["joana prado"])
        #expect(owners("Reposta o vídeo que a Joana Prado postou", .repost) == ["joana prado"])
        #expect(owners("Segue a Joana de Souza no Mural", .follow) == ["joana souza"])
    }

    @Test func eachOfThem() {
        #expect(owners("Reposta o post do Davi e o da Joana", .repost) == ["davi", "joana"])
        #expect(owners("Segue o Davi e a Joana", .follow) == ["davi", "joana"])
        #expect(owners("Follow Joana and Davi", .follow) == ["joana", "davi"])
    }

    /// Who types may leave the capitals out; from a voice, only the words around tell a name in small letters.
    @Test func inSmallLetters() {
        #expect(owners("reposta o último post da joana", .repost) == ["joana"])
        #expect(owners("retweet joana's last post", .repost) == ["joana"])
        #expect(owners("segue a joana no mural", .follow, isTyped: true) == ["joana"])
        #expect(owners("segue ela no mural", .follow, isTyped: true) == [])
        #expect(owners("Segue o cara do foguete", .follow) == [])
    }

    /// What to write names nobody, and neither does what is only about something else.
    @Test(arguments: [
        "Comenta que amei a foto da Joana", "Comenta que a foto do cachorro ficou linda", "Comment that I love Joana's picture", "Escreve um comentário de parabéns nesse post",
        "Comenta que o Flamengo vai ganhar", "Responde que a Joana chegou", "Segue ela no Mural", "Follow her on the wall", "Reposta esse post e abre o Safari",
        "Troca a foto de perfil e reposta isso", "Segue em frente e reposta", "Abre o Safari e reposta esse post", "Reposta esse post, valeu",
    ])
    func nobody(_ text: String) {
        for action in ItemRequest.Action.allCases where action.isSeenByOthers { #expect(owners(text, action) == [], "\(text) \(action)") }
    }

    @Test func thePostInFrontIsNotHers() { #expect(owners("Reposta esse post e segue a Joana", .repost) == []) }
}
