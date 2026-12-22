import AppKit
import VersaillesCore

/// Which windows of the system's list are over another one.
enum WindowStack {
    typealias Window = OwnProcessAccessibility.WindowInfo

    /// `NSWindow.Level.modalPanel`.
    static let modalLayer = 8

    static func isSame(_ one: Rect, _ other: Rect) -> Bool {
        abs(one.minX - other.minX) <= 2 && abs(one.minY - other.minY) <= 2
            && abs(one.size.width - other.size.width) <= 2 && abs(one.size.height - other.size.height) <= 2
    }

    /// Of the windows in `front`, those over `home` that take the mouse. The rules are those of
    /// `OwnProcessAccessibility.foreignWindowTakingTheMouse`, for a window instead of a point: the system's hit test in
    /// the middle of what it covers says whether the mouse goes through it, and without an answer it counts.
    static func takingTheMouse(
        over home: Rect, in front: [Window], below: [Window], screens: [Rect], ownPID: pid_t,
        mouseTarget: @Sendable (Point) async -> Int?
    ) async -> [Window] {
        var over: [Window] = []
        for (index, window) in front.enumerated() {
            guard window.ownerPID != ownPID, window.ownerName != "Window Server",
                  !(window.ownerName == "Dock" && screens.contains(window.frame)),
                  let part = window.frame.intersection(home), part.size.width > 0, part.size.height > 0 else { continue }
            if let number = window.windowNumber, let hit = await mouseTarget(part.center), hit != number,
               (front[(index + 1)...] + below).contains(where: { $0.windowNumber == hit }) {
                // Something behind it gets the click there.
                continue
            }
            over.append(window)
        }
        return over
    }

    static func owner(of window: Window) -> AppRef? {
        let bundleID = NSRunningApplication(processIdentifier: window.ownerPID)?.bundleIdentifier
        guard bundleID != nil || window.ownerName != nil else { return nil }
        return AppRef(bundleID: bundleID, name: window.ownerName ?? "", pid: window.ownerPID)
    }
}
