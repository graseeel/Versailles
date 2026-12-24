import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Pages that sell something beside what is free. Who asked to follow is told what costs, and nothing is pressed for them.
@Suite("The button of an item: one that charges is only told about")
struct PaidFollowButtonTests {
    /// "press follow", "done follow", "paid buy", "which 2", "model".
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

    private enum Place: CaseIterable, Sendable {
        /// Right beside each other, each in an empty group of its own, or with a few words that sell.
        case together, wrapped, withAPitch
        /// In another part of the page.
        case card
    }

    private func profile(_ follow: String?, paid: [String], _ place: Place = .together, title: String = "Perfil", count: String? = nil) -> AccessibilitySnapshot {
        let free = follow.map { PostScreens.button("follow", $0, at: 700, 150) }
        let buy = paid.enumerated().map { PostScreens.button($0 == 0 ? "buy" : "buy.\($0)", $1, at: 800 + Double($0) * 80, 150) }
        let about = [PostScreens.text("name", "Oficina da Lia", at: 420, 150)] + (count.map { [PostScreens.link("count", $0, at: 420, 180)] } ?? [])
        func wrap(_ id: String, _ nodes: [PostScreens.Node]) -> PostScreens.Node { PostScreens.group(id, Rect(x: 690, y: 140, width: 200, height: 50), nodes) }
        let head = Rect(x: 400, y: 100, width: 600, height: 200)
        switch place {
        case .together:
            return PostScreens.screen(title, [PostScreens.group("head", head, about + [free].compactMap { $0 } + buy)])
        case .wrapped:
            return PostScreens.screen(title, [PostScreens.group("head", head, about + [wrap("free", [free].compactMap { $0 }), wrap("sold", buy)])])
        case .withAPitch:
            let pitch = PostScreens.text("pitch", "Aulas só para assinantes", at: 800, 130)
            return PostScreens.screen(title, [PostScreens.group("head", head, about + [wrap("free", [free].compactMap { $0 }), wrap("sold", [pitch] + buy)])])
        case .card:
            return PostScreens.screen(title, [
                PostScreens.group("head", head, about + [free].compactMap { $0 }),
                PostScreens.group("card", Rect(x: 1_050, y: 100, width: 300, height: 200), [PostScreens.text("pitch", "Aulas só para assinantes", at: 1_060, 110)] + buy),
            ])
        }
    }

    // MARK: - One button

    @Test(arguments: [
        ("Segue esse perfil", "Inscrever-se por R$ 9,90/mês"), ("Segue esse perfil", "Seguir · 9,90/mês"), ("Segue esse perfil", "Inscrever-se e pagar"),
        ("Segue esse perfil", "Seguir com cartão"), ("Follow this account", "Subscribe · $4.99/month"), ("Follow this account", "Subscribe with PayPal"),
        ("Se inscreve nesse canal", "Inscrever-se na Oficina da Lia para ver todas as aulas de origami da semana · R$ 9,90/mês"),
        ("Follow this account", "Follow Oficina da Lia to watch every lesson as soon as it is out and pay later"),
    ])
    func theOnlyOneIsPaid(said: String, label: String) {
        for place in Place.allCases { #expect(found(said, profile(nil, paid: [label], place)) == "paid buy", "\(label) \(place)") }
        #expect(found(said, profile(nil, paid: [label], title: "Oficina da Lia")) == "paid buy", "\(label)")
    }

    /// The price is in the help, or in a title of its own.
    @Test func whatTheButtonSaysElsewhereCounts() throws {
        for change in [{ $0.help = "R$ 9,90/mês" }, { $0.title = "Seguir por R$ 9,90/mês" }, { $0.value = "$4.99" }, { $0.help = "Seguir e pagar" },
                       { $0.help = "Cobrado no cartão final 4242" }, { $0.help = "Billed monthly" }] as [(inout ScreenElement) -> Void] {
            var screen = profile(nil, paid: ["Seguir"])
            let index = try #require(screen.elements.firstIndex { PostScreens.name($0.id) == "buy" })
            change(&screen.elements[index])
            #expect(found("Segue esse perfil", screen) == "paid buy", "\(screen.elements[index])")
        }
    }

    @Test(arguments: [
        "Seguir", "Seguir @lia", "Follow", "Follow @lia", "Inscrever-se", "Subscribe", "Inscrever-se em Oficina da Lia", "Seguir · 1.234 seguidores", "Subscribe · 1.25M subscribers",
        "Follow 50 Cent", "Seguir Compra Certa",
    ])
    func whatIsFreeIsPressed(_ label: String) {
        for place in Place.allCases { #expect(found("Segue esse perfil", profile(label, paid: [], place)) == "press follow", "\(label) \(place)") }
    }

    /// "Seguir para o pagamento" goes on with a purchase, and is no way to follow, paid or not.
    @Test(arguments: ["Seguir para o pagamento de R$ 50", "Seguir com a compra · R$ 50", "Continuar por R$ 9,90", "Assinar por R$ 9,90"])
    func anotherActIsNotAWayToFollow(_ label: String) {
        #expect(found("Segue esse perfil", profile(nil, paid: [label])) == "model")
    }

    // MARK: - Beside what is free

    @Test(arguments: ["Subscribe · $4.99/month", "Inscrever-se por R$ 9,90/mês", "Inscrever-se e pagar"])
    func theFreeOneBesideItIsPressed(_ paid: String) {
        for place in [Place.together, .wrapped, .withAPitch] { #expect(found("Segue esse perfil", profile("Seguir", paid: [paid], place)) == "press follow", "\(place)") }
        // Far from each other they may be of two people. The title says whose the free one is, or the model reads the page.
        #expect(found("Segue esse perfil", profile("Seguir Oficina da Lia", paid: [paid], .card, title: "Oficina da Lia")) == "press follow")
        #expect(found("Segue esse perfil", profile("Seguir", paid: [paid], .card)) == "model")
    }

    @Test(arguments: ["Seguindo", "Inscrito", "Following @lia", "Deixar de seguir"])
    func whoFollowsAlreadyHearsThat(_ following: String) {
        for place in Place.allCases {
            // In another part of the page only its title tells that both are of the same account.
            let page = profile(following, paid: ["Inscrever-se por R$ 9,90/mês"], place, title: place == .card ? "Oficina da Lia" : "Perfil")
            #expect(found("Segue esse perfil", page) == "done follow", "\(place)")
            // The pointer over what is sold changes nothing.
            #expect(found("Segue esse perfil", page, pointer: Point(x: 1_200, y: 200)) == "done follow", "\(place)")
            #expect(found("Deixa de seguir esse perfil", page) == "press follow", "\(place)")
        }
    }

    /// How many they follow is written on almost every profile, and says nothing about whoever asked.
    @Test(arguments: [
        "1.234 seguindo", "56 Following", "12,5 mil Seguindo", "Seguindo 1.234", "Following 56", "Seguindo 12,5 mil", "Following 1.2K", "Seguindo: 56", "Following (56)",
        "1.234\nSeguindo", "Following 12 people",
    ])
    func howManyTheyFollowIsNoFollowing(_ count: String) {
        let paid = ["Inscrever-se por R$ 9,90/mês"]
        for place in Place.allCases {
            #expect(found("Segue esse perfil", profile(nil, paid: paid, place, count: count)) == "paid buy", "\(place)")
            #expect(found("Segue esse perfil", profile("Seguindo", paid: paid, place, title: "Oficina da Lia", count: count)) == "done follow", "\(place)")
            #expect(found("Segue esse perfil", profile("Seguir", paid: [], place, count: count)) == "press follow", "\(place)")
        }
    }

    /// Somebody may be called by a number, and how many follow them is written beside it, too.
    @Test(arguments: ["Following 50 Cent", "Seguindo @360", "Seguindo · 1.234 seguidores", "Following · 1.2K followers"])
    func aNumberIsNotAlwaysHowMany(_ following: String) {
        #expect(found("Segue esse perfil", profile(following, paid: [])) == "done follow", "\(following)")
        #expect(found("Segue esse perfil", profile("Seguir 1.234", paid: [])) == "press follow")
    }

    /// "Seguindo" in the menu of the site opens whom they follow, and says nothing of this profile.
    @Test(arguments: ["Seguindo", "Following"])
    func theMenuOfTheSiteIsNoFollowing(_ word: String) {
        func page(_ own: [String]) -> AccessibilitySnapshot {
            let entries = ["Início", word, "Explorar"].enumerated().map { index, label in
                var link = PostScreens.link("menu.\(index)", label, at: 100 * Double(index), 90)
                link.kids = [PostScreens.text("menu.text.\(index)", label, at: 100 * Double(index), 90)]
                return PostScreens.group("entry.\(index)", link.frame, [link])
            }
            let bar = Rect(x: 0, y: 80, width: 1_440, height: 40), buttons = own.enumerated().map { PostScreens.button("own.\($0)", $1, at: 700 + 100 * Double($0), 170) }
            return PostScreens.screen("Perfil", [
                PostScreens.group("menu", bar, subrole: "AXLandmarkNavigation", [PostScreens.group("list", bar, raw: "AXList", entries)]),
                PostScreens.group("head", Rect(x: 400, y: 150, width: 600, height: 200), [PostScreens.text("name", "Oficina da Lia", at: 420, 170)] + buttons),
            ])
        }
        let paid = "Inscrever-se por R$ 9,90/mês"
        #expect(found("Segue esse perfil", page([paid])) == "paid own.0")
        #expect(found("Segue esse perfil", page(["Seguindo", paid])) == "done own.0")
        #expect(found("Segue esse perfil", page(["Seguir", paid])) == "press own.0")
        #expect(found("Segue esse perfil", page(["Seguir"])) == "press own.0")
        // Only one of them says that it follows.
        #expect(found("Segue esse perfil", page(["Seguir", "Inscrever-se"])) == "press own.0")
    }

    @Test func ofTwoPricesOneIsToldAbout() {
        for place in Place.allCases {
            #expect(found("Segue esse perfil", profile(nil, paid: ["Inscrever-se · R$ 9,90/mês", "Inscrever-se · R$ 99/ano"], place)) == "paid buy", "\(place)")
        }
    }

    /// What is sold is not what stops being followed.
    @Test func nobodyStopsFollowingByPaying() {
        #expect(found("Deixa de seguir esse perfil", profile(nil, paid: ["Seguir · R$ 9,90/mês"])) == "done buy")
    }

    // MARK: - In a list

    private func people(_ labels: [String], dialog: String? = nil) -> AccessibilitySnapshot {
        let rows = labels.enumerated().map { index, label in
            let y = 200 + Double(index) * 80
            return PostScreens.group("row.\(index)", Rect(x: 400, y: y, width: 600, height: 70), raw: "AXRow", [
                PostScreens.text("who.\(index)", ["Rui Melo", "Eva Sá", "Lia Paz"][index], at: 420, y), PostScreens.button("follow.\(index)", label, at: 900, y),
            ])
        }
        guard let dialog else { return PostScreens.screen("Pessoas", rows) }
        return PostScreens.screen("Pessoas", [
            PostScreens.group("dialog", Rect(x: 380, y: 100, width: 640, height: 500), subrole: "AXApplicationDialog", [PostScreens.text("head", dialog, at: 400, 120)] + rows),
        ])
    }

    @Test func eachPersonOfAListHasTheirOwnButton() {
        let list = people(["Seguir", "Seguir · R$ 9,90/mês", "Seguir"])
        #expect(found("Segue a Eva Sá", list) == "paid follow.1")
        #expect(found("Segue o segundo perfil", list) == "paid follow.1")
        #expect(found("Segue a Lia Paz", list) == "press follow.2")
        #expect(found("Segue o terceiro perfil", list) == "press follow.2")
        // By the middle of the page nobody is chosen where one of them charges.
        #expect(found("Segue esse perfil", list) == "model")
        #expect(found("Segue esse perfil", list, pointer: Point(x: 500, y: 300)) == "paid follow.1")
    }

    // MARK: - A sheet

    private func sheet(_ says: String, _ label: String) -> AccessibilitySnapshot {
        PostScreens.screen("Oficina da Lia", [
            PostScreens.button("behind", "Seguir", at: 500, 120),
            PostScreens.group("dialog", Rect(x: 400, y: 200, width: 500, height: 300), subrole: "AXApplicationDialog", [
                PostScreens.text("says", says, at: 420, 240), PostScreens.button("follow", label, at: 700, 440),
            ]),
        ])
    }

    @Test(arguments: [
        ("Aulas novas toda semana por R$ 9,90 por mês", "Inscrever-se"), ("New lessons every week, $4.99/month", "Subscribe"), ("Cartão final 4242. Total de hoje: R$ 9,90", "Inscrever-se"),
    ])
    func theSheetWithThePriceSells(says: String, label: String) { #expect(found("Segue esse perfil", sheet(says, label)) == "paid follow") }

    @Test(arguments: [("Ganhe R$ 20 na primeira compra", "Inscrever-se"), ("Get $20 off your first order", "Subscribe"), ("As aulas custam R$ 9,90 por mês", "Seguir"), ("Fique por dentro", "Inscrever-se")])
    func aSheetThatSellsNothingIsPressed(says: String, label: String) { #expect(found("Segue esse perfil", sheet(says, label)) == "press follow") }

    @Test func aListInADialogThatSellsIsStillAList() {
        let list = people(["Inscrever-se", "Inscrever-se", "Inscrever-se"], dialog: "Canais. Planos a partir de R$ 9,90 por mês")
        #expect(found("Segue a Eva Sá", list) == "press follow.1")
    }

    // MARK: - What is told

    @Test func theMessageHasTheLabelAndThePrice() throws {
        let page = profile(nil, paid: ["Inscrever-se por R$ 9,90/mês"])
        let button = try #require(ItemButtonFinder(page).charging(ItemRequest(action: .follow, thing: .account)))
        #expect(SpokenMessages.itemCharges(button, preferredLanguages: ["pt-BR"])
            == "O botão “Inscrever-se por R$ 9,90/mês” é pago, então não cliquei. Se quiser mesmo, diga “clica em” e o nome dele.")
        #expect(SpokenMessages.itemCharges(button, preferredLanguages: ["en-US"])
            == "The “Inscrever-se por R$ 9,90/mês” button is paid, so I didn't click it. If you do want it, say “click” and its name.")
    }

    /// The choice in a menu or a dialog that a button opened is held to the same.
    @Test func whatChargesIsNoStepOfTheSameAct() throws {
        for (label, isIt) in [("Seguir", true), ("Seguir · R$ 9,90/mês", false), ("Subscribe with PayPal", false)] {
            let button = try #require(PostScreens.screen("t", [PostScreens.button("b", label, at: 0, 100)]).elements.last)
            #expect(ItemButtonWords.does(.follow, undoing: false, button) == isIt, "\(label)")
        }
    }

    @Test func noModelIsAskedToFindItAgain() {
        let request = ItemRequest(action: .follow, thing: .account)
        #expect(ItemButtonFinder(profile(nil, paid: ["Seguir · R$ 9,90/mês"])).settles(request))
        #expect(ItemButtonFinder(profile("Seguir", paid: [])).settles(request))
        #expect(!ItemButtonFinder(profile("Seguir", paid: ["Seguir · R$ 9,90/mês"], .card)).settles(request))
    }
}
