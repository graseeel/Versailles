import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// The panel runs a request with `runTurn` and never calls `beginListening`: every request turns the observation on
/// before its first step and off when it ends, however it ends.
@Suite("Observation per request")
struct ObservationPerRequestTests {
    private let step = LoopTestFixtures.step(
        .click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1), origin: .fastPath
    )

    private func router() -> FakeTurnRouter {
        let step = step
        return FakeTurnRouter { _, _ in .local(steps: [step], spokenReply: nil) }
    }

    private func turnedOff(_ observer: FakeObserver) async -> Bool {
        await waitUntil(timeout: .seconds(10).ceilingOnCI) { await observer.endCount >= 1 }
    }

    @Test func onBeforeTheFirstStepAndOffAtTheEnd() async {
        let observer = FakeObserver()
        let atTheStep = LoopLatch()
        let executor = FakeStepExecutor { step in
            let on = await observer.beginCount
            let off = await observer.endCount
            #expect(on == 1 && off == 0, "begin=\(on) end=\(off)")
            await atTheStep.open()
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        }
        let harness = LoopTestHarness(observer: observer, router: router(), executor: executor)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("enviar"))
        #expect(await executor.executedSteps.count == 1)
        #expect(await turnedOff(observer))
        await harness.coordinator.stop()
    }

    @Test func offWhenTheRequestIsCancelled() async {
        let observer = FakeObserver()
        let executor = FakeStepExecutor(stepDelay: .seconds(30))
        let harness = LoopTestHarness(observer: observer, router: router(), executor: executor)
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("enviar")) }
        #expect(await waitUntil { await executor.executedSteps.count == 1 })
        #expect(await observer.beginCount == 1)
        await harness.coordinator.interrupt(source: .escapeKey)
        await turn.value
        #expect(await turnedOff(observer))
        await harness.coordinator.stop()
    }

    @Test func offWhenTheRequestFails() async {
        let observer = FakeObserver()
        let router = FakeTurnRouter { _, _ in throw VersaillesError.providerUnavailable("down") }
        let harness = LoopTestHarness(observer: observer, router: router)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("enviar"))
        #expect(await observer.beginCount == 1)
        #expect(await turnedOff(observer))
        await harness.coordinator.stop()
    }

    @Test func onAsTheCapsuleOpensAndOffWhenItClosesWithoutARequest() async {
        let observer = FakeObserver()
        let harness = LoopTestHarness(observer: observer, router: router())
        await harness.coordinator.beginPanelSpeech(handsOverPartials: false)
        #expect(await waitUntil { await observer.beginCount == 1 })
        #expect(await observer.endCount == 0)
        await harness.coordinator.cancelPanelSpeech()
        #expect(await turnedOff(observer))
        await harness.coordinator.stop()
    }
}
