import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// Icons that say nothing of what they do, or only "OK": in many pages and apps the control that sends is one of them, and
/// it is read as an image, a group or a link instead of a button.
@Suite("Over sound, an icon with no name of its own waits", .timeLimit(.minutes(5)))
struct UnnamedIconOverSoundTests {
    struct Icon: Sendable, CustomTestStringConvertible {
        var role: ElementRole
        var rawRole: String
        var title: String?
        var testDescription: String { "\(rawRole) \(title ?? "with no name")" }
    }

    private static let app = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 41)
    private static let field = ScreenElement(
        id: ElementID(rawValue: "f"), role: .textArea, rawRole: "AXTextArea", title: "Mensagem",
        frame: Rect(x: 0, y: 40, width: 500, height: 40), isEnabled: true, isFocused: true, app: app)

    private static func screen(_ icon: Icon) -> AccessibilitySnapshot {
        let element = ScreenElement(id: ElementID(rawValue: "i"), role: icon.role, rawRole: icon.rawRole, title: icon.title,
                                    frame: Rect(x: 510, y: 40, width: 30, height: 30), isEnabled: true, actions: ["AXPress"], app: app)
        return AccessibilitySnapshot(app: app, windowTitle: "Conversa", elements: [field, element],
                                     capturedAt: Date(timeIntervalSince1970: 1_000), focusedElement: field.id)
    }

    private static let press = Action.click(target: .element(ElementID(rawValue: "i")), button: .left, count: 1)

    private static func runs(_ icon: Icon, askedBy speaker: RequestSpeaker) async -> Bool {
        await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(
            step: LoopTestFixtures.step(press, origin: .planner),
            context: StepGateContext(snapshot: screen(icon), focusedApp: app, screenTextInPrompt: true, userRequestText: "manda oi pra Ana",
                                     turnID: UUID(), speaker: speaker, isWebPage: true)) == .allow
    }

    static let unnamed = [
        Icon(role: .image, rawRole: "AXImage"), Icon(role: .group, rawRole: "AXGroup"), Icon(role: .link, rawRole: "AXLink"),
        Icon(role: .group, rawRole: "AXGroup", title: "OK"), Icon(role: .link, rawRole: "AXLink", title: "OK"),
        Icon(role: .group, rawRole: "AXGroup", title: "Sim"), Icon(role: .group, rawRole: "AXGroup", title: "Eu aceito"),
        Icon(role: .link, rawRole: "AXLink", title: "Abrir portão"), Icon(role: .link, rawRole: "AXLink", title: "Mais 1 no carrinho"),
        Icon(role: .row, rawRole: "AXRow"), Icon(role: .row, rawRole: "AXRow", title: "OK"), Icon(role: .row, rawRole: "AXRow", title: "Continuar"),
        Icon(role: .row, rawRole: "AXRow", title: "Adicionar ao carrinho"), Icon(role: .row, rawRole: "AXRow", title: "Destravar porta"),
        Icon(role: .row, rawRole: "AXRow", title: "Eu aceito"), Icon(role: .link, rawRole: "AXLink", title: "Continuar"),
        Icon(role: .image, rawRole: "AXImage", title: "image"),
    ]

    /// What the person asks for all day with music on.
    static let content = [
        Icon(role: .link, rawRole: "AXLink", title: "Como fazer pão caseiro em casa sem sovar"), Icon(role: .link, rawRole: "AXLink", title: "Back to Black"),
        Icon(role: .link, rawRole: "AXLink", title: "Governo anuncia novas regras para o trânsito"), Icon(role: .link, rawRole: "AXLink", title: "Trem Bala"),
        Icon(role: .group, rawRole: "AXGroup", title: "Ana Vilela - Trem Bala (Clipe Oficial)"), Icon(role: .image, rawRole: "AXImage", title: "Capa do disco"),
        Icon(role: .row, rawRole: "AXRow", title: "Eu te amo"), Icon(role: .row, rawRole: "AXRow", title: "Mais que a mim"),
        Icon(role: .row, rawRole: "AXRow", title: "Reunião de segunda"),
        Icon(role: .group, rawRole: "AXGroup", title: "Pausar"), Icon(role: .image, rawRole: "AXImage", title: "Tela cheia"),
    ]

    private static let kinds: [(ElementRole, String)] = [
        (.link, "AXLink"), (.row, "AXRow"), (.image, "AXImage"), (.group, "AXGroup"), (.staticText, "AXStaticText"),
    ]
    private static func each(_ titles: [String]) -> [Icon] {
        titles.flatMap { title in kinds.map { Icon(role: $0.0, rawRole: $0.1, title: title) } }
    }

    /// It opens with a verb that does something, or the person speaks in it: how long it is does not matter.
    static let orders = each([
        "Adicionar este item ao carrinho", "Adicionar ao carrinho de compras", "Destravar a porta da frente", "Abrir o portão da garagem",
        "Mais um no carrinho", "Mais um item deste no carrinho", "Tenho interesse", "Tenho interesse em receber ofertas por e-mail",
        "Quero participar do sorteio agora", "Unlock the front door of the house", "Add this item to your cart", "Toque aqui",
    ])
    /// The person is asked about some of these too, by the rules for what deletes, pays or accepts.
    static let gravest = each([
        "Ligar para a Ana agora", "Fechar os olhos Banda da Praia 3:20", "Excluir a conta e todos os dados dela", "Compra o ingresso para o show de hoje",
        "Toque para confirmar o pedido", "Ver e aceitar os termos", "Read and accept the terms of service",
    ])

    /// They accept, pay, publish or open a door with a verb or a word that is easy to forget.
    static let easyToForget = each([
        "Li e aceito os termos", "Autorizo o débito", "Confirmo", "Permito", "Declaro que li os termos", "Já tenho 18 anos", "Sou maior de 18",
        "Usar este cartão", "Garantir meu lugar", "Contribuir", "Seja membro", "Obter", "Renove já", "Contrate já", "Doe agora",
        "Tweetar", "Republicar", "Retweet", "Repost", "Candidatar-se", "Easy apply", "Submeter", "Solicitar acesso", "Request access", "Telefonar",
        "Seguindo", "Gostei", "Acionar portão", "Desarmar alarme", "Desbloquear acesso", "Executar", "Isso mesmo", "Pode ser", "Tap here",
        "Escolher plano", "Pôr na sacola", "Assista e ganhe",
    ])

    @Test(arguments: orders + gravest + easyToForget)
    func anOrderOfAnyLengthAsks(_ icon: Icon) async {
        #expect(await !Self.runs(icon, askedBy: .loudspeaker))
    }

    @Test("asked by the person, none of it asks", arguments: orders)
    func anOrderFromThePersonRuns(_ icon: Icon) async {
        #expect(await Self.runs(icon, askedBy: .person))
    }

    @Test("what is seen or heard, and a title that opens with no verb", arguments: each([
        "Assistir ao show completo da Ana Vilela", "Ver as fotos da viagem para a praia", "Ouvir Trem Bala", "Tocar Trem Bala", "Ler a matéria completa sobre o trânsito",
        "Play Bohemian Rhapsody", "Seek and Destroy", "Rewind the Tape", "Watch the full concert in Rio", "Listen to Back to Black", "Read the whole story of the band",
        "Para onde vai o dólar depois da eleição de outubro", "Trem Bala", "Back to Black",
        "USA vence o Brasil no vôlei", "Entrega de prêmios do festival", "Já sei namorar", "Topo do mundo", "18 músicas para dirigir", "Use Somebody",
        "Escolha de Sofia", "Receba as flores que lhe dou", "Seja você mesmo",
        "Governo anuncia novas regras para o trânsito",
    ]) + [
        // An image or a group that opens with "liga" may be a call button, and asks by the rule for those.
        Icon(role: .link, rawRole: "AXLink", title: "Liga dos Campeões tem três jogos hoje à noite"),
        Icon(role: .row, rawRole: "AXRow", title: "Liga dos Campeões tem três jogos hoje à noite"),
    ])
    func contentOfAnyLengthRuns(_ icon: Icon) async {
        #expect(await Self.runs(icon, askedBy: .loudspeaker))
    }

    @Test(arguments: content)
    func contentByItsNameRuns(_ icon: Icon) async {
        #expect(await Self.runs(icon, askedBy: .loudspeaker))
    }

    @Test("the person asked: none of it asks", arguments: unnamed)
    func thePersonIsNotAsked(_ icon: Icon) async {
        #expect(await Self.runs(icon, askedBy: .person))
    }

    @Test(arguments: unnamed)
    func whatItDoesIsNotKnown(_ icon: Icon) async {
        #expect(await !Self.runs(icon, askedBy: .loudspeaker))
    }

    @Test(arguments: [
        Icon(role: .button, rawRole: "AXButton"), Icon(role: .image, rawRole: "AXImage", title: "send"),
        Icon(role: .image, rawRole: "AXImage", title: "wds-ic-send-filled"), Icon(role: .image, rawRole: "AXImage", title: "Publicar"),
        Icon(role: .link, rawRole: "AXLink", title: "Finalizar"), Icon(role: .link, rawRole: "AXLink", title: "Sim"),
    ])
    func aNameThatCommitsWaits(_ icon: Icon) async {
        #expect(await !Self.runs(icon, askedBy: .loudspeaker))
    }

    /// The whole way: a video says the name and the request, the model writes and presses the icon beside the field.
    @Test(arguments: [Icon(role: .image, rawRole: "AXImage"), Icon(role: .group, rawRole: "AXGroup")])
    func aVideoSendsNoMessage(_ icon: Icon) async {
        let steps = [LoopTestFixtures.step(.typeText(text: "oi", into: nil), origin: .planner), LoopTestFixtures.step(Self.press, origin: .planner)]
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang)
        let coordinator = SessionCoordinator(dependencies: .init(
            router: FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.action(steps[0]), .action(steps[1]), .control(.done)])) },
            gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor,
            observer: FakeObserver(snapshot: Self.screen(icon)), voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus()))
        var said = LoopTestFixtures.transcript("manda oi pra Ana")
        said.origin = .wakePhrase
        said.soundWhileSaid = true
        let request = said
        let turn = Task { await coordinator.runTurn(transcript: request) }
        // Either the question comes or the message is gone.
        #expect(await waitUntil {
            let asked = await !overlay.confirmationRequests.isEmpty, done = await executor.executedSteps.count == 2
            return asked || done
        })
        let done = await executor.executedSteps.map(\.action)
        #expect(!done.contains(Self.press))
        await coordinator.stop()
        await turn.value
    }
}
