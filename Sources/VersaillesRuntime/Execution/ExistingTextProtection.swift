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

    /// The reason given when a field that was judged empty has text by the time it would be typed over.
    public static let unseenTextReason =
        "The field has text that was not there when the step was checked, so nothing was typed over it"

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

    /// Marks the step with what the person's request allows; only `set-value` uses it.
    public static func marked(_ step: ActionStep, request: String?) -> ActionStep {
        guard case .setValue = step.action else { return step }
        var marked = step
        marked.userAskedToReplaceText = requestAllowsReplacing(request)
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
