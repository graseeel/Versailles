import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// A stop said in the middle of a held request ("rola pra baixo, para, rola pra cima") stops the turn running, but
/// the person still holds the shortcut and talks: the microphone and the recognizer, which the panel shares with the
/// session, stay open. Any other interruption closes them, as before.
@Suite("Interrupt that keeps the held microphone", .serialized)
struct HeldStopMicrophoneTests {
    private func session(voice: FakeVoiceIO) -> SessionCoordinator {
        let router = FakeTurnRouter { _, _ in .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 20))]) }
        return SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router,
                gate: FakeStepGate(),
                // Runs until the interruption cancels it.
                executor: FakeStepExecutor(stepDelay: .seconds(600)),
                observer: FakeObserver(),
                voice: voice,
                overlay: FakeOverlay(),
                journal: ActionJournal(),
                eventBus: EventBus()
            ),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)),
            timeSource: ManualTimeSource().source
        )
    }

    @Test func aStopWhileHeldEndsTheTurnAndLeavesTheMicrophoneOpen() async {
        let voice = FakeVoiceIO()
        let coordinator = session(voice: voice)
        await coordinator.handleTranscript(LoopTestFixtures.transcript("devagar"))
        #expect(await waitUntil { await coordinator.state == .acting })

        await coordinator.interrupt(source: .voice, keepsMicrophone: true)

        #expect(await coordinator.state == .interrupted)
        #expect(await voice.stopListeningCount == 0)
        await coordinator.stop()
    }

    @Test func anyOtherInterruptStillClosesTheMicrophone() async {
        let voice = FakeVoiceIO()
        let coordinator = session(voice: voice)
        await coordinator.handleTranscript(LoopTestFixtures.transcript("devagar"))
        #expect(await waitUntil { await coordinator.state == .acting })

        await coordinator.interrupt(source: .escapeKey)

        #expect(await coordinator.state == .interrupted)
        #expect(await voice.stopListeningCount == 1)
        await coordinator.stop()
    }
}
