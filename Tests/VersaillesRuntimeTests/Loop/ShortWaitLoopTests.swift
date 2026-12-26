import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

private let calculator = AppRef(bundleID: "com.example.sums", name: "Contas", pid: 7)

private final class Times: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [(String, Duration)] = []
    func add(_ name: String, _ at: Duration) { lock.withLock { stored.append((name, at)) } }
    subscript(_ name: String) -> Duration? { lock.withLock { stored.first { $0.0 == name }?.1 } }
}

/// "Abre X e calcula…": the key after the opening goes out as soon as the application is ready.
@Suite("Between opening and the next key", .timeLimit(.minutes(5)))
struct OpenThenKeyTests {
    private func gap(
        wasRunning: Bool?, hasWindow: Bool = true, isPage: Bool = true, origin: ActionOrigin = .fastPath
    ) async throws -> (Duration, String?) {
        let time = SteppedObservationClock()
        let started = time.now
        let focus = ScreenElement(id: ElementID(rawValue: "focus"), role: .group, rawRole: "AXGroup",
                                  frame: Rect(x: 10, y: 10, width: 100, height: 40), isFocused: true, app: calculator)
        let window = Rect(x: 0, y: 0, width: 300, height: 400)
        let reader = StagedReader(.init(front: calculator, title: "Velha", window: window, focus: focus, isPage: isPage), clock: time)
        var configuration = ScreenObserverConfiguration(ownProcessID: -1, frontmostLookupTimeout: .seconds(60))
        configuration.notificationsEndWait = false
        configuration.pageScanQuery = nil // read in the background: here it would only move the clock
        let observer = ScreenObserver(accessibilityReader: reader, screenSource: FakeScreenSource(), configuration: configuration,
                                      observationClock: time)
        let steps: [Action] = [.openApplication(name: "Contas"), .press(try KeyCombo(key: "escape"))]
        let times = Times()
        let titles = Times()
        let executor = FakeStepExecutor { step in
            var result = ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            if case .openApplication = step.action {
                result.openedApplication = calculator
                result.openedApplicationWasRunning = wasRunning
                times.add("open", started.duration(to: time.now))
                // What was on the screen before is of no use from here on.
                reader.change { ($0.title, $0.window) = ("Nova", hasWindow ? window : nil) }
                if !hasWindow { time.after(.milliseconds(250)) { reader.change { $0.window = window } } }
            } else {
                times.add("key", started.duration(to: time.now))
            }
            return result
        }
        let gate = FakeStepGate { step, context in
            if case .press = step.action, let title = context.snapshot?.windowTitle { titles.add(title, .zero) }
            return .allow
        }
        let coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
            router: FakeTurnRouter { _, _ in .local(steps: steps.map { LoopTestFixtures.step($0, origin: origin) }, spokenReply: nil) },
            gate: gate, executor: executor, observer: observer, voice: FakeVoiceIO(),
            overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus()))
        await time.run { await coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre as contas e limpa")) }
        await coordinator.stop()
        await observer.stop()
        return (try #require(times["key"]) - (try #require(times["open"])), titles["Nova"] == nil ? nil : "Nova")
    }

    @Test func anApplicationAlreadyOpenTakesTheKeyAtOnce() async throws {
        let (gap, title) = try await gap(wasRunning: true)
        #expect(gap < .milliseconds(120), "\(gap)")
        #expect(title == "Nova", "the key is judged on the window in front now")
    }

    @Test func oneJustStartedOrUnknownIsWaitedForAsBefore() async throws {
        for wasRunning in [false, nil] {
            let (gap, title) = try await gap(wasRunning: wasRunning)
            #expect(gap >= .milliseconds(450), "\(gap)")
            #expect(title == "Nova")
        }
    }

    @Test("one just started, and a step a model chose, go on once the window says nothing more", arguments: [
        (false, ActionOrigin.fastPath, 340), (false, .planner, 340), (true, .planner, 160),
    ])
    func goesOnOnceTheWindowIsQuiet(wasRunning: Bool, origin: ActionOrigin, limit: Int) async throws {
        let (gap, title) = try await gap(wasRunning: wasRunning, isPage: false, origin: origin)
        #expect(gap < .milliseconds(limit), "\(gap)")
        #expect(title == "Nova", "judged on the window in front now")
    }

    @Test func oneWithNoWindowYetIsWaitedForAsBefore() async throws {
        let (gap, title) = try await gap(wasRunning: true, hasWindow: false)
        #expect(gap >= .milliseconds(450), "\(gap)")
        #expect(title == "Nova")
    }
}

/// The application changes its focus or window after it looked ready: the executor sends nothing to the old one.
@Suite("A key refused after the opening", .timeLimit(.minutes(5)))
struct KeyAgainTests {
    /// The keys tried, the errors shown and the readings, with a key refused `refusals` times.
    private func keys(refusals: Int, opening: Action = .openApplication(name: "Contas")) async throws -> (tried: Int, failed: Bool, read: Int) {
        let count = Counter()
        let executor = FakeStepExecutor { step in
            guard case .press = step.action else {
                var result = ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
                (result.openedApplication, result.openedApplicationWasRunning) = (LoopTestFixtures.sampleApp, true)
                return result
            }
            guard count.next() <= refusals else {
                return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            }
            return ActionExecutionResult(step: step, outcome: .failed(reason: "focus moved"), duration: .zero,
                                         effectApplied: false, targetChanged: true)
        }
        let observer = FakeObserver()
        let steps = [opening, .press(try KeyCombo(key: "escape"))]
        let harness = LoopTestHarness(
            observer: observer,
            router: FakeTurnRouter { _, _ in .local(steps: steps.map { LoopTestFixtures.step($0, origin: .fastPath) }, spokenReply: nil) },
            executor: executor)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre as contas e limpa"))
        let failed = await harness.overlay.states.contains { $0.0 == .error }
        let read = await observer.reobserveActions.count
        await harness.coordinator.stop()
        return (count.value, failed, read)
    }

    @Test func isTriedOnceMoreOnTheScreenReadAfterTheWholeWait() async throws {
        let once = try await keys(refusals: 1)
        #expect(once.tried == 2 && !once.failed)
        #expect(once.read >= 2, "read again after the refusal, before the second try")
        let twice = try await keys(refusals: 2)
        #expect(twice.tried == 2 && twice.failed)
    }

    @Test func onlyRightAfterAnOpening() async throws {
        let other = try await keys(refusals: 1, opening: .wait(milliseconds: 1))
        #expect(other.tried == 1 && other.failed)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func next() -> Int { lock.withLock { count += 1; return count } }
}

/// "Clica no primeiro vídeo": the request ends when the page shows that the click worked.
@Suite("The last click of a request", .timeLimit(.minutes(5)))
struct LastClickTests {
    private static let click = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)

    private static func harness(_ steps: [ActionStep], _ observer: FakeObserver) -> LoopTestHarness {
        LoopTestHarness(observer: observer, router: FakeTurnRouter { _, _ in .local(steps: steps, spokenReply: nil) },
                        executor: FakeStepExecutor())
    }

    private func run(_ harness: LoopTestHarness) async {
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("clica no primeiro vídeo"))
    }

    @Test func endsOnTheFirstSignWithTheReadingStillUnderWay() async {
        let observer = FakeObserver()
        let reading = LoopLatch(), change = LoopLatch()
        await observer.holdReobserve(on: reading)
        await observer.answerChange(.title, on: change)
        await change.open()
        let harness = Self.harness([LoopTestFixtures.step(Self.click)], observer)
        // The reading does not end before the request does: only the sign can end it.
        let first = Task { await run(harness) }
        #expect(await reading.waitUntilEntered())
        guard await waitUntil({ await harness.coordinator.state == .idle }) else {
            Issue.record("the request waited for the reading")
            await reading.open()
            return await first.value
        }
        await first.value
        #expect(await observer.watched == [ElementID(rawValue: "e1")])
        // The next request waits for the screen the click left.
        let second = Task { await run(harness) }
        #expect(await waitUntil { await harness.coordinator.state == .thinking })
        #expect(await harness.executor.executedSteps.count == 1)
        await reading.open()
        await second.value
        #expect(await harness.executor.executedSteps.count == 2)
        await harness.coordinator.stop()
    }

    @Test func withNoSignItEndsWithTheReadingAsBefore() async {
        let observer = FakeObserver()
        let reading = LoopLatch(), change = LoopLatch()
        await observer.holdReobserve(on: reading)
        await observer.answerChange(nil, on: change)
        await change.open()
        let harness = Self.harness([LoopTestFixtures.step(Self.click)], observer)
        let turn = Task { await run(harness) }
        #expect(await reading.waitUntilEntered())
        #expect(await harness.coordinator.state == .acting)
        await reading.open()
        await turn.value
        #expect(await harness.coordinator.state == .idle)
        #expect(await observer.reobserveActions == [Self.click])
        await harness.coordinator.stop()
    }

    @Test func aScreenThatCannotBeReadIsStillSaid() async {
        let observer = FakeObserver()
        let reading = LoopLatch(), change = LoopLatch()
        await observer.holdReobserve(on: reading, thenThrow: VersaillesError.providerUnavailable("down"))
        await observer.answerChange(nil, on: change)
        await change.open()
        await reading.open()
        let harness = Self.harness([LoopTestFixtures.step(Self.click)], observer)
        await run(harness)
        #expect(await harness.overlay.states.contains { $0.0 == .error && $0.1?.contains(appText("observar a tela", "read the screen")) == true })
        await harness.coordinator.stop()
    }

    @Test func interruptingEndsBothWaits() async {
        let observer = FakeObserver()
        let reading = LoopLatch(), change = LoopLatch()
        await observer.holdReobserve(on: reading)
        await observer.answerChange(.title, on: change)
        let harness = Self.harness([LoopTestFixtures.step(Self.click)], observer)
        let turn = Task { await run(harness) }
        #expect(await reading.waitUntilEntered())
        let stopped = Task { await harness.coordinator.interrupt(source: .escapeKey) }
        #expect(await waitUntil { await harness.coordinator.state == .interrupted })
        await reading.open()
        await change.open()
        await stopped.value
        await turn.value
        #expect(await harness.executor.executedSteps.count == 1)
        await harness.coordinator.stop()
    }

    @Test func aClickWithAStepAfterItKeepsTheFullReading() async {
        let observer = FakeObserver()
        let change = LoopLatch()
        await observer.answerChange(.title, on: change)
        await change.open()
        let second = Action.click(target: .element(ElementID(rawValue: "e3")), button: .left, count: 1)
        let harness = Self.harness([LoopTestFixtures.step(Self.click), LoopTestFixtures.step(second)], observer)
        await run(harness)
        #expect(await observer.watched == [ElementID(rawValue: "e3")])
        #expect(await observer.reobserveActions.first == Self.click)
        await harness.coordinator.stop()
    }
}
