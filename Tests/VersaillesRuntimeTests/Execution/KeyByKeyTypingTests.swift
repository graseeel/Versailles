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

/// A calculator whose display has the focus and says in its name what it shows.
private final class NamedDisplay: InputDriver, @unchecked Sendable {
    /// What else is another once the first key got there.
    enum Change: CaseIterable, Sendable { case owner, element, words, kind, place, focus }

    static let id = ElementID(rawValue: "42,7,4,4")
    let reader = FakeAccessibilityReader(snapshots: [], frontmost: app)
    private let lock = NSLock(), words: String, change: Change?
    private var received: [InputPrimitive] = [], number = "0"

    init(_ words: String, changing change: Change? = nil) {
        (self.words, self.change) = (words, change)
        show("0")
    }

    var userActivity: AsyncStream<UserInputEvent> { AsyncStream { _ in } }
    var primitives: [InputPrimitive] { lock.withLock { received } }
    var typed: String { primitives.map { if case let .typeText(text) = $0 { text } else { "?" } }.joined() }
    var name: String { words + lock.withLock { number } }
    var element: ScreenElement {
        ScreenElement(id: Self.id, role: .staticText, rawRole: "AXStaticText", title: name, frame: Rect(x: 10, y: 80, width: 320, height: 70),
                      isEnabled: true, isFocused: true, app: app)
    }

    func show(_ number: String, changing change: Change? = nil) {
        lock.withLock { self.number = number }
        var display = element, elements: [ScreenElement] = []
        switch change {
        case .owner: display.app = AppRef(bundleID: "com.example.other", name: "Other", pid: 43)
        case .element: display.id = ElementID(rawValue: "42,7,4,5")
        case .words: display.title = "Memory is " + number
        case .kind: (display.role, display.rawRole) = (.row, "AXRow")
        case .place: display.frame?.origin.y += 300
        case .focus:
            display.isFocused = false
            elements.append(ScreenElement(id: ElementID(rawValue: "42,7,4,9"), role: .textField, rawRole: "AXTextField", frame: display.frame, isFocused: true, app: app))
        case nil: break
        }
        elements.append(display)
        reader.setSnapshots([AccessibilitySnapshot(app: display.app ?? app, elements: elements, capturedAt: Date(timeIntervalSince1970: 1_000),
                                                   focusedElement: elements[0].id)], frontmost: display.app ?? app)
    }

    func execute(_ primitive: InputPrimitive) async throws {
        let isNext = primitives.last == .typeText("*")
        lock.withLock { received.append(primitive) }
        guard case let .typeText(key) = primitive else { return }
        let shown = lock.withLock { number }
        show(key.allSatisfy(\.isNumber) ? (isNext || shown == "0" ? key : shown + key) : shown, changing: change)
    }

    func run(_ action: Action, approved: ScreenElement) async -> ActionOutcome {
        let executor = ActionExecutor(input: self, applications: FakeApplicationController(runningApplications: [app]), accessibility: reader,
                                      clock: RecordingClock(), style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) })
        return await executor.execute(ActionStep(id: UUID(), action: action, origin: .planner), approvedTarget: approved)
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

    /// Calculator on Windows: the first key gave the display another name, and the step stopped there.
    @Test(arguments: ["Display is ", "A exibição é "])
    func aDisplayNamedByWhatItShowsTakesTheWholeSum(_ words: String) async {
        let display = NamedDisplay(words)
        #expect(await display.run(.typeText(text: "85*28=", into: nil), approved: display.element) == .success)
        #expect(display.typed == "85*28=" && display.name == words + "28")
    }

    @Test(arguments: NamedDisplay.Change.allCases)
    private func aDisplayThatIsAnotherElementStopsBeforeTheNextKey(_ change: NamedDisplay.Change) async {
        let display = NamedDisplay("Display is ", changing: change)
        guard case .failed = await display.run(.typeText(text: "85*28=", into: nil), approved: display.element) else {
            Issue.record("the step should have stopped")
            return
        }
        #expect(display.typed == "8")
    }

    /// Only a key of the same text tells why the name is another. For the first one, and for any other action, it is another element.
    @Test func noOtherActionTakesAnotherName() async throws {
        for action in [Action.typeText(text: "85", into: nil), .click(target: .element(NamedDisplay.id), button: .left, count: 1),
                       .press(try KeyCombo(key: "delete")), .press(try KeyCombo(key: "escape"))] {
            let display = NamedDisplay("Display is "), approved = display.element
            display.show("7")
            guard case .failed = await display.run(action, approved: approved) else {
                Issue.record("\(action) should have stopped")
                continue
            }
            #expect(display.primitives.isEmpty, "\(action)")
        }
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
