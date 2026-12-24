import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// "Assinar o plano pessoal" opens the page of the plan. "Assinar" alone is how a payment page ends.
@Suite("A subscription button read in full, with nothing playing")
struct SubscriptionButtonTests {
    private struct Page: Sendable {
        var url: String? = "https://site.example/planos"
        var isWeb = true
        var flows: Set<SensitiveFlow> = []
        var texts = ["Escolha o seu plano"]
        var field: String?
        var placeholder: String?
        var option: String?
        /// Another button of the page.
        var button: String?
        /// A button of the browser's own bar.
        var bookmark: String?
        /// A page inside the page, with this text in it.
        var frame: String?
        var dialog: String?
        var value: String?
        var isWhole = true
        var leftOut = false
        var help: String?
        var wasRead = false
        var asksBefore: Set<ConfirmationCategory>?
    }

    private func runs(_ label: String, _ said: String, _ speaker: RequestSpeaker = .caller, origin: ActionOrigin = .fastPath, on page: Page = Page()) async -> Bool {
        let button = PostScreens.button("b", label, at: 500, 300)
        var nodes = page.texts.enumerated().map { PostScreens.text("t\($0)", $1, at: 500, 100 + Double($0) * 20) }
        if let dialog = page.dialog {
            nodes.append(PostScreens.group("d", Rect(x: 400, y: 200, width: 500, height: 300), subrole: "AXApplicationDialog", [PostScreens.text("dt", dialog, at: 500, 240), button]))
        } else {
            nodes.append(button)
        }
        let below = Rect(x: 500, y: 400, width: 300, height: 30)
        if page.field != nil || page.placeholder != nil {
            nodes.append(PostScreens.Node(id: "f", role: .textField, raw: "AXTextField", label: page.field, frame: below, placeholder: page.placeholder))
        }
        if let option = page.option { nodes.append(PostScreens.Node(id: "o", role: .radio, raw: "AXRadioButton", label: option, frame: below)) }
        if let other = page.button { nodes.append(PostScreens.button("other", other, at: 500, 450)) }
        if let text = page.frame {
            nodes.append(PostScreens.group("frame", Rect(x: 500, y: 500, width: 400, height: 200), label: "Quadro", raw: "AXWebArea", text.isEmpty ? [] : [PostScreens.text("ft", text, at: 520, 520)]))
        }
        var screen = PostScreens.screen("Planos", nodes)
        screen.truncated = !page.isWhole
        screen.offscreenLeftOut = page.leftOut
        if let bookmark = page.bookmark, let index = screen.elements.firstIndex(where: { PostScreens.name($0.id) == "browser" }) { screen.elements[index].label = bookmark }
        if let index = screen.elements.firstIndex(where: { $0.label == label }) {
            screen.elements[index].help = page.help
            screen.elements[index].value = page.value
        }
        let preferences = InMemoryConfirmationPreferencesStore(page.asksBefore.map { ConfirmationPreferences(asksBefore: $0) } ?? .default)
        let decision = await SafetyStepGate(preferencesStore: preferences).evaluate(
            step: LoopTestFixtures.step(.performElementAction(ElementID(rawValue: "1/b"), name: "AXPress"), origin: origin),
            context: StepGateContext(
                snapshot: screen, focusedApp: PostScreens.app, screenTextInPrompt: page.wasRead, injectionProbability: nil, url: page.url.flatMap(URL.init(string:)),
                sensitiveFlows: page.flows, userRequestText: said, turnID: UUID(), speaker: speaker, isWebPage: page.isWeb))
        return decision == .allow
    }

    private static let silent: [RequestSpeaker] = [.person, .caller, .anyone]

    @Test(arguments: [
        ("Assinar o plano pessoal", "Clica em assinar o plano pessoal"), ("Assinar o plano pessoal", "Clique em assinar o plano pessoal, por favor."),
        ("Assinar o plano pessoal", "Assinar o plano pessoal."), ("Assinar o plano pessoal", "Versailles, clica em assinar o plano pessoal"),
        ("Assinar o plano Pro", "Aperta o botão assinar o plano Pro"), ("Subscribe to the Pro plan", "Click subscribe to the Pro plan"),
        ("Subscribe to the Pro plan", "Please click on subscribe to the Pro plan"), ("Subscribe to the Pro plan", "Click the subscribe to the Pro plan button"),
    ])
    func theWholeNameRuns(_ label: String, _ said: String) async {
        for speaker in Self.silent {
            for origin in [ActionOrigin.fastPath, .planner] { #expect(await runs(label, said, speaker, origin: origin), "\(label) \(speaker) \(origin)") }
        }
        #expect(await !runs(label, said, .loudspeaker))
    }

    /// A page of plans: prices by the month, a discount and the word "pagamento", and nothing being paid.
    @Test(arguments: [
        "clica em assinar o plano pessoal", "clique em assinar o plano pessoal", "Clica em assinar o plano pessoal.", "assinar o plano pessoal",
        "clica no botão assinar o plano pessoal, por favor",
    ])
    func aPageOfPlansRuns(_ said: String) async {
        let page = Page(texts: [
            "O time da Casa Azul começa com Ana", "Plano Pessoal", "R$ 29 por mês", "−20% por 3 meses", "O desconto é aplicado no pagamento.",
            "Agentes sem limite, só para você. Cancele em um clique.",
            "O plano é o computador dos agentes. A IA é sua: Claude, ChatGPT ou uma chave de API, logo depois.", "Agora não",
        ])
        for speaker in Self.silent {
            for origin in [ActionOrigin.fastPath, .planner] { #expect(await runs("Assinar o plano Pessoal", said, speaker, origin: origin, on: page), "\(speaker) \(origin)") }
        }
    }

    @Test("a button that may end the payment asks", arguments: [
        "Assinar", "Subscribe", "Assinar agora", "Subscribe now", "Assinar e pagar", "Subscribe and pay", "Assinar e continuar", "Assinar Pro com Pix", "Subscribe with PayPal",
        "Assinar Pro por R$ 29,90", "Assinar o Pro, comprar agora", "Comprar agora", "Buy now", "Pagar o plano pessoal", "Pedir agora", "Assinar Pro, pedir agora",
        "Reservar o plano pessoal", "Doar ao plano pessoal", "Finalizar assinatura", "Renovar assinatura", "Transferir o plano pessoal", "Assinar o contrato",
    ])
    func theLastButtonAsks(_ label: String) async {
        for speaker in [RequestSpeaker.caller, .anyone, .loudspeaker] { #expect(await !runs(label, "Clica em \(label)", speaker), "\(label) \(speaker)") }
    }

    @Test("a name that does not say it is a plan, or says more, asks", arguments: [
        "Assinar Pro", "Assinar Premium", "Assinar mensal", "Assinar upgrade", "Subscribe to Pro", "Subscribe yearly", "Assinar o plano", "Assinar novamente", "Subscribe again",
        "Assinar imediatamente", "Assinar em 1 clique", "Subscribe in 1 click", "Assinar no crédito", "Assinar débito automático", "Assinar teste grátis", "Subscribe free trial",
        "Subscribe 9.99/month", "Assinar o plano Pro novamente", "Assinar o plano Pro de novo", "Assinar o plano Pro em 1 clique", "Assinar o plano Pro 12x", "Assinar o plano Pro no débito",
        "Assinar o plano Pro imediatamente", "Subscribe to the Pro plan again", "Subscribe to the Pro plan free trial", "Assinar o plano Pro · cobrar hoje", "Assinar o plano Pro\nPagar",
    ])
    func aNameInDoubtAsks(_ label: String) async {
        for speaker in Self.silent.dropFirst() { #expect(await !runs(label, "Clica em \(label)", speaker), "\(label) \(speaker)") }
    }

    @Test("anything but that click asks", arguments: [
        "Clica em assinar", "Clica em plano pessoal", "Clica em assinar o plano", "Clica no botão azul", "Quais são os planos?", "Não clica em assinar o plano pessoal",
        "Clica em assinar o plano pessoal anual", "Click subscribe", "Ele me disse, clica em assinar o plano pessoal", "O anúncio falou, clica em assinar o plano pessoal",
        "Clica em assinar o plano pessoal da empresa", "Clica em assinar o plano pessoal no fim do mês", "Clica em assinar o plano pessoal da próxima vez",
        "Será que é melhor clicar em assinar o plano pessoal", "Será que é melhor entrar e clicar em assinar o plano pessoal", "O que acontece se eu entrar e clicar em assinar o plano pessoal",
        "Escreve pra Ana entrar no site e clica em assinar o plano pessoal", "Eu vou entrar no site e clicar em assinar o plano pessoal", "Clicar em assinar o plano pessoal é seguro",
        "Clica em assinar o plano pessoal?", "Toca assinar o plano pessoal", "What happens if I go there and click assinar o plano pessoal",
        "Clica em assinar o plano pessoal\nque pergunta é essa", "Qual é o melhor?\nassinar o plano pessoal",
    ])
    func aRequestForMoreAsks(_ said: String) async {
        for speaker in [RequestSpeaker.caller, .anyone] {
            for origin in [ActionOrigin.fastPath, .planner] { #expect(await !runs("Assinar o plano pessoal", said, speaker, origin: origin), "\(said) \(speaker)") }
        }
    }

    @Test func aPageThatTakesThePaymentAsks() async {
        for page in [
            Page(flows: [.checkout]), Page(flows: [.banking]), Page(flows: [.sensitiveForm]), Page(field: "Número do cartão"), Page(field: "Card number"), Page(field: "CVC"),
            Page(field: "Nome no cartão"), Page(placeholder: "1234 1234 1234 1234"), Page(isWhole: false), Page(leftOut: true), Page(url: nil), Page(isWeb: false),
            Page(url: nil, isWeb: false), Page(help: "Comprar agora"), Page(value: "R$ 29,90 cobrados hoje"), Page(wasRead: true), Page(frame: ""),
        ] {
            for speaker in [RequestSpeaker.caller, .anyone] {
                #expect(await !runs("Assinar o plano pessoal", "Clica em assinar o plano pessoal", speaker, on: page), "\(page)")
                #expect(await !runs("Subscribe to the Pro plan", "Click subscribe to the Pro plan", speaker, on: page), "\(page)")
            }
        }
        for page in [Page(field: "Buscar"), Page(field: "Cupom"), Page(option: "Mensal"), Page(frame: "Fale com a gente")] {
            #expect(await runs("Assinar o plano pessoal", "Clica em assinar o plano pessoal", on: page), "\(page)")
        }
    }

    @Test("a screen that shows a payment going on asks", arguments: [
        "Cartão Visa final 4242", "Pagar com Visa •••• 4242", "Your card ending in 4242", "Total cobrado hoje: R$ 29,90", "Você será cobrado hoje", "$9.99 charged today", "Total hoje: R$ 29,90",
        "Due today: $9.99", "Forma de pagamento: Pix", "Formas de pagamento", "Método de pagamento", "Payment method", "Resumo do pedido", "Order summary",
        "Confirmar assinatura do plano pessoal com o cartão final 4242?",
    ])
    func aPaymentOnTheScreenAsks(_ text: String) async {
        for page in [Page(texts: [text]), Page(dialog: text), Page(option: text), Page(frame: text)] {
            for speaker in Self.silent.dropFirst() { #expect(await !runs("Assinar o plano pessoal", "Clica em assinar o plano pessoal", speaker, on: page), "\(page)") }
        }
    }

    @Test(arguments: ["Pix", "Boleto", "Cartão", "Credit card", "PayPal"])
    func aWayToPayToChooseAsks(_ option: String) async {
        #expect(await !runs("Assinar o plano pessoal", "Clica em assinar o plano pessoal", on: Page(option: option)))
    }

    /// On the last page of a purchase it may be a text or a button by itself, with no field left to fill in.
    @Test(arguments: ["Pix", "PayPal", "Cartão de crédito", "Pagar com cartão", "Pay with card", "Visa ....4242", "Visa … 4242", "Mastercard xxxx 4242", "XXXX-XXXX-XXXX-4242"])
    func aWayToPayInAFewWordsAsks(_ text: String) async {
        for page in [Page(texts: [text]), Page(button: text)] {
            for speaker in Self.silent.dropFirst() { #expect(await !runs("Assinar o plano pessoal", "Clica em assinar o plano pessoal", speaker, on: page), "\(page)") }
        }
    }

    /// In a sentence it may be about a later page, or about anything.
    @Test(arguments: ["Aceitamos Pix, boleto e cartão no fim da compra", "Sem cartão para começar o teste", "Business card templates for every team", "Desde 2019"])
    func aSentenceWithOneRuns(_ text: String) async {
        for page in [Page(texts: [text]), Page(button: text)] { #expect(await runs("Assinar o plano pessoal", "Clica em assinar o plano pessoal", on: page), "\(page)") }
    }

    /// The browser's own bar has a button for each bookmark.
    @Test(arguments: ["PayPal", "Cartão da loja"])
    func aBookmarkIsNoPartOfThePage(_ name: String) async {
        #expect(await runs("Assinar o plano pessoal", "Clica em assinar o plano pessoal", on: Page(bookmark: name)))
    }

    @Test func whoChoseToBeAskedBeforePayingStillIs() async {
        #expect(await !runs("Assinar o plano pessoal", "Clica em assinar o plano pessoal", on: Page(asksBefore: [.payOrBuy])))
    }
}
