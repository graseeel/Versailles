import Foundation

/// What a spoken yes needs to approve a question, from nothing that does to the least. Whoever may do more may do less: with
/// the shortcut held it is the person, and all but `byHand` is approved.
public enum VoiceApproval: Int, Comparable, Hashable, Codable, Sendable {
    /// Only the button: the screen tried to give orders, or nobody knows what the step acts on.
    case byHand
    /// The shortcut held, or the button: deleting, a terminal, the system's settings, an installer, a password manager.
    case withTheShortcut
    /// Also after the name: paying, sharing, handing a file over, giving a permission, accepting terms.
    case byName
    /// Also the button's word alone: sending, submitting, closing, quitting, copying, pasting, a doubtful click.
    case alone

    public static func < (left: Self, right: Self) -> Bool { left.rawValue < right.rawValue }

    /// By the reasons only, for a question whose target is not known: a loss counts as a deletion.
    static func needed(for reasons: [SafetyReason]) -> VoiceApproval {
        let own = Set(reasons)
        if !own.isDisjoint(with: keyReasons.union([.possibleDataLoss])) { return .withTheShortcut }
        return own.isSubset(of: wordReasons) ? .alone : .byName
    }

    static func needed(
        for step: ActionStep, risk: RiskLevel, reasons: [SafetyReason], context: SafetyContext, bundleIdentifier: String?
    ) -> VoiceApproval {
        let target = context.target, own = Set(reasons)
        // What opens something does nothing to the window in front.
        let actsInFront = switch step.action {
        case .openApplication, .openURL, .activate, .wait: false
        default: true
        }
        if actsInFront, target.isShellSurface || target.isSystemSettingsSurface || target.isPasswordManagerSurface || target.isSystemSecurityDialog
            || !target.sensitiveFlows.isDisjoint(with: [.deletion, .installation, .securitySettings])
            || RiskClassifier.changesTheSystem(target.app?.bundleID) { return .withTheShortcut }
        if ConfirmationCategoryPolicy.deletes(step.action, target: target) || ComputerPower.ended(by: step.action, target) != nil { return .withTheShortcut }
        let closes = own.contains(.possibleDataLoss) && ConfirmationCategoryPolicy.onlyCloses(step.action, element: target.element)
        var least = needed(for: closes ? reasons.filter { $0 != .possibleDataLoss } : reasons)
        if case let .openURL(url) = step.action, systemSchemes.contains(url.scheme?.lowercased() ?? "") { return .withTheShortcut }
        // A doubtful click on a content says nothing by its words.
        if closes || !own.isDisjoint(with: [.send, .submit]) {
            least = min(least, DialogPurpose.voiceApproval(of: step.action, target: target, closes: closes))
        }
        guard least != .withTheShortcut else { return least }
        // Pasting in a conversation counts as a paste, whatever else it is.
        if ConfirmationCategoryPolicy.category(of: step, risk: risk, reasons: reasons, context: context,
                                               bundleIdentifier: bundleIdentifier) == .copyAndPaste { return .alone }
        if case .drag = step.action { return .byName }
        let entrusts = actsInFront && !closes && !target.sensitiveFlows.isDisjoint(with: entrustingFlows)
        return entrusts || ConfirmationCategoryPolicy.accepts(step.action, target: target) ? .byName : least
    }

    /// Addresses that open the system's settings or a terminal.
    private static let systemSchemes: Set<String> = [
        "x-apple.systempreferences", "ssh", "telnet", "shell", "search-ms", "ms-settings", "ms-windows-store", "ms-appinstaller",
    ]
    private static let keyReasons: Set<SafetyReason> = [
        .permanentDelete, .massDelete, .catastrophicDestruction, .install, .shellReadOnly, .shellWrite, .shellNetwork, .remoteCodeExecution,
        .unresolvedEffectiveInput, .securityTampering, .passwordManager, .systemSettings, .credentialAutofill, .authenticationApproval,
        .permissionDialog,
    ]
    private static let wordReasons: Set<SafetyReason> = [
        .send, .submit, .sensitiveFlow, .unknownTarget, .contaminatedSession, .untrustedOrigin, .injectionObserved,
    ]
    private static let entrustingFlows: Set<SensitiveFlow> = [
        .checkout, .banking, .sharing, .upload, .browserPermission, .accountAccess, .authentication,
    ]
}
