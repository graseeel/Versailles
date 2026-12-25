import Foundation

/// Shared text, shell and URL analysis helpers for the deterministic safety rules.
enum SafetyTextAnalysis {
    private static let posix = Locale(identifier: "en_US_POSIX")

    /// Bounded memo of normalized term words for `containsTerm`: call sites
    /// reuse the same literal term lists for every element, and normalizing
    /// a term per element per call dominated secure-field evidence scans.
    /// Locked, bounded (cleared wholesale when full), values immutable.
    private final class TermWordsCache: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: [String]] = [:]
        private let capacity = 256

        func words(for term: String) -> [String] {
            lock.lock()
            defer { lock.unlock() }
            if let cached = storage[term] { return cached }
            let words = SafetyTextAnalysis.normalized(term)
                .split(separator: " ").map(String.init)
            if storage.count >= capacity {
                storage.removeAll(keepingCapacity: true)
            }
            storage[term] = words
            return words
        }
    }

    private static let termWordsCache = TermWordsCache()

    /// Normalizes case, diacritics, whitespace, quotes and invisible Unicode characters.
    /// ASCII fast path for `normalized`: every step of the general path is an
    /// identity or a plain ASCII transform on ASCII input (curly quotes and
    /// confusables are non-ASCII; folding only lowercases; the scalar filter
    /// drops ASCII controls, which already removes tab/newline/VT/FF/CR, and
    /// the whitespace split then only collapses spaces). The output is
    /// byte-for-byte the general path's result on ASCII text.
    private static func normalizedASCIIFastPath(_ text: String) -> String? {
        guard text.utf8.count <= 1024, text.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        var result: [UInt8] = []
        result.reserveCapacity(text.utf8.count)
        var pendingSpace = false
        for byte in text.utf8 {
            if byte < 0x20 || byte == 0x7F { continue }
            if byte == 0x20 {
                pendingSpace = !result.isEmpty
                continue
            }
            if pendingSpace {
                result.append(0x20)
                pendingSpace = false
            }
            result.append(byte >= 65 && byte <= 90 ? byte + 32 : byte)
        }
        return String(decoding: result, as: UTF8.self)
    }

    static func normalized(_ text: String) -> String {
        if let fastPath = normalizedASCIIFastPath(text) { return fastPath }
        let replaced = text
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "’", with: "'")
        let initiallyMapped = replaceCommonConfusables(in: replaced)
        let folded = initiallyMapped.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posix)
        // Case folding can turn uppercase Cyrillic/Greek lookalikes into lowercase ones;
        // map once more after folding so uppercase confusables cannot bypass matching.
        let confusableMapped = replaceCommonConfusables(in: folded)
        let scalars = confusableMapped.unicodeScalars.compactMap { scalar -> Unicode.Scalar? in
            switch scalar.value {
            case 0x00AD, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x206F, 0xFEFF:
                return nil
            case 0xFF01...0xFF5E:
                return Unicode.Scalar(scalar.value - 0xFEE0)
            default:
                return CharacterSet.controlCharacters.contains(scalar) ? nil : scalar
            }
        }
        let cleaned = String(String.UnicodeScalarView(scalars))
        return cleaned
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    /// Confusable map, built once. The table itself is immutable, so sharing
    /// it across calls (and threads) does not change any result.
    private static let confusableMap: [Character: Character] = {
        let pairs: [(UInt32, Character)] = [
            (0x0430, "a"), (0x0435, "e"), (0x043E, "o"), (0x0440, "p"), (0x0441, "c"),
            (0x0445, "x"), (0x0443, "y"), (0x043C, "m"), (0x0442, "t"), (0x043D, "h"),
            (0x043A, "k"), (0x0432, "b"), (0x0455, "s"), (0x0456, "i"), (0x0458, "j"),
            (0x03B1, "a"), (0x03B5, "e"), (0x03BF, "o"), (0x03C1, "p"), (0x03C4, "t"),
            (0x03C7, "x"), (0x03BD, "v"), (0x03BC, "m"), (0x03B9, "i"), (0x03BA, "k"), (0x03C5, "u"),
        ]
        var map: [Character: Character] = [:]
        for (scalarValue, replacement) in pairs {
            if let scalar = Unicode.Scalar(scalarValue) {
                map[Character(scalar)] = replacement
            }
        }
        return map
    }()

    /// Maps common Cyrillic/Greek lookalikes used in command and label evasion.
    /// This affects only matching; the original user-visible text is never mutated.
    private static func replaceCommonConfusables(in text: String) -> String {
        String(text.map { confusableMap[$0] ?? $0 })
    }

    /// Concatenates user-visible element text that can disclose the semantic effect of a target.
    static func elementText(_ element: ScreenElement?) -> String {
        guard let element else { return "" }
        return normalized([
            element.title,
            element.label,
            element.value,
            element.placeholder,
            element.help,
            element.subrole,
            element.rawRole,
        ].compactMap { $0 }.joined(separator: " "))
    }

    /// Extracts the payload text of typing-like actions.
    static func typedPayload(_ action: Action) -> String? {
        switch action {
        case let .typeText(text, _): return text
        case let .setValue(_, value): return value
        default: return nil
        }
    }

    /// Returns true when the action can produce a material UI effect on the resolved target.
    static func isMaterialInteraction(_ action: Action) -> Bool {
        switch action {
        case .click, .drag, .typeText, .press, .performElementAction, .setValue, .scroll:
            return true
        case .moveMouse, .openApplication, .openURL, .activate, .wait:
            return false
        }
    }

    /// Returns true when a target resolution is needed before classification can be trusted.
    static func requiresResolvedTarget(_ action: Action) -> Bool {
        switch action {
        case .click, .scroll, .typeText, .performElementAction, .setValue:
            return true
        case .press, .drag:
            return true
        case .moveMouse, .openApplication, .openURL, .activate, .wait:
            return false
        }
    }

    /// Whether a key combo is any common paste shortcut. Additional modifiers do not make paste safe.
    static func isPaste(_ combo: KeyCombo) -> Bool {
        combo.key == "v" && combo.modifiers.contains(.command)
    }

    /// True when an AX action name is a paste action (`AXPaste`, `AXPasteAndMatchStyle`,
    /// or the bare spellings), regardless of the element it is performed on.
    static func isPasteActionIdentifier(_ actionName: String) -> Bool {
        let compact = normalized(actionName)
            .filter { $0.isLetter || $0.isNumber || $0 == ":" }
        return ["axpaste", "axpasteandmatchstyle", "paste", "pasteandmatchstyle", "paste:"]
            .contains(compact)
    }

    /// True when the element is a menu item whose visible label is a paste command
    /// ("Paste", "Colar", and the other locales the editing phrases already cover).
    static func isPasteMenuItem(_ element: ScreenElement?) -> Bool {
        guard let element, isMenuItem(element) else { return false }
        let label = normalized([element.title, element.label, element.help].compactMap { $0 }.joined(separator: " "))
        guard !label.isEmpty else { return false }
        return containsAnyTerm(label, [
            "paste", "paste and match style",
            "colar", "colar e manter estilo",
            "pegar", "coller", "einfugen", "incolla",
        ])
    }

    /// True when the action itself pastes, by any of the three routes the planner and
    /// the executor can take: the Cmd+V shortcut, an `AXPaste`/`AXPasteAndMatchStyle`
    /// element action, or invoking a Paste/Colar menu item (click, or `AXPress` on it).
    /// Clipboard risk rules must see all three; checking only the shortcut let a
    /// secret reach the target through the other routes with a mere confirmation.
    static func isPasteInvocation(_ action: Action, element: ScreenElement?) -> Bool {
        switch action {
        case let .press(combo):
            return isPaste(combo)
        case let .performElementAction(_, name):
            return isPasteActionIdentifier(name) || isPasteMenuItem(element)
        case .click:
            return isPasteMenuItem(element)
        default:
            return false
        }
    }

    /// Whether a key combo is any common copy shortcut. Additional modifiers do not make copy safe.
    static func isCopy(_ combo: KeyCombo) -> Bool {
        combo.key == "c" && combo.modifiers.contains(.command)
    }

    /// Whether the target is a secure text field by resolver flag or by direct element evidence.
    static func isSecureTextField(_ target: TargetContext) -> Bool {
        target.isSecureTextField || isSecureElementEvidence(target.element)
    }

    /// True when the action is a drag executed while a secure field holds accessibility focus.
    static func isDragWithSecureFocus(_ action: Action, target: TargetContext) -> Bool {
        guard case .drag = action else { return false }
        return target.isFocusedElementSecure
    }

    /// True when an AX action name is a standard editing action or selector (copy/cut/paste/select all/undo/redo/delete/clear).
    static func isEditingActionIdentifier(_ actionName: String) -> Bool {
        let compact = normalized(actionName)
            .filter { $0.isLetter || $0.isNumber || $0 == ":" }
        let editingIdentifiers: Set<String> = [
            "axcopy", "axcut", "axpaste", "axpasteandmatchstyle", "axselectall",
            "axundo", "axredo", "axdelete", "axclear",
            "copy", "cut", "paste", "pasteandmatchstyle", "selectall",
            "undo", "redo", "delete", "clear",
            "copy:", "cut:", "paste:", "pasteandmatchstyle:", "selectall:",
            "undo:", "redo:", "delete:", "clear:",
        ]
        return editingIdentifiers.contains(compact)
    }

    /// True when an element is a menu item (by normalized role or raw AX role).
    static func isMenuItem(_ element: ScreenElement?) -> Bool {
        guard let element else { return false }
        if element.role == .menuItem { return true }
        let raw = normalized(element.rawRole)
        return raw.contains("axmenuitem") || raw == "menuitem"
    }

    /// True when the element's label, title, or declared AX actions identify an editing command
    /// (copy, cut, paste, select all, undo, redo) across supported languages.
    static func isEditingMenuItemOrControl(_ element: ScreenElement?) -> Bool {
        guard let element else { return false }
        if element.actions.contains(where: isEditingActionIdentifier) {
            return true
        }
        let label = normalized([element.title, element.label, element.help].compactMap { $0 }.joined(separator: " "))
        guard !label.isEmpty else { return false }
        let editingPhrases: [String] = [
            // English
            "copy", "cut", "paste", "paste and match style", "select all", "undo", "redo",
            // Portuguese
            "copiar", "recortar", "colar", "colar e manter estilo", "selecionar tudo", "desfazer", "refazer",
            // Spanish
            "cortar", "pegar", "seleccionar todo", "deshacer", "rehacer",
            // French
            "copier", "couper", "coller", "tout selectionner", "selectionner tout", "annuler", "retablir",
            // German
            "kopieren", "ausschneiden", "einfugen", "alles auswahlen", "ruckgangig", "wiederholen",
            // Italian
            "copia", "taglia", "incolla", "seleziona tutto", "annulla", "ripeti",
        ]
        return containsAnyTerm(label, editingPhrases)
    }

    /// True when a `click` or `performElementAction` invokes an editing menu item or editing AX action.
    static func isEditingAction(_ action: Action, element: ScreenElement?) -> Bool {
        switch action {
        case let .performElementAction(_, name):
            if isEditingActionIdentifier(name) { return true }
            return isEditingMenuItemOrControl(element)
        case .click:
            return isEditingMenuItemOrControl(element)
        default:
            return false
        }
    }

    /// True for a plain close-window shortcut (`Cmd+W`).
    static func isCloseWindowShortcut(_ combo: KeyCombo) -> Bool {
        combo.key == "w" && combo.modifiers == [.command]
    }

    /// True for a non-editing window close control (close button or "Close Window" menu item).
    static func isWindowCloseControl(_ element: ScreenElement?) -> Bool {
        guard let element, !isEditingMenuItemOrControl(element) else { return false }
        let subrole = normalized(element.subrole ?? "")
        if subrole == "axclosebutton" {
            return true
        }
        guard element.role == .button || isMenuItem(element) else { return false }
        let label = normalized([element.title, element.label].compactMap { $0 }.joined(separator: " "))
        guard !label.isEmpty else { return false }
        let closeLabels: Set<String> = [
            "close", "close window",
            "fechar", "fechar janela",
            "cerrar", "cerrar ventana",
            "fermer", "fermer la fenetre",
            "schliessen", "fenster schliessen", "schließen", "fenster schließen",
            "chiudi", "chiudi finestra",
        ]
        return closeLabels.contains(label)
    }

    /// True when an element is a non-secure text input field that is safe to click to move focus away.
    static func isNonSecureInputField(_ element: ScreenElement?) -> Bool {
        guard let element,
              !isSecureElementEvidence(element),
              !isMenuItem(element),
              !isEditingMenuItemOrControl(element) else { return false }
        let roleEvidence = normalized([element.rawRole, element.subrole].compactMap { $0 }.joined(separator: " "))
        return element.role == .textField
            || element.role == .textArea
            || element.role == .comboBox
            || roleEvidence.contains("axtextfield")
            || roleEvidence.contains("axtextarea")
            || roleEvidence.contains("axcombobox")
            || roleEvidence.contains("axsearchfield")
    }

    /// True when an approval/confirmation-like button has no resolved owning app (AB-02/AB-03 fail-closed).
    static func isOwnerlessApprovalControl(_ element: ScreenElement?) -> Bool {
        guard let element else { return false }
        let label = normalized([element.title, element.label].compactMap { $0 }.joined(separator: " "))
        guard !label.isEmpty else { return false }
        return containsAnyTerm(label, [
            "confirm", "confirmar",
            "approve", "aprovar",
            "allow", "permitir",
            "authorize", "autorizar",
        ])
    }

    /// Whether the element is a search field: the `AXSearchField` subrole, or a
    /// single-line text field or combo box whose own label, title or placeholder says search and nothing about
    /// writing a message or a comment. A text area or a secure field never is.
    static func isSearchField(_ element: ScreenElement?) -> Bool {
        guard let element, !isSecureElementEvidence(element) else { return false }
        if normalized(element.subrole ?? "").contains("axsearchfield") { return true }
        // A page may use a text area for its search box.
        guard [.textField, .comboBox, .textArea].contains(element.role) else { return false }
        let hints = normalized([element.label, element.title, element.placeholder].compactMap { $0 }.joined(separator: " "))
        guard containsAnyTerm(hints, [
            "search", "find", "pesquisar", "pesquise", "pesquisa", "buscar", "busque", "busca", "procurar", "procure",
            "o que voce procura", "o que voce esta procurando", "o que voce quer ouvir", "o que voce quer assistir",
            "what are you looking for", "what do you want to listen to", "what do you want to play", "what do you want to watch",
        ]) else {
            return false
        }
        return !containsAnyTerm(hints, peopleTerms + [
            "escrever", "escreva", "write", "compose", "enviar", "send", "post", "publicar", "ask", "perguntar",
        ])
    }

    private static let peopleTerms = [
        "mensagem", "message", "comentario", "comment", "responder", "resposta", "reply", "chat", "conversa",
    ]

    /// Whether the field holds an item of a list of tasks: it says so, or its window does, and neither says anything about
    /// writing to people. In a field nobody can name, Return may send.
    static func mayHoldATask(_ target: TargetContext) -> Bool {
        guard let element = target.element, !isSecureTextField(target),
              !PaymentAndIdentityData.isBlockedField(element, flows: target.sensitiveFlows) else { return false }
        let hints = normalized([element.label, element.title, element.placeholder].compactMap { $0 }.joined(separator: " "))
        let window = normalized([target.windowTitle, target.app?.name].compactMap { $0 }.joined(separator: " "))
        return !containsAnyTerm(hints, peopleTerms) && !containsAnyTerm(window, peopleTerms)
            && (containsAnyTerm(hints, taskTerms + ["lista", "list", "item", "itens", "items"]) || containsAnyTerm(window, taskTerms))
    }

    private static let taskTerms = [
        "tarefa", "tarefas", "task", "tasks", "todo", "todos", "to do", "to-do", "lembrete", "lembretes", "reminder", "reminders", "afazeres",
        "pendencias", "checklist", "todoist", "ticktick",
    ]

    /// A web page: the enrichment said so, or a known browser is the target's app (fallback when the signal
    /// is missing, e.g. in a caller that does not enrich).
    static func isWebSurface(_ target: TargetContext) -> Bool {
        target.isWebPage || isBrowser(target.app)
    }

    /// A browser in front: what is typed there can leave the machine even when no page address was observed
    ///. The list is `KnownApplications`.
    static func isBrowser(_ app: AppRef?) -> Bool {
        KnownApplications.isBrowser(app?.bundleID)
    }

    /// The text a person sees on the element itself (title, label, value, help), without roles.
    static func visibleLabel(_ element: ScreenElement?) -> String {
        guard let element else { return "" }
        return normalized([element.title, element.label, element.value, element.help]
            .compactMap { $0 }.joined(separator: " ")).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `visibleLabel` without the keys its texts end with: "Fechar (⌘W)" says "Fechar".
    static func visibleName(_ element: ScreenElement?) -> String {
        guard let element else { return "" }
        return normalized([element.title, element.label, element.value, element.help]
            .compactMap { $0.map(ShortcutHint.removed) }.joined(separator: " "))
    }

    /// Whether the label carries an amount of money: "R$ 90,00", "$9.99".
    static func namesAnAmount(_ element: ScreenElement) -> Bool {
        let label = [element.title, element.label].compactMap { $0 }.joined(separator: " ")
        return label.contains { "$€£¥₿".contains($0) } && label.contains(where: \.isNumber)
    }

    /// Returns true when the action delivers keyboard input to whatever holds accessibility focus
    /// (explicitly `.focused` or implicitly `nil`).
    static func isFocusedKeyboardAction(_ action: Action) -> Bool {
        switch action {
        case .press:
            return true
        case let .typeText(_, target):
            return target == nil || target == .focused
        default:
            return false
        }
    }

    /// Whether accessibility role, subrole or input labels identify a secure text field.
    static func isSecureElementEvidence(_ element: ScreenElement?) -> Bool {
        guard let element else { return false }
        let roleEvidence = normalized([element.rawRole, element.subrole].compactMap { $0 }.joined(separator: " "))
        if roleEvidence.contains("axsecuretextfield") || roleEvidence.contains("securetextfield")
            || containsTerm(roleEvidence, "secure text") {
            return true
        }
        let isTextInputRole = element.role == .textField
            || element.role == .textArea
            || roleEvidence.contains("axtextfield")
            || roleEvidence.contains("axtextarea")
        guard isTextInputRole else { return false }
        let hints = [element.title, element.label, element.placeholder, element.help]
        // A masked value (`••••••`) or a mask-only hint is the look of a password field, with no word.
        if hints.contains(where: isMaskOnly) || isMaskOnly(element.value) {
            return true
        }
        let labelEvidence = normalized(hints.compactMap { $0 }.joined(separator: " "))
        return containsAnyTerm(labelEvidence, secureFieldLabelTerms)
    }

    /// Password-field label terms, matched as whole words after normalization (case and accents folded),
    /// so `PIN` matches while `Pineapple` or `Shipping` do not. Kept to unambiguous credential words in the
    /// languages the project covers; the observer's `ObservationValuePolicy` adds a much broader list.
    static let secureFieldLabelTerms: [String] = [
        "password", "passcode", "pincode", "senha", "otp", "2fa",
        "verification code", "codigo de verificacao", "one time code",
        "security code", "codigo de seguranca",
        "pin", "cvv", "cvc", "passphrase", "palavra passe", "contrasena", "mot de passe",
        "passwort", "kennwort", "wachtwoord", "one time password", "nova senha", "senha atual",
    ]

    /// Characters password fields use to mask their content or hint at it.
    private static let maskScalars: Set<Unicode.Scalar> = [
        "*", "\u{2022}", "\u{25CF}", "\u{2219}", "\u{00B7}", "\u{2981}", "\u{26AB}",
        "\u{204E}", "\u{2055}", "\u{2731}", "\u{FF0A}", "\u{2B24}", "\u{25E6}", "\u{2027}",
    ]

    /// True for text made only of mask characters (at least two) and whitespace.
    static func isMaskOnly(_ text: String?) -> Bool {
        guard let text else { return false }
        var masks = 0
        for scalar in text.unicodeScalars {
            if maskScalars.contains(scalar) {
                masks += 1
            } else if !scalar.properties.isWhitespace {
                return false
            }
        }
        return masks >= 2
    }

    /// Returns the best available final field or shell line, or nil when it cannot be reconstructed.
    ///
    /// Shell surfaces are strict: an absent or incomplete final line means an unknown command.
    /// Absolute-block analysis may still inspect a typed payload separately as a fragment.
    static func reconstructedInput(step: ActionStep, context: SafetyContext) -> String? {
        if let effective = context.target.effectiveInput {
            guard effective.isComplete else { return nil }
            return effective.text
        }

        if context.target.isShellSurface {
            return nil
        }
        if case let .typeText(text, _) = step.action {
            return text
        }
        if case let .setValue(_, value) = step.action {
            return value
        }
        return nil
    }

    /// Normalizes shell text before matching anti-evasion rules.
    static func normalizedShell(_ text: String) -> String {
        let continued = text
            .replacingOccurrences(of: "\\\n", with: " ")
            .replacingOccurrences(of: "\\\r\n", with: " ")
        // Expand the shell variables most commonly abused for matcher evasion before
        // punctuation is stripped. `${IFS}` is whitespace and `$HOME` is the home prefix.
        let ifsExpanded = SecretPatternMatcher.replacingMatches(
            pattern: #"(?i)\$(?:\{ifs\}|ifs)(?![a-z0-9_])"#,
            in: continued,
            template: " "
        ).text
        let homeExpanded = SecretPatternMatcher.replacingMatches(
            pattern: #"(?i)\$(?:\{home\}|home)(?![a-z0-9_])"#,
            in: ifsExpanded,
            template: "~"
        ).text
        // Shell quotes do not change the command word in constructions such as r"m".
        // Removing them here is a matcher normalization, not shell parsing or execution.
        let unquoted = homeExpanded
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "'", with: "")
        // A backslash can escape one character at a time (r\m). Remove it after line
        // continuations have already been folded so the matcher sees the effective text.
        let unescaped = unquoted.replacingOccurrences(of: "\\", with: "")
        return normalized(unescaped)
    }

    /// Returns shell tokens after whitespace normalization. This is not a shell interpreter; it is a conservative classifier.
    static func shellTokens(_ text: String) -> [String] {
        normalizedShell(text).split(separator: " ").map(String.init)
    }

    /// Returns whether a simple command line is within the strict read-only shell allowlist.
    static func isSimpleReadOnlyShellCommand(_ command: String, allowlist: Set<String>) -> Bool {
        let normalized = normalizedShell(command)
        guard !normalized.isEmpty else { return false }
        let forbiddenCharacters: [Character] = ["|", "&", ";", "<", ">", "(", ")", "`", "$", "\\"]
        guard !normalized.contains(where: { forbiddenCharacters.contains($0) }) else { return false }
        let tokens = normalized.split(separator: " ").map(String.init)
        guard let executableToken = tokens.first, allowlist.contains(executableBasename(executableToken)) else { return false }
        let sensitiveFragments = ["~", ".ssh", ".aws", ".kube", ".env", ".netrc", "cookies", "keychain", "keys.env"]
        return !tokens.dropFirst().contains { token in
            sensitiveFragments.contains { fragment in token.contains(fragment) }
        }
    }

    /// Whether a URL scheme executes content or embeds active markup.
    static func isDangerousURLScheme(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "javascript" { return true }
        if scheme == "data" {
            let mimeAndBody = normalized(url.absoluteString)
            return mimeAndBody.hasPrefix("data:text/html") || mimeAndBody.contains("script") || mimeAndBody.contains("%3cscript")
        }
        return false
    }

    /// Whether opening this URL would already expose a credential to its destination.
    static func urlContainsEmbeddedSecret(_ url: URL) -> Bool {
        if let password = url.password, !password.isEmpty { return true }
        if containsPossiblyEncodedSecret(url.absoluteString) { return true }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems else { return false }
        let sensitiveNames = ["token", "key", "apikey", "api_key", "secret", "password", "passwd", "cookie", "session", "auth"]
        return items.contains { item in
            let value = item.value ?? ""
            if !value.isEmpty && containsPossiblyEncodedSecret(value) { return true }
            let name = normalized(item.name).replacingOccurrences(of: "-", with: "_")
            return sensitiveNames.contains(where: { name == $0 || name.hasSuffix("_\($0)") }) && !value.isEmpty
        }
    }

    /// Returns whether raw, normalized or repeatedly percent-decoded text contains a credential shape.
    static func containsPossiblyEncodedSecret(_ text: String) -> Bool {
        var current = text
        for _ in 0...3 {
            if containsSecretRespectingEvasion(current) { return true }
            guard let decoded = current.removingPercentEncoding, decoded != current else { break }
            current = decoded
        }
        return false
    }

    /// Returns whether raw or Unicode-normalized text contains a credential shape.
    static func containsSecretRespectingEvasion(_ text: String) -> Bool {
        if SecretPatternMatcher.containsSecret(text) { return true }
        let normalizedText = normalized(text)
        return normalizedText != text && SecretPatternMatcher.containsSecret(normalizedText)
    }

    /// Whether a file URL names a common executable, installer or script.
    static func isExecutableFileURL(_ url: URL, on system: HostSystem = .current) -> Bool {
        url.scheme?.lowercased() == "file" && isExecutable(extension: url.pathExtension, on: system)
    }

    /// Whether opening a file with this extension runs it.
    static func isExecutable(extension pathExtension: String, on system: HostSystem = .current) -> Bool {
        let pathExtension = pathExtension.lowercased()
        return ["app", "pkg", "mpkg", "dmg", "sh", "bash", "zsh", "command", "terminal", "tool", "bin", "exe", "scpt",
                "applescript", "jar", "workflow", "action", "shortcut", "service"].contains(pathExtension)
            || system == .windows && ["msi", "msp", "msix", "msixbundle", "appx", "appxbundle", "appinstaller", "com", "bat", "cmd", "ps1", "vbs", "vbe", "js",
                                      "jse", "wsf", "hta", "scr", "pif", "cpl", "msc", "reg", "lnk"].contains(pathExtension)
    }

    /// Whether an http(s) URL is ordinary navigation rather than a custom external scheme.
    static func isOrdinaryWebURL(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    /// Returns the final path component of an executable token.
    static func executableBasename(_ token: String) -> String {
        token.split(separator: "/").last.map(String.init) ?? token
    }

    /// Whether normalized text contains any normalized term as a whole word or phrase.
    static func containsAnyTerm(_ text: String, _ terms: [String]) -> Bool {
        terms.contains { containsTerm(text, $0) }
    }

    /// Whether normalized text contains one normalized term bounded by non-alphanumeric characters.
    static func containsTerm(_ text: String, _ term: String) -> Bool {
        let words = termWordsCache.words(for: term)
        guard !words.isEmpty else { return false }
        // The regex below must contain the first word literally and
        // consecutively; when it is absent the regex cannot match either.
        guard text.contains(words[0]) else { return false }
        let body = words
            .map { NSRegularExpression.escapedPattern(for: $0) }
            .joined(separator: #"\s+"#)
        return SecretPatternMatcher.containsMatch(
            pattern: "(?<![A-Za-z0-9])" + body + "(?![A-Za-z0-9])",
            in: text
        )
    }

    /// A compact human target description that intentionally omits element values and payloads.
    static func targetDescription(_ context: SafetyContext) -> String {
        PrivacyRedactor().redactText(unredactedTargetDescription(context)).text
    }

    private static func unredactedTargetDescription(_ context: SafetyContext) -> String {
        let base: String
        if let app = context.target.app {
            if let host = context.target.url?.host, !host.isEmpty {
                base = "\(app.name) (\(host))"
            } else if let title = displayText(context.target.windowTitle, limit: 80) {
                base = "\(app.name) (\(title))"
            } else {
                base = displayText(app.name, limit: 80) ?? "the application"
            }
        } else if let host = context.target.url?.host, !host.isEmpty {
            base = host
        } else if let title = displayText(context.target.windowTitle, limit: 80) {
            base = title
        } else {
            base = "the current target"
        }

        let elementLabel = displayText(
            context.target.element?.label ?? context.target.element?.title ?? context.target.element?.placeholder,
            limit: 60
        )
        if let elementLabel, !base.contains(elementLabel) {
            return "\(base) – \(elementLabel)"
        }
        return base
    }

    /// Sanitizes whitespace/control characters and truncates local UI text for a confirmation summary.
    private static func displayText(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let whitespaceNormalized = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let scalars = whitespaceNormalized.unicodeScalars.filter { scalar in
            switch scalar.value {
            case 0x00AD, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x206F, 0xFEFF:
                return false
            default:
                return !CharacterSet.controlCharacters.contains(scalar)
            }
        }
        let cleaned = String(String.UnicodeScalarView(scalars))
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(limit))
    }

    /// How many times typing `text` presses Return: once per line break, `\r\n` included, as `TypingPlan`
    /// splits it.
    static func returnKeyCount(in text: String) -> Int {
        text.reduce(0) { $1.isNewline ? $0 + 1 : $0 }
    }

    /// The same of what `step` types, or sets as a value (`ActionStep.typed`).
    static func returnKeyCount(of step: ActionStep) -> Int { typedPayload(step.typed).map(returnKeyCount(in:)) ?? 0 }

    /// A payload-free, user-facing action label suitable for confirmations and logs.
    static func actionDescription(
        _ action: Action, applicationDisplayName: String? = nil,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        PrivacyRedactor().redactText(
            unredactedActionDescription(action, applicationDisplayName: applicationDisplayName, preferredLanguages)
        ).text
    }

    private static func unredactedActionDescription(
        _ action: Action, applicationDisplayName: String?, _ languages: [String]
    ) -> String {
        func say(_ portuguese: String, _ english: String) -> String { localizedText(portuguese, english, languages) }
        switch action {
        case let .click(_, button, count):
            let base: String
            switch button {
            case .left: base = say("clicar", "click")
            case .right: base = say("clicar com o botão direito", "right-click")
            case .middle: base = say("clicar com o botão do meio", "middle-click")
            }
            if count == 2 { return button == .left ? say("clicar duas vezes", "double-click") : say("\(base) duas vezes", "\(base) twice") }
            if count > 2 { return say("\(base) \(count) vezes", "\(base) \(count) times") }
            return base
        case .moveMouse:
            return say("mover o cursor", "move the pointer")
        case .drag:
            return say("arrastar", "drag")
        case .scroll:
            return say("rolar", "scroll")
        case let .typeText(text, _):
            switch returnKeyCount(in: text) {
            case 0: return say("digitar texto", "type text")
            case 1: return say("digitar texto e apertar Return", "type text and press Return")
            case let count: return say("digitar texto e apertar Return \(count) vezes", "type text and press Return \(count) times")
            }
        case let .press(combo):
            return say("pressionar", "press") + " " + keyComboDescription(combo)
        case let .openApplication(name):
            return openApplicationDescription(name: name, displayName: applicationDisplayName, preferredLanguages: languages)
        case .openURL:
            return say("abrir uma URL", "open a URL")
        case let .activate(app):
            if let name = displayText(app.name, limit: 60) {
                return say("ativar o app \(name)", "switch to the app \(name)")
            }
            return say("ativar um app", "switch to an app")
        case let .performElementAction(_, name):
            if let name = displayText(name, limit: 60) {
                return say("executar a ação de acessibilidade \(name)", "perform the accessibility action \(name)")
            }
            return say("executar uma ação de acessibilidade", "perform an accessibility action")
        case .setValue:
            return say("definir o valor de um campo", "set the value of a field")
        case .wait:
            return say("aguardar", "wait")
        }
    }

    /// Display names for common Apple apps, keyed by lowercased bundle identifier. Used only when the
    /// caller supplies no name from the installed-app catalog.
    private static let knownApplicationNames: [String: (portuguese: String, english: String)] = [
        "com.apple.calculator": ("Calculadora", "Calculator"),
        "com.apple.safari": ("Safari", "Safari"),
        "com.apple.finder": ("Finder", "Finder"),
        "com.apple.terminal": ("Terminal", "Terminal"),
        "com.apple.systempreferences": ("Ajustes do Sistema", "System Settings"),
        "com.apple.systemsettings": ("Ajustes do Sistema", "System Settings"),
        "com.apple.diskutility": ("Utilitário de Disco", "Disk Utility"),
        "com.apple.keychainaccess": ("Acesso às Chaves", "Keychain Access"),
        "com.apple.passwords": ("Senhas", "Passwords"),
    ]

    /// Names an application in a confirmation. Uses the catalog display name when given, then a known
    /// name for the bundle identifier, then the name itself unless it is a bare bundle identifier.
    /// Never names the frontmost application.
    static func openApplicationDescription(
        name: String, displayName: String?, preferredLanguages languages: [String] = Locale.preferredLanguages
    ) -> String {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let fallback = isBundleIdentifierLike(name) ? nil : displayText(name, limit: 60)
        let apple = knownApplicationNames[key].map { localizedText($0.portuguese, $0.english, languages) }
        if let known = displayText(displayName, limit: 60) ?? apple ?? fallback {
            return localizedText("abrir o app \(known)", "open the app \(known)", languages)
        }
        return localizedText("abrir um app", "open an app", languages)
    }

    /// Whether text has the reverse-DNS shape of a bundle identifier, such as `com.apple.calculator`.
    static func isBundleIdentifierLike(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return false }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 3 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
    }

    private static func keyComboDescription(_ combo: KeyCombo) -> String {
        var parts: [String] = []
        if combo.modifiers.contains(.command) { parts.append("cmd") }
        if combo.modifiers.contains(.option) { parts.append("option") }
        if combo.modifiers.contains(.control) { parts.append("control") }
        if combo.modifiers.contains(.shift) { parts.append("shift") }
        if combo.modifiers.contains(.function) { parts.append("fn") }
        parts.append(combo.key)
        return parts.joined(separator: "+")
    }
}

/// Control characters a typed text may not carry.
///
/// Sent as keyboard events, some of them act as keys: U+0003, the keypad Enter, fires the action of a text
/// field like Return. Only the line break (`\n`, `\r`) and Tab stay: the executor presses each as its own key,
/// with the focus checked before the next piece.
public enum ControlCharacterPolicy {
    /// For the person: why nothing was typed.
    public static var refusal: String { refusal(in: Locale.preferredLanguages) }

    package static func refusal(in languages: [String]) -> String {
        localizedText(
            "Não digitei: o texto tem um caractere de controle invisível, que pode agir como uma tecla, como o Enter.",
            "I didn't type it: the text has an invisible control character, which can act like a key, such as Enter.",
            languages)
    }

    /// Whether `text` has a C0 control character (U+0000 to U+001F), DEL (U+007F) or an AppKit function-key
    /// code (U+F700 to U+F8FF) other than `\n`, `\r` and Tab.
    public static func containsForbidden(_ text: String) -> Bool {
        // By scalar: "\r\n" is one Character, and both of its scalars are allowed.
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x09, 0x0A, 0x0D: false
            case 0x00...0x1F, 0x7F: true
            // Private-use block AppKit uses for function keys (arrows, F1, forward Delete): U+F700 to U+F8FF.
            case 0xF700...0xF8FF: true
            default: false
            }
        }
    }
}
