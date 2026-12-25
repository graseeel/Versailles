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
        _ value: String, _ placement: TextPlacement?, answers: Bool = true, text: String = "Novo", height: Double = 480, losesText: Bool = false,
        mayBreakTheLine: Bool = true
    ) async -> Run {
        let field = ScreenElement(id: ElementID(rawValue: "body"), role: .textArea, rawRole: "AXTextArea", label: "Corpo", value: value,
                                  frame: Rect(x: 40, y: 80, width: 640, height: height), isFocused: true, app: app)
        let input = FakeInputDriver(), reader = Editor(field, answers: answers, losesText: losesText)
        let executor = ActionExecutor(input: input, applications: FakeApplicationController(runningApplications: [app]), accessibility: reader,
                                      clock: RecordingClock(), style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) })
        var step = ActionStep(id: UUID(), action: .typeText(text: text, into: .focused), rationale: losesText ? nil : ActionStep.directWriteRationale,
                              origin: .planner)
        step.textPlacement = placement
        step.mayBreakTheLine = mayBreakTheLine
        let result = await executor.executeStep(step, approvedTarget: field)
        return Run(result: result, input: input.recordedPrimitives(), asked: reader.asked)
    }

    @Test func theEditorIsAskedToSelectOnlyWhatIsItsOwn() async {
        let text = "O mar acorda cedo\ne chama a lua para dançar", run = await Self.run(text + "\n\nComprar pão", .replacing(text))
        #expect(run.result.outcome == .success && run.result.foundItsText == true)
        #expect(run.asked == [.replacing(text)] && run.typed == "Novo")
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
            // A draft of many lines makes it as tall as an editor. Only the gate can say that Return sends nothing there.
            let tall = await Self.run("O mar", placement, answers: answers, mayBreakTheLine: false)
            #expect(tall.typed == " Novo" && tall.result.outcome == .success, "\(placement)")
        }
        let empty = await Self.run("", .ownLine, mayBreakTheLine: false)
        #expect(empty.typed == "Novo", "with nothing there it starts as it is")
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

    // MARK: - The person's text, which they asked to be another

    /// Only the words that are others are selected and typed over; the rest of the text is not touched.
    @Test func onlyWhatChangesInTheirTextIsTypedOver() async {
        let mine = "Oi, Ana\n\nte ligo amanhã cedo", run = await Self.run("Lista\n" + mine + "\n", .instead(of: mine), text: "Oi, Ana\n\nte ligo sexta cedo")
        #expect(run.result.outcome == .success && run.result.foundItsText == true && run.result.typedFrom == 6)
        #expect(run.asked == [.instead(of: mine, only: 17..<23)] && run.typed == "sexta")
        #expect(!run.input.contains(Self.everything) && !run.input.contains(Self.end))
        // A title put above it takes nothing away.
        let titled = await Self.run(mine, .instead(of: mine), text: "Recado\n\n" + mine)
        #expect(titled.result.outcome == .success && titled.asked == [.instead(of: mine, only: 0..<0)] && titled.typed == "Recado\n\n")
    }

    @Test func aTextWithNothingToChangeIsLeftAsItIs() async {
        let run = await Self.run("O mar\n", .instead(of: "O mar\n"), text: "O mar")
        #expect(run.result.outcome == .success && run.input.isEmpty && run.asked.isEmpty)
    }

    /// Changed since it was read, or never all that the field holds: nothing is typed, nor put below it.
    @Test(arguments: [("O maré mudou", true), ("O mar mudou", false), ("Lista\nO mar", false)])
    func whatIsNotAsItWasReadIsNotTypedOver(_ value: String, _ answers: Bool) async {
        let run = await Self.run(value, .instead(of: "O mar"), answers: answers)
        guard case let .failed(reason) = run.result.outcome else { Issue.record("typed \(run.typed)"); return }
        #expect(reason.contains(ExistingTextProtection.unseenTextReason) && run.input.isEmpty)
    }

    /// An editor that selects nothing it is asked to: all of it by the shortcut, when that is all there is, and then all of the new one.
    @Test func anEditorThatDoesNotAnswerHasAllOfItTypedOver() async {
        let run = await Self.run("Oi, Ana\nte ligo amanhã\n", .instead(of: "Oi, Ana\nte ligo amanhã"), answers: false, text: "Oi, Ana\nte ligo sexta")
        #expect(run.result.outcome == .success && run.result.foundItsText == true && run.result.typedFrom == nil)
        #expect(run.input.first == Self.everything && run.typed == "Oi, Ana\nte ligo sexta")
    }

    // MARK: - What the field holds after it

    /// A field that says something else each time it is read, as one still taking what was typed.
    private final class Late: AccessibilityReader, @unchecked Sendable {
        let field: ScreenElement, base: FakeAccessibilityReader, selected: Range<Int>?
        private let lock = NSLock()
        private var values: [String?], count = 0
        init(_ values: [String?], subrole: String? = nil, selected: Range<Int>? = nil) {
            field = ScreenElement(id: ElementID(rawValue: "body"), role: .textArea, rawRole: "AXTextArea", subrole: subrole, value: "", isFocused: true, app: app)
            (self.values, self.selected) = (values, selected)
            base = FakeAccessibilityReader(snapshots: [AccessibilitySnapshot(app: app, elements: [field], capturedAt: Date(), focusedElement: field.id)], frontmost: app)
        }
        var readings: Int { lock.withLock { count } }
        func pin(_ approved: ScreenElement) async throws -> ScreenElement {
            var live = field
            live.value = lock.withLock { count += 1; return values.count > 1 ? values.removeFirst() : values[0] }
            return live
        }
        func selectedRange(in element: ScreenElement, holding value: String) async -> Range<Int>? { selected }
        func frontmostApplication() async throws -> AppRef? { app }
        func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { try await base.snapshot(query) }
        func element(at point: Point) async throws -> ScreenElement? { nil }
        func perform(_ actionName: String, on element: ElementID) async throws {}
        func setValue(_ value: String, on element: ElementID) async throws {}
        func focus(_ element: ElementID) async throws {}
        func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }

        func executor() -> ActionExecutor {
            ActionExecutor(input: FakeInputDriver(), applications: FakeApplicationController(runningApplications: [app]), accessibility: self, clock: RecordingClock())
        }
        func left(_ typed: String, with earlier: String? = nil, _ corrections: TypedText.Corrections = .justTyped(from: nil)) async -> TextLeft? {
            await executor().textLeft(of: typed, with: earlier, in: field, allowing: corrections)
        }
    }

    @Test func whatStayedInTheFieldIsReadBack() async {
        let field = Late(["Pão\n\nO mar acorda cedo\nE chama a lua"])
        #expect(await field.left("o mar acorda cedo\ne chama a lua", .aWord) == TextLeft(whole: "O mar acorda cedo\nE chama a lua", start: 5))
        #expect(await field.left("e chama a lua", with: "o mar acorda cedo") == TextLeft(whole: "O mar acorda cedo\nE chama a lua", start: 5, isMoreOfAnother: true))
        #expect(await field.left("outra coisa que ninguém digitou aqui", .aWord) == nil)
    }

    /// The last words may still be on their way: a text typed just now is read a few times, and one of before only once.
    @Test func theLastWordsMayStillBeOnTheirWay() async {
        let late = Late(["O mar acorda", "O mar acorda cedo"])
        #expect(await late.left("O mar acorda cedo")?.whole == "O mar acorda cedo" && late.readings == 2)
        let never = Late(["O mar acorda"])
        #expect(await never.left("O mar acorda cedo") == nil && never.readings == 3)
        let before = Late(["O mar acorda"])
        #expect(await before.left("O mar acorda cedo", .aWord) == nil && before.readings == 1)
    }

    /// There twice, the cursor right after one of them says which one was typed.
    @Test func theCursorSaysWhichOfTwoWasTyped() async {
        #expect(await Late(["sim, claro\nsim, claro"], selected: 21..<21).left("sim, claro")?.start == 11)
        #expect(await Late(["sim, claro\nsim, claro"], selected: 10..<10).left("sim, claro")?.start == 0)
        #expect(await Late(["sim, claro\nsim, claro"]).left("sim, claro") == nil)
    }

    /// Sent and gone, hidden, or a secret: nothing comes back.
    @Test func whatIsGoneOrHiddenIsNotRead() async {
        for value in ["", " \n", nil, "••••••••"] as [String?] {
            #expect(await Late([value]).left("O mar") == nil, "\(value ?? "nil")")
        }
        #expect(await Late(["O mar"], subrole: "AXSecureTextField").left("O mar") == nil)
        let secret = Late(["O mar"], subrole: "AXSecureTextField"), masked = Late(["••••••••"]), silent = Late([nil])
        for field in [secret, masked, silent] { #expect(await field.executor().text(in: field.field) == nil) }
    }

    @Test func allThatTheFieldHoldsIsReadWithWhatIsSelected() async {
        let field = Late(["Oi, Ana"], selected: 4..<7), read = await field.executor().text(in: field.field)
        #expect(read == FieldText(whole: "Oi, Ana", selected: 4..<7) && read?.selection == "Ana")
        #expect(FieldText(whole: "Oi, Ana", selected: 3..<4).selection == nil && FieldText(whole: "Oi", selected: 0..<0).selection == nil && FieldText(whole: "Oi", selected: 0..<9).selection == nil)
        let unknown = Late(["Oi, Ana"])
        #expect(await unknown.executor().text(in: unknown.field) == FieldText(whole: "Oi, Ana"))
    }

    @Test func aTextThatWouldActAsAKeyMovesNothing() async {
        for placement in [TextPlacement.replacing("O mar"), .instead(of: "O mar")] {
            let run = await Self.run("O mar", placement, text: "Novo\u{1B}")
            #expect(run.input.isEmpty && run.asked.isEmpty && run.result.outcome != .success)
        }
    }
}
