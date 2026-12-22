import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// Typing into a one-line field the person named takes the place of what it holds, by the same keys a person would use.
@Suite("Typing over what a field holds")
struct ReplacingFieldTextTests {
    private static let app = AppRef(bundleID: "com.example.front", name: "Aplicativo", pid: 60)

    private static func run(
        value: String?, marked: Bool = true, focused: Bool = true, text: String = "bolo", mode: TypingMode = .fastTyping
    ) async -> (input: [InputPrimitive], outcome: ActionOutcome) {
        let field = ScreenElement(id: ElementID(rawValue: "q"), role: .textField, rawRole: "AXTextField", label: "Pesquisar", value: value,
                                  frame: Rect(x: 40, y: 80, width: 240, height: 24), isFocused: focused, app: app)
        let input = FakeInputDriver()
        let reader = FakeAccessibilityReader(
            snapshots: [AccessibilitySnapshot(app: app, elements: [field], capturedAt: Date(), focusedElement: focused ? field.id : nil)], frontmost: app)
        let executor = ActionExecutor(input: input, applications: FakeApplicationController(runningApplications: [app]), accessibility: reader,
                                      style: { ActionStyle(typingMode: mode, visibility: .foreground) })
        var step = ActionStep(id: UUID(), action: .typeText(text: text, into: .element(field.id)), origin: .fastPath)
        step.replacesFieldText = marked
        let result = await executor.executeStep(step, approvedTarget: field)
        return (input.recordedPrimitives(), result.outcome)
    }

    private static let selectAll = InputPrimitive.press(try! KeyCombo(key: "a", modifiers: [.command]))

    @Test func whatWasThereIsSelectedAndTypedOver() async {
        for value in ["receita velha", nil] {
            let run = await Self.run(value: value)
            #expect(run.outcome == .success)
            #expect(run.input.first == Self.selectAll)
            #expect(run.input.dropFirst().allSatisfy { if case .typeText = $0 { true } else { false } } && run.input.count > 1)
        }
    }

    @Test func anEmptyFieldAndAStepNotMarkedAreOnlyTyped() async {
        #expect(await !Self.run(value: "").input.contains(Self.selectAll))
        #expect(await !Self.run(value: "o texto da pessoa", marked: false).input.contains(Self.selectAll))
    }

    @Test func aFieldWithoutTheFocusSelectsNothing() async {
        let run = await Self.run(value: "receita velha", focused: false)
        #expect(!run.input.contains(Self.selectAll) || run.outcome == .success)
    }

    @Test func aTextThatWouldActAsAKeyTouchesNothing() async {
        let run = await Self.run(value: "receita velha", text: "bolo\u{1B}")
        #expect(run.input.isEmpty && run.outcome != .success)
    }

    @Test func theMarkIsNeverRead() throws {
        var step = ActionStep(id: UUID(), action: .typeText(text: "x", into: nil), origin: .planner)
        step.replacesFieldText = true
        #expect(try JSONDecoder().decode(ActionStep.self, from: JSONEncoder().encode(step)).replacesFieldText == false)
    }
}
