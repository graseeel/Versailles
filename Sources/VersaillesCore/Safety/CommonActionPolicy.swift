import Foundation

/// Marks the open-application step built to ask "did you mean this app?" after a misheard name.
///
/// The router builds that step when the spoken name only sounds like an installed app. It is a question
/// about which app the person meant, not a permission, so it stays confirmed while ordinary app opens no
/// longer are (product decision, 20/12/2026 22h20). The marker can only add a confirmation, never remove one.
public enum ApplicationClarification {
    public static let rationale = "versailles.clarify-application"

    /// Whether the step is the "did you mean this app?" question.
    public static func isClarification(_ step: ActionStep) -> Bool {
        guard case .openApplication = step.action else { return false }
        return step.rationale == rationale
    }
}

/// Which common, reversible actions run without a confirmation when the only reason to ask would be
/// that text read from the screen reached the model.
///
/// Product decision (20/12/2026 22h20): the agent is controlled by voice alone, so opening an app or a
/// site, switching apps, common shortcuts, scrolling, clicking ordinary buttons and links, typing into
/// ordinary fields and searching are not confirmed. Sending, buying, deleting, security settings, installs,
/// passwords and payment data keep their confirmations, which come from their risk level, not from here.
/// Absolute blocks and the injection-score contamination are untouched.
public enum CommonActionPolicy {
    /// Contamination reasons that only say "text from the screen (or a page, an e-mail, a document) went to
    /// the model". Every other reason (injection score, third-party audio, an external agent, following
    /// instructions found on screen at the person's request, an untrusted step, unknown provenance) still
    /// makes a low-risk planner step ask.
    public static let screenReadingReasons: Set<TaintReason> = [.externalInstructions]

    /// Whether the taint comes only from screen reading.
    public static func isScreenReadingOnly(_ taint: TaintState) -> Bool {
        guard case let .contaminated(_, reasons) = taint else { return false }
        return !reasons.isEmpty && reasons.isSubset(of: screenReadingReasons)
    }

    /// Whether the taint carries a reason stronger than screen reading, other than the ones ignored.
    public static func hasStrongContamination(_ taint: TaintState, ignoring ignored: Set<TaintReason> = []) -> Bool {
        guard case let .contaminated(_, reasons) = taint else { return false }
        return !reasons.subtracting(ignored).isSubset(of: screenReadingReasons)
    }

    /// Whether an injection score past the limit was recorded in the session.
    public static func hasInjectionScore(_ taint: TaintState) -> Bool {
        guard case let .contaminated(_, reasons) = taint else { return false }
        return reasons.contains(.injectionScore)
    }

    /// Whether a low-risk planner step may run silently although screen text reached the model.
    ///
    /// For a step that acts on the window in front only ordinary surfaces qualify: no sensitive flow, no shell, settings, password manager, system
    /// security dialog, the agent's own UI or a secure field. Key presses are limited to common shortcuts
    /// and navigation keys, and an address that carries personal data still asks.
    public static func allowsLowRiskStepDespiteScreenText(_ step: ActionStep, context: SafetyContext) -> Bool {
        let target = context.target
        // Opening a site or an application, switching to one and waiting do nothing to the window in front, so what that
        // window is (settings, a terminal, a password manager, a checkout) is no reason to ask. The address is still judged.
        switch step.action {
        case .wait, .activate, .openApplication: return !target.isSystemSecurityDialog
        case let .openURL(url): return !target.isSystemSecurityDialog && !urlCarriesPersonalData(url)
        // On Windows and Linux the system's own keys do not reach that window either.
        case let .press(combo) where target.system != .mac && combo.isSystemKey
            && combo.windowsCommand.map([.printScreen, .showDesktop, .startMenu].contains) != false: return !target.isSystemSecurityDialog
        default: break
        }
        // In a chat (the only flow is `.messaging`), typing the message is not the risky part; the
        // send (Return, a line break, the Send button) is judged on its own and asks unless the person asked.
        let typingInAChat = target.sensitiveFlows == [.messaging] && isTypingWithoutLineBreak(step)
        guard target.sensitiveFlows.isEmpty || typingInAChat,
              !target.isShellSurface,
              !target.isSystemSettingsSurface,
              !target.isPasswordManagerSurface,
              !target.isSystemSecurityDialog,
              !target.isOwnConfirmationUI,
              !SafetyTextAnalysis.isSecureTextField(target),
              !target.isFocusedElementSecure else { return false }

        switch step.action {
        case .moveMouse, .scroll:
            return true
        case .click, .performElementAction:
            // On a web page, a button with no words (an icon) could be "send" or "buy"; after
            // screen text it asks. Links and ordinary controls with a label pass.
            return !(SafetyTextAnalysis.isWebSurface(target) && isUnlabeledButton(target.element))
        case .typeText, .setValue:
            return SafetyTextAnalysis.returnKeyCount(of: step) == 0 || lineBreakIsSafe(target)
        case let .press(combo):
            if combo.key == "return" && combo.modifiers.isEmpty {
                return lineBreakIsSafe(target) && (target.returnSendsNothing || target.element?.role != .textArea || target.returnIsANewLine)
            }
            return isCommonShortcut(combo, in: target.app, webPage: target.isWebPage) || isNavigationKey(combo)
        case .drag, .wait, .activate, .openApplication, .openURL:
            return false
        }
    }

    private static func isTypingWithoutLineBreak(_ step: ActionStep) -> Bool {
        switch step.action {
        case .typeText, .setValue: SafetyTextAnalysis.returnKeyCount(of: step) == 0
        default: false
        }
    }

    /// Common shortcuts that act on the front application and are easy to undo: new window, tab or note,
    /// find, address bar, undo and redo, select all, text style, zoom, tab and window switching, hide and
    /// minimize. Close, quit, delete, copy, paste, save and print are not here.
    ///
    /// In the Finder and in the Explorer, Cmd+O, Cmd+Down and Cmd+Up open the selected item (an installer, a script),
    /// so they are not common there; in a browser, Cmd+Shift+N opens a private window.
    public static func isCommonShortcut(_ combo: KeyCombo, in app: AppRef? = nil, webPage: Bool = false) -> Bool {
        let key = combo.key
        let modifiers = combo.modifiers
        // Cmd+H and Cmd+M, by what they do on Windows.
        if let command = combo.windowsCommand { return [.hideApp, .minimizeWindow].contains(command) }
        if modifiers == [.command] {
            if KnownApplications.isFileManager(app?.bundleID), ["o", "up", "down"].contains(key) { return false }
            return commandShortcuts.contains(key)
        }
        if modifiers == [.command, .shift] {
            if key == "n", webPage || SafetyTextAnalysis.isBrowser(app) { return false }
            return commandShiftShortcuts.contains(key)
        }
        if modifiers == [.control] || modifiers == [.control, .shift] {
            return key == "tab"
        }
        return false
    }

    private static let commandShortcuts: Set<String> = [
        "n", "t", "f", "l", "g", "z", "a", "b", "i", "u", "h", "m", "o",
        "1", "2", "3", "4", "5", "6", "7", "8", "9", "0",
        "equal", "minus", "left-bracket", "right-bracket", "grave", "tab",
        "up", "down", "left", "right",
    ]

    private static let commandShiftShortcuts: Set<String> = [
        "n", "t", "z", "g", "left-bracket", "right-bracket", "grave", "tab",
    ]

    /// Arrows, page keys, Tab and Escape, alone or with Shift (to select). Space is not here: on a
    /// focused button it presses the button.
    static func isNavigationKey(_ combo: KeyCombo) -> Bool {
        guard combo.modifiers.isEmpty || combo.modifiers == [.shift] else { return false }
        return ["up", "down", "left", "right", "page-up", "page-down", "home", "end", "tab", "escape"]
            .contains(combo.key)
    }

    /// Return (or a line break being typed) after screen text passes in a real search field, or as a new line
    /// in a multi-line text outside a browser, such as a note. Anywhere else it may send or submit. The Return key
    /// alone, in such a text, also needs an application known to edit documents.
    private static func lineBreakIsSafe(_ target: TargetContext) -> Bool {
        if target.returnSendsNothing { return true }
        if SafetyTextAnalysis.isSearchField(target.element) { return true }
        guard let element = target.element else { return false }
        return element.role == .textArea && !SafetyTextAnalysis.isWebSurface(target)
    }

    /// A button or an unknown control that shows no words: only an icon.
    private static func isUnlabeledButton(_ element: ScreenElement?) -> Bool {
        guard let element else { return true }
        switch element.role {
        case .link, .tab, .menuItem, .checkbox, .radio, .textField, .textArea, .comboBox, .row, .cell, .list:
            return false
        default:
            // A label made only of an emoji or a symbol ("✈", "🗑") says nothing either. A dismiss
            // mark ("×", "✕") is the exception: it closes a notice on the page (rodada 4).
            let label = SafetyTextAnalysis.visibleLabel(element)
            if RiskClassifier.dismissLabels.contains(SafetyTextAnalysis.normalized(label)) { return false }
            return !label.contains { $0.isLetter || $0.isNumber }
        }
    }

    /// An e-mail address, a phone number, a CPF or SSN, or a payment card in the address. A page could
    /// ask the model to carry such data away in a link, so that link still asks.
    static func urlCarriesPersonalData(_ url: URL) -> Bool {
        let raw = url.absoluteString
        let decoded = raw.removingPercentEncoding ?? raw
        return textCarriesPersonalData(decoded.replacingOccurrences(of: "+", with: " "))
    }

    /// An e-mail address, a phone number, a CPF or SSN, a payment card, or another identity or bank
    /// document the absolute block knows (CNPJ, IBAN, RG, passport) in a text.
    static func textCarriesPersonalData(_ text: String) -> Bool {
        if PaymentAndIdentityData.containsBlockedValue(text) { return true }
        if !SecretPatternMatcher.paymentCardMatches(in: text).isEmpty { return true }
        if SecretPatternMatcher.containsMatch(
            pattern: #"\b[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}\b"#, in: text.uppercased()) { return true }
        if SecretPatternMatcher.containsMatch(pattern: #"(?<!\d)(?:\+?\d[ .()-]?){8,14}\d(?!\d)"#, in: text) {
            return true
        }
        return SecretPatternMatcher.containsMatch(pattern: #"(?<!\d)\d{3}\.?\d{3}\.?\d{3}-?\d{2}(?!\d)"#, in: text)
            || SecretPatternMatcher.containsMatch(pattern: #"(?<!\d)\d{3}-\d{2}-\d{4}(?!\d)"#, in: text)
    }
}
