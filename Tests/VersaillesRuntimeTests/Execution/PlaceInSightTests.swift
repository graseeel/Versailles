import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Of the two or three posts that fit on a screen, which one is pressed. The page area goes from y = 80 to y = 900.
@Suite("Which of the posts in sight")
struct PlaceInSightTests {
    private func pressed(_ said: String, on screen: AccessibilitySnapshot, pointer: Point? = nil) -> String {
        guard let request = ItemRequest.read(said) else { return "unread" }
        return switch ItemButtonFinder(screen).find(request, pointer: pointer) {
        case let .press(item): PostScreens.name(item.button.id)
        case let .alreadyDone(item): "done \(PostScreens.name(item.button.id))"
        case let .several(items): "which " + items.map { PostScreens.name($0.button.id) }.joined(separator: " ")
        case .none: "none"
        }
    }

    /// The three posts at these places.
    private static func posts(_ places: [(top: Double, height: Double)], liked: Int? = nil) -> [PostScreens.Post] {
        zip(PostScreens.posts, places).enumerated().map { index, pair in
            var post = pair.0
            (post.top, post.height, post.liked) = (pair.1.top, pair.1.height, index == liked)
            return post
        }
    }

    @Test(arguments: [
        ("Dá like no post de cima.", "like.0"), ("Dá like no posto de baixo.", "like.2"), ("Curte o do meio", "like.1"), ("Curte o post do topo", "like.0"), ("Curte o último", "like.2"),
        ("Curte o segundo", "like.1"), ("Like the bottom one", "like.2"), ("Like the middle post", "like.1"), ("Salva o de cima", "save.0"), ("Save the bottom post", "save.2"),
        ("Curte o que fala de telescópio", "like.2"), ("Curte o do Davi", "like.1"), ("Reposta o post de baixo", "repost.2"), ("Curte o post do pão de queijo", "like.1"),
    ])
    func byItsPlace(_ said: String, _ button: String) { #expect(pressed(said, on: PostScreens.feed()) == button, "\(said)") }

    /// Of two, none is in the middle: that is asked.
    @Test func theMiddleOfTwoIsAQuestion() {
        let two = PostScreens.feed(Self.posts([(100, 380), (500, 380)]))
        #expect(pressed("Curte o do meio", on: two) == "which like.0 like.1")
        #expect(pressed("Curte o de cima", on: two) == "like.0" && pressed("Curte o de baixo", on: two) == "like.1")
    }

    /// One fills the page and only an edge of the others shows: those are the ones above and below.
    @Test func withOneFillingThePageTheEdgesAreAboveAndBelow() {
        let screen = PostScreens.feed(Self.posts([(-180, 300), (130, 700), (840, 500)]))
        #expect(pressed("Curte o de cima", on: screen) == "like.0" && pressed("Curte o do meio", on: screen) == "like.1" && pressed("Curte o de baixo", on: screen) == "like.2")
        // What is out of the page is not there to be counted.
        let gone = PostScreens.feed(Self.posts([(-400, 300), (100, 380), (490, 380)]))
        #expect(pressed("Curte o de cima", on: gone) == "like.1")
        // With two to choose from, a strip of a third is none of them.
        let strip = PostScreens.feed(Self.posts([(100, 380), (490, 380), (875, 380)]))
        #expect(pressed("Curte o de baixo", on: strip) == "like.1" && pressed("Curte o do meio", on: strip) == "which like.0 like.1")
    }

    /// The other is not the one just done, nor the one pointed at.
    @Test func theOtherOne() {
        let places = [(top: 100.0, height: 380.0), (top: 500.0, height: 380.0)]
        #expect(pressed("Curte o outro", on: PostScreens.feed(Self.posts(places, liked: 0))) == "like.1")
        #expect(pressed("Curte o outro post", on: PostScreens.feed(Self.posts(places, liked: 1))) == "like.0")
        #expect(pressed("Curte o outro", on: PostScreens.feed(Self.posts(places)), pointer: Point(x: 600, y: 200)) == "like.1")
        // Of three there are two others.
        #expect(pressed("Curte o outro", on: PostScreens.feed(Self.posts([(120, 260), (390, 260), (660, 260)], liked: 0))) == "which like.1 like.2")
    }

    /// "O post" is the one that takes up the screen: not the only whole one, if small, nor the one the mouse was left on.
    @Test func thePostIsTheOneThatTakesUpTheScreen() {
        let small = PostScreens.feed(Self.posts([(90, 110), (210, 900), (1_120, 300)]))
        #expect(pressed("Dá like no post.", on: small) == "like.1")
        #expect(pressed("Like the post", on: small) == "like.1")
        #expect(pressed("Dá like no post.", on: small, pointer: Point(x: 600, y: 120)) == "like.1")
        let edges = PostScreens.feed(Self.posts([(-150, 300), (160, 560), (730, 400)]))
        #expect(pressed("Curte o post", on: edges, pointer: Point(x: 600, y: 800)) == "like.1")
        // "Esse" goes on being where the person points.
        #expect(pressed("Curte esse post", on: PostScreens.feed(), pointer: Point(x: 600, y: 700)) == "like.2")
    }

    /// Two that take up as much are not chosen from.
    @Test func twoAlikeAreAQuestion() {
        #expect(pressed("Curte o post", on: PostScreens.feed(Self.posts([(80, 410), (490, 410)]))) == "which like.0 like.1")
    }

    /// What others will read is never taken from the middle of the page.
    @Test(arguments: ["Reposta o post", "Comenta no post: que legal"])
    func whatOthersReadIsAsked(_ said: String) {
        #expect(pressed(said, on: PostScreens.feed(Self.posts([(100, 250), (360, 380), (750, 140)]))).hasPrefix("which"), "\(said)")
    }

    /// "Essa foto" is in the post that has one, wherever the others are.
    @Test func aPhotoIsWhereThereIsOne() {
        func picture(_ size: (Double, Double), _ top: Double) -> PostScreens.Node {
            PostScreens.Node(id: "picture", role: .image, raw: "AXImage", label: "Imagem", frame: Rect(x: 420, y: top, width: size.0, height: size.1))
        }
        func feed(_ own: PostScreens.Node, in index: Int) -> AccessibilitySnapshot {
            var nodes = PostScreens.posts.enumerated().map { PostScreens.article($0, $1) }
            nodes[index].kids.append(own)
            return PostScreens.screen("Página inicial", nodes)
        }
        #expect(pressed("Dá like nessa foto.", on: feed(picture((480, 120), 750), in: 2)) == "like.2")
        #expect(pressed("Curte a foto de cima", on: feed(picture((480, 120), 750), in: 2)) == "like.2")
        // A face beside a name is no photo.
        #expect(pressed("Dá like nessa foto.", on: feed(picture((40, 40), 670), in: 2)) == "like.1")
    }

    /// The last one of a page read halfway is not known, and it is read again. Of a list that only goes on, it is the last in sight.
    @Test func theLastOfHalfAPageIsNotKnown() throws {
        var cut = PostScreens.feed(Self.posts([(120, 260), (390, 160)]))
        cut.truncated = true
        for said in ["Curte o de baixo", "Curte o último", "Curte o do meio"] {
            let request = try #require(ItemRequest.read(said))
            #expect(pressed(said, on: cut) == "none" && ItemButtonFinder(cut).needsTheRest(of: request), "\(said)")
        }
        let first = try #require(ItemRequest.read("Curte o de cima"))
        #expect(pressed("Curte o de cima", on: cut) == "like.0" && !ItemButtonFinder(cut).needsTheRest(of: first))
        var long = PostScreens.feed()
        long.offscreenLeftOut = true
        #expect(pressed("Curte o último post", on: long) == "like.2")
    }

    /// "Qual deles?" goes on taking the same answers, and one that says what is in it.
    @Test func theAnswerToWhichOne() throws {
        let screen = PostScreens.feed(), items = ItemButtonFinder(screen).items(for: .like)
        let question = try #require(ItemQuestion(ItemRequest(action: .like), said: "Curte o post", by: .person, items: items, on: screen))
        for (said, index) in [("o de cima", 0), ("o do meio", 1), ("o lá de baixo", 2), ("o que fala do telescópio", 2), ("the bottom one", 2)] {
            #expect(question.reply(to: said, isOpen: true) == .picks(.item(items[index])), "\(said)")
        }
        #expect(question.reply(to: "o outro", isOpen: true) == nil)
    }
}
