import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// End to end through the real FastPath and router, on manual time: what the person gets when they say "continua
/// rolando pra baixo até eu falar pare", and "mais" right after a scroll. Uses only what existed before the
/// continuous loop, so the same file runs on the code before it (the red proof).
@Suite("Continuous scroll and scroll follow-up, end to end", .timeLimit(.minutes(5)))
struct ContinuousScrollRequestTests {
    /// A router that is the real one, as the app has it without any model.
    static func realRouter() -> FakeTurnRouter {
        let engine = TurnRouterEngine(fastPath: FastPathEngine())
        return FakeTurnRouter(routeHandler: { transcript, context in
            try await engine.route(transcript: transcript, context: context)
        })
    }

    /// The front window: every real reading starts with it, and it is what a scroll goes to when nothing in it
    /// is a readable area.
    static let window = ScreenElement(
        id: ElementID(rawValue: "e0"), role: .window, rawRole: "AXWindow",
        frame: Rect(origin: Point(x: 0, y: 0), size: Size(width: 800, height: 600)), app: LoopTestFixtures.sampleApp
    )

    /// A page that keeps moving: every re-observation shows other content.
    static func movingPage() -> FakeObserver {
        FakeObserver(
            snapshot: LoopTestFixtures.snapshot(elements: [window, LoopTestFixtures.fieldE2]),
            reobserveHandler: { _, index in
                ObservationUpdate(
                    snapshot: LoopTestFixtures.snapshot(
                        elements: [window, LoopTestFixtures.fieldE2, ContinuousTestPages.row(at: index)]
                    ),
                    generation: UInt64(index + 2)
                )
            }
        )
    }

    static func scrolls(_ executor: FakeStepExecutor) async -> [Action] {
        await executor.executedSteps.map(\.action).filter {
            if case .scroll = $0 { return true }
            return false
        }
    }

    @Test("'mais' within 10 s of a scroll scrolls again")
    func moreRightAfterScrollScrollsAgain() async throws {
        let executor = FakeStepExecutor()
        let harness = LoopTestHarness(
            observer: Self.movingPage(), router: Self.realRouter(), executor: executor
        )
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("rola pra baixo"))
        #expect(await Self.scrolls(executor).count == 1)

        harness.time.advance(by: .seconds(9))
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("mais"))

        let scrolls = await Self.scrolls(executor)
        #expect(scrolls.count == 2)
        #expect(scrolls.first == scrolls.last)
    }

    @Test("'mais um pouco' after a scroll up scrolls up again")
    func moreAfterScrollUpKeepsDirection() async throws {
        let executor = FakeStepExecutor()
        let harness = LoopTestHarness(
            observer: Self.movingPage(), router: Self.realRouter(), executor: executor
        )
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("sobe"))
        harness.time.advance(by: .seconds(3))
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("mais um pouco"))

        let scrolls = await Self.scrolls(executor)
        #expect(scrolls.count == 2)
        guard case let .scroll(_, _, dy)? = scrolls.last else {
            Issue.record("no scroll")
            return
        }
        // Up is a positive dy, as in the grammar.
        #expect(dy > 0)
    }

    @Test("'mais' more than 10 s after the scroll does not scroll")
    func moreAfterWindowDoesNotScroll() async throws {
        let executor = FakeStepExecutor()
        let harness = LoopTestHarness(
            observer: Self.movingPage(), router: Self.realRouter(), executor: executor
        )
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("rola pra baixo"))
        harness.time.advance(by: .seconds(11))
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("mais"))

        #expect(await Self.scrolls(executor).count == 1)
    }

    @Test("'desce' and 'sobe' scroll on their own, with or without a scroll before")
    func shortScrollsNeedNoWindow() async throws {
        let executor = FakeStepExecutor()
        let harness = LoopTestHarness(
            observer: Self.movingPage(), router: Self.realRouter(), executor: executor
        )
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("desce"))
        harness.time.advance(by: .seconds(30))
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("sobe"))

        #expect(await Self.scrolls(executor).count == 2)
    }

    @Test("'continua rolando pra baixo até eu falar pare' keeps scrolling down, step after step")
    func continuousRequestKeepsScrolling() async throws {
        let executor = FakeStepExecutor()
        let harness = LoopTestHarness(observer: Self.movingPage(), router: Self.realRouter(), executor: executor)
        let turn = Task {
            await harness.coordinator.runTurn(
                transcript: LoopTestFixtures.transcript("continua rolando pra baixo até eu falar pare")
            )
        }
        let scrolled = await ContinuousTestTime.pump(harness.time) {
            await Self.scrolls(executor).count >= 3
        }
        #expect(scrolled)
        for action in await Self.scrolls(executor) {
            guard case let .scroll(_, _, dy) = action else { continue }
            #expect(dy < 0)
        }
        await harness.coordinator.interrupt(source: .escapeKey)
        await turn.value
    }
}

/// Pages for the loop tests.
enum ContinuousTestPages {
    /// One row whose frame moves with `index`, as a page under a scroll does.
    static func row(at index: Int) -> ScreenElement {
        ScreenElement(
            id: ElementID(rawValue: "e\(index + 10)"),
            role: .staticText,
            rawRole: "AXStaticText",
            label: "Linha \(index)",
            frame: Rect(origin: Point(x: 0, y: Double(-300 * index)), size: Size(width: 400, height: 20)),
            isEnabled: true,
            isFocused: false,
            isSelected: false,
            actions: [],
            depth: 1,
            app: LoopTestFixtures.sampleApp
        )
    }
}

/// Moves manual time half a second at a time, only while the loop is asleep between steps.
enum ContinuousTestTime {
    /// The turn watchdog always sleeps; a second sleeper is the loop waiting for its next step.
    /// `realTimeout` nil: for something that has to happen, on a machine however slow; the suite's time limit ends the wait.
    static func pump(
        _ time: ManualTimeSource,
        sleepers: Int = 2,
        step: Duration = .milliseconds(500),
        realTimeout: Duration? = SignalWait.limit,
        until condition: @Sendable () async -> Bool
    ) async -> Bool {
        let deadline = realTimeout.map { ContinuousClock.now.advanced(by: $0) }
        while !Task.isCancelled, deadline.map({ ContinuousClock.now < $0 }) ?? true {
            if await condition() { return true }
            if time.sleeperCount >= sleepers { time.advance(by: step) }
            // On every turn, moved or not: what was just woken, and whatever is awaited, needs the thread this loop is on. With more
            // sleepers than the two it looks for, a loop that only moved time never let go of it.
            try? await Task.sleep(for: .milliseconds(1))
        }
        return await condition()
    }
}
