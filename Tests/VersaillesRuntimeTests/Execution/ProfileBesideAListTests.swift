import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// The page of somebody, whose button is in no list, with whom else to follow in a list beside it. What was found has to be known again
/// before the press and after it.
@Suite("The button of an item: the page's own, beside a list of others")
struct ProfileBesideAListTests {
    private func found(_ said: String, _ screen: AccessibilitySnapshot) -> String {
        guard let request = ItemRequest.read(said) else { return "not a request" }
        let finder = ItemButtonFinder(screen)
        switch finder.find(request) {
        case let .press(item): return "press " + PostScreens.name(item.button.id)
        case let .alreadyDone(item): return "done " + PostScreens.name(item.button.id)
        case let .several(items): return "which " + items.map { PostScreens.name($0.button.id) }.joined(separator: " ")
        case .none: return finder.charging(request).map { "paid " + PostScreens.name($0.id) } ?? "model"
        }
    }

    private typealias Other = (name: String, label: String)

    /// `others`: who is in the list, and what the button of each says.
    private func profile(
        _ label: String, others: [Other], written name: String = "Ana Luz", title: String = "Ana Luz (@analuz) / Mural",
        with more: [PostScreens.Node] = [], generation: Int = 1
    ) -> AccessibilitySnapshot {
        let head = PostScreens.group("head", Rect(x: 400, y: 100, width: 600, height: 200), [
            PostScreens.text("name", name, at: 420, 150), PostScreens.button("follow", label, at: 900, 150),
        ])
        let list = PostScreens.group("side", Rect(x: 1_050, y: 180, width: 300, height: 300), raw: "AXList", others.enumerated().map { index, person in
            let y = 200 + Double(index) * 80
            return PostScreens.group("other.\(index)", Rect(x: 1_050, y: y, width: 300, height: 70), [
                PostScreens.text("who.\(index)", person.name, at: 1_060, y), PostScreens.button("other.follow.\(index)", person.label, at: 1_280, y),
            ])
        })
        return PostScreens.screen(title, [head] + (others.isEmpty ? [] : [list]) + more, generation: generation)
    }
    private func list(_ names: String..., verb: String) -> [Other] { names.map { (name: $0, label: verb) } }

    // MARK: - By name

    /// Whom the page is about comes first when called by the whole name, whoever else has it.
    @Test(arguments: [("Segue a Ana Luz", "Seguir", "Seguir"), ("Follow Ana Luz", "Follow", "Follow"), ("Segue a Ana Luz", "Seguir @analuz", "Seguir"), ("Segue @analuz", "Seguir @analuz", "Seguir")])
    func whoThePageIsAboutComesBeforeAnotherOneInTheList(said: String, label: String, verb: String) {
        for others in [list("Ana Prado", "Rui Melo", verb: verb), list("Ana Luz Prado", verb: verb), list("Rui Melo", "Ana Luz", verb: verb)] {
            #expect(found(said, profile(label, others: others)) == "press follow", "\(others)")
        }
    }

    @Test func theTitleMayBeWhatSaysTheName() {
        let page = profile("Seguir @analuz", others: list("Ana Luz", "Ana Prado", verb: "Seguir"), written: "Perfil")
        #expect(found("Segue a Ana Luz", page) == "press follow")
        // Nothing on this one says whose the button out of the list is.
        #expect(found("Segue a Ana Luz", profile("Seguir", others: list("Ana Prado", verb: "Seguir"), written: "Perfil", title: "Mural")) == "model")
    }

    /// Part of a name fits both, and nobody is followed on a guess.
    @Test func aNameThatFitsBothIsAskedAbout() {
        #expect(found("Segue a Ana", profile("Seguir", others: list("Ana Prado", verb: "Seguir"))) == "which follow other.follow.0")
        #expect(found("Segue a Ana", profile("Seguir", others: list("Rui Melo", verb: "Seguir"))) == "press follow")
    }

    @Test func whoIsInTheListIsStillFollowedThere() {
        let page = profile("Seguir", others: list("Ana Prado", "Rui Melo", verb: "Seguir"))
        #expect(found("Segue o Rui Melo", page) == "press other.follow.1")
        #expect(found("Follow Ana Prado", page) == "press other.follow.0")
        #expect(found("Segue o segundo perfil", page) == "press other.follow.1")
    }

    @Test(arguments: [("Deixa de seguir a Ana Luz", "Seguindo", "Seguir"), ("Unfollow Ana Luz", "Following", "Follow")])
    func whoThePageIsAboutIsUnfollowedThere(said: String, label: String, verb: String) {
        #expect(found(said, profile(label, others: list("Ana Luz", "Rui Melo", verb: verb))) == "press follow")
        #expect(found(said, profile(verb, others: list("Rui Melo", verb: label))) == "done follow")
    }

    /// Where the others say only "Seguir", a header with "Subscribe" is told about, by its name too.
    @Test func whatOnlySubscribesIsToldAboutThere() {
        let others = list("Rui Melo", "Ana Prado", verb: "Seguir")
        #expect(found("Segue a Ana Luz", profile("Subscribe", others: others)) == "paid follow")
        #expect(found("Segue esse perfil", profile("Subscribe", others: others)) == "model")
    }

    // MARK: - Again

    private func pressed(_ said: String, on screen: AccessibilitySnapshot) throws -> ItemFlow {
        let request = try #require(ItemRequest.read(said))
        let button = try #require(screen.elements.first { PostScreens.name($0.id) == "follow" })
        return try #require(ItemFlow(request, button: button.id, on: screen))
    }

    /// The list is there all along, shows up with the press, or goes away with it.
    @Test(arguments: [
        ("Segue esse perfil", "Seguir @analuz", "Seguindo @analuz", "Seguir"), ("Segue a Ana Luz", "Seguir", "Seguindo", "Seguir"),
        ("Follow this account", "Follow @analuz", "Following @analuz", "Follow"), ("Follow Ana Luz", "Follow", "Following", "Follow"),
        ("Deixa de seguir esse perfil", "Seguindo @analuz", "Seguir @analuz", "Seguir"), ("Unfollow Ana Luz", "Following", "Follow", "Follow"),
    ])
    func itsButtonIsKnownAgain(said: String, before: String, after: String, verb: String) throws {
        let some = list("Ana Prado", "Rui Melo", verb: verb), nobody: [Other] = []
        let lists: [(before: [Other], after: [Other])] = [(some, some), (nobody, some), (some, nobody)]
        for (first, then) in lists {
            let page = profile(before, others: first)
            #expect(found(said, page) == "press follow", "\(first.count)")
            var flow = try pressed(said, on: page)
            #expect(flow.read(profile(before, others: then, generation: 2)) == .wait, "\(first.count) \(then.count)")
            #expect(flow.read(profile(after, others: then, generation: 3)) == .done, "\(first.count) \(then.count)")
        }
    }

    /// The button of somebody in the list says nothing about whom the page is about.
    @Test func anotherButtonThatChangesTellsNothing() throws {
        var flow = try pressed("Segue a Ana Luz", on: profile("Seguir", others: list("Ana Luz", "Rui Melo", verb: "Seguir")))
        let another: [Other] = [("Ana Luz", "Seguindo"), ("Rui Melo", "Seguir")]
        #expect(flow.read(profile("Seguir", others: another, generation: 2)) == .wait)
        #expect(flow.read(profile("Seguindo", others: list("Ana Luz", "Rui Melo", verb: "Seguir"), generation: 3)) == .done)
    }

    /// Stopping often asks first, over the page.
    @Test(arguments: [("Deixa de seguir esse perfil", "Seguindo @analuz", "Seguir @analuz", "Deixar de seguir"), ("Unfollow this account", "Following @analuz", "Follow @analuz", "Unfollow")])
    func theQuestionOfThePageIsAnswered(said: String, before: String, after: String, choice: String) throws {
        let others = list("Ana Prado", "Rui Melo", verb: after.components(separatedBy: " ")[0])
        let dialog = PostScreens.group("dialog", Rect(x: 500, y: 300, width: 400, height: 200), subrole: "AXApplicationDialog", [
            PostScreens.text("asks", "\(choice) Ana Luz?", at: 520, 320), PostScreens.button("stop", choice, at: 520, 440), PostScreens.button("keep", "Cancelar", at: 700, 440),
        ])
        var flow = try pressed(said, on: profile(before, others: others))
        let asking = profile(before, others: others, with: [dialog], generation: 2)
        let stop = try #require(asking.elements.first { PostScreens.name($0.id) == "stop" })
        #expect(flow.read(asking) == .run(ItemFlow.press(stop)))
        #expect(flow.read(profile(after, others: others, generation: 3)) == .done)
    }

    /// The one chosen when asked which is looked for on a new reading.
    @Test func theOneChosenIsFoundOutOfTheList() throws {
        let others = list("Ana Prado", verb: "Seguir"), request = try #require(ItemRequest.read("Segue a Ana"))
        guard case let .several(items) = ItemButtonFinder(profile("Seguir", others: others)).find(request) else {
            Issue.record("nothing to choose from")
            return
        }
        for (name, button) in [("Ana Luz", "follow"), ("Ana Prado", "other.follow.0")] {
            let chosen = try #require(items.first { $0.name == name })
            guard case let .press(item) = ItemButtonFinder(profile("Seguir", others: others, generation: 2)).find(chosen: chosen, for: request) else {
                Issue.record("\(name) is gone")
                return
            }
            #expect(PostScreens.name(item.button.id) == button)
        }
    }

    /// The same of any other button of the page itself: under a video, the list is of comments.
    @Test(arguments: [("Curte esse vídeo", "Curtir", "Descurtir"), ("Like this video", "Like", "Unlike")])
    func theVideoIsKnownAgainAboveItsComments(said: String, before: String, after: String) throws {
        func page(_ label: String, generation: Int) -> AccessibilitySnapshot {
            PostScreens.screen("Como dobrar um origami - Vídeos", [
                PostScreens.group("main", Rect(x: 0, y: 80, width: 960, height: 500), [
                    PostScreens.text("title", "Como dobrar um origami", at: 20, 500), PostScreens.button("follow", label, at: 500, 540),
                ]),
                PostScreens.group("comments", Rect(x: 0, y: 600, width: 960, height: 300), raw: "AXList", (0..<2).map { index in
                    let y = 610 + Double(index) * 80
                    return PostScreens.group("comment.\(index)", Rect(x: 0, y: y, width: 900, height: 70), [
                        PostScreens.text("said.\(index)", ["Muito bom o passo final", "Consegui de primeira"][index], at: 20, y),
                        PostScreens.button("comment.like.\(index)", before, at: 20, y + 30),
                    ])
                }),
            ], generation: generation)
        }
        #expect(found(said, page(before, generation: 1)) == "press follow")
        var flow = try pressed(said, on: page(before, generation: 1))
        #expect(flow.read(page(before, generation: 2)) == .wait)
        #expect(flow.read(page(after, generation: 3)) == .done)
    }
}
