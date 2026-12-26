// PORT: an older form of `VersaillesWindows/WindowsTextInserter.swift`, until Linux has what that one asks of the system.
import Foundation
import VersaillesCore
import VersaillesPlatform

/// Decides when a UIA value write is unsafe on Windows, kept pure so tests
/// can exercise it without UI Automation.
public enum WindowsTextInsertionPolicy: Sendable {
    public enum Refusal: Hashable, Sendable {
        /// Secure fields never receive agent-typed text.
        case secureField
        /// The target cannot take a UIA value write; keystrokes are the fallback.
        case unsuitable(String)
    }

    public static func refusal(appName: String?, bundleID: String?, subrole: String?) -> Refusal? {
        if subrole == "AXSecureTextField" { return .secureField }
        if KnownApplications.isTerminal(bundleID)
            || (appName.map { KnownApplications.terminalNames.contains($0.lowercased()) } == true) {
            return .unsuitable("terminal emulators do not pass UIA value writes to the shell")
        }
        if isCalculator(bundleID) { return .unsuitable("a calculator does the sum when it gets the keys") }
        return nil
    }

    static func isCalculator(_ bundleID: String?) -> Bool {
        guard let id = bundleID?.lowercased() else { return false }
        return ["alculator", "kcalc", "qalculate"].contains { id.contains($0) }
    }
}

/// Inserts text through UIA `ValuePattern` on Windows, falling back to
/// keystrokes (via `TextInsertionError.notApplied`) whenever the focused
/// field cannot take a value write safely.
public final class WindowsTextInserter: TextInserter, @unchecked Sendable {
    private let reader: WindowsAccessibilityReader

    public init(reader: WindowsAccessibilityReader) {
        self.reader = reader
    }

    public func insert(_ text: String, in app: AppRef?, into field: ScreenElement) async throws {
        guard let live = await reader.focusedElement() else {
            throw TextInsertionError.notApplied("no focused element")
        }
        switch WindowsTextInsertionPolicy.refusal(
            appName: live.app?.name, bundleID: live.app?.bundleID, subrole: live.subrole
        ) {
        case .secureField:
            throw VersaillesError.invalidInput("Refusing to write text into a secure field")
        case .unsuitable(let reason):
            throw TextInsertionError.notApplied(reason)
        case nil:
            break
        }
        if let app, live.app?.pid != app.pid {
            throw TextInsertionError.focusChanged
        }
        if ElementIdentity.mismatch(approved: field, live: live) != nil {
            throw TextInsertionError.focusChanged
        }
        // A non-empty field means a value write would overwrite existing
        // text; refuse so the caller falls back to keystrokes instead.
        guard (live.value ?? "").isEmpty else {
            throw TextInsertionError.notApplied("focused field already contains text")
        }
        try await reader.setValue(text, on: live.id)
    }
}
