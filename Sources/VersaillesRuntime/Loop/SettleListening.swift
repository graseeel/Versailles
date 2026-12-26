import VersaillesCore

/// Which actions may be read as soon as their change is heard, and the log line of each re-observation.
enum SettleListening {
    /// An action that may open an app, a window, a sheet, a menu or a page: its screen arrives in stages or late,
    /// so it keeps the full wait. A point has no role to judge by, and counts as one.
    static func mayOpenSomething(_ action: Action, target: ScreenElement?) -> Bool {
        switch action {
        case .openApplication, .openURL, .activate, .drag:
            true
        case let .press(combo):
            // Command shortcuts open windows and tabs or load pages; Return submits; Space presses a button.
            !combo.modifiers.isDisjoint(with: [.command, .control, .option]) || combo.windowsCommand != nil
                || [KeyName.return.rawValue, KeyName.space.rawValue].contains(combo.key)
        case .click, .performElementAction:
            opensWhenPressed(target)
        case let .typeText(text, _):
            text.contains(where: \.isNewline)
        case .moveMouse, .scroll, .setValue, .wait:
            false
        }
    }

    private static func opensWhenPressed(_ element: ScreenElement?) -> Bool {
        guard let element else { return true }
        let openers: Set<String> = [
            "AXLink", "AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton", "AXDockItem",
        ]
        return openers.contains(element.rawRole)
    }

    /// Why the wait ended, how long it was and how long the tree took. No screen text.
    static func logLine(_ action: Action, _ measurement: ObservationMeasurement) -> String {
        let end = switch measurement.settleEvidence {
        case .heardDuringAction?: "heardDuringAction"
        case .frameDiff?: "frame"
        case let .accessibilityChange(kind)?: "notification:\(kind.rawValue)"
        case .quietAfterChange?: "quiet"
        case .sameTwice?: "sameTwice"
        case .ready?: "ready"
        case .timeout?: "ceiling"
        case .cancelled?: "cancelled"
        case nil: "none"
        }
        let settle = measurement.settleDuration.map(milliseconds) ?? 0
        let read = max(0, milliseconds(measurement.snapshotDuration))
        let line = "settle action=\(LoopDiagnostics.verb(of: action)) end=\(end) settleMs=\(settle) readMs=\(read)"
        guard let seen = measurement.settleDiagnostics else { return line }
        return line + " heard=\(seen.heard) frames=\(seen.frames) moved=\(seen.movedFrames)"
            + " changed=\(yesNo(seen.changed))"
            + " registered=\(yesNo(seen.registeredBefore))/\(yesNo(seen.registeredAfter)) app=\(seen.app ?? "-")"
            + " installMs=\(seen.installMs.map(String.init) ?? "-") since=\(seen.since.map(String.init) ?? "-")"
            + " first=\(seen.firstMs.map(String.init) ?? "-") last=\(seen.lastMs.map(String.init) ?? "-")"
            + " kinds=\(seen.kinds.isEmpty ? "-" : seen.kinds.joined(separator: ","))"
    }

    /// The same for the last step of a request, which ends at the first sign of a change.
    static func changeLine(_ action: Action, _ sign: ScreenChangeSign, after waited: Duration) -> String {
        "settle action=\(LoopDiagnostics.verb(of: action)) end=changed settleMs=\(milliseconds(waited)) sign=\(sign.rawValue)"
    }

    private static func yesNo(_ value: Bool?) -> String {
        value.map { $0 ? "yes" : "no" } ?? "unknown"
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds) * 1000 + Int(duration.components.attoseconds / 1_000_000_000_000_000)
    }
}
