import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Screens where the item meant has no button to press, or is not in the list, and another one has.
@Suite("The button of an item: never the neighbor's")
struct ItemNeighborsTests {
    private func found(_ said: String, _ screen: AccessibilitySnapshot, pointer: Point? = nil) -> String {
        guard let request = ItemRequest.read(said) else { return "not a request" }
        switch ItemButtonFinder(screen).find(request, pointer: pointer) {
        case let .press(item): return "press " + PostScreens.name(item.button.id)
        case let .alreadyDone(item): return "done " + PostScreens.name(item.button.id)
        case let .several(items): return "which \(items.count)"
        case .none: return "model"
        }
    }

    private func turnedOff(_ name: String, _ screen: AccessibilitySnapshot) -> AccessibilitySnapshot {
        var screen = screen
        screen.elements = screen.elements.map { element in
            var element = element
            if PostScreens.name(element.id) == name { element.isEnabled = false }
            return element
        }
        return screen
    }

    private let second = Point(x: 600, y: 450)

    @Test func aPostThatCannotBeRepostedKeepsItsPlace() {
        let feed = turnedOff("repost.1", PostScreens.feed())
        #expect(found("Dá RT no segundo post", feed) == "model")
        #expect(found("Dá RT no terceiro post", feed) == "press repost.2")
        #expect(found("Dá RT nesse post", feed, pointer: second) == "model")
        #expect(found("Curte o segundo post", feed) == "press like.1")
        let two = turnedOff("repost.1", PostScreens.feed(Array(PostScreens.posts.prefix(2))))
        #expect(found("Dá RT nesse post", two, pointer: second) == "model")
    }

    /// The buttons of the second have not loaded.
    @Test func aPostStillLoadingKeepsItsPlace() {
        var feed = PostScreens.feed()
        feed.elements.removeAll { ["bar.1", "reply.1", "repost.1", "like.1", "explain.1", "save.1"].contains(PostScreens.name($0.id)) }
        #expect(found("Curte o segundo post", feed) == "model")
        #expect(found("Curte o terceiro post", feed) == "press like.2")
        #expect(found("Curte esse post", feed, pointer: second) == "model")
        #expect(found("Dá RT nesse post", feed, pointer: second) == "model")
    }

    /// The button of the photo is in no list, and each comment under it has one like it.
    @Test func whatIsAskedOfAPhotoIsNotDoneToAComment() {
        let comments = (0..<2).map { index in
            let y = 160 + Double(index) * 80
            return PostScreens.group("comment.\(index)", Rect(x: 720, y: y, width: 500, height: 70), [
                PostScreens.text("said.\(index)", "Que lugar é esse aí", at: 730, y), PostScreens.button("comment.like.\(index)", "Curtir", at: 1_100, y),
                PostScreens.button("comment.reply.\(index)", "Responder", at: 1_160, y),
            ])
        }
        let page = PostScreens.screen("Mural", [
            PostScreens.group("photo", Rect(x: 0, y: 100, width: 700, height: 600), [
                PostScreens.text("caption", "Pôr do sol na praia", at: 720, 120), PostScreens.button("like", "Curtir", at: 720, 700),
                PostScreens.button("reply", "Comentar", at: 780, 700),
            ]),
            PostScreens.group("comments", Rect(x: 720, y: 160, width: 500, height: 400), raw: "AXList", comments),
        ])
        for said in ["Curte essa foto", "Curte esse post", "Comenta nessa foto: linda"] { #expect(found(said, page) == "model") }
        #expect(found("Curte esse comentário", page, pointer: Point(x: 800, y: 190)) == "press comment.like.0")
    }

    @Test func whoIsMentionedIsNotTheAuthor() {
        var posts = Array(PostScreens.posts.dropFirst())
        posts[0].words = "Obrigado Débora pela receita de pão"
        let feed = PostScreens.feed(posts)
        for said in ["Curte o post da Débora", "Dá RT no post da Débora", "Comenta no post da Débora: oi"] { #expect(found(said, feed) == "model") }
        #expect(found("Curte o post do telescópio", feed) == "press like.1")
        #expect(found("Curte o post que fala da Débora", feed) == "press like.0")
    }

    private func profile(_ main: String, others: [String]) -> AccessibilitySnapshot {
        let head = PostScreens.group("head", Rect(x: 400, y: 100, width: 600, height: 200), [
            PostScreens.text("name", "Débora Lima", at: 420, 150), PostScreens.button("follow", main, at: 900, 150),
        ])
        let side = PostScreens.group("side", Rect(x: 1_050, y: 180, width: 300, height: 300), raw: "AXList", others.enumerated().map { index, label in
            let y = 200 + Double(index) * 80
            return PostScreens.group("other.\(index)", Rect(x: 1_050, y: y, width: 300, height: 70), [
                PostScreens.text("who.\(index)", ["Rui Melo", "Eva Sá", "Lia Paz"][index], at: 1_060, y), PostScreens.button("other.follow.\(index)", label, at: 1_280, y),
            ])
        })
        return PostScreens.screen("Débora Lima (@debora) / Mural", [head, side])
    }

    @Test func thisProfileIsNoneOfTheSuggested() {
        #expect(found("Segue esse perfil", profile("Seguir @debora", others: ["Seguir @rui", "Seguir @eva"])) == "press follow")
        #expect(found("Segue esse perfil", profile("Seguindo @debora", others: ["Seguir @rui"])) == "done follow")
        #expect(found("Segue esse perfil", profile("Seguir", others: ["Seguir"])) == "model")
        #expect(found("Segue esse perfil", profile("Seguir", others: ["Seguir", "Seguir", "Seguir"])) == "model")
    }

    @Test func thePageOfAPersonIsAboutNoneOfTheirPosts() {
        var posts = PostScreens.posts.map { post in
            var post = post
            (post.author, post.handle) = ("Ana Paula Souza", "anasouza")
            return post
        }
        func page() -> AccessibilitySnapshot {
            var screen = PostScreens.screen("Ana Paula Souza (@anasouza) / Mural", posts.enumerated().map { PostScreens.article($0, $1) })
            screen.elements = screen.elements.map { element in
                var element = element
                element.label = element.label?.replacingOccurrences(of: " Conta verificada", with: "")
                return element
            }
            return screen
        }
        #expect(found("Dá RT nesse post", page(), pointer: second) == "press repost.1")
        (posts[0].top, posts[1].top, posts[2].top) = (-400, 120, 390)
        #expect(found("Curte esse post", page(), pointer: second) == "press like.2")
    }

    // MARK: - Steps

    private let posts = PostScreens.posts.enumerated().map { PostScreens.article($0, $1) }

    private func menu() -> PostScreens.Node {
        let frame = Rect(x: 500, y: 300, width: 200, height: 40)
        return PostScreens.group("menu", frame, raw: "AXMenu", [PostScreens.Node(id: "choose", role: .menuItem, raw: "AXMenuItem", label: "Repostar", frame: frame)])
    }

    @Test func aMenuThatWasOpenIsOfAnotherItem() throws {
        let before = PostScreens.screen("t", posts + [menu()])
        var flow = try #require(ItemFlow(ItemRequest(action: .repost, which: .position(2)), button: ElementID(rawValue: "1/repost.1"), on: before))
        #expect(flow.read(PostScreens.screen("t", posts + [menu()], generation: 2)) == .wait)
        #expect(flow.read(PostScreens.screen("t", posts, generation: 3)) == .wait)
        #expect(flow.read(PostScreens.screen("t", posts + [menu()], generation: 4)).name == "run")
    }

    @Test func aTextStillInTheFieldWasNotPublished() throws {
        func screen(_ text: String?, focused: Bool, _ generation: Int) -> AccessibilitySnapshot {
            guard let text else { return PostScreens.screen("t", posts, generation: generation) }
            let dialog = PostScreens.group("dialog", Rect(x: 400, y: 200, width: 600, height: 300), label: "Criar post", subrole: "AXApplicationDialog", [
                PostScreens.Node(id: "field", role: .textArea, raw: "AXTextArea", label: "Postar sua resposta", value: text,
                                 frame: Rect(x: 420, y: 260, width: 500, height: 100), isFocused: focused),
                PostScreens.button("send", "Responder", at: 900, 460),
            ])
            return PostScreens.screen("t", posts + [dialog], generation: generation)
        }
        var flow = try #require(ItemFlow(ItemRequest(action: .comment, which: .position(1), text: "Oi"), button: ElementID(rawValue: "1/reply.0"),
                                         on: screen(nil, focused: false, 1)))
        #expect(flow.read(screen("", focused: true, 2)).name == "run")
        #expect(flow.read(screen("Oi", focused: true, 3)).name == "run")
        #expect(flow.read(screen("Oi", focused: false, 4)) == .wait)
        #expect(flow.read(screen(nil, focused: false, 5)) == .done)
    }
}
