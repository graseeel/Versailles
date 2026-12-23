import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// "Cancela a reunião das três" is a request when nothing runs, and a stop when something does or a question waits.
@Suite("Cancelling something, in the session", .timeLimit(.minutes(1)))
struct CancelSomethingTurnTests {
    private struct Bench {
        let coordinator: SessionCoordinator
        let router: FakeTurnRouter
        let executor: FakeStepExecutor
        let overlay = LoopFakeOverlay(confirmationBehavior: .hang)

        /// `isSlow`: its step is still being done when the next words come.
        init(isSlow: Bool = false) {
            let step = LoopTestFixtures.step(.wait(milliseconds: 20))
            router = FakeTurnRouter { _, _ in isSlow ? .local(steps: [step]) : .planner(stream: makePlannedStream([.control(.done)])) }
            executor = isSlow ? FakeStepExecutor(stepDelay: .seconds(600), time: ManualTimeSource()) : FakeStepExecutor()
            coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
                router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor,
                observer: FakeObserver(), voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                stopListener: FakeStopListener()))
        }

        func said(_ text: String, _ origin: RequestOrigin = .shortcut) -> Transcript {
            var transcript = LoopTestFixtures.transcript(text)
            transcript.origin = origin
            transcript.soundWhileSaid = false
            return transcript
        }
        var asked: [String] { get async { await router.routedTranscripts.map(\.text) } }
    }

    @Test(arguments: ["cancela a reunião das três", "cancela a pizza", "cancel my two o'clock with Dana"])
    func isARequestWithNothingRunning(text: String) async {
        for origin in [RequestOrigin.shortcut, .wakePhrase, .openMicrophone] {
            let bench = Bench()
            await bench.coordinator.runTurn(transcript: bench.said(text, origin))
            #expect(await bench.asked == [text], "\(origin)")
        }
    }

    /// With the shortcut held, the pause after "cancela" stops at once, and the session shows as stopped when the rest comes.
    @Test func isARequestAfterAPauseThatStoppedNothing() async {
        let bench = Bench()
        await bench.coordinator.beginListening()
        await bench.coordinator.interrupt(source: .voice, keepsMicrophone: true)
        #expect(await bench.coordinator.state == .interrupted)
        await bench.coordinator.runTurn(transcript: bench.said("cancela a reunião das três"))
        #expect(await bench.asked == ["cancela a reunião das três"])
    }

    @Test(arguments: ["cancela", "cancela isso", "cancela por favor", "cancel that", "cancela o pedido"])
    func asksForNothingByItself(text: String) async {
        let bench = Bench()
        await bench.coordinator.runTurn(transcript: bench.said(text))
        #expect(await bench.asked.isEmpty)
        #expect(await bench.coordinator.state == .idle)
    }

    @Test(arguments: ["cancela", "cancela isso", "cancel that", "cancela a reunião das três", "cancel my two o'clock with Dana"])
    func stopsWhatRuns(text: String) async {
        let bench = Bench(isSlow: true)
        await bench.coordinator.handleTranscript(bench.said("devagar"))
        #expect(await waitUntil { await !bench.executor.executedSteps.isEmpty })
        await bench.coordinator.handleTranscript(bench.said(text))
        #expect(await bench.coordinator.state == .interrupted)
        #expect(await bench.asked == ["devagar"], "nothing new is asked")
        await bench.coordinator.stop()
    }
}
