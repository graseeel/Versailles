import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("Whose the item that the model chose is")
struct ItemOwnerTests {
    private static func isAnothers(_ said: String, _ words: String, by author: String = "Davi Rocha", handle: String = "davi") throws -> Bool {
        let request = try #require(ItemRequest.read(said))
        guard case let .of(name) = request.which else { throw NotOfAnybody() }
        let finder = ItemButtonFinder(PostScreens.feed([PostScreens.Post(author: author, handle: handle, words: words, top: 120)]))
        return finder.isAnothers(try #require(finder.items(for: request.action).first), than: name, in: said)
    }
    private struct NotOfAnybody: Error {}

    @Test(arguments: [
        ("Dá RT no post da Joana", "Receita de pão de queijo que nunca falha"), ("Retweet the post by Joana", "Bread recipe that never fails"),
        // Her name is in what somebody else wrote, whoever types with no capitals.
        ("Dá RT no post da Joana", "Obrigado, Joana, pela foto"), ("dá rt no post da joana", "Obrigado, Joana, pela foto"), ("dá rt no post da joana", "Valeu @joana"),
        ("Dá RT no post da Joana", "Joana me ajudou muito hoje"), ("Repost Joana's post", "Thanks Joana for the picture"), ("Dá RT no post da Joana", "Obrigado Joana Prado"),
        ("dá rt no post da joana prado", "Obrigado Joana Prado"),
        ("Dá RT no post da Joana sobre receita", "Receita de pão de queijo que nunca falha"), ("Dá RT no post da Ana", "Uma banana por dia"),
        // The same first name, and the same last one.
        ("Dá RT no post do Davi Souza", "Bom dia a todos"), ("Responde o post da Joana Rocha: que lindo", "Bom dia a todos"),
        ("Dá RT no post do bolo", "Receita de pão de queijo que nunca falha"), ("Reposta o post da receita da Joana", "Receita de pão de queijo que nunca falha"),
        ("Reposta o post do bolo do Davi", "Receita de pão de queijo que nunca falha"),
    ])
    func somebodyElses(_ said: String, _ words: String) throws { #expect(try Self.isAnothers(said, words), "\(said)") }

    @Test(arguments: [
        ("Dá RT no post do Davi", "Bom dia a todos"), ("Dá RT no post do David", "Bom dia a todos"), ("Repost Davi's post", "Bom dia a todos"),
        ("Dá RT no post do Davi Rocha no Mural", "Bom dia a todos"), ("Dá RT no post do Davi de ontem", "Bom dia a todos"),
        ("Dá RT no post do Davi sobre futebol", "Que jogo ontem"), ("Retweet the post by Davi on the wall", "What a game"),
        // What was said is in the post, with a capital only where a sentence or a title has one.
        ("Reposta o post da receita", "Receita de pão de queijo que nunca falha"), ("reposta o post da receita", "Receita de pão de queijo que nunca falha"),
        ("reposta o post do pão de queijo", "Receita de pão de queijo que nunca falha"), ("Reposta o post do pão de queijo", "Receita de Pão de Queijo"),
        ("Repost the post from the bakery", "Bakery opens at nine on Sundays"), ("Reposta o post do bolo", "BOLO DE CENOURA HOJE"),
        // Where or when it was, and whose it is besides.
        ("Reposta o post da receita no Mural", "Receita de pão de queijo que nunca falha"), ("Reposta o post da receita de ontem", "Receita de pão de queijo que nunca falha"),
        ("Reposta o post da receita do Davi", "Receita de pão de queijo que nunca falha"), ("Reposta o post da receita do David", "Receita de pão de queijo que nunca falha"),
    ])
    func theOneThatWasSaid(_ said: String, _ words: String) throws { #expect(try !Self.isAnothers(said, words), "\(said)") }

    /// A page of one person, with a button that has nothing around it: the title says first whose it is, and may tell of others after that.
    @Test(arguments: [("Segue a Joana Prado", "(2) Joana Prado (@joana) / Mural", false), ("Follow Joana Prado", "Joana Prado - Mural", false),
                      ("Segue a Joana Prado", "Davi Rocha no Mural: “Obrigado, Joana Prado”", true)])
    func aPageIsOfWhoItsTitleNames(_ said: String, _ title: String, isAnothers: Bool) throws {
        guard case let .of(name)? = ItemRequest.read(said)?.which else { throw NotOfAnybody() }
        let finder = ItemButtonFinder(PostScreens.screen(title, [PostScreens.button("follow", "Seguir", at: 900, 120)]))
        let item = try #require(finder.items(for: .follow).first)
        #expect(finder.isAnothers(item, than: name, in: said) == isAnothers)
    }

    // MARK: - By position

    /// What is hit may be a drawing inside of the button. Another button of the same post is none, and neither is the post.
    @Test func theButtonThatAPointIsOn() throws {
        var article = PostScreens.article(0, PostScreens.posts[0])
        let bar = try #require(article.kids.firstIndex { $0.id == "bar.0" }), repost = try #require(article.kids[bar].kids.firstIndex { $0.id == "repost.0" })
        let frame = article.kids[bar].kids[repost].frame
        article.kids[bar].kids[repost].kids = [PostScreens.Node(id: "drawing", role: .image, raw: "AXImage", frame: frame)]
        let screen = PostScreens.screen("Página inicial", [article]), finder = ItemButtonFinder(screen)
        func button(_ hit: String?, at point: Point) -> String? {
            finder.button(at: point, hitting: hit.map { ElementID(rawValue: "1/\($0)") }, for: .repost).map { PostScreens.name($0.id) }
        }
        let there = frame.center
        for hit in ["repost.0", "drawing", nil] { #expect(button(hit, at: there) == "repost.0", "\(hit ?? "nothing")") }
        for hit in ["like.0", "words.0", "item.0"] { #expect(button(hit, at: there) == nil, "\(hit)") }
        #expect(button(nil, at: Point(x: 420, y: 180)) == nil)
    }

    // MARK: - The page's own button

    /// A page about one thing, with others under it that have the same button.
    private static func page(likes: Int = 5) -> AccessibilitySnapshot {
        PostScreens.screen("Como dobrar um origami", [
            PostScreens.group("main", Rect(x: 0, y: 80, width: 900, height: 200), [
                PostScreens.text("title", "Como dobrar um origami", at: 20, 100), PostScreens.button("like", "\(likes) curtidas. Curtir", at: 20, 200, pressed: false),
            ]),
        ] + (0..<2).map { index in
            let y = 300 + Double(index) * 100
            return PostScreens.group("comment.\(index)", Rect(x: 0, y: y, width: 900, height: 90), label: "Comentário", subrole: "AXDocumentArticle", [
                PostScreens.text("words.\(index)", index == 0 ? "Muito bom o passo final" : "Consegui de primeira", at: 20, y),
                PostScreens.button("like.\(index)", "Curtir", at: 20, y + 50, pressed: false),
            ])
        }, generation: likes)
    }

    /// It is in no item, and it is known all the same: by its button, and on a later reading.
    @Test func thePageHasAButtonOfItsOwn() throws {
        let finder = ItemButtonFinder(Self.page()), request = try #require(ItemRequest.read("Curte esse vídeo"))
        guard case let .press(own) = finder.find(request) else {
            Issue.record("the page's own button was not found")
            return
        }
        #expect(PostScreens.name(own.button.id) == "like")
        #expect(finder.item(of: own.button.id, for: .like)?.name == own.name)
        let later = ItemButtonFinder(Self.page(likes: 6))
        #expect(later.still(own, for: .like).map { PostScreens.name($0.button.id) } == "like")
        #expect(later.again(own, for: .like).map { PostScreens.name($0.button.id) } == "like")
    }
}
