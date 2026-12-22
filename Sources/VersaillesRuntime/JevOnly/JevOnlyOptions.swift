import Foundation
import VersaillesCore

/// One thing the Jev may choose at a step: an action the app already built, with the words the Jev reads.
public struct JevOnlyOption: Hashable, Sendable {
    /// Key in the choice question (`id_0`, `id_1`, ...), stable within one call.
    public var key: String
    /// What the Jev reads: the role and the (redacted, shortened) label of the element, or the text to type.
    public var label: String
    /// The step that runs when this option is chosen. Built here, never by a model.
    public var action: Action

    public init(key: String, label: String, action: Action) {
        self.key = key
        self.label = label
        self.action = action
    }
}

/// Builds, locally and without any network, the options of one Jev step from the accessibility snapshot of
/// the window in front.
///
/// The Jev never writes an action. It picks one of these, so the worst a bad answer can do is pick another
/// visible element of the same window, and the safety gate still judges the step. Order matters for "o
/// primeiro vídeo": the kept options come back in reading order (top to bottom, then left to right).
public struct JevOnlyOptionBuilder: Sendable {
    public var redactor = PrivacyRedactor()
    /// Cap on options per call. `latencia-jev.md` §2: about 0,4 ms per element, and 4× fewer tokens at 50.
    public var maxOptions = 40
    public var maxLabelCharacters = 80

    public init(redactor: PrivacyRedactor = PrivacyRedactor(), maxOptions: Int = 40, maxLabelCharacters: Int = 80) {
        self.redactor = redactor
        self.maxOptions = maxOptions
        self.maxLabelCharacters = maxLabelCharacters
    }

    private static let clickRoles: Set<ElementRole> = [
        .button, .link, .menuItem, .tab, .checkbox, .radio, .popUpButton, .row, .cell,
    ]
    private static let inputRoles: Set<ElementRole> = [.textField, .textArea, .comboBox]
    private static let stopwords: Set<String> = [
        "the", "and", "for", "with", "this", "that", "uma", "com", "para", "por", "que", "dos", "das",
        "esse", "essa", "este", "esta", "isso", "clica", "clique", "aperta", "aperte", "abre", "abra",
        "digita", "digite", "click", "press", "open", "type",
    ]

    /// Options for one clause.
    /// - Parameters:
    ///   - clause: the step in the person's words, used only to rank which elements to keep.
    ///   - typedText: words the person dictated, when the step is to type them into a field.
    ///   - fieldsOnly: keep only text inputs (the step is "type this text", the question is which field).
    public func build(
        clause: String,
        snapshot: AccessibilitySnapshot,
        metadata: ObservationMetadata?,
        typedText: String?,
        fieldsOnly: Bool
    ) -> [JevOnlyOption] {
        let (secure, hiddenValue) = sensitiveIDs(snapshot: snapshot, metadata: metadata)
        let terms = lexicalTerms(clause)
        // "o primeiro resultado" the screen could not settle (an ad, a grid, two lists): only the list's items.
        let ordinalCandidates = typedText == nil && !fieldsOnly
            ? LocalScreenTargets.ordinalCandidates(for: clause, on: snapshot).map(Set.init)
            : nil
        var scored: [(index: Int, element: ScreenElement, text: String, score: Int)] = []
        for (index, element) in snapshot.elements.enumerated() {
            guard !element.refusesClicks else { continue }
            if let ordinalCandidates, !ordinalCandidates.contains(element.id) { continue }
            let isInput = Self.inputRoles.contains(element.role)
            // Dictated text is never typed into a secure field by this path; the gate would stop it anyway.
            if isInput, typedText != nil, secure.contains(element.id) { continue }
            if fieldsOnly {
                guard isInput else { continue }
            } else {
                let clickable = Self.clickRoles.contains(element.role)
                    || (!element.actions.isEmpty && element.role != .window && element.role != .menuBar)
                guard clickable || isInput else { continue }
            }
            // A secure or hidden-value field is shown by label or title only, like in the other evidence.
            // The raw text only ranks (it never leaves this process); the redactor runs on the kept few below.
            let text = rawText(element, labelOnly: secure.contains(element.id) || hiddenValue.contains(element.id))
            // An element the person could not name is not offered, except the focused one and text inputs.
            guard text != nil || isInput || element.isFocused else { continue }
            var score = 0
            if isInput { score += 60 }
            if Self.clickRoles.contains(element.role) { score += 80 }
            if !element.actions.isEmpty { score += 40 }
            if element.isFocused || element.id == snapshot.focusedElement { score += 70 }
            if element.isSelected { score += 15 }
            if text != nil { score += 20 }
            if element.frame != nil { score += 5 }
            if let text, !terms.isEmpty {
                let normalized = TextNormalizer.normalize(text)
                var matches = 0
                for term in terms where normalized.contains(term) {
                    matches += 1
                    if matches == 2 { break }
                }
                score += min(90, matches * 45)
            }
            scored.append((index, element, text ?? "", score))
        }
        // Keep the best, then restore reading order (offscreen elements last).
        let best = scored
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .prefix(maxOptions)
        // Rows from the top, left to right inside a row: a card one point higher is still in its row.
        let kept = ReadingOrder.sorted(Array(best), frame: { $0.element.frame }, index: { $0.index })
        return kept.enumerated().map { offset, item in
            let role = item.element.role.rawValue
            // Redact the whole text first, then shorten: cutting first could leave half of a secret behind.
            let visible = item.text.isEmpty ? "" : Self.shortened(redactor.redactText(item.text).text, maxLabelCharacters)
            let shown = visible.isEmpty ? "" : " \(Self.quoted(visible))"
            let focus = item.element.isFocused ? " focused" : ""
            if let typedText, Self.inputRoles.contains(item.element.role) {
                let action = Action.typeText(text: typedText, into: .element(item.element.id))
                return JevOnlyOption(
                    key: "id_\(offset)",
                    label: "type \(Self.quoted(Self.shortened(redactor.redactText(typedText).text, 40))) into \(role)\(shown)\(focus)",
                    action: action
                )
            }
            let action = Action.click(target: .element(item.element.id), button: .left, count: 1)
            return JevOnlyOption(key: "id_\(offset)", label: "\(role)\(shown)\(focus)", action: action)
        }
    }

    /// Secure fields (never typed into here) and fields whose value or placeholder must not leave.
    ///
    /// With the observation's metadata the observer already classified this very snapshot
    /// (`ObservationValuePolicy`, once per observation: about 0,1 ms per element), so the result is used as is
    /// instead of classifying again on every step. Without it (tests, benches) the same classification runs here.
    private func sensitiveIDs(
        snapshot: AccessibilitySnapshot, metadata: ObservationMetadata?
    ) -> (secure: Set<ElementID>, hiddenValue: Set<ElementID>) {
        var secure = Set<ElementID>()
        var hidden = Set<ElementID>()
        if let metadata {
            secure.formUnion(metadata.secureElementIDs)
            hidden.formUnion(metadata.hiddenValueElementIDs)
            if metadata.focusedElementIsSecure, let focused = metadata.focusedElement?.id ?? snapshot.focusedElement {
                secure.insert(focused)
            }
        } else {
            hidden = ObservationValuePolicy.classify(snapshot).hiddenElementIDs
        }
        for element in snapshot.elements where SurfaceClassifier.isSecureTextField(element) {
            secure.insert(element.id)
        }
        return (secure, hidden)
    }

    /// The first useful text of an element, trimmed and bounded (not yet redacted). Never the value, and never
    /// the placeholder of a secure or hidden-value field (it may carry the secret itself).
    private func rawText(_ element: ScreenElement, labelOnly: Bool) -> String? {
        let candidates = labelOnly ? [element.label, element.title] : [element.label, element.title, element.placeholder]
        for candidate in candidates {
            guard let candidate else { continue }
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            return String(trimmed.prefix(Self.maxRawCharacters))
        }
        return nil
    }

    /// Far more than any label shown (`maxLabelCharacters`), so a secret that starts inside the shown part
    /// always lies whole inside what the redactor sees.
    private static let maxRawCharacters = 400

    private func lexicalTerms(_ clause: String) -> [String] {
        TextNormalizer.words(TextNormalizer.normalize(clause))
            .filter { $0.count > 2 && !Self.stopwords.contains($0) }
    }

    static func shortened(_ text: String, _ limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.count > limit else { return flat }
        return String(flat.prefix(limit - 1)) + "…"
    }

    static func quoted(_ text: String) -> String {
        var result = "\""
        for character in text {
            switch character {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "\n", "\r", "\t": result += " "
            default: result.append(character)
            }
        }
        return result + "\""
    }
}

/// A shortcut or a scroll the app offers next to the screen's elements, for steps no element answers
/// ("volta a página", "fecha essa aba", "rola até o final"). Fixed and small on purpose: navigation and view
/// only. Editing shortcuts (copy, paste, save, undo) stay with the local grammar, and what every one of
/// these does is still decided by the safety gate, because the step carries the planner's origin.
public struct JevOnlyShortcut: Hashable, Sendable {
    public var key: String
    public var label: String
    public var action: Action

    public init(key: String, label: String, action: Action) {
        self.key = key
        self.label = label
        self.action = action
    }
}

public enum JevOnlyShortcuts {
    /// Same distance the local grammar scrolls ("rola pra baixo": 400).
    private static let scrollDistance = 400.0

    public static let menu: [JevOnlyShortcut] = {
        let keys: [(label: String, key: String, modifiers: Set<Modifier>)] = [
            ("go back to the previous page", "left-bracket", [.command]),
            ("go forward to the next page", "right-bracket", [.command]),
            ("reload the page", "r", [.command]),
            ("open a new tab", "t", [.command]),
            ("close the current tab or window", "w", [.command]),
            ("zoom in", "equal", [.command]),
            ("zoom out", "minus", [.command]),
            ("find text on the page", "f", [.command]),
            ("scroll to the top of the page", "home", []),
            ("scroll to the bottom of the page", "end", []),
            ("press return", "return", []),
            ("press escape", "escape", []),
        ]
        var entries: [(String, Action)] = keys.compactMap { entry in
            (try? KeyCombo(key: entry.key, modifiers: entry.modifiers)).map { (entry.label, Action.press($0)) }
        }
        entries.append(("scroll down a little", .scroll(target: .focused, dx: 0, dy: -scrollDistance)))
        entries.append(("scroll up a little", .scroll(target: .focused, dx: 0, dy: scrollDistance)))
        return entries.enumerated().map { offset, entry in
            JevOnlyShortcut(key: "sc_\(offset)", label: "shortcut \(JevOnlyOptionBuilder.quoted(entry.0))", action: entry.1)
        }
    }()
}
