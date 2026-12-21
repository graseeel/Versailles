import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport

/// Observer double whose hit-test sees elements that the planner-facing snapshot does not hold
/// (the snapshot was pruned; the raw tree was not). Review item N6.
private actor PrunedHitObserver: DetailedObserver {
    private let update: ObservationUpdate
    private let hits: [Point: ObservedHit]

    init(hits: [Point: ObservedHit]) {
        self.hits = hits
        self.update = ObservationUpdate(snapshot: LoopTestFixtures.snapshot(), generation: 1)
    }

    func currentObservation() async throws -> ObservationUpdate { update }
    func reobserve(after action: Action) async throws -> ObservationUpdate { update }
    func currentGeneration() async -> UInt64 { 1 }
    func validateElementReferences(in action: Action, generation referenceGeneration: UInt64) async throws {}
    func hitTest(_ point: Point) async -> ObservedHit? { hits[point] }

    func currentDetailedObservation() async throws -> ScreenObservation {
        let now = ContinuousClock().now
        return ScreenObservation(
            update: update,
            generation: 1,
            metadata: ObservationMetadata(),
            measurement: ObservationMeasurement(
                kind: .current,
                generation: 1,
                operationStartedAt: now,
                operationFinishedAt: now,
                snapshotStartedAt: now,
                snapshotFinishedAt: now,
                snapshotDuration: .zero,
                emittedElementCount: 0,
                snapshotTruncated: false,
                imageIncluded: false
            )
        )
    }

    func reobserveDetailed(after action: Action) async throws -> ScreenObservation {
        try await currentDetailedObservation()
    }

    nonisolated func measurementEvents() async -> AsyncStream<ObservationMeasurement> {
        AsyncStream { _ in }
    }
}

private func hit(_ id: String, ownUI: Bool = false) -> ObservedHit {
    ObservedHit(
        id: ElementID(rawValue: id),
        owner: LoopTestFixtures.sampleApp,
        isOwnVersaillesUI: ownUI,
        isSecure: false,
        role: .button,
        rawRole: "AXButton",
        generation: 1
    )
}

private func run(_ action: Action, hits: [Point: ObservedHit]) async -> (executed: Int, Void) {
    let step = LoopTestFixtures.step(action)
    let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
    let executor = FakeStepExecutor()
    let bus = EventBus()
    let coordinator = SessionCoordinator(
        dependencies: .init(
            router: router,
            gate: FakeStepGate(),
            executor: executor,
            observer: PrunedHitObserver(hits: hits),
            voice: FakeVoiceIO(),
            overlay: LoopFakeOverlay(),
            journal: ActionJournal(),
            eventBus: bus
        ),
        configuration: .init(turnTimeLimit: .seconds(30), interruptedDisplayDuration: .milliseconds(60))
    )
    await coordinator.runTurn(transcript: LoopTestFixtures.transcript("faz"))
    let executed = await executor.executedSteps.count
    await coordinator.stop()
    return (executed, ())
}

@Suite("Point on an element the reading cut away", .serialized)
struct PrunedPointHitTests {
    private let here = Point(x: 10, y: 20)
    private let there = Point(x: 30, y: 40)

    @Test("A click on an element seen at the point but cut from the reading is refused, not sent")
    func clickIsRefused() async {
        let result = await run(.click(target: .point(here), button: .left, count: 1), hits: [here: hit("pruned-1")])
        #expect(result.executed == 0)
    }

    @Test("A drag whose origin or destination is an element cut from the reading is refused")
    func dragIsRefusedAtEitherEnd() async {
        let origin = await run(.drag(from: here, to: there), hits: [here: hit("pruned-1")])
        #expect(origin.executed == 0)
        let destination = await run(.drag(from: here, to: there), hits: [there: hit("pruned-2")])
        #expect(destination.executed == 0)
    }

    @Test("Typing at such a point is refused")
    func typingIsRefused() async {
        let result = await run(.typeText(text: "x", into: .point(here)), hits: [here: hit("pruned-1")])
        #expect(result.executed == 0)
    }

    @Test("An element that is in the reading still lets the click through")
    func knownElementStillWorks() async {
        let result = await run(.click(target: .point(here), button: .left, count: 1), hits: [here: hit("e1")])
        #expect(result.executed == 1)
    }

    @Test("A point with nothing under it (desktop, Dock) keeps its behaviour")
    func emptyPointStillWorks() async {
        let result = await run(.click(target: .point(here), button: .left, count: 1), hits: [:])
        #expect(result.executed == 1)
    }

    @Test("Scrolling at such a point is not touched by this rule")
    func scrollIsNotAffected() async {
        let result = await run(.scroll(target: .point(here), dx: 0, dy: 1), hits: [here: hit("pruned-1")])
        #expect(result.executed == 1)
    }
}
