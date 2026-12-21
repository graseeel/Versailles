import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore

// A proposal (20/12/2026), applied later: while the shortcut is held, the panel hands each partial to
// the session for speculation only. The panel already shows the partials and runs the early clauses itself, so the
// session must never act on them nor publish them again.
@Suite("Speculation on held partials")
struct HeldPartialSpeculationTests {
    @Test func aHeldPartialIsSpeculatedButNeverActsNorIsPublishedAgain() async {
        let router = FakeTurnRouter { _, _ in .ignore }
        let harness = LoopTestHarness(router: router)
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.speculate(partial: LoopTestFixtures.transcript("abre as notas e escreve", isFinal: false))

        #expect(await router.speculatedTexts == ["abre as notas e escreve"])
        #expect(await router.routedTranscripts.isEmpty)
        #expect(await harness.executor.executedSteps.isEmpty)
        let published = await collector.events.filter { if case .transcript = $0 { true } else { false } }
        #expect(published.isEmpty)
        await collector.stop()
    }

    /// Round 2 (orchestrator, 20/12/2026): while a turn runs (an early clause, or the final), a held partial is
    /// not speculated: the draft would be made over a screen that turn is changing, and paid for in vain.
    @Test func aHeldPartialWhileATurnRunsIsNotSpeculated() async {
        let router = FakeTurnRouter { _, _ in
            try await Task.sleep(for: .milliseconds(400))
            return .ignore
        }
        let harness = LoopTestHarness(router: router)
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("abre as notas", isFinal: true))
        for _ in 0..<200 where await router.routedTranscripts.isEmpty {
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(await router.routedTranscripts.count == 1, "the turn is running")

        await harness.coordinator.speculate(partial: LoopTestFixtures.transcript("abre as notas e escreve", isFinal: false))

        #expect(await router.speculatedTexts.isEmpty)
    }

    @Test func aFinalHandedOverAsAPartialIsIgnored() async {
        let router = FakeTurnRouter { _, _ in .ignore }
        let harness = LoopTestHarness(router: router)

        await harness.coordinator.speculate(partial: LoopTestFixtures.transcript("abre as notas", isFinal: true))

        #expect(await router.speculatedTexts.isEmpty)
        #expect(await router.routedTranscripts.isEmpty)
    }
}
