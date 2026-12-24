import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("The button of an item: the right one, or none")
struct ItemButtonFinderTests {
    /// "press like.1", "done like.1", "which 2", "model".
    private func found(_ said: String, _ screen: AccessibilitySnapshot, pointer: Point? = nil) -> String {
        guard let request = ItemRequest.read(said) else { return "not a request" }
        switch ItemButtonFinder(screen).find(request, pointer: pointer) {
        case let .press(item): return "press " + PostScreens.name(item.button.id)
        case let .alreadyDone(item): return "done " + PostScreens.name(item.button.id)
        case let .several(items): return "which " + items.map(\.name).joined(separator: ", ")
        case .none: return "model"
        }
    }

    private func posts(_ change: (inout [PostScreens.Post]) -> Void) -> [PostScreens.Post] {
        var posts = PostScreens.posts
        change(&posts)
        return posts
    }

    @Test(arguments: [
        ("Curte o post da Débora", "press like.0"), ("Curte o post do Davi Rocha", "press like.1"), ("Curte o tweet que fala do telescópio", "press like.2"),
        ("Curte o primeiro post", "press like.0"), ("Curte o segundo post", "press like.1"), ("Curte o último post", "press like.2"),
        ("Salva o post da Débora", "press save.0"), ("Dá RT no post do Davi", "press repost.1"), ("Comenta no post do Caio: que lindo", "press reply.2"),
        ("Curte o quinto post", "model"), ("Curte o post da Marina", "model"), ("Descurte o post da Débora", "done like.0"),
        ("Segue o Davi Rocha", "model"),
    ])
    func eachItemHasItsOwnButton(said: String, wanted: String) { #expect(found(said, PostScreens.feed()) == wanted) }

    @Test(arguments: [("Like the post by Davi Rocha", "press like.1"), ("Bookmark the first post", "press save.0"), ("Repost the second post", "press repost.1"),
                      ("Reply to the third post saying nice", "press reply.2")])
    func inEnglish(said: String, wanted: String) { #expect(found(said, PostScreens.feed(english: true)) == wanted) }

    @Test func thisIsTheOneThePersonPointsAt() {
        let feed = PostScreens.feed(posts { $0[2].top = 640 })
        for (index, y) in [200.0, 450, 700].enumerated() {
            #expect(found("Curte esse post", feed, pointer: Point(x: 600, y: y)) == "press like.\(index)")
            #expect(found("Comenta nesse post: oi", feed, pointer: Point(x: 600, y: y)) == "press reply.\(index)")
        }
    }

    @Test func thisIsTheOneInTheMiddleOnlyForWhatNobodyElseReads() {
        // Nobody points at the page: the pointer is over the browser's bar.
        let away = Point(x: 600, y: 20)
        #expect(found("Curte esse post", PostScreens.feed(), pointer: away) == "press like.1")
        #expect(found("Salva esse post", PostScreens.feed()) == "press save.1")
        #expect(found("Dá RT nesse post", PostScreens.feed(), pointer: away).hasPrefix("which "))
        #expect(found("Comenta nesse post: oi", PostScreens.feed()).hasPrefix("which "))
    }

    @Test func theMiddleOnTheEdgeOfTwoIsAsked() {
        let edge = PostScreens.feed([posts { $0[0].top = 230 }[0], posts { $0[1].top = 495 }[1]])
        #expect(found("Curte esse post", edge) == "which Débora Lima, Davi Rocha")
    }

    @Test func theOnlyWholeOneIsThis() {
        let scrolled = PostScreens.feed(posts { ($0[0].top, $0[1].top, $0[2].top) = (-60, 220, 790) })
        #expect(found("Comenta nesse post: oi", scrolled) == "press reply.1")
    }

    @Test func aPageOfOnePostIsAboutThatPost() {
        #expect(found("Curte esse post", PostScreens.single()) == "press like.0")
        #expect(found("Comenta nesse post: oi", PostScreens.single(), pointer: Point(x: 600, y: 700)) == "press reply.0")
    }

    @Test func pressingAgainWouldUndoIt() {
        let feed = PostScreens.feed(posts { ($0[1].liked, $0[1].saved, $0[1].reposted) = (true, true, true) })
        #expect(found("Curte o post do Davi", feed) == "done like.1")
        #expect(found("Salva o post do Davi", feed) == "done save.1")
        #expect(found("Dá RT no post do Davi", feed) == "done repost.1")
        #expect(found("Descurte o post do Davi", feed) == "press like.1")
        #expect(found("Tira o post do Davi dos itens salvos", feed) == "press save.1")
    }

    @Test func aGuessNeedsSomethingToTakeBack() {
        #expect(found("Discute o post do Davi", PostScreens.feed()) == "model")
        #expect(found("Discute o post do Davi", PostScreens.feed(posts { $0[1].liked = true })) == "press like.1")
    }

    @Test func aVideoHasAThumbUpAndAThumbDown() {
        #expect(found("Curte esse vídeo", PostScreens.video()) == "press like")
        #expect(found("Curte esse vídeo", PostScreens.video(liked: true)) == "done like")
        #expect(found("Descurte esse vídeo", PostScreens.video(liked: true)) == "press like")
        #expect(found("Salva esse vídeo", PostScreens.video()) == "press save")
        #expect(found("Se inscreve nesse canal", PostScreens.video()) == "press follow")
        #expect(found("Se inscreve nesse canal", PostScreens.video(following: true)) == "done follow")
    }

    @Test func whatIsAskedOfAVideoIsNotDoneToAComment() {
        #expect(found("Comenta nesse vídeo: muito bom", PostScreens.video()) == "model")
        #expect(found("Comenta nesse vídeo: muito bom", PostScreens.video(), pointer: Point(x: 100, y: 890)) == "model")
        #expect(found("Curte esse comentário", PostScreens.video(), pointer: Point(x: 100, y: 890)) == "press commentLike.0")
    }

    @Test func aShopRepeatsGroupsWithNoRole() {
        #expect(found("Adiciona a segunda caneca aos favoritos", PostScreens.shop()) == "not a request")
        #expect(found("Adiciona o segundo produto aos favoritos", PostScreens.shop()) == "press save.1")
        #expect(found("Salva o produto que fala de prato", PostScreens.shop()) == "press save.2")
        #expect(found("Adiciona o primeiro produto aos favoritos", PostScreens.shop(kept: [0])) == "done save.0")
        #expect(found("Salva o produto que fala de caneca", PostScreens.shop()) == "which Caneca azul, Caneca verde")
    }

    @Test func anInboxHasAStarInEachRow() {
        #expect(found("Marca o segundo e-mail com estrela", PostScreens.inbox()) == "press save.1")
        #expect(found("Marca o e-mail da Clara Dias com estrela", PostScreens.inbox()) == "press save.2")
        #expect(found("Marca o primeiro e-mail com estrela", PostScreens.inbox(starred: [0])) == "done save.0")
        #expect(found("Tira a estrela do primeiro e-mail", PostScreens.inbox(starred: [0])) == "press save.0")
    }

    @Test func aRepositoryHasOneStar() {
        #expect(found("Dá uma estrela nesse repositório", PostScreens.repository()) == "press save")
        #expect(found("Star this repo", PostScreens.repository(starred: true)) == "done save")
    }

    /// A button that sends what is in the field beside it would publish somebody's draft.
    @Test func theButtonOfAComposerIsNoWayToReply() {
        let send = PostScreens.button("send", "Comentar", at: 700, 500)
        let field = PostScreens.Node(id: "field", role: .textArea, raw: "AXTextArea", label: "Seu comentário", value: "Rascunho meu",
                                     frame: Rect(x: 100, y: 500, width: 500, height: 40))
        let page = PostScreens.screen("Notícia", [PostScreens.text("t", "A ponte nova abriu hoje", at: 100, 200),
                                                  PostScreens.group("composer", Rect(x: 100, y: 480, width: 800, height: 80), [field, send])])
        #expect(found("Comenta nesse post: oi", page) == "model")
    }

    @Test(arguments: [
        ("488 curtidas. Curtir", "like offers"), ("Curtiu", "like undoes"), ("Gostei", "like names"), ("Não gostei", nil), ("Gostei, Não gostei", nil), ("Like or Dislike", nil), ("Descurtir", "like undoes"),
        ("Unlike", "like undoes"), ("Dislike this video", nil), ("488 curtidas", nil), ("1.234 Likes", nil), ("Like", "like offers"),
        ("Salvar post", "save offers"), ("Salvar alterações", nil), ("Salvar como…", nil), ("Salvar rascunho", nil), ("Salvar", "save offers"),
        ("Remover dos itens salvos", "save undoes"), ("Itens salvos", nil), ("6 reposts. Repost", "repost offers"), ("Desfazer repost", "repost undoes"),
        ("Comentário", "comment offers"), ("Comentários", nil), ("10 Respostas. Responder", "comment offers"), ("Responder a todos", nil),
        ("Seguir @debora", "follow offers"), ("Seguindo", "follow undoes"), ("Deixar de seguir @debora", "follow undoes"), ("Seguir para o pagamento", nil),
        ("Seguidores", nil), ("Following @debora", "follow undoes"), ("Explique este post", nil), ("Mais", nil), ("Compartilhar", nil),
    ] as [(String, String?)])
    func whatALabelSays(label: String, wanted: String?) {
        let screen = PostScreens.screen("t", [PostScreens.button("b", label, at: 0, 100)])
        let reading = screen.elements.last.flatMap(ItemButtonWords.reading(of:))
        #expect(reading.map { "\($0.action.rawValue) \($0.says)" } == wanted)
    }

    @Test func theModelIsToldWhoseEachButtonIs() {
        let owners = ItemButtonFinder(PostScreens.feed()).owners()
        let named = Dictionary(uniqueKeysWithValues: owners.map { (PostScreens.name($0.key), $0.value) })
        #expect(named["like.1"] == "Davi Rocha")
        #expect(named["save.2"] == "Caio Prado")
        #expect(named["more.0"] == nil)
        #expect(ItemButtonFinder(PostScreens.repository()).owners().isEmpty)
    }
}
