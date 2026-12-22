import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

// 21/12/2026: in the real Calculator, "47*12=" in one keyboard event showed 4; key by key, 564. A control that is
// not a text field reads only the first character of an event, so it gets one event per character. In a text field
// nothing changes: blocks of up to 20 units, with no wait.

private let app = AppRef(bundleID: "com.example.app", name: "App", pid: 42)
private let target = ElementID(rawValue: "e1")

private func snapshot(role: ElementRole, rawRole: String) -> AccessibilitySnapshot {
    AccessibilitySnapshot(
        app: app,
        windowTitle: "Janela",
        elements: [
            ScreenElement(id: target, role: role, rawRole: rawRole, frame: Rect(x: 50, y: 60, width: 400, height: 300),
                          isEnabled: true, isFocused: true, app: app),
        ],
        capturedAt: Date(timeIntervalSince1970: 1_000),
        focusedElement: target
    )
}

/// Takes only the first character of each event, as Calculator does.
private final class FirstCharacterControl: InputDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var received: [InputPrimitive] = []
    /// Runs with the number of events so far, after each one.
    private let onEvent: @Sendable (Int) -> Void

    init(onEvent: @escaping @Sendable (Int) -> Void = { _ in }) { self.onEvent = onEvent }

    var userActivity: AsyncStream<UserInputEvent> { AsyncStream { _ in } }
    var primitives: [InputPrimitive] { lock.withLock { received } }
    var shown: String {
        primitives.compactMap { primitive -> String? in
            switch primitive {
            case let .typeText(text): text.first.map { String($0) }
            case let .press(combo) where combo.key == "return": "⏎"
            default: nil
            }
        }.joined()
    }

    func execute(_ primitive: InputPrimitive) async throws {
        onEvent(lock.withLock { received.append(primitive); return received.count })
    }
}

private struct Harness {
    let input: FirstCharacterControl
    let reader: FakeAccessibilityReader
    let clock = RecordingClock()
    let executor: ActionExecutor
    let screen: AccessibilitySnapshot

    init(role: ElementRole, rawRole: String, typing: TypingMode = .fastTyping, inserter: FakeTextInserter? = nil,
         focusLeavesAfter: Int? = nil) {
        let screen = snapshot(role: role, rawRole: rawRole)
        let reader = FakeAccessibilityReader(snapshots: [screen], frontmost: app)
        self.screen = screen
        self.reader = reader
        input = FirstCharacterControl { count in
            guard count == focusLeavesAfter else { return }
            var moved = screen
            moved.elements[0].isFocused = false
            moved.focusedElement = nil
            reader.setSnapshots([moved], frontmost: app)
        }
        executor = ActionExecutor(
            input: input,
            applications: FakeApplicationController(runningApplications: [app]),
            accessibility: reader,
            textInserter: inserter,
            clock: clock,
            style: { ActionStyle(typingMode: typing, visibility: .foreground) }
        )
    }

    func type(_ text: String) async -> ActionOutcome {
        let step = ActionStep(id: UUID(), action: .typeText(text: text, into: nil), origin: .planner)
        return await executor.execute(step, approvedTarget: screen.elements[0])
    }
}

@Suite("Typing key by key outside a text field")
struct KeyByKeyTypingTests {
    @Test func aControlThatReadsOneCharacterPerEventGetsTheWholeSum() async {
        let harness = Harness(role: .scrollArea, rawRole: "AXScrollArea")
        #expect(await harness.type("47*12=") == .success)
        #expect(harness.input.shown == "47*12=")
        #expect(harness.clock.sleeps == Array(repeating: ActionExecutor.keyInterval, count: 5), "between keys, not after the last")
    }

    @Test(arguments: [
        (ElementRole.textField, "AXTextField"), (.textArea, "AXTextArea"), (.comboBox, "AXComboBox"), (.other, "AXSearchField"),
    ])
    func aTextFieldKeepsItsBlocksAndItsSpeed(_ role: ElementRole, _ rawRole: String) async {
        let harness = Harness(role: role, rawRole: rawRole)
        #expect(await harness.type("47 × 12 = e mais texto aqui") == .success)
        #expect(harness.input.primitives == [.typeText("47 × 12 = e mais tex"), .typeText("to aqui")])
        #expect(harness.clock.sleeps.isEmpty)
    }

    @Test func accentsAndEmojiAreOneKeyEach() async {
        let harness = Harness(role: .group, rawRole: "AXGroup")
        #expect(await harness.type("a\u{0303}é👍🏽") == .success)
        #expect(harness.input.primitives == [.typeText("ã"), .typeText("é"), .typeText("👍🏽")])
    }

    @Test func aLineBreakIsStillTheReturnKeyInASumToo() async {
        let harness = Harness(role: .scrollArea, rawRole: "AXScrollArea")
        #expect(await harness.type("2 + 3\n") == .success)
        #expect(harness.input.shown == "2+3⏎")
    }

    @Test func aFocusThatLeavesStopsBeforeTheNextKey() async {
        let harness = Harness(role: .scrollArea, rawRole: "AXScrollArea", focusLeavesAfter: 2)
        guard case .failed = await harness.type("47*12=") else {
            Issue.record("the step should have stopped")
            return
        }
        #expect(harness.input.shown == "47")
    }

    @Test func pasteModeFallsBackToOneKeyAtATime() async {
        let harness = Harness(role: .scrollArea, rawRole: "AXScrollArea", typing: .paste)
        #expect(await harness.type("47*12=") == .success)
        #expect(harness.input.shown == "47*12=")
    }

    @Test func aTextTooLongForACalculatorKeepsTheBlocks() {
        let limit = TypingPacing().insertThreshold
        #expect(ActionExecutor.keysOneByOne(String(repeating: "a", count: limit), limit: limit)?.count == limit)
        #expect(ActionExecutor.keysOneByOne(String(repeating: "a", count: limit + 1), limit: limit) == nil)
    }
}
