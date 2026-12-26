import Foundation
import VersaillesCore

/// The agent process identity used to recognize the agent's own UI in accessibility data.
///
/// The strongest signal is the process identifier: any element owned by the agent's own pid is
/// the agent's own UI by construction. Bundle prefixes and process names cover the cases where
/// pid attribution is missing or the UI runs in a helper process (overlay, test host).
public struct AgentProcessIdentity: Sendable, Hashable {
    public var pids: Set<Int32>
    public var bundleIDPrefixes: [String]
    public var processNames: [String]

    public init(
        pids: Set<Int32> = [ProcessInfo.processInfo.processIdentifier],
        bundleIDPrefixes: [String] = ["dev.versailles"],
        processNames: [String] = ["Versailles", "versailles", "VersaillesApp", "versailles-testhost"]
    ) {
        self.pids = pids
        self.bundleIDPrefixes = bundleIDPrefixes
        self.processNames = processNames
    }

    /// True when the application reference belongs to the agent itself. PID equality decides
    /// immediately; otherwise a bundle-prefix or exact process-name match is enough — both are
    /// fail-closed directions (mistaking foreign UI for our own can only over-block, and the
    /// prefixes/names are not attainable by unrelated App Store software in practice).
    public func matches(_ app: AppRef?) -> Bool {
        guard let app else { return false }
        if pids.contains(app.pid) { return true }
        if let bundleID = app.bundleID?.lowercased() {
            for prefix in bundleIDPrefixes {
                let normalizedPrefix = prefix.lowercased()
                let dotted = normalizedPrefix.hasSuffix(".") ? normalizedPrefix : normalizedPrefix + "."
                // Dot-boundary matching: `dev.versailles` matches itself and `dev.versailles.*`
                // but never look-alikes such as `dev.versaillesish.evil`.
                if bundleID == normalizedPrefix || bundleID.hasPrefix(dotted) {
                    return true
                }
            }
        }
        return processNames.contains(app.name)
    }
}

/// Deterministic classification of the surface a step targets, derived from raw observation
/// facts (application references, element roles) — never from model output.
///
/// This classifier is the anti-F1 core: the semantic flags the safety policy needs cannot be
/// "forgotten" by upstream wiring because they are computed inside trusted safety code from
/// facts the observer cannot omit (a snapshot either exists or the target is unknown).
public enum SurfaceClassifier {
    /// Secure text entry is an element property and never depends on the owning application.
    /// Matches role/subrole evidence and conservative password labels on text fields and text areas.
    public static func isSecureTextField(_ element: ScreenElement?) -> Bool {
        guard let element else { return false }
        let roleEvidence = normalized([element.rawRole, element.subrole].compactMap { $0 }.joined(separator: " "))
        if roleEvidence.contains("securetextfield") || roleEvidence.contains("secure text") {
            return true
        }
        let isTextInputRole = element.role == .textField
            || element.role == .textArea
            || roleEvidence.contains("axtextfield")
            || roleEvidence.contains("axtextarea")
        guard isTextInputRole else { return false }
        let labelEvidence = normalized([
            element.title,
            element.label,
            element.placeholder,
            element.help,
        ].compactMap { $0 }.joined(separator: " "))
        return matchesAnyTokenPhrase(labelEvidence, secureLabelTerms)
    }

    /// Secure text entry derived from the observation layer's raw focused-element metadata, preserving
    /// protection even when the focused element was pruned from the planner-facing snapshot.
    public static func isSecureFocusedElement(_ focused: ObservedFocusedElement?) -> Bool {
        guard let focused else { return false }
        if focused.isSecure { return true }
        let roleEvidence = normalized([focused.rawRole, focused.subrole].compactMap { $0 }.joined(separator: " "))
        return roleEvidence.contains("securetextfield") || roleEvidence.contains("secure text")
    }

    /// True for terminal emulators where typed text is interpreted as shell commands.
    public static func isShellSurface(app: AppRef?, on system: HostSystem = .current) -> Bool {
        KnownApplications.isTerminal(app: app, on: system)
    }

    /// Whether `action` would run what is written in `element`, as in a terminal: the Explorer runs whatever is in its address bar, and the window
    /// of "Executar" is for nothing else. Going to a folder of this computer is what the bar is for, and runs nothing.
    public static func runs(_ action: Action, in element: ScreenElement?, of app: AppRef?, window: String?, on system: HostSystem = .current) -> Bool {
        guard system == .windows, KnownApplications.isFileManager(app?.bundleID) else { return false }
        let isToRun = ["executar", "run"].contains(normalized(window ?? ""))
        let isAddress = element.map { element in
            [.textField, .textArea, .comboBox].contains(element.role) && matchesAnyTokenPhrase(
                normalized([element.title, element.label, element.placeholder].compactMap { $0 }.joined(separator: " ")), ["endereco", "enderecos", "address"])
        } == true
        guard isToRun || isAddress else { return false }
        let written: String?
        switch action {
        case let .typeText(text, _): written = text
        case let .setValue(_, value): written = value
        // Nobody knows what is pasted.
        case let .press(combo) where combo.isPaste: written = nil
        case let .press(combo) where combo.key == KeyName.return.rawValue: written = element?.value
        case .click, .performElementAction:
            guard isToRun, element?.isPressable == true, element?.subrole != "AXCloseButton" else { return false }
            return !matchesAnyTokenPhrase(normalized([element?.title, element?.label].compactMap { $0 }.joined(separator: " ")), ["cancelar", "cancel"])
        default: return false
        }
        return written.map(isAFolder) != true
    }

    /// "C:\Users\Ana\Contas 2026", "shell:Downloads". Not one of another computer, nor a program, nor what has options after it.
    private static func isAFolder(_ text: String) -> Bool {
        let place = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "\\")
        guard place.range(of: #"^([A-Za-z]:|shell:[A-Za-z][A-Za-z ]*$|%userprofile%)(\\[^\\<>:"|?*%&;]*)*$"#, options: [.regularExpression, .caseInsensitive]) != nil,
              place.range(of: #"\s[-\\]|^.:\\windows"#, options: [.regularExpression, .caseInsensitive]) == nil else { return false }
        let last = place.split(separator: "\\").last ?? ""
        return !last.contains(".") || !KnownApplications.runs(extension: String(last.split(separator: ".").last ?? ""), on: .windows)
    }

    /// True for System Settings / System Preferences surfaces. On Windows, for Settings, the registry editor, MMC and the classic Control
    /// Panel, by the name of the executable.
    public static func isSystemSettingsSurface(app: AppRef?, on system: HostSystem = .current) -> Bool {
        guard let app else { return false }
        if let bundleID = app.bundleID?.lowercased(),
           bundleID == "com.apple.systemsettings" || bundleID == "com.apple.systempreferences" {
            return true
        }
        return KnownApplications.isExecutable(app, in: KnownApplications.systemToolExecutableNames, on: system)
            || app.bundleID.map { KnownApplications.systemToolDesktopNames.contains($0.lowercased()) } == true
    }

    /// Whether the window is of the classic Control Panel, which Windows shows inside the Explorer: by the way to the page that the address bar
    /// tells, by the way home that each page has, or by its title. In the folders on the side it is only one more line.
    static func showsTheControlPanel(_ snapshot: AccessibilitySnapshot?, on system: HostSystem = .current) -> Bool {
        guard system == .windows, let snapshot, KnownApplications.isFileManager(snapshot.app.bundleID) else { return false }
        let names: Set<String> = ["painel de controle", "control panel", "todos os itens do painel de controle", "all control panel items"]
        if names.contains(normalized(snapshot.windowTitle ?? "")) { return true }
        return snapshot.elements.contains { element in
            if [.button, .popUpButton, .link].contains(element.role), names.contains(normalized(element.title ?? "")) { return true }
            return ![.row, .cell].contains(element.role) && matchesAnyTokenPhrase(
                normalized([element.title, element.label, element.value].compactMap { $0 }.joined(separator: " ")),
                ["endereco painel de controle", "address control panel", "pagina inicial do painel de controle", "control panel home"])
        }
    }

    /// True for dedicated password-manager applications, including Apple Passwords.
    public static func isPasswordManagerSurface(app: AppRef?) -> Bool {
        guard let app else { return false }
        return KnownApplications.isPasswordManager(app.bundleID, name: app.name)
    }

    /// True for the privileged system dialogs owned by SecurityAgent, TCC, LocalAuthentication,
    /// CoreServicesUIAgent, EscrowSecurityAlert, Passwords and UserNotificationCenter.
    ///
    /// When no snapshot/element context is available, `com.apple.UserNotificationCenter` fails
    /// closed (`true`). Use the context-aware overload to distinguish permission/security alerts
    /// from benign notifications.
    public static func isSystemSecurityDialog(owner: AppRef?) -> Bool {
        isSystemSecurityDialog(owner: owner, snapshot: nil, targetElement: nil, isSecureField: false)
    }

    /// Context-aware security dialog classification (AB-02).
    ///
    /// In addition to the unconditional privileged owners, this handles:
    /// - `com.apple.UserNotificationCenter` when it presents a permission or security alert
    ///   (failing closed when no context is available);
    /// - a fallback rule for any `com.apple.*` UI presenting a dialog or sheet that contains
    ///   a secure field or authorization buttons ("Permitir", "Allow", or "OK" in an
    ///   authorization/security dialog);
    /// - on Windows, the programs that ask for a password or for a permission, the ones it does not let this app look into, and
    ///   the same fallback for a dialog of a program of its own.
    public static func isSystemSecurityDialog(
        owner: AppRef?,
        snapshot: AccessibilitySnapshot?,
        targetElement: ScreenElement?,
        isSecureField: Bool = false,
        on system: HostSystem = .current
    ) -> Bool {
        guard let owner else { return false }
        if isUnconditionalSystemSecurityDialogOwner(owner)
            || KnownApplications.isExecutable(owner, in: KnownApplications.securityDialogExecutableNames, on: system) {
            return true
        }
        if system == .windows, isHidden(owner) || asksForPermission(owner, snapshot: snapshot, targetElement: targetElement, isSecureField: isSecureField) {
            return true
        }
        if isUserNotificationCenter(owner) {
            let hasContext = snapshot != nil || targetElement != nil || isSecureField
            guard hasContext else { return true }
            return isSecureField
                || snapshotHasSecureElement(snapshot)
                || hasPermissionOrSecurityEvidence(snapshot: snapshot, targetElement: targetElement)
        }
        if isAppleSystemBundle(owner), isDialogOrSheet(snapshot: snapshot, targetElement: targetElement) {
            if isSecureField || snapshotHasSecureElement(snapshot) {
                return true
            }
            if hasAuthorizationButton(snapshot: snapshot, targetElement: targetElement) {
                return true
            }
        }
        return false
    }

    // MARK: - Windows

    /// Whether Windows does not say what program `owner` is: it runs with more rights than this app, as the window of User Account Control and
    /// whatever was opened as administrator do. Nothing pressed here would get there, and nothing should.
    private static func isHidden(_ owner: AppRef) -> Bool {
        guard owner.bundleID == nil else { return false }
        // With no path, the name is the title of the window, or the number of the process.
        let name = normalized(owner.name)
        return name.hasPrefix("pid-") || hiddenWindowTitles.contains(name)
    }

    /// Whether a dialog of Windows asks for a password, or for leave to do something: to run a file from the internet, to let a program through the
    /// firewall, to go into a folder of another person. By what the dialog itself says: the Explorer around it has an "Acesso rápido" of its own.
    private static func asksForPermission(
        _ owner: AppRef, snapshot: AccessibilitySnapshot?, targetElement: ScreenElement?, isSecureField: Bool
    ) -> Bool {
        guard isDialogOrSheet(snapshot: snapshot, targetElement: targetElement) else { return false }
        // Windows shows this one in the name of whatever program opened the file.
        if matchesAnyTokenPhrase(normalized(snapshot?.windowTitle ?? ""), ["abrir arquivo aviso de seguranca", "open file security warning"]) { return true }
        guard owner.bundleID.map(KnownApplications.comesWithWindows) == true else { return false }
        if isSecureField || snapshotHasSecureElement(snapshot) { return true }
        let asked = normalized([snapshot?.windowTitle, snapshot.flatMap { DialogText.around(targetElement, in: $0) }].compactMap { $0 }.joined(separator: " "))
        guard matchesAnyTokenPhrase(asked, securityDialogTextTerms) else { return false }
        return candidateElements(snapshot: snapshot, targetElement: targetElement).contains { element in
            element.isPressable && matchesAnyTokenPhrase(normalized([element.title, element.label].compactMap { $0 }.joined(separator: " ")), goingOnTerms)
        }
    }

    /// How User Account Control calls its window.
    private static let hiddenWindowTitles: Set<String> = ["controle de conta de usuario", "user account control"]
    /// What a button that says yes is called there: "Executar", for a file from the internet, and "Continuar", for the folder of another person.
    private static let goingOnTerms = [
        "permitir", "allow", "ok", "sim", "yes", "confirmar", "confirm", "autorizar", "authorize", "continuar", "continue", "executar", "run", "abrir", "open",
        "instalar", "install",
    ]

    // MARK: - Helpers

    private static func isUnconditionalSystemSecurityDialogOwner(_ owner: AppRef) -> Bool {
        if let bundleID = owner.bundleID?.lowercased() {
            // SecurityAgent is matched by its exact bundle ID, case-insensitively
            // and without looking at the display name: the real bundle is
            // `com.apple.SecurityAgent` (no dot boundary after `security`, so a
            // `com.apple.security` dot-prefix never matched it), and its name may
            // be empty or localized ("Agente de Segurança"). Exactness keeps
            // look-alikes such as `com.apple.securityagent.helper` out.
            if bundleID == securityAgentBundleID {
                return true
            }
            for prefix in securityDialogBundlePrefixes where matchesDotBoundary(bundleID, prefix: prefix) {
                return true
            }
        }
        return securityDialogProcessNames.contains(owner.name.lowercased())
    }

    private static func isUserNotificationCenter(_ owner: AppRef) -> Bool {
        if let bundleID = owner.bundleID?.lowercased(),
           matchesDotBoundary(bundleID, prefix: "com.apple.usernotificationcenter") {
            return true
        }
        return owner.name.lowercased() == "usernotificationcenter"
    }

    private static func isAppleSystemBundle(_ owner: AppRef) -> Bool {
        guard let bundleID = owner.bundleID?.lowercased() else { return false }
        return bundleID.hasPrefix("com.apple.")
    }

    private static func matchesDotBoundary(_ value: String, prefix: String) -> Bool {
        let dotted = prefix.hasSuffix(".") ? prefix : prefix + "."
        return value == prefix || value.hasPrefix(dotted)
    }

    private static func isDialogOrSheet(snapshot: AccessibilitySnapshot?, targetElement: ScreenElement?) -> Bool {
        var elements: [ScreenElement] = []
        if let targetElement { elements.append(targetElement) }
        if let snapshot { elements.append(contentsOf: snapshot.elements) }
        for element in elements {
            let roleEvidence = normalized([element.rawRole, element.subrole].compactMap { $0 }.joined(separator: " "))
            if dialogRoleTokens.contains(where: { roleEvidence.contains($0) }) {
                return true
            }
        }
        return false
    }

    private static func snapshotHasSecureElement(_ snapshot: AccessibilitySnapshot?) -> Bool {
        guard let snapshot else { return false }
        return snapshot.elements.contains(where: { isSecureTextField($0) })
    }

    private static func hasPermissionOrSecurityEvidence(
        snapshot: AccessibilitySnapshot?,
        targetElement: ScreenElement?
    ) -> Bool {
        let text = collectedText(snapshot: snapshot, targetElement: targetElement)
        return matchesAnyTokenPhrase(text, securityDialogTextTerms)
    }

    private static func hasAuthorizationButton(
        snapshot: AccessibilitySnapshot?,
        targetElement: ScreenElement?
    ) -> Bool {
        let elements = candidateElements(snapshot: snapshot, targetElement: targetElement)
        let dialogText = collectedText(snapshot: snapshot, targetElement: targetElement)
        let dialogMentionsAuthorization = matchesAnyTokenPhrase(dialogText, securityDialogTextTerms)

        for element in elements {
            let isButtonLike = element.isPressable
                || normalized(element.rawRole).contains("axbutton")
                || element.actions.contains(where: { $0.caseInsensitiveCompare("AXPress") == .orderedSame })
            guard isButtonLike else { continue }
            let label = normalized([element.title, element.label].compactMap { $0 }.joined(separator: " "))
            if matchesAnyTokenPhrase(label, ["permitir", "allow"]) {
                return true
            }
            if dialogMentionsAuthorization && matchesAnyTokenPhrase(label, ["ok", "confirmar", "confirm", "autorizar", "authorize", "continuar", "continue"]) {
                return true
            }
        }
        return false
    }

    private static func candidateElements(
        snapshot: AccessibilitySnapshot?,
        targetElement: ScreenElement?
    ) -> [ScreenElement] {
        var elements: [ScreenElement] = []
        if let targetElement { elements.append(targetElement) }
        if let snapshot { elements.append(contentsOf: snapshot.elements) }
        return elements
    }

    private static func collectedText(
        snapshot: AccessibilitySnapshot?,
        targetElement: ScreenElement?
    ) -> String {
        var parts: [String] = []
        if let windowTitle = snapshot?.windowTitle {
            parts.append(windowTitle)
        }
        for element in candidateElements(snapshot: snapshot, targetElement: targetElement) {
            parts.append(contentsOf: [
                element.title,
                element.label,
                element.value,
                element.placeholder,
                element.help,
            ].compactMap { $0 })
        }
        return normalized(parts.joined(separator: " "))
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
    }

    private static func matchesAnyTokenPhrase(_ text: String, _ phrases: [String]) -> Bool {
        let tokens = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !tokens.isEmpty else { return false }
        for phrase in phrases {
            let phraseTokens = phrase.split(separator: " ").map(String.init)
            guard !phraseTokens.isEmpty, phraseTokens.count <= tokens.count else { continue }
            for start in 0...(tokens.count - phraseTokens.count) {
                if Array(tokens[start..<(start + phraseTokens.count)]) == phraseTokens {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Deterministic lookup tables

    // Terminal and password-manager lists: `KnownApplications` (Core), one copy for every classifier.

    /// Lowercased exact bundle ID of SecurityAgent (compared case-insensitively).
    private static let securityAgentBundleID = "com.apple.securityagent"

    private static let securityDialogBundlePrefixes: [String] = [
        "com.apple.coreauthd",
        "com.apple.localauthentication",
        "com.apple.loginwindow",
        "com.apple.tcc.authorizationpromptservice",
        "com.apple.coreservices.uiagent",
        "com.apple.escrowsecurityalert",
        "com.apple.passwords",
    ]

    private static let securityDialogProcessNames: Set<String> = [
        "securityagent",
        "coreauthd",
        "coreautha",
        "loginwindow",
        "authorizationpromptservice",
        "coreservicesuiagent",
        "escrowsecurityalert",
        "passwords",
        "senhas",
    ]

    private static let dialogRoleTokens: [String] = [
        "axdialog",
        "axsheet",
        "axsystemdialog",
        "axalert",
        "dialog",
        "sheet",
        "alert",
    ]

    private static let secureLabelTerms: [String] = [
        "password", "passcode", "pincode", "senha", "otp", "2fa",
        "verification code", "codigo de verificacao", "one time code",
        "security code", "codigo de seguranca",
    ]

    private static let securityDialogTextTerms: [String] = [
        "permitir", "allow",
        "autorizacao", "autorizar", "authorization", "authorize",
        "permissao", "permissoes", "permission", "permissions",
        "acesso", "access",
        "seguranca", "security",
        "privacidade", "privacy",
        "senha", "password",
        "touch id", "face id", "passcode",
        "keychain", "chaves",
        "confiar", "trust",
        "desbloquear", "unlock",
        "aprovar", "approve",
        "administrador", "administrator",
        "tcc",
        "gatekeeper",
    ]
}
