import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// Text typed by the side of what a field has, or in the place of what the assistant typed there before.
@Suite("Typing where the text belongs")
struct TextPlacementExecutionTests {
    private static let app = AppRef(bundleID: "com.example.notes", name: "Notas", pid: 61)
    private static let end = InputPrimitive.press(try! KeyCombo(key: "down", modifiers: [.command]))
    private static let everything = InputPrimitive.press(try! KeyCombo(key: "a", modifiers: [.command]))

    /// An editor that says what is selected in it, unless `answers` is false. With `losesText`, what is typed does not stay there.
    private final class Editor: AccessibilityReader, @unchecked Sendable {
        let base: FakeAccessibilityReader, value: String, answers: Bool, readsWrittenFields: Bool
        private let lock = NSLock()
        private var kept: [TextPlacement] = []
        init(_ field: ScreenElement, answers: Bool, losesText: Bool) {
            readsWrittenFields = losesText
            base = FakeAccessibilityReader(snapshots: [AccessibilitySnapshot(app: app, elements: [field], capturedAt: Date(), focusedElement: field.id)], frontmost: app)
            (value, self.answers) = (field.value ?? "", answers)
        }
        var asked: [TextPlacement] { lock.withLock { kept } }
        func place(_ placement: TextPlacement, in element: ScreenElement) async throws -> TextSelection? {
            lock.withLock { kept.append(placement) }
            return answers ? placement.selection(in: value, selected: nil) : nil
        }
        func readWrittenField(_ element: ScreenElement) async throws -> WrittenFieldReading { .read(value: value, isFocused: false) }
        func frontmostApplication() async throws -> AppRef? { try await base.frontmostApplication() }
        func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { try await base.snapshot(query) }
        func element(at point: Point) async throws -> ScreenElement? { try await base.element(at: point) }
        func pin(_ approved: ScreenElement) async throws -> ScreenElement { try await base.pin(approved) }
        func perform(_ actionName: String, on element: ElementID) async throws { try await base.perform(actionName, on: element) }
        func setValue(_ value: String, on element: ElementID) async throws { try await base.setValue(value, on: element) }
        func focus(_ element: ElementID) async throws { try await base.focus(element) }
        func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }
    }

    private struct Run {
        var result: ActionExecutionResult, input: [InputPrimitive], asked: [TextPlacement]
        /// What went out as keys, with the line breaks.
        var typed: String {
            input.map { if case let .typeText(text) = $0 { text } else if $0 == .press(try! KeyCombo(key: "return")) { "\n" } else { "" } }.joined()
        }
    }

    private static func run(
        _ value: String, _ placement: TextPlacement?, answers: Bool = true, text: String = "Novo", height: Double = 480, losesText: Bool = false
    ) async -> Run {
        let field = ScreenElement(id: ElementID(rawValue: "body"), role: .textArea, rawRole: "AXTextArea", label: "Corpo", value: value,
                                  frame: Rect(x: 40, y: 80, width: 640, height: height), isFocused: true, app: app)
        let input = FakeInputDriver(), reader = Editor(field, answers: answers, losesText: losesText)
        let executor = ActionExecutor(input: input, applications: FakeApplicationController(runningApplications: [app]), accessibility: reader,
                                      clock: RecordingClock(), style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) })
        var step = ActionStep(id: UUID(), action: .typeText(text: text, into: .focused), rationale: losesText ? nil : ActionStep.directWriteRationale,
                              origin: .planner)
        step.textPlacement = placement
        let result = await executor.executeStep(step, approvedTarget: field)
        return Run(result: result, input: input.recordedPrimitives(), asked: reader.asked)
    }

    @Test func theEditorIsAskedToSelectOnlyWhatIsItsOwn() async {
        let run = await Self.run("O mar\ne a lua\n\nComprar pão", .replacing("O mar\ne a lua"))
        #expect(run.result.outcome == .success && run.result.foundItsText == true)
        #expect(run.asked == [.replacing("O mar\ne a lua")] && run.typed == "Novo")
        #expect(!run.input.contains(Self.everything) && !run.input.contains(Self.end))
    }

    @Test func whatIsNotFoundIsLeftAndTheNewTextGoesBelow() async {
        let run = await Self.run("O mar mudou", .replacing("O mar calmo"))
        #expect(run.result.outcome == .success && run.result.foundItsText == false)
        #expect(run.typed == "\n\nNovo" && !run.input.contains(Self.everything))
    }

    /// What is selected cannot be known: the cursor goes to the end of everything first, by the key a person would use.
    @Test(arguments: [TextPlacement.replacing("O mar"), .after("O mar"), .ownLine, .unlessThere("Novo")])
    func anEditorThatDoesNotAnswerIsWrittenAtItsEnd(_ placement: TextPlacement) async {
        let run = await Self.run("O mar", placement, answers: false)
        #expect(run.result.outcome == .success && run.result.foundItsText == false)
        #expect(run.input.first == Self.end && !run.input.contains(Self.everything))
        #expect(run.typed == ([.ownLine, .unlessThere("Novo")].contains(placement) ? "\nNovo" : "\n\nNovo"))
    }

    @Test func anEmptyFieldAndAPlainStepAreOnlyTyped() async {
        let empty = await Self.run("", .ownLine, answers: false)
        #expect(empty.typed == "Novo" && !empty.input.contains(Self.end))
        let plain = await Self.run("O mar", nil)
        #expect(plain.typed == "Novo" && plain.asked.isEmpty && plain.result.foundItsText == nil)
    }

    /// Asked for twice, or corrected with nothing to correct.
    @Test(arguments: [TextPlacement.unlessThere("O mar"), .replacing("O mar\n")])
    func aTextThatIsThereAlreadyIsNotTypedAgain(_ placement: TextPlacement) async {
        let run = await Self.run("Lista\nO mar", placement, text: "O mar")
        #expect(run.result.outcome == .success && run.result.foundItsText == true)
        #expect(run.input.isEmpty && run.asked == [.unlessThere("O mar")])
        let gone = await Self.run("Lista", .unlessThere("O mar"), text: "O mar")
        #expect(gone.typed == "\nO mar" && gone.result.foundItsText == false)
    }

    /// There each line break is the Return key, and the gate was shown a text with none.
    @Test func inTheLineOfAChatNothingThatSendsIsAdded() async {
        for (placement, answers) in [(TextPlacement.ownLine, true), (.after("O mar"), true), (.beside("O mar"), true), (.replacing("O sol"), true), (.after("O mar"), false)] {
            let run = await Self.run("O mar", placement, answers: answers, height: 60)
            #expect(run.typed == " Novo", "\(placement)")
        }
    }

    @Test func aDictatedLineGoesBesideTheTextAndMovesNothing() async {
        let glued = await Self.run("O mar", .beside("O mar"))
        #expect(glued.typed == "\nNovo" && glued.input.count(where: { $0 == Self.end || $0 == Self.everything }) == 0)
        for (value, answers) in [("O mar", false), ("Lista", true)] {
            let run = await Self.run(value, .beside("O mar"), answers: answers)
            #expect(run.typed == "Novo" && !run.input.contains(Self.end), "like any dictation")
        }
    }

    /// The line break put before it does not keep it from being looked for.
    @Test(arguments: [TextPlacement.ownLine, .beside("O mar"), nil])
    func aTextTheFieldDidNotKeepIsAFailure(_ placement: TextPlacement?) async {
        let run = await Self.run("O mar", placement, losesText: true)
        #expect(run.result.outcome != .success && run.typed.hasSuffix("Novo"))
    }

    @Test func aTextThatWouldActAsAKeyMovesNothing() async {
        let run = await Self.run("O mar", .replacing("O mar"), text: "Novo\u{1B}")
        #expect(run.input.isEmpty && run.asked.isEmpty && run.result.outcome != .success)
    }
}
