import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport

// Findings N2, N3, N4 and V5: what can change between the
// last check and the key, the press or the click.

private typealias Node = LiveTreeAccessibilityReader.Node

private let archiveFrame = Rect(x: 100, y: 140, width: 120, height: 24)
private let subjectFrame = Rect(x: 100, y: 220, width: 120, height: 24)
private let intruder = AppRef(bundleID: "com.example.update", name: "Atualizador", pid: 77)
private let returnKey = try! KeyCombo(key: "return")

private func node(_ key: String, _ role: ElementRole, frame: Rect, actions: [String]) -> Node {
    Node(key: key, element: ScreenElement(
        id: ElementID(rawValue: "template"),
        role: role,
        rawRole: role == .textField ? "AXTextField" : "AXButton",
        title: key,
        frame: frame,
        actions: actions
    ))
}

private func liveReader(focusedKey: String? = "Assunto") -> LiveTreeAccessibilityReader {
    LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: [
        node("Arquivar", .button, frame: archiveFrame, actions: ["AXPress"]),
        node("Senha", .textField, frame: Rect(x: 100, y: 180, width: 120, height: 24), actions: []),
        node("Assunto", .textField, frame: subjectFrame, actions: []),
    ], focusedKey: focusedKey)
}

/// Runs `afterPrimitive` with the number of primitives sent so far, like an app reacting to input.
private final class ReactiveInput: InputDriver, @unchecked Sendable {
    let base = FakeInputDriver()
    private let afterPrimitive: @Sendable (Int) -> Void

    init(afterPrimitive: @escaping @Sendable (Int) -> Void) { self.afterPrimitive = afterPrimitive }

    var userActivity: AsyncStream<UserInputEvent> { base.userActivity }

    func execute(_ primitive: InputPrimitive) async throws {
        try await base.execute(primitive)
        afterPrimitive(base.recordedPrimitives().count)
    }
}

/// The live tree, where another application comes to the front right after the `switchOnPin`-th `pin`.
private final class FrontSwitchingReader: AccessibilityReader, @unchecked Sendable {
    let base: LiveTreeAccessibilityReader
    private let switchOnPin: Int
    private let lock = NSLock()
    private var pins = 0

    init(_ base: LiveTreeAccessibilityReader, switchOnPin: Int) {
        self.base = base
        self.switchOnPin = switchOnPin
    }

    func frontmostApplication() async throws -> AppRef? { try await base.frontmostApplication() }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { try await base.snapshot(query) }
    func element(at point: Point) async throws -> ScreenElement? { try await base.element(at: point) }
    func perform(_ actionName: String, on element: ElementID) async throws { try await base.perform(actionName, on: element) }
    func setValue(_ value: String, on element: ElementID) async throws { try await base.setValue(value, on: element) }
    func focus(_ element: ElementID) async throws { try await base.focus(element) }
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }

    private func countPin() -> Int {
        lock.withLock {
            pins += 1
            return pins
        }
    }

    func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        let live = try await base.pin(approved)
        if countPin() == switchOnPin { base.withState { $0.front = intruder } }
        return live
    }
}

/// Changes the screen while the visible cursor travels.
private struct ChangingGuide: PointerGuide {
    let onTravel: @Sendable () -> Void
    func travel(to point: Point) async { onTravel() }
    func click() async {}
    func beginTyping(near point: Point?) async {}
    func finish() async {}
}

private func makeExecutor(
    _ reader: any AccessibilityReader,
    input: any InputDriver,
    typing: TypingMode = .fastTyping,
    inserter: (any TextInserter)? = nil,
    guide: (any PointerGuide)? = nil,
    applications: FakeApplicationController = FakeApplicationController(runningApplications: [LoopTestFixtures.sampleApp])
) -> ActionExecutor {
    ActionExecutor(
        input: input,
        applications: applications,
        accessibility: reader,
        textInserter: inserter,
        pointerGuide: guide,
        clock: RecordingClock(),
        style: { ActionStyle(typingMode: typing, visibility: .foreground) }
    )
}

private func typed(_ input: FakeInputDriver) -> String {
    input.recordedPrimitives().compactMap { primitive -> String? in
        if case let .typeText(text) = primitive { text } else { nil }
    }.joined()
}

private extension AccessibilitySnapshot {
    func named(_ name: String) -> ScreenElement? { elements.first { $0.title == name } }
}

private extension ActionExecutionResult {
    var failureReason: String? {
        guard case let .failed(reason) = outcome else { return nil }
        return reason
    }
}

private let subject = ElementID(rawValue: "e3")
private let archive = ElementID(rawValue: "e1")

@Suite("Approved target, round 3: the application in front")
struct FrontApplicationRound3Tests {
    /// N3: an application that activates itself mid-typing must not receive the rest of the text.
    @Test func anotherApplicationComingForwardStopsTheTypingWhereItIs() async {
        let reader = liveReader()
        let approved = reader.capture().named("Assunto")
        let input = ReactiveInput { sent in
            if sent == 2 { reader.withState { $0.front = intruder } }
        }
        let apps = FakeApplicationController(runningApplications: [LoopTestFixtures.sampleApp, intruder])

        // Three blocks of up to 20 characters: the app comes forward after the second one.
        let text = String(repeating: "segredo ", count: 6)
        let result = await makeExecutor(reader, input: input, applications: apps).executeStep(
            LoopTestFixtures.step(.typeText(text: text, into: .element(subject))),
            approvedTarget: approved
        )

        #expect(typed(input.base) == String(text.prefix(40)))
        #expect(result.failureReason != nil)
        #expect(result.effectApplied)
        #expect(!result.targetChanged)
        // Not brought back: the person, or the app, chose what is in front now.
        #expect(apps.recordedActivatedApplications().isEmpty)
    }

    /// N3: the front is the last thing checked before a key, after the wait for the focus.
    @Test func aKeyIsNotPressedWhenTheFrontChangedWhileWaitingForTheFocus() async {
        let live = liveReader()
        let approved = live.capture().named("Assunto")
        // Pins: confirmFocus, then awaitFocus.
        let reader = FrontSwitchingReader(live, switchOnPin: 2)
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.press(returnKey)),
            approvedTarget: approved
        )

        #expect(input.recordedPrimitives().isEmpty)
        #expect(result.failureReason != nil)
        #expect(!result.effectApplied)
    }

    /// N3: the same for the first group of a typed text.
    @Test(arguments: [ActionTarget.element(ElementID(rawValue: "e3")), .focused])
    func theFirstGroupIsNotTypedWhenTheFrontChangedWhileWaitingForTheFocus(_ target: ActionTarget) async {
        let live = liveReader()
        let approved = live.capture().named("Assunto")
        let reader = FrontSwitchingReader(live, switchOnPin: 2)
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.typeText(text: "oi", into: target)),
            approvedTarget: approved
        )

        #expect(input.recordedPrimitives().isEmpty)
        #expect(result.failureReason != nil)
    }

    @Test func typingWithTheApplicationInFrontThroughoutStillWorks() async {
        let reader = liveReader()
        let approved = reader.capture().named("Assunto")
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.typeText(text: "oi\ntchau", into: .element(subject))),
            approvedTarget: approved
        )

        #expect(result.outcome == .success)
        #expect(typed(input) == "oitchau")
    }
}

@Suite("Approved target, round 3: bursts")
struct BurstRound3Tests {
    /// N4: "Só colar" into a field that refuses it types in one burst; the focus is checked before each line.
    @Test func burstStopsWhenTheReturnMovedTheFocus() async {
        let reader = liveReader()
        let approved = reader.capture().named("Assunto")
        let input = ReactiveInput { sent in
            if sent == 2 { reader.withState { $0.focusedKey = "Senha" } }
        }
        let inserter = FakeTextInserter(behavior: .failing(TextInsertionError.notApplied("not settable")))

        let result = await makeExecutor(reader, input: input, typing: .paste, inserter: inserter).executeStep(
            LoopTestFixtures.step(.typeText(text: "a\nsegredo", into: .element(subject))),
            approvedTarget: approved
        )

        #expect(input.base.recordedPrimitives() == [.typeText("a"), .press(returnKey)])
        #expect(result.failureReason != nil)
        #expect(result.effectApplied)
        #expect(reader.effects.filter { $0.key == "Senha" }.isEmpty)
    }

    /// N4: a text too long to type letter by letter goes out in one burst too.
    @Test func longTextBurstChecksTheFocusAndTheFrontBeforeEachLine() async {
        let reader = liveReader()
        let approved = reader.capture().named("Assunto")
        let input = ReactiveInput { sent in
            if sent == 1 { reader.withState { $0.front = intruder } }
        }
        let text = String(repeating: "x", count: 450) + "\n" + String(repeating: "y", count: 450)

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.typeText(text: text, into: .element(subject))),
            approvedTarget: approved
        )

        #expect(input.base.recordedPrimitives() == [.typeText(String(repeating: "x", count: 450))])
        #expect(result.failureReason != nil)
        #expect(result.effectApplied)
    }

    @Test func longTextBurstStopsWhenTheFocusMoves() async {
        let reader = liveReader()
        let approved = reader.capture().named("Assunto")
        let input = ReactiveInput { sent in
            if sent == 2 { reader.withState { $0.focusedKey = "Senha" } }
        }
        let text = String(repeating: "x", count: 450) + "\n" + String(repeating: "y", count: 450)

        _ = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.typeText(text: text, into: .element(subject))),
            approvedTarget: approved
        )

        #expect(!typed(input.base).contains("y"))
    }
}

@Suite("Approved target, round 3: AXPress")
struct PressRound3Tests {
    /// N2, after Hulot (21/12/2026): the press no longer waits for the drawn cursor, so there is no travel
    /// window any more. The button is checked right before the press: one that became another is not pressed,
    /// and what the cursor's trip does afterwards cannot change that.
    @Test func thePressChecksTheButtonRightBeforeItGoesOut() async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        reader.withState { $0.nodes[0].element.title = "Apagar tudo" }
        let guide = ChangingGuide {}

        let result = await makeExecutor(reader, input: FakeInputDriver(), guide: guide).executeStep(
            LoopTestFixtures.step(.click(target: .element(archive), button: .left, count: 1)),
            approvedTarget: approved
        )

        #expect(reader.effects.isEmpty)
        #expect(result.targetChanged)
        #expect(!result.effectApplied)
    }

    /// N2: a button disabled after the approval is not pressed, nor clicked with the mouse.
    @Test func thePressIsNotMadeOnAButtonDisabledAfterTheApproval() async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        reader.withState { $0.nodes[0].element.isEnabled = false }
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input, guide: ChangingGuide {}).executeStep(
            LoopTestFixtures.step(.click(target: .element(archive), button: .left, count: 1)),
            approvedTarget: approved
        )

        #expect(reader.effects.isEmpty)
        #expect(input.recordedPrimitives().isEmpty)
        #expect(result.failureReason == "Element is disabled: e1")
    }

    /// Hulot (21/12/2026): the press goes out while the drawn cursor is still on its way, and the step still
    /// waits for the cursor to arrive before it ends.
    @Test func thePressDoesNotWaitForTheDrawnCursor() async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        let guide = FakePointerGuide(holdTravel: true)
        let executor = makeExecutor(reader, input: FakeInputDriver(), guide: guide)

        let running = Task {
            await executor.executeStep(
                LoopTestFixtures.step(.click(target: .element(archive), button: .left, count: 1)),
                approvedTarget: approved
            )
        }
        var pressed = false
        for _ in 0..<100_000 where !pressed {
            pressed = !reader.effects.isEmpty
            await Task.yield()
        }
        #expect(pressed, "pressed while the cursor is held mid-way")
        #expect(!guide.recordedCalls().contains(.finish), "the drawn cursor is not removed mid-trip")
        guide.releaseTravel()
        let result = await running.value

        #expect(result.outcome == .success)
        #expect(guide.recordedCalls().last == .finish)
    }

    /// V5, decided by the orchestrator: a press that timed out may have worked, so no real click follows.
    @Test func aPressThatTimedOutIsNeverFollowedByARealClick() async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        reader.withState { $0.performError = .timeout }
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.click(target: .element(archive), button: .left, count: 1)),
            approvedTarget: approved
        )

        #expect(input.recordedPrimitives().isEmpty)
        #expect(result.failureReason != nil)
        // The next reading of the screen decides; the request is not carried out again.
        #expect(result.effectApplied)
        #expect(!result.targetChanged)
    }
}
