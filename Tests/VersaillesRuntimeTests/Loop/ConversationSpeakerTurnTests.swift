import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// The words of an open conversation, from the transcript to the gate.
@Suite("A conversation over sound asks before what cannot be taken back", .timeLimit(.minutes(1)))
struct ConversationSpeakerTurnTests {
    /// The model answers with a click on "Enviar", judged by the real gate.
    private func sends(_ origin: RequestOrigin, _ conversation: ConversationSound?) async -> Bool {
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang)
        let send = LoopTestFixtures.step(.click(target: .element(LoopTestFixtures.buttonE1.id), button: .left, count: 1), origin: .planner)
        let router = FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.action(send), .control(.done)])) }
        let coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
            router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
            executor: executor, observer: FakeObserver(), voice: FakeVoiceIO(), overlay: overlay,
            journal: ActionJournal(), eventBus: EventBus()))
        var transcript = LoopTestFixtures.transcript("manda oi pra Ana")
        transcript.origin = origin
        transcript.conversation = conversation
        let turn = Task { [transcript] in await coordinator.runTurn(transcript: transcript) }
        _ = await waitUntil {
            let sent = await !executor.executedSteps.isEmpty
            let asked = await !overlay.confirmationRequests.isEmpty
            return sent || asked
        }
        let sent = await !executor.executedSteps.isEmpty
        await coordinator.stop()
        await turn.value
        return sent
    }

    @Test func aSendWaitsOnlyOverSound() async {
        #expect(await sends(.openMicrophone, .silence))
        #expect(await !sends(.openMicrophone, .playing))
        #expect(await sends(.shortcut, nil))
        #expect(await sends(.typed, nil))
    }
}
