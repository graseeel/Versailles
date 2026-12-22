import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// Answers said by name in silence, the best a voice can do with no shortcut held, that still approve nothing.
@Suite("By name and in silence, what still needs the button or the shortcut", .timeLimit(.minutes(1)))
struct WhoMayAnswerTests {
    private struct Silence: MediaPlaybackProbing {
        func isAudioPlaying() async -> Bool? { false }
        func isAnySoundPlaying() async -> Bool? { false }
    }

    private struct Bench {
        let coordinator: SessionCoordinator
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang), listener = FakeStopListener()

        init(_ label: String, router: any TurnRouter = TurnRouterEngine()) {
            let app = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 41)
            let button = ScreenElement(id: ElementID(rawValue: "b"), role: .button, rawRole: "AXButton", title: label,
                                       frame: Rect(x: 0, y: 0, width: 90, height: 30), isEnabled: true, actions: ["AXPress"], app: app)
            let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Janela", elements: [button], capturedAt: Date(timeIntervalSince1970: 1_000))
            coordinator = SessionCoordinator(dependencies: .init(
                router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor,
                observer: FakeObserver(snapshot: snapshot), voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                stopListener: listener, mediaPlayback: Silence()))
        }

        func ask(_ text: String) -> Task<Void, Never> {
            var said = LoopTestFixtures.transcript(text)
            said.origin = .wakePhrase
            said.soundWhileSaid = false
            let request = said
            return Task { await coordinator.runTurn(transcript: request) }
        }
    }

    @Test(arguments: [
        ("Esvaziar Lixeira", "pode esvaziar"), ("Esvaziar Lixeira", "pode apagar"), ("Excluir conta", "pode excluir"), ("Excluir conta", "pode apagar"),
        ("Encerrar conta", "pode"), ("Formatar disco", "pode"), ("Enviar", "sim"), ("Pagar agora", "pode"),
    ])
    func theQuestionStays(label: String, words: String) async {
        let bench = Bench(label)
        let turn = bench.ask("clica em \(label)")
        #expect(await waitUntil { await !bench.overlay.confirmationRequests.isEmpty })
        #expect(await waitUntil { await bench.listener.isOpen })
        await bench.listener.hearAnswer(words)
        // The pill says how to answer only when the words were weighed and refused.
        #expect(await waitUntil { await !bench.overlay.hints.isEmpty })
        #expect(await bench.executor.executedSteps.isEmpty)
        #expect(await bench.coordinator.state == .awaitingConfirmation)
        await bench.coordinator.stop()
        await turn.value
    }

    @Test func aYesFromBeforeTheQuestionDoesNotAnswerIt() async {
        let thinking = LoopLatch()
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "b")), button: .left, count: 1), origin: .planner)
        let bench = Bench("Enviar", router: FakeTurnRouter { _, _ in
            await thinking.enterAndWait()
            return .planner(stream: makePlannedStream([.action(step), .control(.done)]))
        })
        let turn = bench.ask("manda oi pra Ana")
        #expect(await waitUntil { await bench.listener.isOpen })
        await bench.listener.hearAnswer("pode mandar")
        await thinking.open()
        #expect(await waitUntil { await !bench.overlay.confirmationRequests.isEmpty })
        #expect(await bench.executor.executedSteps.isEmpty)
        #expect(await bench.coordinator.state == .awaitingConfirmation)
        await bench.coordinator.stop()
        await turn.value
    }
}
