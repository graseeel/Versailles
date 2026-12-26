import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// Everything the assistant says to the person also reaches the pill, with the voice off or in text mode (M5, M7).
@Suite("VisibleMessages", .serialized)
struct VisibleMessagesTests {
    private static let silent = SessionCoordinatorConfiguration(
        interruptedDisplayDuration: .milliseconds(120),
        silentMode: true,
        reopenListeningOnAsk: false
    )

    @Test("A question from the model is written on the pill, not only spoken")
    func askIsShownOnThePillInTextMode() async {
        let question = "Qual nota você quer apagar?"
        let router = FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.control(.ask(question))])) }
        let harness = LoopTestHarness(router: router, configuration: Self.silent)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("apaga a nota Teste"))
        _ = await waitUntil { await harness.coordinator.state == .idle }

        let shown = await harness.overlay.states
        // A question is not a failure: the neutral state, never the error with its "try again".
        #expect(shown.contains { $0.0 == .interrupted && $0.1 == question })
        #expect(!shown.contains { $0.0 == .error })
        // The question is not shown twice, and a plain "idle" only comes after it (the pill holds it readable).
        #expect(shown.filter { $0.1 == question }.count == 1)
        let questionIndex = shown.firstIndex { $0.1 == question }
        let idleIndex = shown.firstIndex { $0.0 == .idle }
        #expect(questionIndex != nil && idleIndex != nil && questionIndex! < idleIndex!)
        // Nothing was spoken: the voice is off, and the words still reached the person.
        #expect(await harness.voice.spokenTexts.isEmpty)
        await harness.coordinator.stop()
    }

    @Test("With the microphone reopened the question stays in the listening pill until the answer")
    func askStaysInTheListeningPill() async {
        let question = "Para qual data devo pesquisar?"
        let router = FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.control(.ask(question))])) }
        let configuration = SessionCoordinatorConfiguration(
            interruptedDisplayDuration: .milliseconds(120),
            silentMode: true,
            reopenListeningOnAsk: true
        )
        let harness = LoopTestHarness(router: router, configuration: configuration)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("reserva um voo"))
        _ = await waitUntil { await harness.coordinator.state == .listening }

        let last = await harness.overlay.states.last
        #expect(last?.0 == .listening)
        #expect(last?.1 == question)
        await harness.coordinator.stop()
    }

    /// Whoever typed is not talking: no microphone opens by itself, and the question waits, written, for what they type next.
    @Test("A question after a typed request opens no microphone and stays written on the pill")
    func askAfterTypingStaysWritten() async {
        let question = "Para qual data devo pesquisar?"
        let router = FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.control(.ask(question))])) }
        let configuration = SessionCoordinatorConfiguration(
            interruptedDisplayDuration: .milliseconds(120),
            silentMode: true,
            reopenListeningOnAsk: true
        )
        let harness = LoopTestHarness(router: router, configuration: configuration)

        var typed = LoopTestFixtures.transcript("reserva um voo")
        typed.origin = .typed
        await harness.coordinator.runTurn(transcript: typed)
        _ = await waitUntil { await harness.coordinator.state == .idle }

        let shown = await harness.overlay.states
        #expect(shown.contains { $0.0 == .interrupted && $0.1 == question })
        #expect(!shown.contains { $0.0 == .listening || $0.0 == .error })
        await harness.coordinator.stop()
    }

    @Test("A refusal for suspicious page text is written on the pill with the voice off")
    func suspiciousTextRefusalIsShown() async {
        let refusal = SuspiciousScreenTextPolicy.refusal
        let click = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))
        let router = FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.action(click)])) }
        let gate = FakeStepGate { _, _ in .block(reason: refusal) }
        let harness = LoopTestHarness(router: router, gate: gate, configuration: Self.silent)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("preenche o formulário"))
        _ = await waitUntil { await harness.overlay.states.contains { $0.0 == .interrupted } }

        #expect(await harness.executor.executedSteps.isEmpty)
        let shown = await harness.overlay.states
        #expect(shown.contains { $0.0 == .interrupted && $0.1 == refusal })
        // The sentence stays up for as long as an error does; the pill is never told "idle" over it earlier.
        let firstIdle = shown.firstIndex { $0.0 == .idle }
        let refusalIndex = shown.firstIndex { $0.1 == refusal }
        if let firstIdle, let refusalIndex {
            #expect(refusalIndex < firstIdle)
        }
        await harness.coordinator.stop()
    }

    @Test("The sentence of a refusal outlasts the plain interruption time")
    func refusalIsHeldAsLongAsAnError() async {
        let refusal = SuspiciousScreenTextPolicy.refusal
        let click = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))
        let router = FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.action(click)])) }
        let gate = FakeStepGate { _, _ in .block(reason: refusal) }
        let harness = LoopTestHarness(router: router, gate: gate, configuration: Self.silent)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("preenche o formulário"))
        await harness.time.waitForSleepers(1)

        // The plain interruption (120 ms here) is over, the refusal's own hold (3 s) is not.
        harness.time.advance(by: .milliseconds(200))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await harness.coordinator.state == .interrupted)
        harness.time.advance(by: .seconds(3))
        _ = await waitUntil { await harness.coordinator.state == .idle }
        #expect(await harness.coordinator.state == .idle)
        await harness.coordinator.stop()
    }

    @Test("Declining a confirmation is answered on the pill, not only aloud")
    func declinedConfirmationIsShown() async {
        let step = LoopTestFixtures.step(
            .click(target: .element(ElementID(rawValue: "e3")), button: .left, count: 1), risk: .medium
        )
        let gate = FakeStepGate { step, _ in
            .confirm(request: ConfirmationRequest(
                id: UUID(), summary: "Confirmar ação?", risk: .medium, step: step,
                expiresAt: Date().addingTimeInterval(60)
            ))
        }
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let overlay = LoopFakeOverlay(confirmationBehavior: .deny())
        let harness = LoopTestHarness(router: router, gate: gate, overlay: overlay, configuration: Self.silent)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("apaga"))

        #expect(await harness.executor.executedSteps.isEmpty)
        #expect(await overlay.states.contains { $0.1 == appText("Ok, não fiz isso.", "OK, I didn't do that.") })
        await harness.coordinator.stop()
    }
}
