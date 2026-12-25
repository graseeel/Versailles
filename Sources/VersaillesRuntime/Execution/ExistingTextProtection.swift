import Foundation
import VersaillesCore

/// Keeps a `set-value` from wiping the text a multi-line field already holds (test 3.4, 21/12/2026).
///
/// `set-value` replaces the whole value. In a document or another multi-line field that already has text,
/// that erased the person's work without a question. The rule: unless the request itself asks to replace or
/// erase the text, the executor writes the new text after the existing one, and logs that it did so. When it
/// cannot do that safely (the current text cannot be read), it refuses with a clear reason so the planner can
/// take another way, such as a new document. Single-line fields and empty fields keep the plain `set-value`.
public enum ExistingTextProtection {
    /// What the executor does with one `set-value`.
    public enum Decision: Equatable, Sendable {
        /// Replace the value, as asked: single-line or empty field, a value that keeps the current text, or a
        /// request that asks to replace it.
        case replace
        /// Write this whole value instead: the current text, a separator and the new text.
        case append(String)
        /// Neither is safe: nothing is written.
        case refuse
    }

    /// The reason given to the planner when the step is refused.
    public static let refusalReason =
        "The field already has text that could not be read, so set-value was refused to avoid erasing it; "
        + "write into a new document or ask the person whether to replace the text"

    /// The reason given to the planner when what it writes would leave out some of the text there is with nobody asking for that.
    public static let lossReason =
        "Nothing was written: the new text leaves out some of the text the field holds, and the person did not ask to lose it. "
        + "To change that text, write all of it again with only what they asked for changed; to add to it, put the cursor where the "
        + "new part goes and type only that part"

    /// The reason given to the planner when its Return would fall in a text, in the place of what is selected there.
    public static let returnReason =
        "Return not sent: the focus is in a text now, and there Return would take the place of what is selected. If a value was just "
        + "applied, that part is done; if a field of a bar still needs Return, click that field first; to write in the text, move the cursor first"

    /// Whether the next round of the planner is told `reason`: with only "(failed)" beside the step, it would write the same again.
    static func isToldToThePlanner(_ reason: String) -> Bool { [refusalReason, lossReason, returnReason, lineBreakReason].contains(reason) }

    /// The reason given when a field that was judged empty has text by the time it would be typed over.
    public static let unseenTextReason =
        "The field has text that was not there when the step was checked, so nothing was typed over it"

    /// The reason given when a change in the person's own text has a line break that only a key which may send it could type.
    public static let lineBreakReason = "A line break there could send the text, so nothing was typed"

    /// Decides one `set-value` on `element` as read live right before acting.
    public static func decide(newValue: String, element: ScreenElement, replacingAllowed: Bool) -> Decision {
        guard !replacingAllowed, isMultiline(element) else { return .replace }
        guard let current = element.value else { return .refuse }
        if current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .replace }
        // The planner already kept the current text (it read it and added to it): nothing is lost.
        if newValue.hasPrefix(current) { return .replace }
        if newValue.isEmpty { return .refuse }
        return .append(current + separator(after: current) + newValue)
    }

    // MARK: - What a model writes over it

    /// What the person's request lets a model do with the text there is.
    struct Asked {
        /// What they ask to be done with a text; nil when they ask for none of it to change.
        var intent: TextIntent?
        /// Their own words.
        var said = ""
        /// They ask in so many words for the text to be another (`requestAllowsReplacing`).
        var allowsReplacing = false
        /// "Põe o título Compras": it goes above the text, whatever is selected.
        var isForATitle = false
        /// What may have come from the loudspeaker takes the place of nothing.
        var mayBeNobody = false
        var cursor = Cursor.asTheyLeftIt
        /// They ask for the text there is to be another one, and say nothing of how much of it may go: "refaz".
        var changesIt = false
        /// "Volta como estava": the text there was, and no other, takes the place of the one there is.
        var goesBack = false
        /// What the text was before the last changes of it.
        var before: [String] = []

        /// `request`: without the assistant's name in front. `writing`: what it asks of a text (`WritingRequest`).
        init(_ request: String, writing: WritingRequest? = nil, mayBeNobody: Bool = false, cursor: Cursor = .asTheyLeftIt, before: [String] = []) {
            (said, self.mayBeNobody, self.cursor) = (request, mayBeNobody, cursor)
            isForATitle = writing.map { $0.addsATitle && $0.isWhole } == true
            guard !mayBeNobody else { return }
            changesIt = writing.map { $0.kind == .remake && $0.isWhole } == true
            (goesBack, self.before) = (FastPathEngine().goingBack(in: request) != nil, before)
            // "Substitui amanhã por sexta", "troca o título": all the rest of the text stays.
            (intent, allowsReplacing) = (TextIntent(request), requestAllowsReplacing(request) && writing?.isOfAPart != true)
        }
    }

    /// Where the steps of this very request left the cursor.
    enum Cursor {
        case asTheyLeftIt, clicked, selecting, atTheTop, wrote

        /// Nil for what does nothing to it.
        init?(after action: Action) {
            switch action {
            case let .press(combo):
                let moves = ["up", "down", "left", "right", "home", "end", "page-up", "page-down"].contains(combo.key), shifts = combo.modifiers.contains(.shift)
                if combo.key == "a" && combo.modifiers == [.command] || moves && shifts { self = .selecting } else {
                    guard moves else { return nil }
                    self = ["up", "home"].contains(combo.key) && !combo.modifiers.isDisjoint(with: [.command, .control]) ? .atTheTop : .clicked
                }
            case let .click(_, _, count): self = count > 1 ? .selecting : .clicked
            case .drag: self = .selecting
            case .typeText, .setValue: self = .wrote
            default: return nil
            }
        }
    }

    enum Place: Equatable {
        /// As any other step.
        case asItIs
        /// After all the text there is.
        case below
        case at(TextPlacement)
        /// Nothing is written, and the model is told why (`lossReason`).
        case refused
    }

    /// Where what a model writes with `action` goes in a field of several lines that holds `there`: in the place of the text, or of what is
    /// selected in it, only when it is that text as the person asked for it to be. Else both stay.
    static func place(for action: Action, over there: FieldText, asked: Asked) -> Place {
        switch action {
        case let .setValue(_, new):
            guard !asked.mayBeNobody, !new.allSatisfy(\.isWhitespace), !there.whole.allSatisfy(\.isWhitespace) else { return .asItIs }
            switch asked.allowsReplacing ? .inItsPlace : fit(new, over: there.whole, asked: asked) {
            case .inItsPlace: return losesAPicture(there, in: new) ? .refused : .at(.instead(of: there.whole))
            case .besideIt: return asked.isForATitle && !new.trimmingCharacters(in: .whitespacesAndNewlines).contains(where: \.isNewline) ? .at(.atTop) : .below
            case .losesSome: return .refused
            }
        case let .typeText(new, _):
            let line = new.trimmingCharacters(in: .whitespacesAndNewlines)
            if asked.isForATitle, [.asTheyLeftIt, .clicked].contains(asked.cursor), !line.isEmpty, !line.contains(where: \.isNewline) { return .at(.atTop) }
            guard !line.isEmpty else { return .asItIs }
            guard let selection = there.selection else {
                // The model does not see where the cursor is, and glues what it types to the word before. What it begins with a blank or a
                // sign, one letter for a word, and what goes on with its own text are as it wants them.
                let isOfTheWord = new.first.map { $0.isWhitespace || ",.;:!?)]}\u{2026}\u{201D}".contains($0) } == true || line.count < 3 && line.allSatisfy(\.isLetter)
                guard asked.cursor != .wrote, !isOfTheWord, let cursor = there.selected?.upperBound, !there.whole.allSatisfy(\.isWhitespace) else { return .asItIs }
                return .at(isASentence(line) && goesAfterOpenWords(cursor, in: there.whole) ? .ownLine : .apart)
            }
            if asked.mayBeNobody { return .at(.afterSelected) }
            // A word it went and selected is one it means to change.
            let isAFewWords = selection.split(whereSeparator: \.isWhitespace).count <= 6 && !selection.contains(where: \.isNewline)
            if asked.allowsReplacing || asked.cursor == .selecting && isAFewWords { return .at(.instead(of: selection)) }
            switch asked.cursor == .selecting ? fit(new, over: selection, asked: asked) : TextChange.fit(new, over: selection, for: asked.intent, said: asked.said) {
            case .inItsPlace: return .at(.instead(of: selection))
            case .besideIt: return .at(.ownLine)
            case .losesSome: return .refused
            }
        default:
            return .asItIs
        }
    }

    /// How `new` fits in the place of `old`, which the model itself went and selected, or sets another value for. That is no way to add: where
    /// the words ask for the text to be another, and where it is one that was there before or tells the same, both do not stay. One that
    /// nobody knows from before is no way back, and nothing is written.
    private static func fit(_ new: String, over old: String, asked: Asked) -> TextChange.Fit {
        let fit = TextChange.fit(new, over: old, for: asked.intent, said: asked.said)
        guard fit == .besideIt, asked.intent == nil else { return fit }
        let isIt = asked.changesIt || asked.before.contains { TextPlacement.isAll($0, of: new) } || TextChange.tellsTheSame(new, as: old, said: asked.said)
        return isIt ? .inItsPlace : asked.goesBack ? .losesSome : .besideIt
    }

    /// "A Bia ligou agora."
    private static func isASentence(_ text: String) -> Bool {
        text.first?.isUppercase == true && text.last.map { ".!?\u{2026}".contains($0) } == true && text.split(whereSeparator: \.isWhitespace).count >= 3
    }

    /// Whether the line there is before the cursor ends no sentence: "Comprar pão". Another sentence does not go on from it.
    private static func goesAfterOpenWords(_ cursor: Int, in text: String) -> Bool {
        let before = String(decoding: Array(text.utf16).prefix(cursor), as: UTF16.self)
        return before.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last?.last { !$0.isWhitespace }.map { $0.isLetter || $0.isNumber } == true
    }

    /// A picture in the middle of the text is one sign of it, which nobody can type: it stays only where nothing is typed over it.
    private static func losesAPicture(_ there: FieldText, in new: String) -> Bool {
        let picture: Character = "\u{FFFC}"
        guard there.whole.contains(picture) else { return false }
        return there.selected == nil || new.count { $0 == picture } != there.whole.count { $0 == picture }
            || TextChange.difference(from: there.whole, to: new)?.text.contains(picture) == true
    }

    /// A multi-line text field: a text area by role or raw role (documents, note bodies, web `textarea`).
    public static func isMultiline(_ element: ScreenElement) -> Bool {
        if element.role == .textArea { return true }
        let raw = element.rawRole.lowercased()
        return raw == "axtextarea" || raw.hasSuffix("textarea") || raw.hasSuffix("textview")
    }

    /// Whether the person's request asks to replace or erase the existing text. Kept to explicit verbs
    /// ("substitui", "sobrescreve", "replace", "overwrite") or an erase/replace verb whose object is the text
    /// ("apaga o texto e…", "troca o texto", "limpa o documento", "clear the text").
    public static func requestAllowsReplacing(_ request: String?) -> Bool {
        guard let request else { return false }
        let words = request
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .split { !$0.isLetter }
            .map(String.init)
        guard !words.isEmpty else { return false }
        if words.contains(where: { word in replaceStems.contains { word.hasPrefix($0) } }) {
            return true
        }
        for (index, word) in words.enumerated() where eraseVerbs.contains(word) {
            let window = words[(index + 1)..<min(words.count, index + 5)]
            if window.contains(where: textObjects.contains) { return true }
        }
        return false
    }

    /// Marks the step with what the person's request allows; only `set-value` uses it. `mayBeNobody`: what may have come from the
    /// loudspeaker allows nothing. `mayBeForAnother`: words that may be for somebody else have to say the field they empty.
    public static func marked(_ step: ActionStep, request: String?, mayBeNobody: Bool = false, mayBeForAnother: Bool = false) -> ActionStep {
        guard case let .setValue(_, value) = step.action, !mayBeNobody else { return step }
        var marked = step
        marked.userAskedToReplaceText = requestAllowsReplacing(request)
            || value.allSatisfy(\.isWhitespace) && WrittenOver.isToBeEmptied(request, sayingTheField: mayBeForAnother)
        return marked
    }

    private static func separator(after current: String) -> String {
        if current.hasSuffix("\n\n") { return "" }
        if current.hasSuffix("\n") { return "\n" }
        return "\n\n"
    }

    private static let replaceStems: [String] = [
        "substitu", "sobrescrev", "sobreescrev", "replace", "overwrit", "reemplaz", "remplac",
    ]

    private static let eraseVerbs: Set<String> = [
        "apaga", "apague", "apagar", "apagues", "troca", "troque", "trocar", "limpa", "limpe", "limpar",
        "deleta", "delete", "deletar", "remove", "remova", "remover", "exclui", "exclua", "excluir", "elimina", "elimine", "eliminar",
        "clear", "erase", "wipe", "swap", "change",
    ]

    private static let textObjects: Set<String> = [
        "texto", "conteudo", "documento", "campo", "tudo", "nota",
        "text", "content", "contents", "document", "field", "everything", "note", "all",
    ]
}
