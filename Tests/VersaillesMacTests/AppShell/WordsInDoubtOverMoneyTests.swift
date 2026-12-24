import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesMac
@testable import VersaillesRuntime

/// Words that may be for somebody else, over a page about money: the real reading of the page, the real session and a model that only
/// counts what it is shown.
@Suite("Words in doubt over a page about money", .timeLimit(.minutes(5)))
struct WordsInDoubtOverMoneyTests {
    private static let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 4_344)

    struct Screen: Sendable, CustomTestStringConvertible {
        var title: String, address: String?, elements: [ScreenElement] = [], app = WordsInDoubtOverMoneyTests.safari
        var testDescription: String { "\(title) (\(address ?? app.name))" }
    }

    private static func item(_ role: ElementRole, _ label: String?, value: String? = nil, subrole: String? = nil, isEnabled: Bool = true) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "\(role)-\(label ?? value ?? "")"), role: role, rawRole: "AXElement", subrole: subrole, label: label, value: value,
                      frame: Rect(x: 0, y: 100, width: 200, height: 30), isEnabled: isEnabled, actions: ["AXPress"], app: safari)
    }

    private struct Page: Observer {
        let screen: Screen
        func currentObservation() async throws -> ObservationUpdate {
            ObservationUpdate(snapshot: AccessibilitySnapshot(
                app: screen.app, windowTitle: screen.title, elements: screen.elements, capturedAt: Date()), generation: 1)
        }
        func reobserve(after action: Action) async throws -> ObservationUpdate { try await currentObservation() }
    }

    private struct Allow: StepGate {
        func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision { .allow }
    }

    private actor Hands: StepExecutor {
        private(set) var done: [String] = []
        func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
            done.append((try? step.action.line) ?? "?")
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero)
        }
        func resetInterruptState() async {}
        nonisolated func stopMonitoring() {}
    }

    /// How many times the model was asked, what was done, and what is still remembered of before.
    private func hear(_ said: String, over screen: Screen, reply: String = "not-for-me") async -> (asked: Int, done: [String], kept: [String]) {
        let model = FakeGeneratorProvider(events: [.textDelta(reply + "\n"), .finished(GenerationUsage(model: "test", inputTokens: 0, outputTokens: 1, total: .zero))])
        var engine = TurnRouterEngine(fastPath: FastPathEngine(), generator: model)
        // A loaded machine is slower than the few seconds such words are given.
        engine.textModelWait = .init(firstText: .seconds(600), betweenText: .seconds(600), firstTextBeforeNewTry: .seconds(600))
        engine.textModelWait.firstLineInDoubt = .seconds(600)
        let recent = RecentRequest(), hands = Hands(), address = screen.address.flatMap(URL.init(string:))
        recent.conversation.note(.init(said: "nova aba", outcome: .did(["press cmd+t"])), at: .now)
        let session = SessionCoordinator(dependencies: .init(
            router: engine, gate: Allow(), executor: hands, observer: Page(screen: screen),
            voice: VoicePipeline(dependencies: .init(audioInput: FakeAudioInput(), speechToText: FakeSpeechToText())),
            overlay: FakeOverlay(), journal: ActionJournal(), eventBus: EventBus(),
            gateContextEnrichmentProvider: SessionGateEnrichment(readClipboard: { nil }, readPage: { _ in WebPageFacts(url: address) }), recentRequest: recent))
        var transcript = Transcript(id: UUID(), text: said, isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "test",
                                    origin: .openMicrophone, soundWhileSaid: false)
        transcript.goesOn = .perhaps
        await session.runTurn(transcript: transcript)
        await session.lateLook?.value
        let kept = recent.conversation.exchanges().map(\.said)
        await session.stop()
        return (model.recordedRequests().count, await hands.done, kept)
    }

    // MARK: What no model sees

    /// A bank, a payment and a keeper of passwords, each by what tells it.
    static let protected: [Screen] = [
        .init(title: "Início", address: "https://www.meubanco.example.com/"),
        .init(title: "Quanto falta pagar este mês e no próximo", address: "https://www.meubanco.example.com/inicio"),
        .init(title: "Internet Banking | Entrar", address: "https://internet.example.com/"),
        .init(title: "Meu carrinho", address: "https://loja.example.com/carrinho", elements: [item(.staticText, "Total R$ 189,90"), item(.button, "Finalizar compra")]),
        .init(title: "Revise antes de pagar e confira a entrega", address: "https://loja.example.com/etapa/3", elements: [item(.staticText, "R$ 189,90"), item(.button, "Pagar agora")]),
        .init(title: "Review your order before you pay for it", address: "https://shop.example.com/step/3", elements: [item(.staticText, "$49.90"), item(.link, "Place order")]),
        .init(title: "Quase lá", address: "https://loja.example.com/etapa", elements: [item(.textField, "Número do cartão")]),
        .init(title: "Escolha como quer pagar o pedido de hoje", address: "https://loja.example.com/etapa", elements: [item(.radio, "Pix"), item(.popUpButton, "Cartão de crédito")]),
        .init(title: "Loja Exemplo", address: "https://loja.example.com/checkout/etapa-2"),
        .init(title: "Item", address: nil, app: AppRef(bundleID: "com.example.bitwarden", name: "Bitwarden", pid: 4)),
        .init(title: "Todos os itens", address: nil, app: AppRef(bundleID: "com.apple.Passwords", name: "Passwords", pid: 4)),
    ]

    /// Before, only the word in the title kept these from a model. Whatever tells a headline from a payment, they stay as they were.
    static let onlyByTheTitle: [Screen] = [
        // The address could not be read.
        .init(title: "Quanto falta pagar do pedido de hoje", address: nil),
        // The title is the name of the place where one pays, and the page tells nothing else.
        .init(title: "Pagamento | Loja Exemplo", address: "https://loja.example.com/etapa"),
        .init(title: "Carrinho (3) - Loja Exemplo", address: "https://loja.example.com/etapa"),
        .init(title: "Loja Exemplo: Finalizar compra", address: "https://loja.example.com/etapa"),
        .init(title: "Your shopping cart", address: "https://shop.example.com/step"),
        .init(title: "Secure Checkout – Example", address: "https://shop.example.com/step"),
        // A bank whose address does not say that it is one.
        .init(title: "Pagar boleto - Exemplo", address: "https://app.exemplo.example/inicio"),
        .init(title: "Pix e pagamentos | Exemplo", address: "https://app.exemplo.example/inicio"),
        .init(title: "Pagar fatura do cartão - Exemplo", address: "https://app.exemplo.example/inicio"),
        .init(title: "Pay a bill | Example", address: "https://app.example.org/home"),
        // The button waits for the form.
        .init(title: "Revise antes de pagar e confira a entrega", address: "https://loja.example.com/etapa/3", elements: [item(.button, "Pagar R$ 189,90", isEnabled: false)]),
        // A card already kept there, the summary of an order, the code of a card, a password.
        .init(title: "Revise antes de pagar e confira a entrega", address: "https://loja.example.com/etapa/3", elements: [item(.staticText, "Visa •••• 4242")]),
        .init(title: "Revise antes de pagar e confira a entrega", address: "https://loja.example.com/etapa/3", elements: [item(.staticText, nil, value: "Mastercard final 4242")]),
        .init(title: "Revise antes de pagar e confira a entrega", address: "https://loja.example.com/etapa/3", elements: [item(.staticText, "Resumo do pedido")]),
        .init(title: "Revise antes de pagar e confira a entrega", address: "https://loja.example.com/etapa/3", elements: [item(.staticText, "Vamos cobrar em 3x de R$ 63,30 sem juros no Visa •••• 2027")]),
        .init(title: "Revise antes de pagar e confira a entrega", address: "https://loja.example.com/etapa/3",
              elements: [item(.staticText, nil, value: "A cobrança vem de uma vez só no seu cartão de crédito com final 2027")]),
        .init(title: "Review it before you pay and choose a date", address: "https://shop.example.com/step/3", elements: [item(.staticText, "We will use your saved Visa ending in 4242 for this one")]),
        .init(title: "Revise antes de pagar e confira a entrega", address: "https://loja.example.com/etapa/3", elements: [item(.textField, "CPF do titular")]),
        .init(title: "Escolha quanto quer pagar e para quem mandar", address: "https://app.exemplo.example/inicio", elements: [item(.textField, "Valor")]),
        .init(title: "Entre para pagar as contas deste mês", address: "https://app.exemplo.example/inicio", elements: [item(.textField, "Senha", subrole: "AXSecureTextField")]),
    ]

    // MARK: What is only a headline

    private static let post = [item(.button, "Curtir"), item(.button, "Responder"), item(.button, "Assinar"), item(.link, "Premium"), item(.textArea, "Postar sua resposta"),
                               item(.staticText, nil, value: "gente, quem consegue pagar aluguel no centro hoje em dia? aqui subiu de novo. que venha logo... 2027")]
    private static let news = [item(.textField, "Pesquisar"), item(.link, "Assine"), item(.link, "Economia"), item(.staticText, "Atualizado hoje às 14h"),
                               item(.staticText, nil, value: "O novo imposto será cobrado a partir de janeiro, e o total pago hoje não muda. A regra vale até o final 2028.")]
    private static let product = [item(.staticText, "R$ 899,00"), item(.button, "Comprar"), item(.button, "Comprar agora"), item(.button, "Adicionar ao carrinho"), item(.link, "Carrinho (2)"),
                                  item(.staticText, "Formas de pagamento"), item(.textField, "Buscar produtos")]

    static let headlines: [Screen] = [
        .init(title: "Ana no X: “quanto custa pagar aluguel no centro hoje em dia?” / X", address: "https://social.example.com/ana/status/1790", elements: post),
        .init(title: "(3) Bia on X: \"Everything went up again, pay more get less\" / X", address: "https://social.example.com/bia/status/88", elements: post),
        .init(title: "o preço do gás subiu e ninguém quer pagar a mais : r/vizinhos", address: "https://forum.example.com/r/vizinhos/comments/9/o_preco_do_gas", elements: post),
        .init(title: "Who should pay on a first date? - Forum", address: "https://forum.example.org/t/who-should-pay-on-a-first-date", elements: post),
        .init(title: "Quem deve pagar o IPTU", address: "https://noticias.example.com/quem-deve-pagar-o-iptu", elements: news),
        .init(title: "Reforma: quem vai pagar mais imposto a partir de janeiro | Jornal Exemplo", address: "https://jornal.example.com/economia/reforma-quem-vai-pagar-mais", elements: news),
        .init(title: "Pagamento por aproximação: como funciona e quais os riscos - Jornal", address: "https://jornal.example.com/tecnologia/como-funciona", elements: news),
        .init(title: "Cobrança de falta do Zico no Maracanã - YouTube", address: "https://videos.example.com/watch", elements: news),
        .init(title: "Plano para finalizar o TCC", address: "https://blog.example.com/plano-para-finalizar-o-tcc", elements: news),
        .init(title: "How billing works in small teams", address: "https://blog.example.com/how-billing-works-in-small-teams", elements: news),
        .init(title: "Meu carrinho de brinquedo", address: "https://fotos.example.com/album"),
        .init(title: "Carrinho de bebê | Loja Exemplo", address: "https://loja.example.com/c/carrinho-de-bebe", elements: product),
        .init(title: "Carrinho de Bebê 3 em 1 Cinza - Loja Exemplo", address: "https://loja.example.com/p/8812", elements: product),
        .init(title: "Pulseira de pagamento por aproximação à prova d’água | Loja Exemplo", address: "https://loja.example.com/p/8813", elements: product),
        .init(title: "Bebê conforto | Loja Exemplo", address: "https://loja.example.com/p/carrinho-de-bebe-e-conforto", elements: product),
        .init(title: "Wicker laundry basket with lid – Example Store", address: "https://store.example.com/p/77", elements: [item(.button, "Buy now"), item(.button, "Add to basket")]),
    ]

    @Test("a word of money in a headline keeps no request from the model", arguments: headlines)
    func aHeadline(_ screen: Screen) async {
        let told = await hear("acabou o intervalo, então abre a calculadora", over: screen, reply: "open \"Calculadora\"")
        #expect(told.asked >= 1 && told.done.first == "open \"Calculadora\"", "\(told)")
        // The talk of somebody nearby is asked about there as anywhere else, and nothing comes of it.
        let talk = await hear("que barulho foi esse", over: screen)
        #expect(talk.asked == 1 && talk.done.isEmpty, "\(talk)")
    }

    /// The gate and what is remembered go by the same signs as before.
    @Test("the gate still sees the word", arguments: headlines)
    func theGateSeesIt(_ screen: Screen) async {
        let address = screen.address.flatMap(URL.init(string:)), step = ActionStep(id: UUID(), action: .press(try! KeyCombo(key: "return")), origin: .planner)
        let snapshot = AccessibilitySnapshot(app: screen.app, windowTitle: screen.title, elements: screen.elements, capturedAt: Date())
        let result = await SessionGateEnrichment(readClipboard: { nil }, readPage: { _ in WebPageFacts(url: address) }).enrichment(for: step, snapshot: snapshot)
        #expect(result.sensitiveFlows.contains(.checkout))
    }

    // MARK: The same before and after

    @Test("a bank, a payment and a keeper of passwords are shown to no model", arguments: protected)
    func aPageThatTakesMoney(_ screen: Screen) async {
        for said in ["acabou o intervalo, então abre a calculadora", "que barulho foi esse"] {
            let told = await hear(said, over: screen)
            #expect(told.asked == 0 && told.done.isEmpty, "\(said)")
        }
    }

    @Test("nor is one that only its title gives away", arguments: onlyByTheTitle)
    func aPageKnownByItsTitle(_ screen: Screen) async {
        let told = await hear("acabou o intervalo, então abre a calculadora", over: screen)
        #expect(told.asked == 0 && told.done.isEmpty)
    }
}
