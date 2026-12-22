import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// The gate as the session uses it: a request to send one message does not forward another.
@Suite("Sending does not release forwarding")
struct ForwardingNeedsItsOwnRequestTests {
    @Test("one answer of the model with two sends: the person asked for one, to Ana")
    func twoSendsInOneAnswer() async throws {
        let send = LoopTestFixtures.buttonE1
        let forward = {
            var button = LoopTestFixtures.buttonE3
            button.title = "Encaminhar para todos"
            button.label = "Encaminhar para todos"
            return button
        }()
        let observer = FakeObserver(snapshot: LoopTestFixtures.snapshot(elements: [send, LoopTestFixtures.fieldE2, forward]))
        let overlay = LoopFakeOverlay()
        let executor = FakeStepExecutor()
        let clicks = [send.id, forward.id].map { id in
            PlannedStep.action(LoopTestFixtures.step(.click(target: .element(id), button: .left, count: 1), origin: .planner))
        }
        let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: FakeTurnRouter { _, _ in .planner(stream: makePlannedStream(clicks + [.control(.done)])) },
                gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: executor, observer: observer, voice: FakeVoiceIO(), overlay: overlay,
                journal: ActionJournal(), eventBus: EventBus(), userActivity: activity),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120)))
        await coordinator.start(monitorVoice: false)
        await coordinator.handleTranscript(LoopTestFixtures.transcript("manda oi pra Ana"))
        _ = await waitUntil(timeout: .seconds(5)) {
            let executed = await executor.executedSteps.count
            let state = await coordinator.state
            return executed >= 2 || state == .awaitingConfirmation
        }
        let executed = await executor.executedSteps.map { "\($0.action)" }
        #expect(executed.count == 1, "ran without a question: \(executed)")
        await coordinator.stop()
    }
}
