import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// Icons that say nothing of what they do, or only "OK": in many pages and apps the control that sends is one of them, and
/// it is read as an image, a group or a link instead of a button.
@Suite("Over sound, an icon with no name of its own waits", .timeLimit(.minutes(1)))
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
        Icon(role: .row, rawRole: "AXRow", title: "Fechar os olhos Banda da Praia 3:20"), Icon(role: .row, rawRole: "AXRow", title: "Reunião de segunda"),
        Icon(role: .group, rawRole: "AXGroup", title: "Pausar"), Icon(role: .image, rawRole: "AXImage", title: "Tela cheia"),
    ]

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
