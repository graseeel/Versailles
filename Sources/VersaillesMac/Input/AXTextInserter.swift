import AppKit
import ApplicationServices
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// What may and may not be written through the accessibility selected-text attribute.
///
/// Kept apart from the AX calls so the decision can be tested without an accessibility permission.
public enum AXTextInsertionPolicy: Sendable {
    public enum Refusal: Hashable, Sendable {
        /// A password field: the text is never written, whatever its source.
        case secureField
        /// This kind of element takes the write without really receiving the text; use another way.
        case unsuitable(String)
    }

    /// Terminal emulators accept the write into their text view, but the shell never reads it from there
    /// (observed by the reference project `cua`, see `docs/pesquisa/uso-do-computador.md` §1.4).
    /// The list is `KnownApplications.terminalBundleIdentifiers` (lowercased, compared case-insensitively).
    public static var terminalBundleIDs: Set<String> { KnownApplications.terminalBundleIdentifiers }

    public static func refusal(bundleID: String?, role: String?, subrole: String?) -> Refusal? {
        if subrole == (kAXSecureTextFieldSubrole as String) { return .secureField }
        if KnownApplications.isTerminal(bundleID) {   // one list for every caller
            return .unsuitable("terminal emulators do not pass this text to the shell")
        }
        return nil
    }

    /// The first thing that tells the focused element apart from the approved one, nil when it is the same
    ///. Same identity rule as `pin`: ids, values and focus are not identity.
    ///
    /// The process is compared on its own: a focused element of another process is never the approved one,
    /// whatever its attributes say.
    static func focusMismatch(approved: ScreenElement, live: ScreenElement, livePID: pid_t) -> String? {
        guard let approvedApp = approved.app else { return "application" }
        guard approvedApp.pid == livePID else { return "application" }
        return ElementIdentity.mismatch(approved: approved, live: live)
    }
}

/// Inserts text at the focused element through `AXSelectedText`: the whole text appears at once, the
/// pasteboard is not touched and, since the request goes to the application itself, the window does not
/// have to be in front.
///
/// Nothing here has been run against a real application: it needs the Accessibility permission, which the
/// development machine was not given. The decisions it takes are covered by `AXTextInsertionPolicy` tests.
public final class AXTextInserter: TextInserter, Sendable {
    /// How long a lagging application gets to show the inserted text before the write counts as unconfirmed.
    private static let confirmationPolls = 5
    private static let confirmationPoll = Duration.milliseconds(20)

    public init() {}

    public func insert(_ text: String, in app: AppRef?, into field: ScreenElement) async throws {
        guard AXIsProcessTrusted() else { throw VersaillesError.permissionDenied(.accessibility) }

        let root = app.map { AXUIElementCreateApplication($0.pid) } ?? AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(root, 0.25)

        var focusedRef: CFTypeRef?
        let focusStatus = AXUIElementCopyAttributeValue(root, kAXFocusedUIElementAttribute as CFString, &focusedRef)
        guard focusStatus == .success, let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            throw TextInsertionError.notApplied("no focused element")
        }
        let element = unsafeDowncast(focusedRef as AnyObject, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(element, 0.25)

        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        let refusal = AXTextInsertionPolicy.refusal(
            bundleID: bundleID,
            role: Self.string(element, kAXRoleAttribute),
            subrole: Self.string(element, kAXSubroleAttribute)
        )
        switch refusal {
        case .secureField:
            throw VersaillesError.invalidInput("Refusing to write text into a secure field")
        case let .unsuitable(reason):
            throw TextInsertionError.notApplied(reason)
        case nil:
            break
        }

        // N7: the focus is read again here, so it may have moved since the approved field was checked. The
        // text goes only to that same element; a focus that cannot be read is a doubt, and also no write.
        let attributes = AXAttributeReader(messagingTimeout: 0.25)
        let read = attributes.draftRead(element: element, id: field.id, parent: nil, depth: field.depth)
        guard !read.incomplete else { throw TextInsertionError.focusChanged }
        var live = ScreenElement(draft: read.draft, app: field.app)
        live.isFocused = true
        guard Self.focusMismatchOrNil(field, live, pid) == nil else { throw TextInsertionError.focusChanged }

        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue else {
            throw TextInsertionError.notApplied("selected text is not settable")
        }
        // Without a readable value there is no way to confirm the write, so do not attempt it.
        guard let before = Self.string(element, kAXValueAttribute) else {
            throw TextInsertionError.notApplied("value is not readable")
        }

        let status = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString)
        switch status {
        case .success:
            break
        case .attributeUnsupported, .notImplemented, .illegalArgument, .noValue:
            throw TextInsertionError.notApplied("accessibility error \(status.rawValue)")
        default:
            // Unknown whether the text went in: a different error, so nobody writes it a second time.
            throw VersaillesError.system(operation: "AXSelectedText", code: status.rawValue)
        }

        for _ in 0..<Self.confirmationPolls {
            if Self.string(element, kAXValueAttribute) != before { return }
            try await Task.sleep(for: Self.confirmationPoll)
        }
        // The call succeeded but the field did not change (some web views behave like this). Failing is safer
        // than writing the text again by keystrokes in case it only arrives late.
        throw VersaillesError.providerUnavailable(InputFailureText.textDidNotAppear())
    }

    private static func focusMismatchOrNil(_ approved: ScreenElement, _ live: ScreenElement, _ pid: pid_t) -> String? {
        AXTextInsertionPolicy.focusMismatch(approved: approved, live: live, livePID: pid)
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
