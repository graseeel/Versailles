import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// "Pode cancelar" may be about a button in front, and is a request then. Right after the assistant's last step, or with no
/// name in a microphone left open, it is about nothing, and a model was asked about it all the same.
@Suite("Nothing to cancel", .timeLimit(.minutes(5)))
struct NothingToCancelTests {
    private static let step = LoopTestFixtures.step(.scroll(target: .focused, dx: 0, dy: -400), origin: .fastPath)

    private static func session() -> LoopTestHarness {
        var configuration = SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120))
        // The window is on the real clock: a stalled machine takes longer than it to get to the next words.
        configuration.stopAfterStepWindow = 3_600
        return LoopTestHarness(router: FakeTurnRouter(routeHandler: { _, _ in .local(steps: [], spokenReply: nil) }), configuration: configuration)
    }

    /// Whether the words became a turn. `afterAStep`: the assistant has just done something.
    private static func isARequest(_ text: String, _ origin: RequestOrigin, afterAStep: Bool) async -> Bool {
        let harness = session()
        if afterAStep { await harness.journal.record(step: step, outcome: .success, duration: .zero) }
        var transcript = LoopTestFixtures.transcript(text)
        transcript.origin = origin
        await harness.coordinator.runTurn(transcript: transcript)
        let isRouted = await !harness.router.routedTranscripts.isEmpty
        #expect(await SignalWait.poll { await harness.coordinator.state == .idle }, "\(text) \(origin)")
        await harness.coordinator.stop()
        return isRouted
    }

    @Test(arguments: ["Pode cancelar", "Pode cancelar isso", "Can you cancel?", "Can you cancel it?"])
    func atRestItIsARequestOnlyWhenTheAssistantWasCalled(text: String) async {
        for origin in [RequestOrigin.shortcut, .wakePhrase, .typed] {
            #expect(await Self.isARequest(text, origin, afterAStep: false), "\(origin)")
            #expect(await !Self.isARequest(text, origin, afterAStep: true), "\(origin)")
        }
        for afterAStep in [false, true] { #expect(await !Self.isARequest(text, .openMicrophone, afterAStep: afterAStep)) }
    }

    /// An open conversation hears the name with the rest.
    @Test(arguments: ["Versailles, pode cancelar", "Pode cancelar, Versailles"])
    func theNameInAnOpenMicrophoneCallsToo(text: String) async {
        #expect(await Self.isARequest(text, .openMicrophone, afterAStep: false))
        #expect(await !Self.isARequest(text, .openMicrophone, afterAStep: true))
    }

    /// What names a thing is a request at any time.
    @Test(arguments: ["Pode cancelar a reunião das três", "Can you cancel my appointment"])
    func aThingThatIsNamedIsStillCancelled(text: String) async {
        for origin in [RequestOrigin.shortcut, .openMicrophone] {
            for afterAStep in [false, true] { #expect(await Self.isARequest(text, origin, afterAStep: afterAStep), "\(origin) \(afterAStep)") }
        }
    }

    /// "Chega" and what only says why end in silence, after a step or not.
    @Test(arguments: ["Chega, já entendi", "Chega, era só isso", "Enough, never mind", "Enough, I got it"])
    func enoughEndsInSilence(text: String) async {
        for afterAStep in [false, true] { #expect(await !Self.isARequest(text, .shortcut, afterAStep: afterAStep), "\(afterAStep)") }
    }

    /// With something running it is a stop, as it always was, with the name too. Said once more, while the pill still says that
    /// something was stopped, it asks for nothing.
    @Test(arguments: ["Pode cancelar", "Can you cancel?", "Versailles, pode cancelar"])
    func whatRunsIsStopped(text: String) async {
        let hold = LoopLatch()
        let router = FakeTurnRouter(routeHandler: { _, _ in
            await hold.enterAndWait()
            return .local(steps: [Self.step], spokenReply: nil)
        })
        let harness = LoopTestHarness(router: router, configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .seconds(3_600)))
        let running = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("resume essa página")) }
        #expect(await SignalWait.poll { await router.routedTranscripts.count == 1 })
        let stopping = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked(text)) }
        #expect(await SignalWait.poll { await harness.coordinator.state == .interrupted })
        await hold.open()
        await running.value
        await stopping.value
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked(text))
        #expect(await router.routedTranscripts.count == 1)
        #expect(await harness.executor.executedSteps.isEmpty)
        await harness.coordinator.stop()
    }
}
