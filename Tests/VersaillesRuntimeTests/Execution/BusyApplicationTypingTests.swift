import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport

// Item 1 of the 22:20 test: a direct write failed with "Timed out" in ~0.4 s. Before each group of
// keys the executor reads the approved field again (`pin`); an application still busy with the keys just sent
// does not answer that read in time (`cannotComplete`, or the read's own time budget), which the reader reports
// as `VersaillesError.timeout`. That is "no answer yet", not "the focus moved": the read is asked again, a
// bounded number of times, and keys still go only to a field confirmed to have the focus.

private let editor = AppRef(bundleID: "com.example.editor", name: "Editor", pid: 42)
private let body = ElementID(rawValue: "e1")

private func makeSnapshot(focused: Bool = true) -> AccessibilitySnapshot {
    AccessibilitySnapshot(
        app: editor,
        windowTitle: "Document",
        elements: [
            ScreenElement(
                id: body, role: .textArea, rawRole: "AXTextArea", value: "",
                frame: Rect(x: 50, y: 60, width: 400, height: 300), isEnabled: true, isFocused: focused,
                actions: [], app: editor
            ),
        ],
        capturedAt: Date(timeIntervalSince1970: 1_000),
        focusedElement: focused ? body : nil
    )
}

/// The real reader's answer when the application is too busy to reply: the reads whose number (from 1) is in
/// `unanswered` throw `.timeout`; the others answer from the scripted tree.
private final class BusyApplicationReader: AccessibilityReader, @unchecked Sendable {
    let base: FakeAccessibilityReader
    private let lock = NSLock()
    private let unanswered: @Sendable (Int) -> Bool
    private var pins = 0

    init(base: FakeAccessibilityReader, unanswered: @escaping @Sendable (Int) -> Bool) {
        self.base = base
        self.unanswered = unanswered
    }

    var pinCount: Int { lock.withLock { pins } }

    func frontmostApplication() async throws -> AppRef? { try await base.frontmostApplication() }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { try await base.snapshot(query) }
    func element(at point: Point) async throws -> ScreenElement? { try await base.element(at: point) }
    func perform(_ actionName: String, on element: ElementID) async throws { try await base.perform(actionName, on: element) }
    func setValue(_ value: String, on element: ElementID) async throws { try await base.setValue(value, on: element) }
    func focus(_ element: ElementID) async throws { try await base.focus(element) }
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }

    func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        let number = lock.withLock { () -> Int in
            pins += 1
            return pins
        }
        if unanswered(number) { throw VersaillesError.timeout }
        return try await base.pin(approved)
    }
}

private struct BusyHarness {
    let input = FakeInputDriver()
    let reader: BusyApplicationReader
    let clock = RecordingClock()
    let executor: ActionExecutor
    let snapshot: AccessibilitySnapshot

    init(unanswered: @escaping @Sendable (Int) -> Bool, focused: Bool = true) {
        snapshot = makeSnapshot(focused: focused)
        reader = BusyApplicationReader(
            base: FakeAccessibilityReader(snapshots: [snapshot], frontmost: editor),
            unanswered: unanswered
        )
        executor = ActionExecutor(
            input: input,
            applications: FakeApplicationController(runningApplications: [editor]),
            accessibility: reader,
            clock: clock,
            style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) }
        )
    }

    func type(_ text: String) async -> ActionExecutionResult {
        let step = ActionStep(id: UUID(), action: .typeText(text: text, into: .focused), origin: .planner)
        return await executor.executeStep(step, approvedTarget: snapshot.elements.first)
    }

    func typed() -> String {
        input.recordedPrimitives().compactMap { primitive -> String? in
            if case let .typeText(text) = primitive { text } else { nil }
        }.joined()
    }
}

@Suite("Typing into an application that is slow to answer")
struct BusyApplicationTypingTests {
    @Test func aFieldReadThatGoesUnansweredForAMomentIsAskedAgainAndTheTextIsTyped() async {
        // Three reads in a row go unanswered: the application is still busy with the keys of the previous piece.
        let harness = BusyHarness(unanswered: { $0 <= 3 })
        let result = await harness.type("abc")

        #expect(result.outcome == .success)
        #expect(harness.typed() == "abc")
        #expect(harness.reader.pinCount > 3)
    }

    @Test func aFieldThatGoesUnansweredMidTextResumesWhereItStopped() async {
        // The checks before the first group answer; the application then gets busy with those keys and does not
        // answer the check before the second group, twice.
        // Two blocks: 20 characters fill the first one (round 2: blocks of up to 20 UTF-16 units).
        let firstBlock = String(repeating: "a", count: 20)
        let answered = BusyHarness(unanswered: { _ in false })
        _ = await answered.type(firstBlock)
        let beforeFirstGroup = answered.reader.pinCount
        let harness = BusyHarness(unanswered: { $0 > beforeFirstGroup && $0 <= beforeFirstGroup + 2 })
        let result = await harness.type(firstBlock + "b")

        #expect(result.outcome == .success)
        #expect(harness.typed() == firstBlock + "b")
        #expect(harness.reader.pinCount == beforeFirstGroup + 3)
    }

    @Test func anApplicationThatNeverAnswersGetsNoKeysAndTheReasonSaysWhy() async {
        let harness = BusyHarness(unanswered: { _ in true })
        let result = await harness.type("abc")

        guard case let .failed(reason) = result.outcome else {
            Issue.record("expected a failure, got \(result.outcome)")
            return
        }
        #expect(harness.typed().isEmpty)
        #expect(result.effectApplied == false)
        #expect(reason.contains("did not answer"))
        #expect(reason != "Timed out")
        // Bounded: it gives up after a short while, it does not wait forever.
        #expect(harness.reader.pinCount < 50)
        #expect(harness.clock.totalSlept <= .seconds(3))
    }

    @Test func aFocusThatReallyMovedIsStillRefusedAtOnce() async {
        // The application answers, and the field no longer has the focus: no extra patience, nothing typed.
        let harness = BusyHarness(unanswered: { _ in false }, focused: false)
        let step = ActionStep(id: UUID(), action: .typeText(text: "abc", into: .focused), origin: .planner)
        var approved = harness.snapshot.elements[0]
        approved.isFocused = true
        let result = await harness.executor.executeStep(step, approvedTarget: approved)

        guard case .failed = result.outcome else {
            Issue.record("expected a failure, got \(result.outcome)")
            return
        }
        #expect(harness.typed().isEmpty)
        #expect(harness.reader.pinCount <= 2)
    }
}
