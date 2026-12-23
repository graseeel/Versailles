import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// A name is heard, not spelled: "David" may be the "Davi" on the screen.
@Suite("The author's name, written in another way")
struct HeardNameTests {
    private func found(_ said: String, _ screen: AccessibilitySnapshot) -> String {
        guard let request = ItemRequest.read(said) else { return "not a request" }
        switch ItemButtonFinder(screen).find(request) {
        case let .press(item): return "press " + PostScreens.name(item.button.id)
        case let .alreadyDone(item): return "done " + PostScreens.name(item.button.id)
        case let .several(items): return "which \(items.count)"
        case .none: return "model"
        }
    }

    private func feed(_ authors: [String], words: [String] = [], english: Bool = false) -> AccessibilitySnapshot {
        let plain = ["Hoje choveu bastante na serra", "O mercado abriu mais cedo", "Terminei de ler um livro bom"]
        return PostScreens.feed(authors.enumerated().map { index, author in
            PostScreens.Post(author: author, handle: "conta\(index)", words: index < words.count ? words[index] : plain[index], top: 120 + Double(index) * 270)
        }, english: english)
    }

    @Test("two spellings of one name, both ways", arguments: [
        ("David", "Davi"), ("Deborah", "Débora"), ("Luis", "Luiz"), ("Tiago", "Thiago"), ("Victor", "Vitor"), ("Matheus", "Mateus"), ("Kaique", "Caíque"), ("Yuri", "Iuri"),
        ("Sophia", "Sofia"), ("Cynthia", "Cíntia"),
        ("Kaio", "Caio"), ("Cayo", "Caio"), ("Felipe", "Filipe"), ("Joana", "Juana"), ("Raphael", "Rafael"), ("Debora", "Débora"), ("Luís", "Luiz"), ("Kaike", "Kaique"), ("Isaac", "Isac"),
    ])
    func oneName(_ one: String, _ other: String) {
        for (said, written) in [(one, other), (other, one)] {
            #expect(found("Curte o post do \(said)", feed(["Olga Nunes", "\(written) Rocha"])) == "press like.1", "\(said) \(written)")
            #expect(found("Like \(said)'s post", feed(["Olga Nunes", "\(written) Rocha"], english: true)) == "press like.1", "\(said) \(written)")
        }
    }

    @Test("somebody else's name", arguments: [
        ("Ana", "Ano"), ("Caio", "Cairo"), ("Lia", "Léo"), ("Lia", "Léa"), ("Maria", "Mario"), ("Carla", "Carlos"), ("Paula", "Paulo"), ("Daniel", "Daniela"), ("Rafael", "Rafaela"),
        ("Beto", "Bento"), ("Adriana", "Ariana"), ("Marina", "Maria"), ("Fernanda", "Fernando"), ("Jô", "Ju"), ("Pedro", "Pietro"),
    ])
    func anotherName(_ one: String, _ other: String) {
        for (said, written) in [(one, other), (other, one)] {
            #expect(found("Curte o post da \(said)", feed(["Olga Nunes", "\(written) Rocha"])) == "model", "\(said) \(written)")
            #expect(found("Like \(said)'s post", feed(["Olga Nunes", "\(written) Rocha"], english: true)) == "model", "\(said) \(written)")
        }
    }

    /// The same sounds but for the vowel most names are stressed on.
    @Test("another vowel where the name is stressed", arguments: [
        ("Nelson", "Nilson"), ("Gelson", "Gilson"), ("Adelson", "Adilson"), ("Milena", "Melina"), ("Delma", "Dilma"), ("Telma", "Tilma"), ("Selma", "Silma"), ("Celso", "Cilso"),
        ("Hilda", "Elda"), ("Inês", "Enes"), ("Ivan", "Evan"), ("Cleo", "Clio"),
    ])
    func anotherVowel(_ one: String, _ other: String) { anotherName(one, other) }

    @Test("the account's own name comes before one that sounds alike", arguments: [("victor", "Vitor"), ("david", "Davi")])
    func theAccountWins(_ handle: String, _ alike: String) {
        func screen(english: Bool) -> AccessibilitySnapshot {
            PostScreens.feed([
                PostScreens.Post(author: "Equipe Rocha", handle: handle, words: "Hoje choveu bastante na serra", top: 120),
                PostScreens.Post(author: "\(alike) Prado", handle: "aprado", words: "O mercado abriu mais cedo", top: 390),
            ], english: english)
        }
        #expect(found("Curte o post do \(handle)", screen(english: false)) == "press like.0")
        #expect(found("Dá RT no post do \(handle)", screen(english: false)) == "press repost.0")
        #expect(found("Comenta no post do \(handle): que legal", screen(english: false)) == "press reply.0")
        #expect(found("Like \(handle)'s post", screen(english: true)) == "press like.0")
    }

    @Test func theAccountWinsOverNilson() {
        let screen = PostScreens.feed([
            PostScreens.Post(author: "Equipe Rocha", handle: "nelson", words: "Hoje choveu bastante na serra", top: 120),
            PostScreens.Post(author: "Nilson Prado", handle: "nprado", words: "O mercado abriu mais cedo", top: 390),
        ])
        #expect(found("Curte o post do nelson", screen) == "press like.0")
    }

    @Test func everyActionTakesIt() {
        let screen = feed(["Olga Nunes", "Davi Rocha"])
        #expect(found("Salva o post do David", screen) == "press save.1")
        #expect(found("Dá RT no post do David", screen) == "press repost.1")
        #expect(found("Comenta no post do David: que legal", screen) == "press reply.1")
        #expect(found("Curte o post do David Rocha", screen) == "press like.1")
        #expect(found("Curte o post do David Nunes", screen) == "model")
        let people = PostScreens.screen("Pessoas", ["Olga Nunes", "Davi Rocha"].enumerated().map { index, name in
            PostScreens.group("person.\(index)", Rect(x: 400, y: 120 + Double(index) * 90, width: 600, height: 80), subrole: "AXDocumentArticle", [
                PostScreens.text("name.\(index)", name, at: 420, 130 + Double(index) * 90),
                PostScreens.button("follow.\(index)", "Seguir \(name)", at: 900, 130 + Double(index) * 90),
            ])
        })
        #expect(found("Segue o David Rocha", people) == "press follow.1")
        #expect(found("Follow David Rocha", people) == "press follow.1")
    }

    @Test func theSameNameWinsAndTwoAlikeAreAsked() {
        #expect(found("Curte o post do David", feed(["Davi Rocha", "David Nunes"])) == "press like.1")
        #expect(found("Curte o post do David", feed(["Davi Rocha", "Davi Nunes"])) == "which 2")
        #expect(found("Like Victor's post", feed(["Vitor Rocha", "Vitor Nunes"], english: true)) == "which 2")
    }

    @Test func whatThePostSaysIsNotItsAuthor() {
        #expect(found("Curte o post do David", feed(["Olga Nunes", "Caio Prado"], words: ["Obrigada Davi pela ajuda"])) == "model")
        #expect(found("Curte o post que fala do David", feed(["Davi Rocha", "Caio Prado"])) == "model")
        // Nothing says who wrote it: the first text may be the name, or the post.
        func loose(_ first: String) -> AccessibilitySnapshot {
            PostScreens.screen("Mural", [first, "Olga Nunes"].enumerated().map { index, text in
                PostScreens.group("item.\(index)", Rect(x: 400, y: 120 + Double(index) * 200, width: 600, height: 180), subrole: "AXDocumentArticle", [
                    PostScreens.text("first.\(index)", text, at: 420, 130 + Double(index) * 200), PostScreens.button("like.\(index)", "Curtir", at: 420, 260 + Double(index) * 200),
                ])
            })
        }
        #expect(found("Curte o post do David", loose("Davi Rocha")) == "press like.0")
        #expect(found("Curte o post do David", loose("Obrigada Davi pela ajuda")) == "model")
    }

    @Test func askingWhichIsNotAlreadyDoneInTheLog() throws {
        final class Lines: @unchecked Sendable { var all: [String] = [] }
        func line(_ said: String, _ screen: AccessibilitySnapshot) throws -> String {
            let lines = Lines()
            var router = TurnRouterEngine()
            router.onScreenIntent = { lines.all.append($0.logLine) }
            _ = router.itemDecision(try #require(ItemRequest.read(said)), snapshot: screen, context: RouterSessionContext(sessionOpen: true),
                                    metrics: RoutingMetrics(), started: ContinuousClock().now)
            return try #require(lines.all.first)
        }
        #expect(try line("Curte o post do David", feed(["Davi Rocha", "Davi Nunes"])).hasPrefix("screen intent kind=item.like outcome=which candidates=2 "))
        var liked = PostScreens.posts
        liked[1].liked = true
        #expect(try line("Curte o post do Davi", PostScreens.feed(liked)).hasPrefix("screen intent kind=item.like outcome=alreadyDone candidates=0 "))
    }
}
