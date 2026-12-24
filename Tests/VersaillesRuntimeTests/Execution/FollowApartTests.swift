import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Pages with a button to follow and another one to subscribe, with a list of whom else to follow, or with somebody else's button. "Segue"
/// presses only what follows, and only whoever was meant.
@Suite("The button of an item: to follow is not to subscribe, nor of anybody else")
struct FollowApartTests {
    /// "press follow", "done follow", "paid other", "which 2", "model".
    private func found(_ said: String, _ screen: AccessibilitySnapshot, pointer: Point? = nil) -> String {
        guard let request = ItemRequest.read(said) else { return "not a request" }
        let finder = ItemButtonFinder(screen)
        switch finder.find(request, pointer: pointer) {
        case let .press(item): return "press " + PostScreens.name(item.button.id)
        case let .alreadyDone(item): return "done " + PostScreens.name(item.button.id)
        case let .several(items): return "which \(items.count)"
        case .none: return finder.charging(request, pointer: pointer).map { "paid " + PostScreens.name($0.id) } ?? "model"
        }
    }

    private let head = Rect(x: 400, y: 100, width: 600, height: 200), side = Rect(x: 1_050, y: 100, width: 300, height: 200)

    // MARK: - Beside another button

    private enum Place: CaseIterable, Sendable {
        /// Right beside each other, each in a group with nothing to read, or the other one in a box with a few words.
        case together, wrapped, boxed
        /// All of it in one card.
        case article
    }

    private func profile(_ follow: PostScreens.Node, _ other: String, _ place: Place, title: String = "Perfil") -> AccessibilitySnapshot {
        let name = PostScreens.text("name", "Oficina da Lia", at: 420, 150), pitch = PostScreens.text("pitch", "Aulas só para assinantes", at: 800, 130)
        let second = PostScreens.button("other", other, at: 860, 150)
        func wrap(_ id: String, _ nodes: [PostScreens.Node]) -> PostScreens.Node { PostScreens.group(id, Rect(x: 690, y: 120, width: 300, height: 60), nodes) }
        let all: PostScreens.Node = switch place {
        case .together: PostScreens.group("head", head, [name, follow, second])
        case .wrapped: PostScreens.group("head", head, [name, wrap("free", [follow]), wrap("sold", [second])])
        case .boxed: PostScreens.group("head", head, [name, follow, wrap("sold", [pitch, second])])
        case .article: PostScreens.group("head", head, subrole: "AXDocumentArticle", [name, follow, pitch, second])
        }
        return PostScreens.screen(title, [all])
    }
    private func button(_ label: String) -> PostScreens.Node { PostScreens.button("follow", label, at: 700, 150) }

    @Test(arguments: [
        ("Segue esse perfil", "Seguir", "Inscrever-se"), ("Segue esse perfil", "Seguir @lia", "Subscribe"), ("Segue esse canal", "Seguir", "Assinar"),
        ("Follow this account", "Follow", "Subscribe"), ("Follow this account", "Follow @lia", "Subscribe to @lia"),
    ])
    func onlyTheOneThatFollowsIsPressed(said: String, follow: String, other: String) {
        for place in Place.allCases { #expect(found(said, profile(button(follow), other, place)) == "press follow", "\(other) \(place)") }
    }

    @Test(arguments: [
        ("Segue esse perfil", "Deixa de seguir esse perfil", "Seguindo", "Inscrever-se"), ("Segue esse perfil", "Para de seguir esse perfil", "Seguindo", "Inscrito"),
        ("Follow this account", "Unfollow this account", "Following", "Subscribe"), ("Follow this account", "Stop following this account", "Following @lia", "Subscribed"),
    ])
    func whoFollowsHearsThatAndStopsByTheSameButton(follow: String, stop: String, label: String, other: String) {
        for place in Place.allCases {
            let page = profile(button(label), other, place)
            #expect(found(follow, page) == "done follow", "\(other) \(place)")
            #expect(found(stop, page) == "press follow", "\(other) \(place)")
        }
    }

    /// The subscription is another thing: whoever has it may not follow, and nobody ends it by asking to unfollow.
    @Test(arguments: [("Segue esse perfil", "Deixa de seguir esse perfil", "Seguir", "Inscrito"), ("Follow this account", "Unfollow this account", "Follow", "Subscribed")])
    func whoSubscribedMayNotFollow(follow: String, stop: String, label: String, other: String) {
        for place in Place.allCases {
            let page = profile(button(label), other, place)
            #expect(found(follow, page) == "press follow", "\(place)")
            #expect(found(stop, page) == "done follow", "\(place)")
        }
    }

    /// Some pages have a link where others have a button.
    @Test(arguments: ["Follow", "Follow @lia"])
    func aLinkMayBeTheOneThatFollows(_ label: String) {
        for place in Place.allCases {
            let page = profile(PostScreens.link("follow", label, at: 700, 150), "Subscribe", place, title: "Oficina da Lia (@lia) / Mural")
            #expect(found("Follow this account", page) == "press follow", "\(place)")
        }
    }

    /// In two parts of the page, each with words of its own, they may be of two accounts. The title says which one it is about.
    @Test func farFromEachOtherOnlyTheTitleTells() {
        func page(_ label: String, title: String) -> AccessibilitySnapshot {
            PostScreens.screen(title, [
                PostScreens.group("head", head, [PostScreens.text("name", "Oficina da Lia", at: 420, 150), button(label)]),
                PostScreens.group("card", side, [PostScreens.text("pitch", "Aulas só para assinantes", at: 1_060, 110), PostScreens.button("other", "Subscribe", at: 1_200, 150)]),
            ])
        }
        #expect(found("Segue esse perfil", page("Seguir", title: "Oficina da Lia")) == "press follow")
        #expect(found("Segue esse perfil", page("Seguindo", title: "Oficina da Lia")) == "done follow")
        #expect(found("Segue esse perfil", page("Seguir", title: "Perfil")) == "model")
        #expect(found("Segue esse perfil", page("Seguindo", title: "Perfil")) == "model")
        // Pointed at, it is still not what was asked.
        #expect(found("Segue esse perfil", page("Seguir", title: "Perfil"), pointer: Point(x: 1_200, y: 200)) == "paid other")
    }

    /// Whoever says the verb of the other button wants that one.
    @Test func theOtherVerbStillPressesTheOtherButton() {
        for said in ["Se inscreve nesse canal", "Subscribe to this channel"] { #expect(found(said, profile(button("Seguir"), "Subscribe", .boxed)) == "press other") }
        for said in ["Cancela a inscrição nesse canal", "Unsubscribe from this channel"] { #expect(found(said, profile(button("Seguindo"), "Inscrito", .boxed)) == "press other") }
    }

    /// None of these follows whoever the page is about, and "Inscrever-se" is then how it says that.
    @Test func withNoButtonThatOnlyFollowsTheOtherVerbIsTheWay() {
        let elsewhere = [
            PostScreens.link("else", "Following", at: 500, 860), PostScreens.link("else", "Follow us on the radio", at: 500, 860), PostScreens.button("else", "Seguir no rádio", at: 500, 860),
            PostScreens.Node(id: "else", role: .radio, raw: "AXRadioButton", label: "Seguindo", frame: Rect(x: 500, y: 860, width: 80, height: 30)),
        ]
        for other in elsewhere {
            for label in ["Inscrever-se", "Subscribe"] {
                let page = PostScreens.screen("Perfil", [
                    PostScreens.group("head", head, [PostScreens.text("name", "Oficina da Lia", at: 420, 150), button(label)]),
                    PostScreens.group("foot", Rect(x: 0, y: 860, width: 1_440, height: 30), [PostScreens.text("more", "Mais da oficina", at: 20, 860), other]),
                ])
                #expect(found("Segue esse perfil", page) == "press follow", "\(label) \(other.label ?? "")")
            }
        }
    }

    // MARK: - In a list

    private func people(_ labels: [String]) -> AccessibilitySnapshot {
        PostScreens.screen("Pessoas", labels.enumerated().map { index, label in
            let y = 200 + Double(index) * 80
            return PostScreens.group("row.\(index)", Rect(x: 400, y: y, width: 600, height: 70), raw: "AXRow", [
                PostScreens.text("who.\(index)", ["Rui Melo", "Eva Sá", "Lia Paz"][index], at: 420, y), PostScreens.button("follow.\(index)", label, at: 900, y),
            ])
        })
    }

    @Test func eachPersonKeepsTheirPlaceWhateverTheirButtonSays() {
        let list = people(["Seguir", "Subscribe", "Seguir"])
        for said in ["Segue a Eva Sá", "Follow Eva Sá", "Segue o segundo perfil"] { #expect(found(said, list) == "paid follow.1", "\(said)") }
        for said in ["Segue a Lia Paz", "Segue o terceiro perfil"] { #expect(found(said, list) == "press follow.2", "\(said)") }
        #expect(found("Deixa de seguir a Eva Sá", list) == "done follow.1")
        // A subscription does not tell whether she is followed.
        let subscribed = people(["Seguindo", "Inscrito", "Seguir"])
        for said in ["Segue a Eva Sá", "Deixa de seguir a Eva Sá"] { #expect(found(said, subscribed) == "model", "\(said)") }
        #expect(found("Deixa de seguir o Rui Melo", subscribed) == "press follow.0")
        // The same word for everybody is how that page calls it.
        #expect(found("Segue a Eva Sá", people(["Subscribe", "Subscribe", "Subscribe"])) == "press follow.1")
    }

    @Test func whatOnlyMayBePaidIsToldAsThat() throws {
        func told(_ label: String, in languages: [String]) throws -> String {
            let finder = ItemButtonFinder(people(["Seguir", label, "Seguir"]))
            let button = try #require(finder.charging(ItemRequest(action: .follow, which: .of(["eva", "sa"]), thing: .account)))
            return SpokenMessages.itemCharges(button, isKnown: finder.isPaid(button), preferredLanguages: languages)
        }
        let portuguese = try told("Subscribe", in: ["pt-BR"]), english = try told("Subscribe", in: ["en-US"]), priced = try told("Subscribe · $4.99/month", in: ["pt-BR"])
        #expect(portuguese == "Só achei “Subscribe”, que pode ser pago, então não cliquei. Se quiser mesmo, diga “clica em” e o nome dele.")
        #expect(english == "I only found “Subscribe”, which may be paid, so I didn't click it. If you do want it, say “click” and its name.")
        #expect(priced.hasPrefix("O botão “Subscribe · $4.99/month” é pago"))
    }

    /// The model may choose the other button. Whoever asked to follow asked for no subscription, and is asked before it is pressed.
    @Test(arguments: [("Segue esse perfil", "Inscrever-se"), ("Segue a Ana Luz", "Subscribe"), ("Follow this account", "Subscribe"), ("Segue esse canal", "Assinar")])
    func theModelDoesNotPressTheOtherOneUnasked(said: String, label: String) throws {
        let screen = profile(button("Seguir"), label, .boxed)
        let other = try #require(screen.elements.first { PostScreens.name($0.id) == "other" })
        let target = TargetContext(app: other.app, windowTitle: "Perfil", url: URL(string: "https://site.example/lia"), element: other, isWebPage: true)
        let asked = SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: .performElementAction(other.id, name: "AXPress"), rationale: "", origin: .planner),
            context: SafetyContext(target: target, now: Date(timeIntervalSince1970: 1_700_000_000)), taint: .clean,
            asksBefore: [.deletePermanently, .passwordManagersAndInstallers], requestText: said, speaker: .person)
        #expect(asked.verdict == .confirm, "\(asked)")
    }

    // MARK: - Somebody else's button on the same page

    private enum Layout: CaseIterable, Sendable {
        /// Each account in a group of its own, only one of them, or neither: the page writes one after the other.
        case grouped, ownGrouped, otherGrouped, flat
    }

    /// The page of Lia, who charges, and a suggestion further down, in no list and in no card.
    private func page(_ own: String, suggesting label: String, _ layout: Layout, title: String = "Oficina da Lia") -> AccessibilitySnapshot {
        let mine = [PostScreens.text("name", "Oficina da Lia", at: 420, 150), PostScreens.button("own", own, at: 700, 150)]
        let theirs = [PostScreens.text("who", "Rui Melo", at: 420, 400), PostScreens.button("other", label, at: 700, 400)]
        let first = PostScreens.group("mine", head, mine), second = PostScreens.group("theirs", Rect(x: 400, y: 380, width: 600, height: 60), theirs)
        let nodes: [PostScreens.Node] = switch layout {
        case .grouped: [first, second]
        case .ownGrouped: [first] + theirs
        case .otherGrouped: mine + [second]
        case .flat: mine + theirs
        }
        return PostScreens.screen(title, nodes)
    }

    @Test(arguments: [("Segue esse perfil", "Inscrever-se por R$ 9,90/mês", "Seguindo"), ("Follow this account", "Subscribe · $4.99/month", "Following")])
    func followingSomebodyElseIsNotFollowingThem(said: String, own: String, other: String) {
        for layout in Layout.allCases {
            let answer = found(said, page(own, suggesting: other, layout))
            #expect(answer == "paid own" || answer == "model", "\(layout) \(answer)")
            #expect(found(said, page(own, suggesting: other, layout, title: "Perfil")) != "done other", "\(layout)")
        }
        #expect(found(said, page(own, suggesting: other, .grouped)) == "paid own")
    }

    @Test(arguments: [("Deixa de seguir esse perfil", "Inscrever-se por R$ 9,90/mês", "Seguindo"), ("Unfollow this account", "Subscribe · $4.99/month", "Following")])
    func nobodyElseIsUnfollowed(said: String, own: String, other: String) {
        for layout in Layout.allCases {
            for title in ["Oficina da Lia", "Perfil"] { #expect(!found(said, page(own, suggesting: other, layout, title: title)).hasSuffix("other"), "\(layout) \(title)") }
        }
    }

    @Test(arguments: [("Segue esse perfil", "Inscrever-se por R$ 9,90/mês", "Seguir"), ("Follow this account", "Subscribe · $4.99/month", "Follow")])
    func nobodyElseIsFollowedForBeingFree(said: String, own: String, other: String) {
        for layout in Layout.allCases {
            for title in ["Oficina da Lia", "Perfil"] { #expect(!found(said, page(own, suggesting: other, layout, title: title)).hasSuffix("other"), "\(layout) \(title)") }
        }
    }

    /// The same name in both places is the same account, whatever the page is called.
    @Test func whatTheSameAccountSellsElsewhereChangesNothing() {
        func page(_ card: String) -> AccessibilitySnapshot {
            PostScreens.screen("Perfil", [
                PostScreens.group("head", head, [PostScreens.text("name", "Oficina da Lia", at: 420, 150), button("Seguindo")]),
                PostScreens.group("card", side, [PostScreens.text("pitch", card, at: 1_060, 110), PostScreens.button("other", "Inscrever-se por R$ 9,90/mês", at: 1_200, 150)]),
            ])
        }
        #expect(found("Segue esse perfil", page("Oficina da Lia")) == "done follow")
        #expect(found("Segue esse perfil", page("Rui Melo")) == "model")
    }
}
