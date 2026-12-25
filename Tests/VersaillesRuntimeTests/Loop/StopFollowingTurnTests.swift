import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// "Para de seguir a Ana Luz" opens as a stop does. It is a request, and stops something only while she is being followed.
@Suite("Asking to unfollow, in the session", .timeLimit(.minutes(5)))
struct StopFollowingTurnTests {
    private struct Bench {
        let coordinator: SessionCoordinator
        let router: FakeTurnRouter
        let executor: FakeStepExecutor

        /// `isSlow`: its step is still being done when the next words come.
        init(isSlow: Bool = false) {
            let step = LoopTestFixtures.step(.wait(milliseconds: 20))
            router = FakeTurnRouter { _, _ in isSlow ? .local(steps: [step]) : .planner(stream: makePlannedStream([.control(.done)])) }
            executor = isSlow ? FakeStepExecutor(stepDelay: .seconds(600), time: ManualTimeSource()) : FakeStepExecutor()
            coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
                router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor,
                observer: FakeObserver(), voice: FakeVoiceIO(), overlay: LoopFakeOverlay(confirmationBehavior: .hang), journal: ActionJournal(),
                eventBus: EventBus(), stopListener: FakeStopListener()))
        }

        func said(_ text: String, _ origin: RequestOrigin = .shortcut, by voice: MeasuredVoice? = nil) -> Transcript {
            var transcript = LoopTestFixtures.transcript(text)
            transcript.origin = origin
            transcript.soundWhileSaid = voice != nil
            transcript.measured = voice
            if origin == .openMicrophone { transcript.conversation = voice == nil ? .silence : .playing }
            return transcript
        }
        /// `text` is being done.
        func begin(_ text: String) async {
            await coordinator.handleTranscript(said(text))
            #expect(await waitUntil { await !executor.executedSteps.isEmpty })
        }
        var asked: [String] { get async { await router.routedTranscripts.map(\.text) } }
    }

    @Test(arguments: ["Para de seguir a Ana Luz", "Stop following Ana Luz", "Para de seguir a Ana Luz e abre o Safari", "Stop following Ana Luz and open Safari"],
          [RequestOrigin.shortcut, .wakePhrase, .openMicrophone])
    func isARequestWithNothingRunning(_ text: String, _ origin: RequestOrigin) async {
        let bench = Bench()
        await bench.coordinator.runTurn(transcript: bench.said(text, origin))
        #expect(await bench.asked == [text])
    }

    /// Without the capitals nobody tells a name from "os links": it is asked when there is nothing to stop, and stops what there is.
    @Test(arguments: ["para de seguir a ana luz", "stop following ana luz"])
    func typedInSmallLettersItIsARequestWithNothingRunning(_ text: String) async {
        let idle = Bench()
        await idle.coordinator.runTurn(transcript: idle.said(text, .typed))
        #expect(await idle.asked == [text])
        for doing in ["Abre o Safari", "Segue a Ana Luz"] {
            let bench = Bench(isSlow: true)
            await bench.begin(doing)
            await bench.coordinator.handleTranscript(bench.said(text, .typed))
            #expect(await bench.coordinator.state == .interrupted)
            #expect(await bench.asked == [doing])
            await bench.coordinator.stop()
        }
    }

    /// As any other request, and not only the end of the one before.
    @Test(arguments: [
        ("Abre o Safari", "Para de seguir a Ana Luz"), ("Segue o Caio Prado", "Para de seguir a Ana Luz"), ("Deixa de seguir a Ana Luz", "Para de seguir a Ana Luz"),
        ("Open Safari", "Stop following Ana Luz"), ("Follow Caio Prado", "Stop following Ana Luz"),
    ])
    func takesThePlaceOfAnotherRequest(_ doing: String, _ said: String) async {
        let bench = Bench(isSlow: true)
        await bench.begin(doing)
        await bench.coordinator.handleTranscript(bench.said(said))
        #expect(await waitUntil { await bench.asked == [doing, said] })
        await bench.coordinator.stop()
    }

    @Test(arguments: [
        ("Segue a Ana Luz", "Para de seguir a Ana Luz"), ("Segue a Ana Luz", "Para de seguir a Ana"), ("Segue a Ana Luz", "Para de seguir essa conta"),
        ("Segue a Ana Luz", "Para de seguir"), ("Follow Ana Luz", "Stop following Ana Luz"), ("Follow this account", "Stop following Ana Luz"),
        // What always stopped still does, whatever is being done.
        ("Abre o Safari", "Para de seguir"), ("Abre o Safari", "Para de rolar"), ("Open Safari", "Stop"),
    ])
    func stopsTheFollowBeingDone(_ doing: String, _ said: String) async {
        let bench = Bench(isSlow: true)
        await bench.begin(doing)
        await bench.coordinator.handleTranscript(bench.said(said))
        #expect(await bench.coordinator.state == .interrupted)
        #expect(await bench.asked == [doing], "nothing new is asked")
        await bench.coordinator.stop()
    }

    /// Said by what this Mac plays, it neither asks nor stops.
    @Test(arguments: ["Para de seguir a Ana Luz", "Stop following Ana Luz"], [RequestOrigin.wakePhrase, .openMicrophone])
    func aVideoAsksForNothing(_ text: String, _ origin: RequestOrigin) async {
        let idle = Bench()
        await idle.coordinator.runTurn(transcript: idle.said(text, origin, by: .loudspeaker))
        #expect(await idle.asked.isEmpty)
        for doing in ["Abre o Safari", "Segue a Ana Luz"] {
            let bench = Bench(isSlow: true)
            await bench.begin(doing)
            await bench.coordinator.handleTranscript(bench.said(text, origin, by: .loudspeaker))
            #expect(await bench.coordinator.state != .interrupted)
            #expect(await bench.asked == [doing])
            await bench.coordinator.stop()
        }
    }
}
