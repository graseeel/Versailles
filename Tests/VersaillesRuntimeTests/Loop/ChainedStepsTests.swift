import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// A local plan does not stop to read the screen between steps that need no element of it, and ends before reading
/// what its last step did.
@Suite("Chained steps", .timeLimit(.minutes(5)))
struct ChainedStepsTests {
    private static let notes = LoopTestFixtures.sampleApp
    private static let open = LoopTestFixtures.step(.openApplication(name: "Notes"), origin: .fastPath)

    private static func press(_ key: String, _ modifiers: Set<Modifier> = [.command]) -> ActionStep {
        LoopTestFixtures.step(.press(combo(key, modifiers)), origin: .fastPath)
    }

    private static func harness(
        _ steps: [ActionStep], observer: FakeObserver, executor: FakeStepExecutor? = nil
    ) -> LoopTestHarness {
        let executor = executor ?? FakeStepExecutor { step in
            var result = ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            if case .openApplication = step.action { result.openedApplication = notes }
            return result
        }
        return LoopTestHarness(
            observer: observer,
            router: FakeTurnRouter { _, _ in .local(steps: steps, spokenReply: nil) },
            executor: executor
        )
    }

    private static func ready(_ observer: FakeObserver) async {
        await observer.answerReadiness { app in
            .ready(ObservationUpdate(snapshot: LoopTestFixtures.snapshot(), generation: 2))
        }
    }

    private func run(_ harness: LoopTestHarness) async {
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre as notas e cria uma nota"))
    }

    @Test func aShortcutThatLeavesThePageRunsWithoutAnyReadingInBetween() async {
        let observer = FakeObserver()
        await Self.ready(observer)
        let harness = Self.harness([Self.open, Self.press("n")], observer: observer)
        await run(harness)
        #expect(await harness.executor.executedSteps.count == 2)
        #expect(await observer.readinessAsked.map(\.app) == [Self.notes])
        #expect(await observer.readinessAsked.map(\.forTyping) == [false])
        // One reading behind the last step, none between the two.
        #expect(await waitUntil { await observer.reobserveActions.count == 1 })
        #expect(await observer.reobserveActions == [Self.press("n").action])
        await harness.coordinator.stop()
    }

    @Test func thePlannerNeverGetsTheShortCheckAsTheScreen() async {
        let observer = FakeObserver()
        // The short check's "screen" has no elements: the planner must not be given that.
        await observer.answerReadiness { _ in
            .ready(ObservationUpdate(snapshot: LoopTestFixtures.snapshot(elements: [], focused: nil)))
        }
        var newNote = Self.press("n")
        newNote.rationale = ActionStep.newItemRationale(for: .note)
        let executor = FakeStepExecutor { step in
            var result = ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            if case .openApplication = step.action { result.openedApplication = Self.notes }
            return result
        }
        let steps = [Self.open, newNote]
        let router = FakeTurnRouter { _, _ in .local(steps: steps, spokenReply: nil) }
        let harness = LoopTestHarness(
            observer: observer, router: router, executor: executor,
            newItemMenuProbe: FixedMenuProbe(title: "New Window")
        )
        await run(harness)
        let context = await router.continuationContexts.first
        #expect(context?.snapshot?.elements.isEmpty == false)
        #expect(await observer.reobserveActions.first == Self.open.action)
        await harness.coordinator.stop()
    }

    @Test func aShortcutThatActsOnThePageReadsTheScreenWithoutTheWait() async {
        let observer = FakeObserver()
        await Self.ready(observer)
        let harness = Self.harness([Self.open, Self.press("l", [.command, .option])], observer: observer)
        await run(harness)
        let readings = await observer.currentCount
        #expect(await harness.executor.executedSteps.count == 2)
        #expect(readings >= 2)
        #expect(await waitUntil { await observer.reobserveActions.count == 1 })
        await harness.coordinator.stop()
    }

    @Test func anApplicationThatDoesNotGetReadyIsReadInFull() async {
        let observer = FakeObserver()
        await observer.answerReadiness { _ in .notReady }
        let harness = Self.harness([Self.open, Self.press("n")], observer: observer)
        await run(harness)
        #expect(await harness.executor.executedSteps.count == 2)
        #expect(await observer.reobserveActions.first == Self.open.action)
        await harness.coordinator.stop()
    }

    @Test func theRequestEndsBeforeTheLastReadingComes() async {
        let observer = FakeObserver()
        let reading = LoopLatch()
        await observer.holdReobserve(on: reading)
        let harness = Self.harness([Self.press("n")], observer: observer)
        await run(harness)
        #expect(await harness.coordinator.state == .idle)
        #expect(await reading.waitUntilEntered())
        await reading.open()
        await harness.coordinator.stop()
    }

    @Test func aFailedReadingBehindIsSaid() async {
        let observer = FakeObserver()
        let reading = LoopLatch()
        await observer.holdReobserve(on: reading, thenThrow: VersaillesError.providerUnavailable("down"))
        let harness = Self.harness([Self.press("n")], observer: observer)
        await run(harness)
        await reading.open()
        #expect(await waitUntil {
            await harness.overlay.states.contains { $0.0 == .error && $0.1?.contains(appText("observar", "read the screen")) == true }
        })
        await harness.coordinator.stop()
    }

    @Test func aNewRequestWaitsForThatReadingInsteadOfTheScreenBeforeIt() async {
        let observer = FakeObserver()
        let reading = LoopLatch()
        await observer.holdReobserve(on: reading)
        let harness = Self.harness([Self.press("n")], observer: observer)
        await run(harness)
        #expect(await reading.waitUntilEntered())
        let second = Task { await run(harness) }
        #expect(await waitUntil { await harness.coordinator.state == .thinking })
        #expect(await harness.executor.executedSteps.count == 1)
        await reading.open()
        await second.value
        #expect(await harness.executor.executedSteps.count == 2)
        await harness.coordinator.stop()
    }

    @Test func otherwiseTheScreenIsReadInFull() async {
        let observer = FakeObserver()
        await Self.ready(observer)
        // Return may confirm a dialog; a shortcut after a shortcut may have opened a window.
        let harness = Self.harness([Self.press("t"), Self.press("n")], observer: observer)
        await run(harness)
        #expect(await observer.readinessAsked.isEmpty)
        #expect(await observer.reobserveActions.first == Self.press("t").action)
        await harness.coordinator.stop()
    }

    @Test func whichNextStepsAreReadOnceTheApplicationIsReady() {
        #expect(AfterStep.goesToTheFocus(.press(combo("escape", []))))
        #expect(AfterStep.goesToTheFocus(.press(combo("down", []))))
        #expect(AfterStep.goesToTheFocus(.scroll(target: .focused, dx: 0, dy: -100)))
        // They act on the very element with the focus.
        for key in ["return", "space", "delete"] { #expect(!AfterStep.goesToTheFocus(.press(combo(key, [])))) }
        #expect(!AfterStep.goesToTheFocus(.press(combo("v", [.command]))))
        #expect(!AfterStep.goesToTheFocus(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)))
    }

    /// Bookmarks a page there too, and nobody knows yet which of the two it will do.
    @Test func whatMayDeleteOnWindowsIsReadInFull() {
        for modifiers in [[Modifier.command], [.control]] as [Set<Modifier>] {
            #expect(!AfterStep.needsNoElement(.press(combo("d", modifiers)), on: .windows))
            #expect(!AfterStep.goesToTheFocus(.press(combo("d", modifiers)), on: .windows))
            #expect(AfterStep.needsNoElement(.press(combo("d", modifiers)), on: .mac))
        }
        #expect(AfterStep.needsNoElement(.press(combo("n", [.command])), on: .windows))
    }

    @Test func whichNextStepsNeedNoElement() {
        #expect(AfterStep.needsNoElement(.press(combo("n", [.command]))))
        #expect(AfterStep.needsNoElement(.press(combo("q", [.command]))))
        #expect(AfterStep.needsNoElement(.typeText(text: "oi", into: .focused)))
        #expect(!AfterStep.needsNoElement(.press(combo("return", []))))
        #expect(!AfterStep.needsNoElement(.press(combo("return", [.command]))))
        #expect(!AfterStep.needsNoElement(.press(combo("v", [.command]))))
        #expect(!AfterStep.needsNoElement(.press(combo("delete", [.command]))))
        #expect(!AfterStep.needsNoElement(.typeText(text: "oi\n", into: .focused)))
        #expect(!AfterStep.needsNoElement(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)))
    }
}

/// Test combos are fixed and valid.
private func combo(_ key: String, _ modifiers: Set<Modifier>) -> KeyCombo {
    try! KeyCombo(key: key, modifiers: modifiers)
}

private struct FixedMenuProbe: NewItemMenuProbing {
    let title: String
    func commandNMenuItemTitle(in app: AppRef, timeout: Duration) async -> String? { title }
}
