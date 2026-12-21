import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport

private let textEdit = AppRef(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 42)
private let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 7)

private let button = ElementID(rawValue: "e1")
private let canvas = ElementID(rawValue: "e2")
private let field = ElementID(rawValue: "e3")

private func makeSnapshot() -> AccessibilitySnapshot {
    AccessibilitySnapshot(
        app: textEdit,
        windowTitle: "Document",
        elements: [
            ScreenElement(
                id: button, role: .button, rawRole: "AXButton", title: "Save",
                frame: Rect(x: 100, y: 200, width: 80, height: 30), isEnabled: true,
                actions: ["AXPress"], app: textEdit
            ),
            ScreenElement(
                id: canvas, role: .group, rawRole: "AXGroup", title: "Canvas",
                frame: Rect(x: 300, y: 400, width: 100, height: 60), isEnabled: true,
                actions: [], app: textEdit
            ),
            ScreenElement(
                id: field, role: .textField, rawRole: "AXTextField", value: "",
                frame: Rect(x: 50, y: 60, width: 200, height: 24), isEnabled: true, isFocused: true,
                actions: [], app: textEdit
            ),
        ],
        capturedAt: Date(timeIntervalSince1970: 1_000),
        focusedElement: field
    )
}

/// Activating an application brings it to the front of the fake reader, unless told not to.
private final class SwitchingApplications: ApplicationController, @unchecked Sendable {
    let base = FakeApplicationController(runningApplications: [textEdit, finder])
    private let reader: FakeAccessibilityReader
    private let snapshot: AccessibilitySnapshot
    private let bringsToFront: Bool

    init(reader: FakeAccessibilityReader, snapshot: AccessibilitySnapshot, bringsToFront: Bool) {
        self.reader = reader
        self.snapshot = snapshot
        self.bringsToFront = bringsToFront
    }

    func open(application: String) async throws -> AppRef { try await base.open(application: application) }
    func open(url: URL) async throws { try await base.open(url: url) }
    func runningApplications() async throws -> [AppRef] { try await base.runningApplications() }

    func activate(_ app: AppRef) async throws {
        try await base.activate(app)
        if bringsToFront { reader.setSnapshots([snapshot], frontmost: app) }
    }
}

private struct Harness {
    let input = FakeInputDriver()
    let reader: FakeAccessibilityReader
    let apps: SwitchingApplications
    let guide = FakePointerGuide()
    let inserter: FakeTextInserter
    let clock = RecordingClock()
    let executor: ActionExecutor
    let snapshot = makeSnapshot()

    init(
        typing: TypingMode = .fastTyping,
        visibility: ActionVisibility = .foreground,
        front: AppRef = textEdit,
        activationBringsToFront: Bool = true,
        inserter: FakeTextInserter = FakeTextInserter(),
        guide: FakePointerGuide? = nil,
        withInserter: Bool = true,
        inputOverride: (any InputDriver)? = nil,
        clockOverride: (any Clock<Duration>)? = nil
    ) {
        let snapshot = self.snapshot
        self.reader = FakeAccessibilityReader(snapshots: [snapshot], frontmost: front)
        self.apps = SwitchingApplications(reader: reader, snapshot: snapshot, bringsToFront: activationBringsToFront)
        self.inserter = inserter
        let pointer = guide ?? self.guide
        self.executor = ActionExecutor(
            input: inputOverride ?? input,
            applications: apps,
            accessibility: reader,
            textInserter: withInserter ? inserter : nil,
            pointerGuide: pointer,
            clock: clockOverride ?? clock,
            style: { ActionStyle(typingMode: typing, visibility: visibility) }
        )
    }

    func run(_ action: Action, approving id: ElementID?) async -> ActionExecutionResult {
        let step = ActionStep(id: UUID(), action: action, origin: .planner)
        let target = snapshot.elements.first { $0.id == id }
        return await executor.executeStep(step, approvedTarget: target)
    }

    func typed() -> String {
        input.recordedPrimitives().compactMap { primitive -> String? in
            if case let .typeText(text) = primitive { text } else { nil }
        }.joined()
    }

    func typeCalls() -> Int {
        input.recordedPrimitives().filter { if case .typeText = $0 { true } else { false } }.count
    }
}

private func clickCanvas() -> Action { .click(target: .element(canvas), button: .left, count: 1) }
private func type(_ text: String) -> Action { .typeText(text: text, into: .element(field)) }

@Suite("Fast typing")
struct FastTypingExecutorTests {
    @Test func typesForRealAndFastWithTheAccentsIntact() async {
        let harness = Harness()
        let phrase = "Não, você já fez a ação às 10h"

        let result = await harness.run(type(phrase), approving: field)

        #expect(result.outcome == .success)
        #expect(harness.typed() == phrase)
        // Blocks of one keyboard event each, with no wait (orchestrator, 20/12/2026, round 2; it was one
        // character every 50 ms): "Não, você já fez a a" and "ção às 10h".
        #expect(harness.typeCalls() == 2)
        #expect(harness.clock.sleeps.isEmpty)
        #expect(harness.clock.totalSlept < .seconds(3))
        #expect(result.inputLevel == .keys)
        #expect(harness.inserter.recordedInsertions().isEmpty)
    }

    @Test func longerTextSpeedsUpInsteadOfTakingLonger() async {
        let harness = Harness()
        let text = String(repeating: "texto de teste ", count: 20)  // 300 characters

        let result = await harness.run(type(text), approving: field)

        #expect(result.outcome == .success)
        #expect(harness.typed() == text)
        #expect(harness.typeCalls() < text.count)
        #expect(harness.clock.totalSlept <= .seconds(3))
    }

    @Test func textBeyondTheLimitIsInsertedAtOnceEvenInTypingMode() async {
        let harness = Harness()
        let text = String(repeating: "x", count: 900)

        let result = await harness.run(type(text), approving: field)

        #expect(result.outcome == .success)
        #expect(harness.inserter.recordedInsertions() == [text])
        #expect(harness.typeCalls() == 0)
        #expect(result.inputLevel == .accessibility)
    }

    @Test func accentsAreNotSplitAcrossGroupsEvenWhenTheTextArrivesDecomposed() async {
        let harness = Harness()
        let text = String(repeating: "ac\u{0327}a\u{0303}o ", count: 40)

        _ = await harness.run(type(text), approving: field)

        let groups = harness.input.recordedPrimitives().compactMap { primitive -> String? in
            if case let .typeText(text) = primitive { text } else { nil }
        }
        #expect(groups.joined() == text.precomposedStringWithCanonicalMapping)
        for group in groups {
            #expect(group.unicodeScalars.first?.properties.generalCategory != .nonspacingMark)
        }
    }

    @Test func theVisibleCursorShowsTypingAndIsRemovedAtTheEnd() async {
        let harness = Harness()

        _ = await harness.run(type("oi"), approving: field)

        let calls = harness.guide.recordedCalls()
        #expect(calls == [.beginTyping(Point(x: 150, y: 72)), .finish])
    }

    @Test func aTypingThatFailsBeforeAnyKeyIsNotMarkedApplied() async {
        let result = await Harness(front: finder, activationBringsToFront: false)
            .run(type("oi"), approving: field)

        #expect(result.effectApplied == false)
    }
}

@Suite("Paste only")
struct PasteExecutorTests {
    @Test func theTextGoesToTheApplicationOfTheApprovedElement() async {
        let harness = Harness(typing: .paste)
        let text = "Não, você já fez a ação às 10h"

        let result = await harness.run(type(text), approving: field)

        #expect(result.outcome == .success)
        #expect(harness.inserter.recordedInsertions() == [text])
        #expect(harness.inserter.recordedApplications() == [textEdit])
        #expect(harness.input.recordedPrimitives().isEmpty)
        #expect(harness.clock.sleeps.isEmpty)
        #expect(result.inputLevel == .accessibility)
        #expect(result.effectApplied)
    }

    @Test func aLineBreakIsTheReturnKeyAndNotAUnicodeCharacter() async throws {
        let harness = Harness()

        let result = await harness.run(type("oi\ntchau"), approving: field)

        #expect(result.outcome == .success)
        let returnKey = try KeyCombo(key: "return")
        let primitives = harness.input.recordedPrimitives()
        #expect(primitives.filter { $0 == .press(returnKey) }.count == 1)
        #expect(harness.typed() == "oitchau")
        #expect(!harness.typed().contains("\n"))
        // Return sits between the two lines.
        let index = try #require(primitives.firstIndex(of: .press(returnKey)))
        #expect(primitives[..<index].allSatisfy { if case .typeText = $0 { true } else { false } })
        #expect(index == 1, "\"oi\" goes as one block, then Return")
        #expect(result.inputLevel == .keys)
    }

    @Test func windowsAndOldMacLineBreaksAreOneReturnEach() async throws {
        let harness = Harness()

        _ = await harness.run(type("a\r\nb\rc"), approving: field)

        let returnKey = try KeyCombo(key: "return")
        #expect(harness.input.recordedPrimitives().filter { $0 == .press(returnKey) }.count == 2)
        #expect(harness.typed() == "abc")
    }

    @Test func theBurstFallbackAlsoPressesReturnForLineBreaks() async throws {
        let inserter = FakeTextInserter(behavior: .failing(TextInsertionError.notApplied("not settable")))
        let harness = Harness(typing: .paste, inserter: inserter)

        _ = await harness.run(type("a\nb"), approving: field)

        let returnKey = try KeyCombo(key: "return")
        #expect(harness.input.recordedPrimitives() == [.typeText("a"), .press(returnKey), .typeText("b")])
    }

    @Test func pasteModeHandsLineBreaksToTheInserterUntouched() async {
        let harness = Harness(typing: .paste)

        _ = await harness.run(type("a\nb"), approving: field)

        #expect(harness.inserter.recordedInsertions() == ["a\nb"])
        #expect(harness.input.recordedPrimitives().isEmpty)
    }

    @Test func whenTheFieldCannotTakeItThePlainTextIsSentInOneBurst() async {
        let inserter = FakeTextInserter(behavior: .failing(TextInsertionError.notApplied("not settable")))
        let harness = Harness(typing: .paste, inserter: inserter)

        let result = await harness.run(type("olá"), approving: field)

        #expect(result.outcome == .success)
        #expect(harness.input.recordedPrimitives() == [.typeText("olá")])
        #expect(result.inputLevel == .keys)
    }

    @Test func anUnknownOutcomeNeverWritesTheTextASecondTime() async {
        let inserter = FakeTextInserter(behavior: .failing(VersaillesError.providerUnavailable("not confirmed")))
        let harness = Harness(typing: .paste, inserter: inserter)

        let result = await harness.run(type("olá"), approving: field)

        #expect(result.outcome == .failed(reason: "not confirmed"))
        #expect(harness.input.recordedPrimitives().isEmpty)
    }

    @Test func withoutAnInserterItIsOneBurstNotLetterByLetter() async {
        let harness = Harness(typing: .paste, withInserter: false)

        let result = await harness.run(type("olá, mundo"), approving: field)

        #expect(result.outcome == .success)
        #expect(harness.input.recordedPrimitives() == [.typeText("olá, mundo")])
        #expect(harness.clock.sleeps.isEmpty)
    }

    @Test func aSecureFieldRefusalFromTheInserterStopsTheStep() async {
        let inserter = FakeTextInserter(behavior: .failing(VersaillesError.invalidInput("secure field")))
        let harness = Harness(typing: .paste, inserter: inserter)

        let result = await harness.run(type("segredo"), approving: field)

        #expect(result.outcome == .failed(reason: "secure field"))
        #expect(harness.input.recordedPrimitives().isEmpty)
    }
}

@Suite("Foreground and background")
struct VisibilityExecutorTests {
    /// Lets the executor run until the visible cursor is travelling, then reports whether it got there.
    private func waitForTravel(_ guide: FakePointerGuide) async -> Bool {
        for _ in 0..<100_000 {
            if guide.recordedCalls().contains(where: { if case .travel = $0 { true } else { false } }) { return true }
            await Task.yield()
        }
        return false
    }

    /// Hulot (21/12/2026): the real click gives the cursor at most `pointerArrivalCap` (40 ms), then goes out
    /// while the cursor is still on its way; the step still lets the cursor arrive before removing it.
    @Test func theRealClickWaitsForTheVisibleCursorOnlyBriefly() async {
        let guide = FakePointerGuide(holdTravel: true)
        let harness = Harness(guide: guide)

        let running = Task { await harness.run(clickCanvas(), approving: canvas) }
        #expect(await waitForTravel(guide))
        var clicked = false
        for _ in 0..<2_000 where !clicked {
            clicked = !harness.input.recordedPrimitives().isEmpty
            if !clicked { try? await Task.sleep(for: .milliseconds(5)) }
        }
        // Still travelling, yet the mouse was used once the cap had passed.
        #expect(clicked)
        #expect(!guide.recordedCalls().contains(.finish))

        guide.releaseTravel()
        let result = await running.value

        #expect(result.outcome == .success)
        #expect(harness.input.recordedPrimitives() == [.click(button: .left, at: Point(x: 350, y: 430), count: 1)])
        #expect(guide.recordedCalls() == [.travel(Point(x: 350, y: 430)), .click, .finish])
        #expect(result.inputLevel == .mouse)
    }

    @Test func accessibilityClicksShowTheCursorInTheForegroundButNeverUseTheMouse() async {
        let harness = Harness()

        let result = await harness.run(
            .click(target: .element(button), button: .left, count: 1), approving: button
        )

        #expect(result.outcome == .success)
        #expect(harness.reader.recordedActions().map(\.kind) == [.perform])
        #expect(harness.input.recordedPrimitives().isEmpty)
        // The cursor reaches the button's centre, pulses, and is gone at the end of the step.
        #expect(harness.guide.recordedCalls() == [.travel(Point(x: 140, y: 215)), .click, .finish])
        #expect(result.inputLevel == .accessibility)
        #expect(result.usedAccessibilityAction == "AXPress")
    }

    @Test func foregroundBringsTheTargetApplicationForwardAndWaitsForIt() async {
        let harness = Harness(front: finder)

        let result = await harness.run(
            .click(target: .element(button), button: .left, count: 1), approving: button
        )

        #expect(result.outcome == .success)
        #expect(harness.apps.base.recordedActivatedApplications() == [textEdit])
        #expect(harness.clock.sleeps == [.milliseconds(25)])
        // Activation came before the press.
        #expect(harness.reader.recordedActions().map(\.kind) == [.perform])
    }

    @Test func nothingIsSentWhenTheApplicationNeverComesForward() async {
        let harness = Harness(front: finder, activationBringsToFront: false)

        let result = await harness.run(clickCanvas(), approving: canvas)

        #expect(result.outcome == .failed(reason: "Could not bring TextEdit to the front"))
        #expect(result.effectApplied == false)
        #expect(harness.input.recordedPrimitives().isEmpty)
        #expect(harness.reader.recordedActions().isEmpty)
        #expect(harness.clock.totalSlept == .milliseconds(750))
        // The cursor drawing is cleaned up even when the step fails.
        #expect(harness.guide.recordedCalls().last == .finish)
    }

    @Test func backgroundPressesWithoutBringingTheWindowForwardOrDrawingTheCursor() async {
        let harness = Harness(visibility: .background, front: finder, activationBringsToFront: false)

        let result = await harness.run(
            .click(target: .element(button), button: .left, count: 1), approving: button
        )

        #expect(result.outcome == .success)
        #expect(harness.apps.base.recordedActivatedApplications().isEmpty)
        #expect(harness.clock.sleeps.isEmpty)
        #expect(harness.input.recordedPrimitives().isEmpty)
        #expect(harness.guide.recordedCalls() == [.finish])
        #expect(result.inputLevel == .accessibility)
    }

    @Test func backgroundStillBringsTheWindowForwardBeforeTheMouseNeedsIt() async {
        let harness = Harness(visibility: .background, front: finder)

        let result = await harness.run(clickCanvas(), approving: canvas)

        #expect(result.outcome == .success)
        // A real click lands on whatever is in front, so the window has to be there first.
        #expect(harness.apps.base.recordedActivatedApplications() == [textEdit])
        #expect(harness.input.recordedPrimitives() == [.click(button: .left, at: Point(x: 350, y: 430), count: 1)])
        // But no cursor is drawn in background mode.
        #expect(harness.guide.recordedCalls() == [.finish])
        #expect(result.inputLevel == .mouse)
    }

    @Test func backgroundKeysAlsoWaitForTheTargetToBeInFront() async {
        let harness = Harness(typing: .fastTyping, visibility: .background, front: finder)

        let result = await harness.run(type("ok"), approving: field)

        #expect(result.outcome == .success)
        #expect(harness.apps.base.recordedActivatedApplications() == [textEdit])
        #expect(harness.typed() == "ok")
    }

    @Test func backgroundPasteNeedsNoFrontWindowAtAll() async {
        let harness = Harness(typing: .paste, visibility: .background, front: finder, activationBringsToFront: false)

        let result = await harness.run(type("olá"), approving: field)

        #expect(result.outcome == .success)
        #expect(harness.inserter.recordedInsertions() == ["olá"])
        #expect(harness.apps.base.recordedActivatedApplications().isEmpty)
    }

    @Test func aPointClickInTheForegroundShowsTheCursorToo() async {
        let harness = Harness()

        let result = await harness.run(.click(target: .point(Point(x: 10, y: 20)), button: .left, count: 1), approving: nil)

        #expect(result.outcome == .success)
        #expect(harness.guide.recordedCalls() == [.travel(Point(x: 10, y: 20)), .click, .finish])
        #expect(harness.input.recordedPrimitives() == [.click(button: .left, at: Point(x: 10, y: 20), count: 1)])
    }

    @Test func theLevelUsedReachesTheJournal() async {
        let harness = Harness()
        let journal = ActionJournal()

        let clicked = await harness.run(clickCanvas(), approving: canvas)
        let pressed = await harness.run(.click(target: .element(button), button: .left, count: 1), approving: button)
        let typed = await harness.run(type("a"), approving: field)
        let waited = await harness.run(.wait(milliseconds: 0), approving: nil)

        #expect(await journal.record(clicked).inputLevel == .mouse)
        #expect(await journal.record(pressed).inputLevel == .accessibility)
        #expect(await journal.record(typed).inputLevel == .keys)
        #expect(await journal.record(waited).inputLevel == nil)
    }
}

@Suite("Typing and the person's own input")
struct TypingInterruptionTests {
    /// Records the keys and, after a given number of groups, behaves as if the person pressed a key.
    private final class InterruptingInput: InputDriver, @unchecked Sendable {
        let base = FakeInputDriver()
        private let interruptAfter: Int?
        private let calls = Counter()

        init(interruptAfter: Int?) { self.interruptAfter = interruptAfter }

        var userActivity: AsyncStream<UserInputEvent> { base.userActivity }

        func execute(_ primitive: InputPrimitive) async throws {
            try await base.execute(primitive)
            if calls.increment() == interruptAfter {
                base.simulateUserActivity(.keyPressed)
                // The person's key reaches the watcher on another task while this block is still being posted
                // (blocks go out with no wait between them since round 2).
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        func increment() -> Int {
            lock.lock()
            defer { lock.unlock() }
            value += 1
            return value
        }
    }

    @Test func fastTypingDoesNotInterruptItself() async {
        let input = InterruptingInput(interruptAfter: nil)
        let harness = Harness(inputOverride: input)
        let text = "Não, você já fez a ação às 10h"

        let result = await harness.run(type(text), approving: field)

        // The driver filters the agent's own events (agentTag), so nothing but the person's input reaches
        // the executor: a full typing run ends in success with every character sent.
        #expect(result.outcome == .success)
        #expect(result.interruptSource == nil)
        // Two blocks since round 2: "Não, você já fez a a" and "ção às 10h".
        #expect(input.base.recordedPrimitives().count == 2)
    }

    @Test func aRealKeyPressMidTypingStopsItAtOnce() async {
        let input = InterruptingInput(interruptAfter: 2)
        // Real time: the person's event is handled on another task and needs a moment to arrive.
        let harness = Harness(inputOverride: input, clockOverride: ContinuousClock())
        let text = "uma frase bem comprida para ser interrompida no meio, com texto bastante para vários blocos de vinte"
        guard case let .groups(blocks, _) = TypingPlan.make(text) else {
            Issue.record("expected blocks")
            return
        }

        let result = await harness.run(type(text), approving: field)

        #expect(result.outcome == .cancelled)
        #expect(result.interruptSource == .userKeyboard)
        #expect(input.base.recordedPrimitives().count < blocks.count, "the blocks after the key press never go")
        #expect(result.effectApplied)
    }
}
