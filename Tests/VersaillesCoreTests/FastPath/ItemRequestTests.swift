import Foundation
import Testing
@testable import VersaillesCore

/// One action on one item of the screen, by its words. The sentences are invented.
@Suite("Item request: like, save, repost, comment, follow")
struct ItemRequestTests {
    struct Case: CustomTestStringConvertible, Sendable {
        var said: String
        var wanted: ItemRequest
        var testDescription: String { said }
    }

    private static func `case`(
        _ said: String, _ action: ItemRequest.Action, undoes: Bool = false, _ which: ItemRequest.Which = .this,
        _ thing: ItemRequest.Thing = .post, text: String? = nil, subscribes: Bool = false
    ) -> Case {
        var wanted = ItemRequest(action: action, undoes: undoes, which: which, thing: thing, text: text)
        wanted.subscribes = subscribes
        return Case(said: said, wanted: wanted)
    }

    /// The half the grammar was written with.
    static let known: [Case] = [
        `case`("Curte esse post.", .like),
        `case`("Curta este vídeo", .like, .this, .video),
        `case`("Dá um like nesse post", .like),
        `case`("Deixa um like nesse vídeo.", .like, .this, .video),
        `case`("Like this post.", .like),
        `case`("Can you like this photo?", .like, .this, .photo),
        `case`("Give this post a like", .like),
        `case`("Descurte esse post", .like, undoes: true),
        `case`("Tira o like desse post", .like, undoes: true),
        `case`("Unlike this post", .like, undoes: true),
        `case`("Curte o post da Débora", .like, .of(["debora"])),
        `case`("Curte o primeiro post", .like, .position(1)),
        `case`("Salva esse post para mim.", .save),
        `case`("Guarda esse post", .save),
        `case`("Adiciona esse post aos itens salvos", .save),
        `case`("Adiciona esse produto aos favoritos", .save, .this, .product),
        `case`("Bookmark this.", .save, .this, .item),
        `case`("Save this post", .save),
        `case`("Tira esse post dos salvos", .save, undoes: true),
        `case`("Dá uma estrela nesse repositório", .save, .this, .item),
        `case`("Marca esse e-mail com estrela", .save, .this, .email),
        `case`("Dá RT nesse post", .repost),
        `case`("Dá um retweet no tweet que fala do foguete", .repost, .about(["foguete"])),
        `case`("Reposta esse post", .repost),
        `case`("Repost this", .repost, .this, .item),
        `case`("Desfaz o repost desse post", .repost, undoes: true),
        `case`("Comenta nesse post: eu estou usando o Versailles", .comment, text: "Eu estou usando o Versailles"),
        `case`("Responde nesse post dizendo parabéns pelo lançamento!", .comment, text: "Parabéns pelo lançamento!"),
        `case`("Reply to this post saying congratulations, well done.", .comment, text: "Congratulations, well done."),
        `case`("Segue a Débora Lima", .follow, .of(["debora", "lima"]), .account),
    ]

    /// The half kept for the end.
    static let held: [Case] = [
        `case`("Por favor, curte essa publicação", .like),
        `case`("Curte o segundo tweet", .like, .position(2)),
        `case`("Curte o último post", .like, .position(ItemRequest.last)),
        `case`("Like the third post", .like, .position(3)),
        `case`("Like the post by Davi Rocha", .like, .of(["davi", "rocha"])),
        `case`("Curte o vídeo que fala de astronomia", .like, .about(["astronomia"]), .video),
        `case`("Deixa uma curtida no post do Davi", .like, .of(["davi"])),
        `case`("Você pode curtir esse comentário?", .like, .this, .comment),
        `case`("Remove o like desse vídeo", .like, undoes: true, .this, .video),
        `case`("Salva o post da Débora Lima", .save, .of(["debora", "lima"])),
        `case`("Favorita essa receita", .save, .this, .item),
        `case`("Guarda esse vídeo nos favoritos", .save, .this, .video),
        `case`("Add this product to my favorites", .save, .this, .product),
        `case`("Star this repo", .save, .this, .item),
        `case`("Bookmark the first tweet", .save, .position(1)),
        `case`("Remove this post from bookmarks", .save, undoes: true),
        `case`("Desfavorita esse item", .save, undoes: true, .this, .item),
        `case`("Retuíta esse tweet", .repost),
        `case`("Republica o post da Débora", .repost, .of(["debora"])),
        `case`("Retweet the post about the rocket", .repost, .about(["rocket"])),
        `case`("Give this post a like, please", .like),
        `case`("Undo the repost of this post", .repost, undoes: true),
        `case`("Comenta no post da Débora: que notícia boa", .comment, .of(["debora"]), text: "Que notícia boa"),
        `case`("Deixa um comentário nesse vídeo dizendo adorei a edição", .comment, .this, .video, text: "Adorei a edição"),
        `case`("Comment on this post: looks great", .comment, text: "Looks great"),
        `case`("Responde ao primeiro post com bom dia, pessoal", .comment, .position(1), text: "Bom dia, pessoal"),
        `case`("Follow @debora", .follow, .of(["debora"]), .account),
        `case`("Deixa de seguir esse perfil", .follow, undoes: true, .this, .account),
        `case`("Se inscreve nesse canal", .follow, .this, .account, subscribes: true),
        `case`("Unsubscribe from this channel", .follow, undoes: true, .this, .account, subscribes: true),
    ]

    @Test(arguments: known) func asked(_ item: Case) { #expect(ItemRequest.read(item.said) == item.wanted) }

    @Test(arguments: held) func askedInOtherWords(_ item: Case) { #expect(ItemRequest.read(item.said) == item.wanted) }

    /// A page may have a button for each, and only one of them is free.
    @Test(arguments: [
        ("Segue esse canal", false), ("Deixa de seguir esse canal", false), ("Para de seguir esse canal", false), ("Follow this channel", false), ("Unfollow this channel", false),
        ("Se inscreve nesse canal", true), ("Inscreva-se nesse canal", true), ("Cancela a inscrição nesse canal", true), ("Subscribe to this channel", true),
        // Only the verb says so, not the name of whom to follow.
        ("Follow Subscribe Weekly", false), ("Subscribe to Follow Weekly", true),
    ])
    func followingIsNotSubscribing(said: String, subscribes: Bool) throws {
        let request = try #require(ItemRequest.read(said))
        #expect(request.action == .follow && request.subscribes == subscribes)
    }

    /// Close to it, and about something else, about two things, or with words still to be written.
    @Test(arguments: [
        "Curte o show", "Curte a vida", "Curte muito isso aí não", "Eu curti esse post", "Curte e salva esse post", "Curte todos os posts",
        "Salva", "Salva o arquivo", "Salva como PDF", "Salva isso", "Salva esse documento", "Salva a página", "Save", "Save this", "Save the file", "Save as PDF",
        "Guarda o meu lugar", "Adiciona leite na lista", "Segue em frente", "Segue o baile", "Siga adiante", "Segue as instruções", "Follow the instructions",
        "Follow up with Ana", "Seguir para o pagamento", "Comenta comigo depois", "Comenta que eu adorei", "Comenta algo engraçado nesse post",
        "Comenta nesse post dizendo que eu adorei", "Comenta nesse post com carinho", "Comenta nesse post com um elogio", "Responde algo engraçado",
        "Responde o e-mail da Ana", "Responde a Ana: já estou indo", "Responde: já vou", "Responde a mensagem dizendo que sim", "Reply to Ana saying yes",
        "Marca o primeiro", "Marca uma reunião com a Estrela", "Dá uma olhada nesse post", "Dá play nesse vídeo", "Lê esse post", "Abre o primeiro post",
        "Like a rolling stone", "I like this", "It looks like this post is old", "Would you like this photo?", "O que é curtir um post?", "Como eu salvo esse post?",
        "Não curte esse post", "Reposta o arquivo na pasta", "Tira esse post da tela", "Remove esse item da lista", "Pessoas que curtem esse post",
        "Subscribe", "Curte", "Like", "Compartilha esse post", "Traduz esse post",
    ])
    func notAnItem(_ said: String) { #expect(ItemRequest.read(said) == nil) }

    @Test func theDictatedTextIsKeptAsItWasSaid() {
        #expect(ItemRequest.read("Comenta nesse post: “curte e salva: hoje, às 10h?”")?.text == "Curte e salva: hoje, às 10h?")
        #expect(ItemRequest.read("Comenta: que lindo nesse post")?.text == "Que lindo")
    }

    /// Nobody says "dois-pontos": recognizers write a full stop, a comma or nothing.
    @Test(arguments: [
        ("Comente nesse post hoje foi um dia incrível", "Hoje foi um dia incrível"), ("Comente nesse post. Hoje foi um dia incrível.", "Hoje foi um dia incrível."),
        ("Comenta neste vídeo, parabéns pela edição!", "Parabéns pela edição!"), ("Comenta no post da Débora, que cor bonita.", "Que cor bonita."),
        ("Comenta no post da Débora que cor bonita!", "Que cor bonita!"), ("Comment on this post, this looks amazing.", "This looks amazing."),
        ("Comenta nesse post, show de bola", "Show de bola"), ("Comenta nesse post dizendo que ideia boa.", "Que ideia boa."),
        ("Comenta que legal nesse post.", "Que legal"), ("Comenta que incrível nesse poço.", "Que incrível"), ("Comenta nesse post lindo demais", "Lindo demais"),
        ("Comenta no primeiro post, boa sorte", "Boa sorte"), ("Comenta no post da Débora Lima, boa sorte", "Boa sorte"), ("Respondi esse post dizendo boa noite, gente.", "Boa noite, gente."),
        ("Comenta no posto da Débora, que dia lindo", "Que dia lindo"), ("Comente nesse post estou testando versais.", "Estou testando Versailles."),
    ])
    func whatComesAfterTheItemIsTheText(said: String, text: String) { #expect(ItemRequest.read(said)?.text == text) }

    /// What the text should be, how or when, or something else to do: the model reads these.
    @Test(arguments: [
        "Comenta nesse post elogiando a cor", "Comenta nesse post agradecendo", "Comenta nesse post sobre o preço", "Comenta nesse post uma piada",
        "Comenta nesse post minha opinião", "Comenta nesse post a minha opinião", "Comenta nesse post o que você acha", "Comenta nesse post que ele está certo",
        "Comenta nesse post que a cor está linda", "Comenta nesse post dizendo que a notícia é boa", "Comenta nesse post em inglês", "Comenta nesse post amanhã",
        "Comenta nesse post, e curte", "Comenta nesse post, muito bom, e curte", "Comenta nesse post. Fecha a aba.", "Comenta nesse post, depois fecha a aba",
        "Comenta nesse post, muito bom. Depois fecha a aba.", "Comenta nesse post educadamente", "Comenta nesse post bem bonito", "Comenta esse post comigo",
        "Comenta esse post", "Comenta no post da Débora uma piada", "Comenta no post da Débora muito bom, parabéns", "Comment on this post praising the color", "Comment on this post something funny",
        "Respondi esse post ontem", "Comenta nesse post se der tempo",
    ])
    func whatTheTextShouldBeIsNotTheText(_ said: String) { #expect(ItemRequest.read(said) == nil) }

    @Test(arguments: ["Comente nesse post", "Comenta nesse post.", "Comenta nesse post:", "Comenta nesse post, por favor", "Comment on this post"])
    func aCommentWithNoWordsWaitsForThem(_ said: String) {
        let request = ItemRequest.read(said)
        #expect(request?.lacksText == true)
        #expect(!SpokenSentence.isComplete(said))
        #expect(SpokenSentence.isComplete(said + " muito bom"))
    }

    @Test(arguments: [
        ("Curte o posto do Davi", ItemRequest(action: .like, which: .of(["davi"]))), ("Salva esse poço.", ItemRequest(action: .save)),
        ("Dá um RT nesse push.", ItemRequest(action: .repost)), ("Tira esse poste dos salvos.", ItemRequest(action: .save, undoes: true)),
        ("Curtiu o primeiro post.", ItemRequest(action: .like, which: .position(1))), ("Curtiu o post do Davi", ItemRequest(action: .like, which: .of(["davi"]))),
        ("Salvo esse post", ItemRequest(action: .save)), ("Retweita esse post.", ItemRequest(action: .repost)), ("Retwita esse post", ItemRequest(action: .repost)),
        ("Reposta a esse post", ItemRequest(action: .repost)), ("Reposta desse post.", ItemRequest(action: .repost)),
    ])
    func whatRecognizersWriteForThese(said: String, wanted: ItemRequest) { #expect(ItemRequest.read(said) == wanted) }

    @Test(arguments: ["Curtiu o post do Davi?", "O Davi curtiu esse post", "Salvo engano", "Passa no posto", "Encontro você no posto do centro", "Fecha o poço",
                      "Respondi a Ana", "Discute o contrato", "Curtiu?"])
    func andTheirOwnWords(_ said: String) { #expect(ItemRequest.read(said) == nil) }

    @Test func aWordThatIsAlsoItsOwnIsOnlyAGuess() {
        #expect(ItemRequest.read("Discute esse post")?.isGuess == true)
        #expect(ItemRequest.read("Descute esse post")?.undoes == true)
        #expect(ItemRequest.read("Descurte esse post")?.isGuess == false)
    }

    /// The palace keeps its name; the application gets its own.
    @Test(arguments: [
        ("Estou usando Versalhes", "Estou usando Versailles"), ("Testei o versais ontem.", "Testei o Versailles ontem."), ("I tried Versalles", "I tried Versailles"),
        ("Pedi pelo Versalhes, e foi", "Pedi pelo Versailles, e foi"), ("Fui a Versalhes", "Fui a Versalhes"), ("O Palácio de Versalhes", "O Palácio de Versalhes"),
        ("Moro em Versalhes", "Moro em Versalhes"), ("Gosto do versátil", "Gosto do versátil"), ("Usei a versão nova", "Usei a versão nova"),
    ])
    func theNameOfTheApplicationInATextForOthers(said: String, written: String) { #expect(SpokenName.written(in: said) == written) }

    @Test func theEngineHandsTheItemToTheScreen() {
        let engine = FastPathEngine()
        func intent(_ text: String) -> ScreenIntent? {
            let now = Date()
            return engine.evaluate(
                transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", confidence: 0.9, startedAt: now, updatedAt: now, providerID: "test"),
                sessionOpen: true, snapshot: nil, lastActionLine: nil).intent
        }
        #expect(intent("Curte esse post") == .item(ItemRequest(action: .like)))
        #expect(intent("Versailles, salva esse post para mim") == .item(ItemRequest(action: .save)))
        #expect(intent("Salva o arquivo") == nil)
        #expect(intent("Curtiu o primeiro post.") == .item(ItemRequest(action: .like, which: .position(1))))
        #expect(intent("Comente nesse post. Hoje foi um dia incrível.") == .item(ItemRequest(action: .comment, text: "Hoje foi um dia incrível.")))
    }

    /// A video tells whoever watches to like it: over sound, the open microphone does not obey that.
    @Test(arguments: ["Curte esse vídeo", "Comenta nesse vídeo: primeiro", "Se inscreve nesse canal"])
    func aVideoDoesNotAskForIt(_ said: String) {
        let now = Date()
        let decision = FastPathEngine().evaluate(
            transcript: Transcript(id: UUID(), text: said, isFinal: true, locale: "pt-BR", confidence: 0.9, startedAt: now, updatedAt: now, providerID: "test"),
            sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(decision.intent != nil)
        #expect(!decision.onlyMovesTheScreen(saying: said))
        #expect(decision.consequences(saying: said).contains(.sendOrPublish))
    }
}
