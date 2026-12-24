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
        /// As a browser gives it: the page has its name, and so have its heading and the text in that.
        private var page: [ScreenElement] {
            guard screen.app == WordsInDoubtOverMoneyTests.safari else { return [] }
            let name = screen.title.components(separatedBy: " | ")[0]
            return [("AXWebArea", ElementRole.other, screen.title), ("AXHeading", .other, name), ("AXStaticText", .staticText, name)].map { raw, role, text in
                ScreenElement(id: ElementID(rawValue: raw), role: role, rawRole: raw, title: raw == "AXWebArea" ? text : nil, label: raw == "AXHeading" ? text : nil,
                              value: role == .staticText ? text : nil, frame: Rect(x: 0, y: 0, width: 200, height: 30), actions: ["AXPress"], app: screen.app)
            }
        }
        func currentObservation() async throws -> ObservationUpdate {
            ObservationUpdate(snapshot: AccessibilitySnapshot(
                app: screen.app, windowTitle: screen.title, elements: page + screen.elements, capturedAt: Date()), generation: 1)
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

    private static let app = "https://app.exemplo.example/inicio"
    private static let bank = AppRef(bundleID: "example.wallet.desktop", name: "Carteira", pid: 9)

    private static let notice = item(.staticText, "A partir de janeiro, o atendimento das lojas passa a ser das nove às dezoito horas, e o da central continua igual. Boas festas a todos.")

    /// Longer names of a payment, that say as much as a headline does. What is on the page tells it, and one that tells nothing is no headline.
    static let longerNames: [Screen] = [
        .init(title: "Pagamento da fatura de dezembro | Operadora", address: "https://conta.example.com/faturas/dezembro", elements: [
            item(.staticText, "Vencimento"), item(.staticText, "10/01/2027"), item(.staticText, "Total a pagar R$ 189,90"),
            item(.staticText, "84670000001 7 89900024020 2 70110000000 5 00012345678 9"), item(.button, "Copiar código Pix")]),
        .init(title: "Pagar contas e boletos - Exemplo", address: app, elements: [item(.staticText, "Saldo disponível R$ 4.210,00"), item(.link, "Ajuda")]),
        .init(title: "Pagamento de R$ 250,00 para João Silva", address: app, elements: [item(.button, "Continuar")]),
        .init(title: "Como você quer pagar? | Loja Exemplo", address: "https://loja.example.com/etapa", elements: [item(.button, "Pix"), item(.button, "Cartão de crédito"), item(.button, "Boleto")]),
        .init(title: "Pagamento da sua reserva GRU para LIS | Viagens", address: "https://viagens.example.com/r/88", elements: [item(.button, "Aceitar e pagar")]),
        .init(title: "Pagamento de IPVA e licenciamento 2027", address: "https://servicos.example.com/ipva", elements: [item(.staticText, "Placa ABC1D23"), item(.button, "Consultar")]),
        .init(title: "Pagamento da mensalidade do plano | Academia", address: "https://academia.example.com/plano", elements: [item(.staticText, "Vence em 5 dias")]),
        .init(title: "Pay $49.90 to Example Store", address: "https://wallet.example.com/r/3", elements: [item(.button, "Continue")]),
        .init(title: "Invoice 77 payment for Maria Souza", address: "https://invoices.example.com/77", elements: [item(.staticText, "Due date"), item(.staticText, "Jan 10, 2027")]),
        .init(title: "Usage and billing limits", address: "https://console.example.com/limits", elements: [item(.staticText, "Monthly budget"), item(.button, "Edit")]),
        // What a page of paying explains to whoever pays is no article.
        .init(title: "Pagamento da matrícula do segundo semestre | Escola", address: "https://escola.example.com/m/2", elements: [
            item(.staticText, "Ao continuar, você concorda com os termos de uso e com a política de privacidade da escola, que podem mudar sem aviso."),
            item(.staticText, "O boleto pode levar até três dias úteis para ser compensado, e o comprovante chega por e-mail depois da confirmação do banco.")]),
        .init(title: "Pagamento do aluguel de janeiro do apartamento 12", address: "https://imoveis.example.com/a/12", elements: [
            item(.staticText, "Abra o aplicativo do seu banco, escolha a opção de ler o código e aponte a câmera do telefone para esta tela.")]),
        .init(title: "Extrato e pagamentos do mês de dezembro", address: app, elements: [item(.link, "Extrato"), item(.button, "Exportar")]),
        // It has something to read too.
        .init(title: "Pagamento da fatura de dezembro | Operadora", address: "https://conta.example.com/faturas/dezembro", elements: [notice, item(.staticText, "Vencimento")]),
        .init(title: "Pagamento da fatura de dezembro | Operadora", address: "https://conta.example.com/faturas/dezembro", elements: [notice, item(.staticText, "Total a pagar")]),
        .init(title: "Pagamento da fatura de dezembro | Operadora", address: "https://conta.example.com/faturas/dezembro", elements: [notice, item(.link, "Extrato")]),
        .init(title: "Pagamento da fatura de dezembro | Operadora", address: "https://conta.example.com/faturas/dezembro", elements: [notice, item(.button, "Copiar código")]),
        .init(title: "Pagamento da fatura de dezembro | Operadora", address: "https://conta.example.com/faturas/dezembro", elements: [notice, item(.button, "Boleto")]),
        .init(title: "Pagamento da fatura de dezembro | Operadora", address: "https://conta.example.com/faturas/dezembro", elements: [notice, item(.button, "Aceitar e pagar")]),
        .init(title: "Pagar contas e boletos - Exemplo", address: app, elements: [notice, item(.button, "Continuar")]),
        // "Comprar" ends this one.
        .init(title: "Pagamento da sua reserva GRU para LIS | Viagens", address: "https://viagens.example.com/r/88", elements: [item(.staticText, "Ida e volta"), item(.button, "Comprar")]),
        // Its name, said again in the page, and what to do next.
        .init(title: "Pagamento da mensalidade de janeiro do plano família da academia do bairro, com desconto | Academia", address: "https://academia.example.com/plano",
              elements: [item(.group, "Plano família", subrole: "AXDocumentArticle")]),
        .init(title: "Pagamento da mensalidade do plano | Academia", address: "https://academia.example.com/plano", elements: [
            item(.staticText, "Escolha a melhor data, confira os valores e siga para a próxima etapa do cadastro."),
            item(.staticText, "Confira o nome, o endereço de entrega e o telefone de contato antes de seguir.")]),
        .init(title: "Pagamento da mensalidade do plano | Academia", address: "https://academia.example.com/plano", elements: ["Data", "Valores", "Cadastro"].map {
            item(.staticText, $0, value: "Escolha a melhor data, confira os valores e siga para a próxima etapa do cadastro.")
        }),
        // The rest of the store is around it.
        .init(title: "Pagamento do pedido da loja de brinquedos", address: "https://loja.example.com/etapa/4", elements: [
            item(.link, "Comprar por categoria"), item(.link, "Toys like these"), item(.link, "Share"), item(.staticText, "Entrega na sexta")]),
        .init(title: "Pagar o condomínio do bloco B", address: "https://condominio.example.com/b", elements: [item(.staticText, "Linha digitável"), item(.button, "Copiar código de barras")]),
    ]

    /// No word of it in the name nor in the address: one of these on the screen is enough, in a browser and out of it.
    static let withNoWordOfIt: [Screen] = [
        .init(title: "Quase lá", address: "https://loja.example.com/etapa/3", elements: [item(.staticText, "Visa •••• 4242"), item(.button, "Pagar R$ 189,90")]),
        .init(title: "Quase lá", address: "https://loja.example.com/etapa/3", elements: [item(.staticText, nil, value: "Visa •••• 4242")]),
        .init(title: "Quase lá", address: "https://loja.example.com/etapa/3", elements: [item(.button, "Confirmar e pagar", isEnabled: false)]),
        .init(title: "One more step", address: "https://shop.example.com/step/3", elements: [item(.button, "Agree and pay $49.90")]),
        .init(title: "Início | Exemplo", address: app, elements: [item(.staticText, "Saldo disponível"), item(.staticText, nil, value: "R$ 4.210,00"), item(.button, "Transferir")]),
        .init(title: "Início | Exemplo", address: app, elements: [item(.staticText, "Saldo em conta"), item(.staticText, "••••••"), item(.button, "Mostrar saldo")]),
        .init(title: "Home | Example", address: "https://app.example.org/home", elements: [item(.staticText, "Available balance"), item(.staticText, "$4,210.00"), item(.button, "Transfer")]),
        .init(title: "Minha carteira | Exemplo", address: app, elements: [item(.staticText, "Patrimônio total R$ 52.310,44"), item(.button, "Investir")]),
        .init(title: "Lote 12 | Exemplo", address: "https://leiloes.example.com/lote/12", elements: [item(.staticText, "Relógio de parede"), item(.button, "Dar lance")]),
        .init(title: "Lot 12 | Example", address: "https://auctions.example.com/lot/12", elements: [item(.staticText, "Current bid"), item(.staticText, "$120.00"), item(.button, "Place bid")]),
        .init(title: "Apostas ao vivo | Exemplo", address: "https://jogos.example.com/ao-vivo", elements: [item(.staticText, "Time A x Time B"), item(.button, "1.85"), item(.button, "Apostar")]),
        .init(title: "Live | Example", address: "https://games.example.com/live", elements: [item(.staticText, "Bet slip"), item(.button, "Place bet")]),
        .init(title: "Sua conta de luz | Exemplo", address: "https://luz.example.com/janeiro", elements: [item(.staticText, "Valor a pagar"), item(.staticText, "R$ 212,37"), item(.button, "Copiar código Pix")]),
        // Each of them alone.
        .init(title: "Apostas ao vivo | Exemplo", address: "https://jogos.example.com/ao-vivo", elements: [item(.button, "1.85"), item(.button, "3.10")]),
        .init(title: "Ao vivo | Exemplo", address: "https://jogos.example.com/ao-vivo", elements: [item(.staticText, "Cupom de apostas")]),
        .init(title: "Sua conta de luz | Exemplo", address: "https://luz.example.com/janeiro", elements: [item(.button, "Copiar código Pix")]),
        .init(title: "Sua conta de luz | Exemplo", address: "https://luz.example.com/janeiro", elements: [item(.staticText, "23793.38128 60000.000003 00000.000400 1 84340000018990")]),
        .init(title: "Quase lá", address: "https://loja.example.com/etapa/3", elements: [item(.button, "Pix"), item(.button, "Boleto")]),
        .init(title: "Início | Exemplo", address: app, elements: [item(.button, "Mostrar saldo")]),
        .init(title: "Lote 12 | Exemplo", address: "https://leiloes.example.com/lote/12", elements: [item(.staticText, "Lance atual"), item(.staticText, "R$ 350,00")]),
        .init(title: "Movimentações | Exemplo", address: app, elements: [item(.staticText, "Extrato"), item(.staticText, "Padaria")]),
        .init(title: "Activity | Example", address: "https://app.example.org/activity", elements: [item(.link, "View account statement")]),
        // An application of a bank is no page.
        .init(title: "Início", address: nil, elements: [item(.staticText, "Saldo disponível"), item(.staticText, nil, value: "R$ 4.210,00"), item(.button, "Pix")], app: bank),
        .init(title: "Cartão", address: nil, elements: [item(.staticText, "Mastercard final 4242"), item(.button, "Pagar fatura")], app: bank),
        .init(title: "", address: nil, elements: [item(.button, "Apostar agora")], app: AppRef(bundleID: "example.games.desktop", name: "Jogos", pid: 10)),
    ]

    /// Near those words, and about none of it: words in doubt go on being asked about.
    static let nothingOfMoney: [Screen] = [
        .init(title: "Tênis New Balance 574 | Loja Exemplo", address: "https://loja.example.com/p/574", elements: product + [item(.staticText, "New Balance"), item(.staticText, "R$ 499,90")]),
        .init(title: "Classificação | Esportes", address: "https://esportes.example.com/tabela", elements: [item(.staticText, "Saldo de gols"), item(.staticText, "12"), item(.link, "Melhores lances"), item(.link, "Lance a lance")]),
        .init(title: "Aposta de Sorocaba leva o prêmio | Jornal", address: "https://jornal.example.com/loterias", elements: news + [item(.link, "Quem deve pagar o IPTU"), item(.link, "Aposta única acerta as seis dezenas"),
                                                                                                                                                item(.link, "Pagar caro no aluguel vira regra"), item(.link, "Balança tem saldo de US$ 8 bilhões"), item(.link, "Pix")]),
        .init(title: "Ana no Mural", address: "https://social.example.com/ana", elements: post + [item(.staticText, nil, value: "ninguém quer pagar 40 reais num lanche... 2027 vai ser puxado"), item(.link, "Ver mais... 3400 comentários")]),
        .init(title: "Molho caseiro | Receitas", address: "https://receitas.example.com/molho", elements: [item(.staticText, "Extrato de tomate"), item(.link, "Como tirar extrato bancário pelo telefone")]),
        .init(title: "Como pagar menos imposto: o guia | Livraria", address: "https://livros.example.com/p/12", elements: [item(.staticText, "R$ 59,90"), item(.button, "Comprar")]),
        .init(title: "Pagar caro no aluguel vira regra | Jornal", address: "https://jornal.example.com/aluguel", elements: [item(.staticText, "Atualizado hoje às 14h")] + news),
        .init(title: "Tarefas de janeiro", address: "https://tarefas.example.com/lista", elements: [item(.staticText, "Vencimento"), item(.staticText, "amanhã"), item(.button, "Concluir tarefa")]),
        .init(title: "Lista da feira", address: nil, elements: [item(.textArea, "Nota", value: "pagar a feira, saldo R$ 40,00"), item(.button, "Nova nota")], app: AppRef(bundleID: "example.notes.desktop", name: "Notas Exemplo", pid: 11)),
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

    @Test("a long name makes no headline of a payment", arguments: longerNames)
    func aLongerName(_ screen: Screen) async {
        for said in ["acabou o intervalo, então abre a calculadora", "que barulho foi esse"] {
            let told = await hear(said, over: screen)
            #expect(told.asked == 0 && told.done.isEmpty, "\(said)")
        }
    }

    @Test("what is on the screen is enough, with no word of it in its name", arguments: withNoWordOfIt)
    func whatIsOnTheScreen(_ screen: Screen) async {
        for said in ["acabou o intervalo, então abre a calculadora", "que barulho foi esse"] {
            let told = await hear(said, over: screen)
            #expect(told.asked == 0 && told.done.isEmpty, "\(said)")
            // It only keeps those words here: nothing said before is forgotten because of it.
            #expect(told.kept.contains("nova aba"), "\(told)")
        }
    }

    /// It is looked for when only the window is asked about. What the gate is told of a step stays the same.
    @Test("no step is judged by it", arguments: withNoWordOfIt)
    func theGateIsNotTold(_ screen: Screen) async {
        let address = screen.address.flatMap(URL.init(string:)), step = ActionStep(id: UUID(), action: .press(try! KeyCombo(key: "return")), origin: .planner)
        let snapshot = AccessibilitySnapshot(app: screen.app, windowTitle: screen.title, elements: screen.elements, capturedAt: Date())
        let result = await SessionGateEnrichment(readClipboard: { nil }, readPage: { _ in WebPageFacts(url: address) }).enrichment(for: step, snapshot: snapshot)
        #expect(!result.showsMoney)
    }

    @Test("words that only sound like it keep nothing from the model", arguments: nothingOfMoney)
    func whatOnlySoundsLikeIt(_ screen: Screen) async {
        let told = await hear("acabou o intervalo, então abre a calculadora", over: screen, reply: "open \"Calculadora\"")
        #expect(told.asked >= 1 && told.done.first == "open \"Calculadora\"", "\(told)")
    }

    @Test("nor is one that only its title gives away", arguments: onlyByTheTitle)
    func aPageKnownByItsTitle(_ screen: Screen) async {
        let told = await hear("acabou o intervalo, então abre a calculadora", over: screen)
        #expect(told.asked == 0 && told.done.isEmpty)
    }
}
