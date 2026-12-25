import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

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
        return nil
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
        let before = live.value ?? ""
        if before.isEmpty {
            try await reader.setValue(text, on: live.id)
        } else if try WindowsInputDriver.insert(text, into: Self.focusedWindow()) {
            // The editor took it at the caret.
        } else {
            throw TextInsertionError.notApplied("focused field already contains text")
        }
        for _ in 0..<5 {
            if let now = await reader.focusedElement()?.value, now != before { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw VersaillesError.providerUnavailable(InputFailureText.textDidNotAppear())
    }

    private static func focusedWindow() -> HWND? {
        var info = GUITHREADINFO()
        info.cbSize = DWORD(MemoryLayout<GUITHREADINFO>.size)
        return GetGUIThreadInfo(GetWindowThreadProcessId(GetForegroundWindow(), nil), &info) ? info.hwndFocus : nil
    }
}
