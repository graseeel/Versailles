import ApplicationServices
import CoreFoundation
import Foundation
import os
import VersaillesCore
import VersaillesRuntime

/// Finds an item of the front app's menu bar by its title, in the system's language, and presses it with
/// `kAXPressAction` ("tela cheia" → "Entrar em Tela Cheia" / "Enter Full Screen"). No menu opens on screen and the
/// cursor does not move.
///
/// Reads only the direct items of each top menu, left to right, never the Apple menu (the system's) and never a
/// submenu, unless one is asked for by its title ("Mover e Redimensionar" → "Esquerda"). Titles compare without case,
/// accents or a trailing ellipsis (`ScreenIntentResolver.normalizedName`). A disabled item is skipped: an enabled one
/// further on may still match.
///
/// Bounded by `timeout` in total, like `AXNewItemMenuProbe`: each accessibility call gets only the time left, and the
/// caller has `.notPressed` as soon as the time is up before the press. A press already sent whose answer is unclear
/// is `.unconfirmed`, never `.notPressed`, so no fallback key can undo it. One diagnostic line per call gives the
/// outcome, counts and time; never a title.
public struct AXMenuCommand: MenuCommandPressing {
    private static let queue = DispatchQueue(label: "dev.versailles.ax.menu-command", qos: .userInitiated)

    public init() {}

    public func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async -> MenuCommandOutcome {
        await press(titles, submenus: [], in: app, seconds: AXNewItemMenuProbe.boundedSeconds(timeout))
    }

    public func pressMenuItem(
        titledAnyOf titles: [String], inSubmenuTitledAnyOf submenus: [String], in app: AppRef, timeout: Duration
    ) async -> MenuCommandOutcome {
        guard !submenus.isEmpty else { return .notPressed }
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        return await press(titles, submenus: submenus, in: app, seconds: max(0.01, min(1, seconds)))
    }

    public func offersMenuItem(beginningWithAnyOf beginnings: [String], in app: AppRef, timeout: Duration) async -> Bool {
        guard app.pid > 0, AXIsProcessTrusted() else { return false }
        let pid = app.pid, deadline = ContinuousClock.now.advanced(by: .milliseconds(Int((AXNewItemMenuProbe.boundedSeconds(timeout) * 1000).rounded())))
        // Each call waits only for the time left, so this ends by itself.
        return await withCheckedContinuation { continuation in
            Self.queue.async {
                continuation.resume(returning: Self.offers(beginnings, in: AXCommandMenuBar(pid: pid, deadline: deadline), isPastDeadline: { ContinuousClock.now >= deadline }))
            }
        }
    }

    private func press(_ titles: [String], submenus: [String], in app: AppRef, seconds: Double) async -> MenuCommandOutcome {
        guard app.pid > 0, !titles.isEmpty, AXIsProcessTrusted() else { return .notPressed }
        let started = ContinuousClock.now
        let deadline = started.advanced(by: .milliseconds(Int((seconds * 1000).rounded())))
        let pid = app.pid
        let outcome: Search = await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation), turn = PressOrTimeout()
            Self.queue.async {
                once.resume(Self.press(titles: titles, submenus: submenus, in: AXCommandMenuBar(pid: pid, deadline: deadline),
                                       isPastDeadline: { ContinuousClock.now >= deadline }, mayPress: turn.press))
            }
            // The caller never waits past the deadline. Once the press is on its way, its answer may be late but the
            // press may have happened: unconfirmed, never "not pressed".
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds + 0.005) {
                once.resume(Search(result: turn.timeIsUp(), reason: .timedOut))
            }
        }
        let elapsed = started.duration(to: ContinuousClock.now)
        let milliseconds = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        ShortcutTrace.log("menu command pid=\(pid) outcome=\(outcome.result.rawValue) reason=\(outcome.reason.rawValue) "
            + "menus=\(outcome.menusRead) items=\(outcome.itemsRead) limit=\(Int((seconds * 1000).rounded()))ms "
            + "took=\(String(format: "%.0f", milliseconds))ms")
        return outcome.result
    }

    // MARK: - Search and press (no accessibility here)

    /// What one search came to, and how much it read.
    struct Search: Equatable, Sendable {
        enum Reason: String, Sendable {
            case pressed, notFound, disabled, noMenuBar, timedOut, refused, unclear
        }

        var result: MenuCommandOutcome
        var reason: Reason
        var menusRead = 0
        var itemsRead = 0
    }

    /// How the app answered a press.
    enum PressAnswer: Equatable, Sendable {
        case done
        /// Refused before anything happened (the item no longer accepts the action).
        case refused
        /// No answer in time, or an answer that does not prove a refusal: it may have happened.
        case unclear
    }

    /// Which came first, the press or the end of the time, decided once and for both: whoever was told "not pressed" may already be doing the
    /// same in another way, and a press after that would do it twice.
    final class PressOrTimeout: Sendable {
        private enum First { case press, timeout }
        private let first = OSAllocatedUnfairLock<First?>(initialState: nil)

        /// Whether the press may go out: not once the caller was told that there was none.
        func press() -> Bool {
            first.withLock { first in
                if first == nil { first = .press }
                return first == .press
            }
        }

        /// What the caller is told when the time is up, which from then on stays true.
        func timeIsUp() -> MenuCommandOutcome {
            first.withLock { first in
                if first == nil { first = .timeout }
                return first == .press ? .unconfirmed : .notPressed
            }
        }
    }

    /// Presses the first enabled direct item of the top menus (the Apple menu, index 0, is never read) whose title
    /// is one of `titles`; with `submenus`, of the submenu that has one of those titles. `mayPress` is asked right before the press.
    static func press<Bar: CommandMenuBar>(titles: [String], submenus: [String] = [], in bar: Bar, isPastDeadline: () -> Bool,
                                           mayPress: () -> Bool = { true }) -> Search {
        let wanted = names(titles)
        guard let top = bar.topMenus() else { return Search(result: .notPressed, reason: .noMenuBar) }
        var menus = Array(top.dropFirst())
        if !submenus.isEmpty {
            let holders = names(submenus)
            var holder: Bar.Element?
            // The Window menu is one of the last.
            for menu in menus.reversed() where holder == nil && !isPastDeadline() {
                holder = bar.directItems(of: menu)?.first { item in
                    !isPastDeadline() && bar.title(of: item).map { holders.contains(ScreenIntentResolver.normalizedName($0)) } == true
                }
            }
            menus = [holder].compactMap { $0 }
        }
        var search = Search(result: .notPressed, reason: isPastDeadline() ? .timedOut : .notFound)
        var sawDisabled = false
        for menu in menus {
            guard !isPastDeadline() else { return Search(result: .notPressed, reason: .timedOut, menusRead: search.menusRead, itemsRead: search.itemsRead) }
            guard let items = bar.directItems(of: menu) else { continue }
            search.menusRead += 1
            for item in items {
                guard !isPastDeadline() else {
                    return Search(result: .notPressed, reason: .timedOut, menusRead: search.menusRead, itemsRead: search.itemsRead)
                }
                search.itemsRead += 1
                guard let title = bar.title(of: item), wanted.contains(ScreenIntentResolver.normalizedName(title)) else {
                    continue
                }
                guard bar.isEnabled(item) else {
                    sawDisabled = true
                    continue
                }
                guard mayPress() else {
                    return Search(result: .notPressed, reason: .timedOut, menusRead: search.menusRead, itemsRead: search.itemsRead)
                }
                switch bar.press(item) {
                case .done:
                    search.result = .pressed
                    search.reason = .pressed
                case .refused:
                    search.result = .notPressed
                    search.reason = .refused
                case .unclear:
                    search.result = .unconfirmed
                    search.reason = .unclear
                }
                return search
            }
        }
        if sawDisabled { search.reason = .disabled }
        return search
    }

    /// Whether the first direct item of the top menus whose title begins with one of `beginnings` is enabled.
    static func offers<Bar: CommandMenuBar>(_ beginnings: [String], in bar: Bar, isPastDeadline: () -> Bool) -> Bool {
        let wanted = names(beginnings)
        for menu in (bar.topMenus() ?? []).dropFirst() where !isPastDeadline() {
            for item in bar.directItems(of: menu) ?? [] {
                guard !isPastDeadline() else { return false }
                guard let title = bar.title(of: item).map(ScreenIntentResolver.normalizedName), wanted.contains(where: title.hasPrefix) else { continue }
                return bar.isEnabled(item)
            }
        }
        return false
    }

    private static func names(_ titles: [String]) -> Set<String> {
        Set(titles.map(ScreenIntentResolver.normalizedName).filter { !$0.isEmpty })
    }
}

/// What the menu command needs from an app's menu bar.
protocol CommandMenuBar {
    associatedtype Element
    /// The top menus, left to right (the Apple menu first); nil when the app has no menu bar to read.
    func topMenus() -> [Element]?
    /// The direct items of a top menu, or of an item that opens a submenu: the items of its menu, not those of their submenus.
    func directItems(of topMenu: Element) -> [Element]?
    func title(of item: Element) -> String?
    func isEnabled(_ item: Element) -> Bool
    func press(_ item: Element) -> AXMenuCommand.PressAnswer
}

/// An app's menu bar read through Accessibility, each call bounded by the time left until `deadline`.
struct AXCommandMenuBar: CommandMenuBar {
    let pid: pid_t
    let deadline: ContinuousClock.Instant

    func topMenus() -> [AXUIElement]? {
        let application = AXUIElementCreateApplication(pid)
        guard let bar = element(application, kAXMenuBarAttribute as String) else { return nil }
        return elements(bar, kAXChildrenAttribute as String)
    }

    func directItems(of topMenu: AXUIElement) -> [AXUIElement]? {
        // A menu bar item holds one menu (AXMenu), whose children are the items.
        guard let menu = elements(topMenu, kAXChildrenAttribute as String)?.first else { return nil }
        return elements(menu, kAXChildrenAttribute as String)
    }

    func title(of item: AXUIElement) -> String? {
        bound(item)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    func isEnabled(_ item: AXUIElement) -> Bool {
        bound(item)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &value) == .success else { return false }
        return (value as? Bool) ?? false
    }

    func press(_ item: AXUIElement) -> AXMenuCommand.PressAnswer {
        bound(item)
        switch AXUIElementPerformAction(item, kAXPressAction as CFString) {
        case .success: return .done
        case .actionUnsupported, .invalidUIElement, .illegalArgument, .notImplemented, .apiDisabled: return .refused
        default: return .unclear
        }
    }

    /// Lets one call on `element` wait only for the time left.
    private func bound(_ element: AXUIElement) {
        let left = ContinuousClock.now.duration(to: deadline)
        let seconds = Double(left.components.seconds) + Double(left.components.attoseconds) / 1e18
        AXUIElementSetMessagingTimeout(element, Float(max(0.005, seconds)))
    }

    private func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        bound(element)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement]? {
        bound(element)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let array = value as? [AnyObject] else { return nil }
        return array.compactMap { item in
            CFGetTypeID(item) == AXUIElementGetTypeID() ? unsafeDowncast(item, to: AXUIElement.self) : nil
        }
    }
}

/// Resumes a continuation once: with the search's outcome, or with the deadline's, whichever comes first.
private final class ResumeOnce: Sendable {
    private let continuation: OSAllocatedUnfairLock<CheckedContinuation<AXMenuCommand.Search, Never>?>

    init(_ continuation: CheckedContinuation<AXMenuCommand.Search, Never>) {
        self.continuation = OSAllocatedUnfairLock(initialState: continuation)
    }

    func resume(_ outcome: AXMenuCommand.Search) {
        let pending = continuation.withLock { current -> CheckedContinuation<AXMenuCommand.Search, Never>? in
            defer { current = nil }
            return current
        }
        pending?.resume(returning: outcome)
    }
}
