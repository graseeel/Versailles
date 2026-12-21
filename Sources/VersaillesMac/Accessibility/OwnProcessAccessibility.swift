import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import VersaillesCore

/// Keeps every accessibility request away from Versailles' own process.
///
/// An AX request addressed to the calling process is not sent over IPC: HIServices answers it
/// in-process, on the thread that made the call. The reader runs on Swift's cooperative pool, so
/// such a request runs AppKit and SwiftUI accessibility code off the main thread. On 19/12/2026 that
/// raised "NSWindow geometry should only be modified on the main thread!" inside a SwiftUI graph
/// transaction; HIServices swallowed the exception, the SwiftUI graph lock stayed held, and the next
/// main-thread transaction (`AccessibilityFocusState`) blocked forever. The rule here is therefore
/// absolute: decide from process identity and window-server geometry, never from AX, whether a target
/// belongs to Versailles, and never build or query an `AXUIElement` for the own pid.
enum OwnProcessAccessibility {
    /// The pid every guard compares against.
    static let processID: pid_t = ProcessInfo.processInfo.processIdentifier

    /// One on-screen window as the window server reports it, in global top-left points.
    struct WindowInfo: Equatable, Sendable {
        var ownerPID: pid_t
        var frame: Rect
        var alpha: Double
        /// Window level; 0 for ordinary windows.
        var layer: Int = 0
        /// The process name of the owner (`kCGWindowOwnerName`), readable without Screen Recording.
        var ownerName: String? = nil
        /// The window server's number for the window (`kCGWindowNumber`); nil when unknown.
        var windowNumber: Int? = nil
    }

    /// The window that a real click at `point` would reach instead of the approved application, or nil when
    /// there is none.
    ///
    /// `mouseTarget` is the window that the window server's own hit test gives for a mouse-down at the point
    /// (`windowNumberTakingTheMouse(at:)`). The windows in front of it let the mouse through there and are
    /// left out, whatever their alpha or layer: on 21/12/2026 a full-screen window of `screencaptureui`
    /// (layer 24, alpha 1) stayed in front of every app and let every click through, and counting it refused
    /// every click by coordinates. The window list has no flag for this, and neither alpha nor layer tells it.
    /// The window server is the one that routes the click.
    ///
    /// From the mouse target on (or from the front, when there is no target or the list does not have it),
    /// the first window at the point decides, leaving out:
    /// - own windows (the drawn cursor, the highlight, the pill), which `AXAccessibilityReader.pin(_:at:)`
    ///   handles before this, unless the window server says one of them takes the click;
    /// - the window server's menu bar, which hands the click to the application in front;
    /// - the Dock's full-screen click-through window, recognized by covering a whole screen.
    ///   The Dock strip itself is a smaller window and counts.
    ///
    /// Without the window server's answer everything else counts, a transparent window too: a refused click
    /// is the safe mistake. Nothing at the point leaves the decision to the accessibility hit test.
    static func foreignWindowTakingTheMouse(
        at point: Point,
        approvedPID: pid_t,
        in windowsFrontToBack: [WindowInfo],
        screens: [Rect],
        mouseTarget: Int? = nil,
        ownPID: pid_t = processID
    ) -> WindowInfo? {
        var atPoint = windowsFrontToBack.filter { $0.frame.contains(point) }
        if let mouseTarget, let hit = atPoint.firstIndex(where: { $0.windowNumber == mouseTarget }) {
            atPoint.removeFirst(hit)
        }
        for window in atPoint {
            if window.ownerPID == approvedPID { return nil }
            if window.ownerPID == ownPID {
                if let mouseTarget, window.windowNumber == mouseTarget { return window }
                continue
            }
            if window.ownerName == "Window Server" { continue }
            if window.ownerName == "Dock", screens.contains(window.frame) { continue }
            return window
        }
        return nil
    }

    /// The number of the window that a mouse-down at `point` (global top-left points) would hit, from the
    /// window server's hit test, which skips the windows that let the mouse through. Nil when nothing is
    /// there or there is no screen.
    @MainActor
    static func windowNumberTakingTheMouse(at point: Point) -> Int? {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return nil }
        let number = NSWindow.windowNumber(
            at: appKitScreenPoint(for: point, primaryScreenHeight: primaryHeight),
            belowWindowWithWindowNumber: 0
        )
        return number > 0 ? number : nil
    }

    /// `point` in AppKit's screen coordinates: the origin at the bottom left of the primary screen, y upward.
    static func appKitScreenPoint(for point: Point, primaryScreenHeight: Double) -> NSPoint {
        NSPoint(x: point.x, y: primaryScreenHeight - point.y)
    }

    /// Returns an own window that contains `point`, if any.
    ///
    /// Fail-closed: every own window that contains the point counts, whatever lies in front of it and
    /// whatever its alpha. The window-server order cannot tell where a system-wide AX hit test lands: the
    /// Dock keeps a full-screen, click-through window (layer 20, alpha 1) in front of every normal-level
    /// window, and the hit test passes through it into ours. Filtering by window layer
    /// does not fix that either, because any application can own click-through windows. A false "own
    /// surface" only makes the safety gate more conservative; a false "external" sends AX into this process.
    static func ownWindow(at point: Point, in windows: [WindowInfo], ownPID: pid_t = processID) -> WindowInfo? {
        windows.first { $0.ownerPID == ownPID && $0.frame.contains(point) }
    }

    /// Whether `element` belongs to the own process. Reading the pid of an `AXUIElement` is local and
    /// sends no accessibility request.
    static func isOwnProcess(_ element: AXUIElement, ownPID: pid_t = processID) -> Bool {
        var pid = pid_t(0)
        return AXUIElementGetPid(element, &pid) == .success && pid == ownPID
    }

    /// Returns false, and fails a debug assertion, when `element` belongs to the own process.
    ///
    /// Every AX read and write in this module passes through this check. The callers above it already
    /// refuse the own pid, so reaching the failure means a new path bypassed them.
    static func permitsRequest(to element: AXUIElement, operation: @autoclosure () -> String) -> Bool {
        guard isOwnProcess(element) else { return true }
        reportRefusal("Accessibility request to Versailles' own process refused: \(operation())")
        return false
    }

    /// Receives the refusals of the guards in this module instead of the debug assertion. Set only by
    /// tests, for the synchronous scope of `withValue`, so each guard can be checked on its own without
    /// crashing the test process.
    @TaskLocal static var refusalObserver: (@Sendable (String) -> Void)?

    /// Reports that a guard refused a request for the own process. Reaching a guard means a path above
    /// it failed to refuse first, so debug builds stop unless a test is observing refusals.
    static func reportRefusal(_ message: @autoclosure () -> String) {
        if let observer = refusalObserver {
            observer(message())
        } else {
            assertionFailure(message())
        }
    }

    /// The on-screen windows, front to back, from the window server. Owner pid, bounds and alpha are
    /// available without the Screen Recording permission; window titles, which need it, are not read.
    static func onScreenWindowsFrontToBack() -> [WindowInfo]? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        return list.compactMap { entry in
            guard let owner = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let boundsValue = entry[kCGWindowBounds as String],
                  CFGetTypeID(boundsValue as CFTypeRef) == CFDictionaryGetTypeID(),
                  let bounds = CGRect(dictionaryRepresentation: boundsValue as! CFDictionary),
                  let frame = rect(from: bounds) else {
                return nil
            }
            let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let ownerName = entry[kCGWindowOwnerName as String] as? String
            let number = (entry[kCGWindowNumber as String] as? NSNumber)?.intValue
            return WindowInfo(
                ownerPID: owner, frame: frame, alpha: alpha, layer: layer, ownerName: ownerName, windowNumber: number
            )
        }
    }

    /// The visible windows of this process, from AppKit, converted to global top-left points. Used only
    /// when the window-server list is unavailable, so a hit test never waits on the main thread otherwise.
    ///
    /// - Parameter clickableOnly: leaves out windows that let the mouse through, such as the drawn cursor.
    @MainActor
    static func ownWindowsFromAppKit(clickableOnly: Bool = false) -> [WindowInfo] {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return [] }
        return NSApplication.shared.windows.compactMap { window in
            guard window.isVisible, !(clickableOnly && window.ignoresMouseEvents) else { return nil }
            let frame = window.frame
            guard let rect = rect(from: CGRect(
                x: frame.minX,
                y: primaryHeight - frame.maxY,
                width: frame.width,
                height: frame.height
            )) else { return nil }
            return WindowInfo(ownerPID: processID, frame: rect, alpha: window.alphaValue)
        }
    }

    /// The frames of the active displays, in the same global top-left points as the window list.
    static func displayFrames() -> [Rect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return [] }
        return displays.prefix(Int(count)).compactMap { rect(from: CGDisplayBounds($0)) }
    }

    private static func rect(from cgRect: CGRect) -> Rect? {
        guard cgRect.origin.x.isFinite, cgRect.origin.y.isFinite,
              cgRect.width.isFinite, cgRect.height.isFinite,
              cgRect.width > 0, cgRect.height > 0 else {
            return nil
        }
        return Rect(x: cgRect.origin.x, y: cgRect.origin.y, width: cgRect.width, height: cgRect.height)
    }
}

/// The process facts the reader needs before it may send an AX request. The live values come from
/// `NSWorkspace`, `NSRunningApplication`, AppKit and the window server, never from AX.
struct AccessibilityProcessEnvironment: Sendable {
    var isProcessTrusted: @Sendable () -> Bool
    var frontmostApplication: @Sendable () async -> AppRef?
    var isOwnProcessActive: @Sendable () async -> Bool
    /// On-screen windows, own ones included, in any order.
    var windows: @Sendable () async -> [OwnProcessAccessibility.WindowInfo]
    /// Own windows that take the mouse: a real click inside one of them never reaches another application.
    var clickableOwnWindows: @Sendable () async -> [OwnProcessAccessibility.WindowInfo] = { [] }
    /// Every on-screen window, front to back, from the window server; nil when it cannot be listed.
    var windowsFrontToBack: @Sendable () async -> [OwnProcessAccessibility.WindowInfo]? = { [] }
    /// The frames of the active displays, in global top-left points.
    var displayFrames: @Sendable () async -> [Rect] = { [] }
    /// The number of the window a mouse-down at a point would hit, by the window server's hit test; nil when
    /// it cannot tell.
    var windowTakingTheMouse: @Sendable (Point) async -> Int? = { _ in nil }

    static let live = AccessibilityProcessEnvironment(
        isProcessTrusted: { AXIsProcessTrusted() },
        frontmostApplication: {
            await MainActor.run {
                guard let application = NSWorkspace.shared.frontmostApplication else { return nil }
                return AppRef(runningApplication: application)
            }
        },
        isOwnProcessActive: {
            await MainActor.run { NSRunningApplication.current.isActive }
        },
        windows: {
            if let windows = OwnProcessAccessibility.onScreenWindowsFrontToBack() {
                return windows
            }
            return await MainActor.run { OwnProcessAccessibility.ownWindowsFromAppKit() }
        },
        clickableOwnWindows: {
            await MainActor.run { OwnProcessAccessibility.ownWindowsFromAppKit(clickableOnly: true) }
        },
        windowsFrontToBack: { OwnProcessAccessibility.onScreenWindowsFrontToBack() },
        displayFrames: { OwnProcessAccessibility.displayFrames() },
        windowTakingTheMouse: { point in
            await MainActor.run { OwnProcessAccessibility.windowNumberTakingTheMouse(at: point) }
        }
    )
}

extension AppRef {
    init(runningApplication application: NSRunningApplication) {
        let pid = application.processIdentifier
        self.init(
            bundleID: application.bundleIdentifier,
            name: RunningApplicationName.localized(application) ?? application.bundleIdentifier ?? "pid \(pid)",
            pid: pid
        )
    }
}
