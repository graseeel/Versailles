import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A browser takes a text only by keys. The first of them takes away the text that is typed over, so the new one goes to its end, or
/// the person is told that it did not.
@Suite("A change of text by keys")
struct ChangeByKeysTests {
    private static let old = "O mar acorda cedo e chama a lua para dançar.", new = "A chuva desce a rua, lava o chão e vai embora bem cedo!"
    private static let search = EditorOnScreen.Field(
        key: "search", role: .textField, rawRole: "AXTextField", label: "Buscar", frame: Rect(x: 0, y: 0, width: 300, height: 24))

    private static func editor(_ text: String = old, tellsSelection: Bool = true, takesInsertion: Bool = false, returnSends: Bool = false) -> EditorOnScreen {
        EditorOnScreen(text, others: [search], corrections: .none, tellsSelection: tellsSelection, takesInsertion: takesInsertion, returnSends: returnSends)
    }

    private static func executor(_ editor: EditorOnScreen) -> ActionExecutor {
        ActionExecutor(
            input: editor, applications: FakeApplicationController(runningApplications: [editor.app]), accessibility: editor, textInserter: editor,
            clock: RecordingClock(), style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) })
    }

    private static func write(
        _ text: String, _ placement: TextPlacement?, replacesAll: Bool = false, mayBreakTheLine: Bool = false, in editor: EditorOnScreen, by executor: ActionExecutor? = nil
    ) async -> ActionExecutionResult {
        var step = ActionStep(id: UUID(), action: .typeText(text: text, into: .focused), rationale: ActionStep.directWriteRationale, origin: .planner)
        (step.textPlacement, step.replacesFieldText, step.mayBreakTheLine) = (placement, replacesAll, mayBreakTheLine)
        return await (executor ?? Self.executor(editor)).executeStep(step, approvedTarget: editor.screen.snapshot.elements.first(where: \.isFocused))
    }

    /// What takes the place of a text: a correction, a new version of the assistant's own, a text typed over what the person selected,
    /// right after one of the assistant's or not, and a field typed over.
    enum Over: CaseIterable, Sendable {
        case theirs, theirsAllOfIt, itsOwn, selected, selectedAfterAText, all

        var placement: TextPlacement? {
            switch self {
            case .theirs, .theirsAllOfIt: .instead(of: ChangeByKeysTests.old)
            case .itsOwn: .replacing(ChangeByKeysTests.old)
            case .selectedAfterAText: .beside("Outra coisa")
            case .selected, .all: nil
            }
        }
    }

    private static func over(_ kind: Over) -> EditorOnScreen {
        // One that selects nothing it is asked to has all of it selected with the keyboard.
        let editor = Self.editor(tellsSelection: kind != .theirsAllOfIt)
        if [.selected, .selectedAfterAText].contains(kind) { editor.select(old) }
        return editor
    }

    @Test(arguments: Over.allCases) func aStopWaitsForTheLastKey(_ kind: Over) async {
        let editor = Self.over(kind), executor = Self.executor(editor)
        editor.after(block: 1) {
            editor.act(.mouseClicked)
            while await executor.interruptionSnapshot().handledInputEventCount == 0 { await Task.yield() }
        }
        let result = await Self.write(Self.new, kind.placement, replacesAll: kind == .all, in: editor, by: executor)
        #expect(editor.text == Self.new, "whole")
        #expect(result.outcome == .cancelled && result.interruptSource == .userMouse && !result.stoppedHalfway, "and the request ends there")
        editor.undo()
        #expect(editor.text == Self.old)
    }

    @Test(arguments: Over.allCases, [true, false]) func whereTheFocusLeavesItStopsAndSaysSo(_ kind: Over, _ isAnotherApp: Bool) async {
        let editor = Self.over(kind)
        editor.after(block: 1) {
            if isAnotherApp { editor.leave(to: AppRef(bundleID: "com.example.call", name: "Chamada", pid: 721)) } else { editor.focus(on: "search") }
        }
        let result = await Self.write(Self.new, kind.placement, replacesAll: kind == .all, in: editor)
        #expect(result.stoppedHalfway && result.effectApplied && !result.targetChanged)
        guard case let .failed(reason) = result.outcome else { Issue.record("it did not end"); return }
        #expect(reason.hasPrefix("Stopped halfway") && !reason.contains("chuva"))
        #expect(editor.text(in: "search").isEmpty && editor.text != Self.new && Self.new.hasPrefix(editor.text) && !editor.text.isEmpty)
        editor.focus(on: "body")
        editor.undo()
        #expect(editor.text == Self.old, "Command-Z brings all of it back")
    }

    /// So does a paragraph that no line break cuts and that is too long to be typed by groups.
    @Test(arguments: [Over.theirs, .theirsAllOfIt, .selected]) func aLongParagraphStopsWhereTheFocusLeavesIt(_ kind: Over) async {
        let long = Array(repeating: Self.new, count: 40).joined(separator: " "), editor = Self.over(kind)
        editor.after(block: 3) { editor.focus(on: "search") }
        let result = await Self.write(long, kind.placement, in: editor)
        #expect(result.stoppedHalfway && editor.text(in: "search").isEmpty && editor.text != long && long.hasPrefix(editor.text))
        let whole = Self.over(kind)
        #expect(await Self.write(long, kind.placement, in: whole).outcome == .success && whole.text == long)
    }

    /// The person clicked somewhere else: it is a stop, and half of a change too.
    @Test func aStopThatTakesTheFocusAwayIsBoth() async {
        let editor = Self.editor(), executor = Self.executor(editor)
        editor.after(block: 1) {
            editor.focus(on: "search")
            editor.act(.mouseClicked)
            while await executor.interruptionSnapshot().handledInputEventCount == 0 { await Task.yield() }
        }
        let result = await Self.write(Self.new, .instead(of: Self.old), in: editor, by: executor)
        #expect(result.outcome == .cancelled && result.interruptSource == .userMouse && result.stoppedHalfway)
        #expect(editor.text(in: "search").isEmpty && editor.text != Self.new)
    }

    /// A text that takes nothing away stops at once.
    @Test(arguments: [nil, TextPlacement.ownLine, .after(old), .beside("Outra coisa")], [true, false])
    func aNewTextStopsWhereItIs(_ placement: TextPlacement?, _ isAStop: Bool) async {
        let editor = Self.editor(), executor = Self.executor(editor)
        editor.after(block: 1) {
            guard isAStop else { return editor.focus(on: "search") }
            editor.act(.mouseClicked)
            while await executor.interruptionSnapshot().handledInputEventCount == 0 { await Task.yield() }
        }
        let result = await Self.write(Self.new, placement, in: editor, by: executor)
        #expect(result.outcome != .success && !result.stoppedHalfway && result.effectApplied)
        #expect(editor.text.hasPrefix(Self.old) && editor.text != Self.old && !editor.text.contains(Self.new) && editor.text(in: "search").isEmpty)
    }

    // MARK: - Line breaks in the person's own text

    @Test(arguments: [true, false]) func aLineBreakInADraftWithLinesIsNotAReturn(_ tellsSelection: Bool) async {
        let draft = "Oi, Ana\nte vejo amanha\nabraço", better = "Oi, Ana!\n\nTe vejo amanhã.\nAbraço"
        let chat = Self.editor(draft, tellsSelection: tellsSelection, returnSends: true)
        let sent = await Self.write(better, .instead(of: draft), in: chat)
        #expect(sent.outcome == .success && chat.text == better && chat.messages.isEmpty)
        #expect(chat.sent.contains("shift+return") && !chat.sent.contains("return"))
        // Only one line of it is selected: the others say what breaks a line there.
        let one = Self.editor("Lista\npão, leite", tellsSelection: true, returnSends: true)
        one.select("pão, leite")
        #expect(await Self.write("pão\nleite", .instead(of: "pão, leite"), in: one).outcome == .success)
        #expect(one.text == "Lista\npão\nleite" && one.messages.isEmpty)
        // Where Return only breaks the line it is the key for it.
        let note = Self.editor(draft, tellsSelection: tellsSelection)
        #expect(await Self.write(better, .instead(of: draft), mayBreakTheLine: true, in: note).outcome == .success)
        #expect(note.text == better && note.sent.contains("return") && !note.sent.contains("shift+return"))
    }

    /// All of a draft goes back in the box it was erased from. Its lines were there, so none of them is sent; and what was typed there since stays.
    @Test(arguments: [true, false]) func aDraftGoesBackInAnEmptyBox(_ takesInsertion: Bool) async {
        let draft = "Oi, Ana\nte vejo amanhã\nabraço", chat = Self.editor("", takesInsertion: takesInsertion, returnSends: true)
        #expect(await Self.write(draft, .instead(of: ""), in: chat).outcome == .success)
        #expect(chat.text == draft && chat.messages.isEmpty)
        let other = Self.editor("Já comecei outra", takesInsertion: takesInsertion, returnSends: true), result = await Self.write(draft, .instead(of: ""), in: other)
        #expect(result.outcome != .success && !result.effectApplied && other.text == "Já comecei outra" && other.sent.isEmpty)
        let note = Self.editor("")
        #expect(await Self.write(draft, .instead(of: ""), mayBreakTheLine: true, in: note).outcome == .success)
        #expect(note.text == draft && !note.sent.contains("shift+return"))
    }

    /// A draft of one line never showed which key breaks a line there: the new text goes in all at once, or not at all.
    @Test(arguments: [(true, false), (false, false), (true, true)]) func aFirstLineBreakIsNeverAKey(_ tellsSelection: Bool, _ takesInsertion: Bool) async {
        let draft = "pão, leite e café", list = "pão\nleite\ncafé"
        let chat = Self.editor(draft, tellsSelection: tellsSelection, takesInsertion: takesInsertion, returnSends: true)
        chat.select("leite")
        let result = await Self.write(list, .instead(of: draft), in: chat)
        #expect(chat.messages.isEmpty && chat.sent.isEmpty)
        if takesInsertion {
            #expect(result.outcome == .success && chat.text == list)
        } else {
            #expect(result.outcome == .failed(reason: ExistingTextProtection.lineBreakReason) && !result.effectApplied && !result.stoppedHalfway)
            #expect(chat.text == draft && chat.selectedText == "leite", "nothing is touched, not even what is selected")
        }
        // With no line break there is nothing to ask of any key.
        let same = Self.editor(draft, tellsSelection: tellsSelection, takesInsertion: takesInsertion, returnSends: true)
        #expect(await Self.write("pão, leite e chá", .instead(of: draft), in: same).outcome == .success)
        #expect(same.text == "pão, leite e chá" && same.messages.isEmpty)
    }
}
