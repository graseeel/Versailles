import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

private let browser = AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3)
private let calculator = AppRef(bundleID: "com.apple.calculator", name: "Calculadora", pid: 9)

private func typed(_ text: String) -> Transcript {
    let now = Date()
    return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                      providerID: FastPathEngine.typedProviderID)
}

private func sum(_ keys: String, app: String = "Calculadora") -> [Action] {
    [.openApplication(name: app), Action(line: "press escape")!, .typeText(text: keys, into: .focused)]
}

@Suite("A sum for the calculator, typed with no model")
struct CalculatorRequestTests {
    @Test(arguments: [
        ("abre a calculadora e calcula 90 vezes 52", "90*52="),
        ("Abre a calculadora. Calcula 90 vezes 52.", "90*52="),
        ("por favor abre a calculadora e faz a conta de 12 mais 7", "12+7="),
        ("abre a calculadora e quanto é 100 dividido por 8", "100/8="),
        ("abre a calculadora e calcula 1.200 menos 350", "1200-350="),
        ("abrir calculadora e calcule 1,5 vezes 4", "1,5*4="),
        ("abre a calculadora e calcula noventa vezes cinquenta e dois", "90*52="),
        ("calcula 90 vezes 52 na calculadora", "90*52="),
        ("quanto é 7 vezes 8 na calculadora?", "56"),
    ])
    func read(_ said: String, _ keys: String) {
        let expected = keys == "56" ? "7*8=" : keys
        #expect(CalculatorRequest.read(said, locale: "pt-BR")?.keys == expected)
    }

    @Test(arguments: [
        "abre a calculadora", "calcula 90 vezes 52", "quanto é 90 vezes 52", "abre o Notas e calcula 90 vezes 52",
        "abre a calculadora e calcula o imposto do salário", "abre a calculadora e calcula 15% de 80",
        "abre a calculadora e calcula 2 mais 3 vezes 4", "abre a calculadora e manda 90 vezes 52 para a Ana",
        "calcula 90 vezes 52 na calculadora e manda para a Ana", "fecha a calculadora",
    ])
    func leftToTheModel(_ said: String) {
        #expect(CalculatorRequest.read(said, locale: "pt-BR") == nil)
    }

    @Test func theRouterAsksNoModel() async throws {
        let decider = FakeDecisionProvider(answers: [:])
        let writer = FakeGeneratorProvider(
            capabilities: [.textInput, .textGeneration, .streamingOutput],
            fallbackEvents: [.textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero))],
            canTurnThinkingOff: true)
        let engine = TurnRouterEngine(decisionProvider: decider, generator: writer, plannerSpeculationEnabled: false)
        let route = try await engine.route(
            transcript: typed("abre a calculadora e calcula 90 vezes 52"),
            context: RoutingContext(snapshot: AccessibilitySnapshot(app: browser, elements: [], capturedAt: Date()),
                                    sessionOpen: true))
        guard case let .local(steps, _) = route else {
            Issue.record("expected local steps, got \(route)")
            return
        }
        #expect(steps.map(\.action) == sum("90*52="))
        #expect(steps.allSatisfy { $0.origin == .fastPath })
    }

    /// The display has the keyboard and is not a text field.
    private static let display = ScreenElement(
        id: ElementID(rawValue: "d"), role: .scrollArea, rawRole: "AXScrollArea", isEnabled: true, isFocused: true,
        app: calculator)

    @Test(.timeLimit(.minutes(5))) func theWholeTurnIsThreeSteps() async {
        let executor = FakeStepExecutor()
        var screen = AccessibilitySnapshot(app: calculator, elements: [Self.display], capturedAt: Date())
        screen.focusedElement = Self.display.id
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: TurnRouterEngine(), gate: FakeStepGate(), executor: executor,
                observer: FakeObserver(snapshot: screen), voice: FakeVoiceIO(), overlay: FakeOverlay(),
                journal: ActionJournal(), eventBus: EventBus()),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)),
            timeSource: ManualTimeSource().source)
        await coordinator.runTurn(transcript: typed("abre a calculadora e calcula 90 vezes 52"))
        #expect(await executor.executedSteps.map(\.action) == sum("90*52="))
    }

    /// The display is not a text field: emptying it and typing the sum ask nothing.
    @Test(arguments: [ElementRole.scrollArea, .group])
    func theGateLetsTheSumThrough(_ role: ElementRole) {
        var display = Self.display
        display.role = role
        display.rawRole = role == .group ? "AXGroup" : "AXScrollArea"
        for action in sum("90*52=").dropFirst() {
            let step = ActionStep(id: UUID(), action: action, origin: .fastPath)
            let result = RiskClassifier.classify(
                step: step,
                context: SafetyContext(target: TargetContext(app: calculator, element: display), now: Date()))
            #expect(result.risk <= .low, "\(action): \(result.risk) \(result.reasons)")
        }
    }
}
