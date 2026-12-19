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

    /// Secure text entry derived from Le Nôtre's raw focused-element metadata, preserving
    /// protection even when the focused element was pruned from the planner-facing snapshot.
    public static func isSecureFocusedElement(_ focused: ObservedFocusedElement?) -> Bool {
        guard let focused else { return false }
        if focused.isSecure { return true }
        let roleEvidence = normalized([focused.rawRole, focused.subrole].compactMap { $0 }.joined(separator: " "))
        return roleEvidence.contains("securetextfield") || roleEvidence.contains("secure text")
    }

    /// True for terminal emulators where typed text is interpreted as shell commands.
    public static func isShellSurface(app: AppRef?) -> Bool {
        guard let app else { return false }
        if let bundleID = app.bundleID?.lowercased(), shellBundleIDs.contains(bundleID) {
            return true
        }
        return shellProcessNames.contains(app.name.lowercased())
    }

    /// True for System Settings / System Preferences surfaces.
    public static func isSystemSettingsSurface(app: AppRef?) -> Bool {
        guard let app else { return false }
        guard let bundleID = app.bundleID?.lowercased() else { return false }
        return bundleID == "com.apple.systemsettings" || bundleID == "com.apple.systempreferences"
    }

    /// True for dedicated password-manager applications, including Apple Passwords.
    public static func isPasswordManagerSurface(app: AppRef?) -> Bool {
        guard let app else { return false }
        if let bundleID = app.bundleID?.lowercased() {
            if passwordManagerBundleIDs.contains(bundleID) {
                return true
            }
            for needle in passwordManagerBundleNeedles where bundleID.contains(needle) {
                return true
            }
        }
        let name = app.name.lowercased()
        return passwordManagerProcessNames.contains(name)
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
    ///   authorization/security dialog).
    public static func isSystemSecurityDialog(
        owner: AppRef?,
        snapshot: AccessibilitySnapshot?,
        targetElement: ScreenElement?,
        isSecureField: Bool = false
    ) -> Bool {
        guard let owner else { return false }
        if isUnconditionalSystemSecurityDialogOwner(owner) {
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
            let isButtonLike = element.role == .button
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

    private static let shellBundleIDs: Set<String> = [
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "dev.warpterminal.warp-stable",
        "io.alacritty",
        "org.alacritty",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
        "co.hypercare.hyper",
        "com.mitchellh.ghostty",
    ]

    private static let shellProcessNames: Set<String> = [
        "terminal", "iterm2", "iterm", "warp", "alacritty", "kitty", "wezterm", "hyper", "ghostty",
    ]

    private static let passwordManagerBundleIDs: Set<String> = [
        "com.apple.passwords",
    ]

    private static let passwordManagerBundleNeedles: [String] = [
        "1password", "bitwarden", "lastpass", "dashlane", "keepass", "keychain",
    ]

    private static let passwordManagerProcessNames: Set<String> = [
        "1password", "bitwarden", "lastpass", "dashlane", "keychain access", "passwords", "senhas",
    ]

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
