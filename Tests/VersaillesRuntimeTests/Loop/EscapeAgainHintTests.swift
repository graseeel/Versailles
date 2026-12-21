import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

// Test 5.1 (21/12/2026): one Esc three seconds into a request did nothing, and the pill stayed on "Pensando" with
// no word that a second Esc was needed. Esc×2 stays on purpose (one Esc belongs to the app in front); the first
// Esc of a running request now shows "Aperte Esc de novo para parar" for the Esc×2 window.

/// Router that parks the turn in `thinking` until the test releases it.
private actor ParkedRouter: TurnRouter {
    let latch = LoopLatch()

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        await latch.enterAndWait()
        try Task.checkCancellation()
        return .ignore
    }
}

private func makeCoordinator(router: any TurnRouter, overlay: LoopFakeOverlay, time: ManualTimeSource) -> SessionCoordinator {
    SessionCoordinator(
        dependencies: .init(
            router: router,
            gate: FakeStepGate(),
            executor: FakeStepExecutor(),
            observer: FakeObserver(),
            voice: FakeVoiceIO(),
            overlay: overlay,
            journal: ActionJournal(),
            eventBus: EventBus()
        ),
        configuration: .init(interruptedDisplayDuration: .milliseconds(60)),
        timeSource: time.source
    )
}

@Suite("The first Esc of a running request says how to stop", .serialized)
struct EscapeAgainHintTests {
    @Test func theFirstEscWhileThinkingShowsTheHintForTheWindowThenRestoresThePill() async {
        let router = ParkedRouter()
        let overlay = LoopFakeOverlay()
        let time = ManualTimeSource()
        let coordinator = makeCoordinator(router: router, overlay: overlay, time: time)
        let turn = Task { await coordinator.runTurn(transcript: LoopTestFixtures.transcript("escreve um texto longo")) }
        #expect(await router.latch.waitUntilEntered())
        #expect(await coordinator.state == .thinking)

        await coordinator.handleUserInputEvent(.escapePressed(Date()))

        let hint = SpokenMessages.pressEscapeAgainToStop()
        let last = await overlay.states.last
        #expect(last?.0 == .thinking)
        #expect(last?.1 == hint)
        #expect(await coordinator.state == .thinking, "one Esc alone does not stop the request")

        // When the Esc×2 window closes, the pill gets its own words back.
        let restored = await time.advanceUntil {
            let states = await overlay.states
            guard let hintIndex = states.lastIndex(where: { $0.1 == hint }) else { return false }
            return states[(hintIndex + 1)...].first.map { $0.0 == .thinking && $0.1 == nil } ?? false
        }
        let shown = await overlay.states.map { "\($0.0.rawValue):\($0.1 ?? "nil")" }
        #expect(restored, "\(shown)")

        await router.latch.open()
        _ = await turn.value
        await coordinator.stop()
    }

    @Test func aSecondEscWithinTheWindowStillStopsTheRequest() async {
        let router = ParkedRouter()
        let overlay = LoopFakeOverlay()
        let time = ManualTimeSource()
        let coordinator = makeCoordinator(router: router, overlay: overlay, time: time)
        let turn = Task { await coordinator.runTurn(transcript: LoopTestFixtures.transcript("escreve um texto longo")) }
        #expect(await router.latch.waitUntilEntered())

        let now = Date()
        await coordinator.handleUserInputEvent(.escapePressed(now))
        await coordinator.handleUserInputEvent(.escapePressed(now.addingTimeInterval(0.25)))
        #expect(await waitUntil(timeout: .seconds(5)) { await coordinator.state == .interrupted })

        await router.latch.open()
        _ = await turn.value
        await coordinator.stop()
    }

    @Test func noHintWhenNoRequestRuns() async {
        let overlay = LoopFakeOverlay()
        let time = ManualTimeSource()
        let coordinator = makeCoordinator(router: FakeTurnRouter { _, _ in .ignore }, overlay: overlay, time: time)
        await coordinator.handleUserInputEvent(.escapePressed(Date()))
        #expect(await overlay.states.allSatisfy { $0.1 != SpokenMessages.pressEscapeAgainToStop() })
        await coordinator.stop()
    }

    @Test func theHintIsInEnglishOnAnEnglishSystem() {
        #expect(SpokenMessages.pressEscapeAgainToStop(preferredLanguages: ["pt-BR"]) == "Aperte Esc de novo para parar")
        #expect(SpokenMessages.pressEscapeAgainToStop(preferredLanguages: ["en-US"]) == "Press Esc again to stop")
    }
}
