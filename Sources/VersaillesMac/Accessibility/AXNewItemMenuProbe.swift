import ApplicationServices
import CoreFoundation
import Foundation
import os
import VersaillesCore
import VersaillesRuntime

/// Reads the title of the menu bar item whose keyboard shortcut is Command-N via macOS Accessibility.
///
/// Reads attributes only: no menu is opened on screen. The top menus are read where Command-N usually is
/// (`menuReadingOrder`): the File menu first (the third in the bar, after the Apple menu and the app's own
/// menu), then the others left to right and the app's own menu last; never the Apple menu. Only each menu's
/// direct items are read, never a submenu, and each item's shortcut and title come in one call
/// (`AXUIElementCopyMultipleAttributeValues`).
///
/// Bounded by `timeout` in total: each accessibility call gets only the time left, and the caller has nil as
/// soon as the time is up, even while a call still waits on the app. One diagnostic line per read gives the
/// outcome, how many menus and items were read and how long it took; never a title.
///
/// The depth-first walk it replaces started at the Apple menu and read every item and submenu on the way: in
/// Notes, the Command-N item was the 98th node, after 377 calls and 99 ms on a cold read, and every probe in
/// the logs of 21/12/2026 gave up as "unavailable" at its 50 ms limit. Notes' File menu has it as its first
/// item: 5 calls, 22 ms cold, 16 ms warm.
public struct AXNewItemMenuProbe: NewItemMenuProbing {
    private static let queue = DispatchQueue(label: "dev.versailles.ax.menu-probe", qos: .userInitiated)

    public init() {}

    public func commandNMenuItemTitle(in app: AppRef, timeout: Duration) async -> String? {
        guard app.pid > 0, AXIsProcessTrusted() else { return nil }
        let seconds = Self.boundedSeconds(timeout)
        let started = ContinuousClock.now
        let deadline = started.advanced(by: .milliseconds(Int((seconds * 1000).rounded())))
        let pid = app.pid
        let outcome: ReadOutcome = await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            Self.queue.async {
                once.resume(Self.commandN(in: AXMenuBar(pid: pid, deadline: deadline),
                                          isPastDeadline: { ContinuousClock.now >= deadline }))
            }
            // The caller never waits past the deadline, even when one call is still waiting on the app.
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds + 0.005) {
                once.resume(ReadOutcome(result: .timedOut))
            }
        }
        let elapsed = started.duration(to: ContinuousClock.now)
        let milliseconds = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        ShortcutTrace.log("newItem menu probe pid=\(pid) result=\(outcome.result.rawValue) menus=\(outcome.menusRead) "
            + "items=\(outcome.itemsRead) limit=\(Int((seconds * 1000).rounded()))ms "
            + "took=\(String(format: "%.0f", milliseconds))ms")
        return outcome.title
    }

    /// The timeout in seconds, between 10 and 200 ms.
    static func boundedSeconds(_ timeout: Duration) -> Double {
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        return max(0.01, min(0.2, seconds))
    }

    // MARK: - Reading order and decision (no accessibility here)

    /// One direct item of a menu, by the attributes the probe reads.
    struct MenuItemFacts: Equatable, Sendable {
        var commandCharacter: String?
        var commandModifiers: Int?
        var title: String?
    }

    /// What one read found, and how much it read.
    struct ReadOutcome: Equatable, Sendable {
        enum Result: String, Sendable {
            case found, notFound, noMenuBar, timedOut
        }

        var result: Result
        var title: String?
        var menusRead = 0
        var itemsRead = 0
    }

    /// The menus a probe reads, in order, by their index in the menu bar (the Apple menu is 0).
    ///
    /// The File menu (index 2) first, where apps put Command-N; then the others left to right; the app's own menu
    /// (index 1), which seldom has it, last. Never the Apple menu, which is the system's.
    static func menuReadingOrder(topMenuCount: Int) -> [Int] {
        guard topMenuCount > 1 else { return [] }
        guard topMenuCount > 2 else { return [1] }
        return [2] + Array(3..<topMenuCount) + [1]
    }

    /// Whether the item's shortcut is Command-N alone. In macOS Accessibility, `kAXMenuItemCmdModifiersAttribute`
    /// 0 means Command only (no Shift, Option or Control); without Command it carries the "no command" bit.
    static func isCommandN(_ item: MenuItemFacts) -> Bool {
        guard let character = item.commandCharacter, character.caseInsensitiveCompare("n") == .orderedSame else {
            return false
        }
        return item.commandModifiers == 0
    }

    /// The Command-N item among the direct items of the menus, read in `menuReadingOrder` and stopped at the first
    /// one, or when `isPastDeadline` says the time is up.
    static func commandN<Bar: MenuBarReading>(in bar: Bar, isPastDeadline: () -> Bool) -> ReadOutcome {
        guard let menus = bar.topMenus() else { return ReadOutcome(result: .noMenuBar) }
        var outcome = ReadOutcome(result: .notFound)
        for index in menuReadingOrder(topMenuCount: menus.count) {
            guard !isPastDeadline() else {
                outcome.result = .timedOut
                return outcome
            }
            guard let items = bar.directItems(of: menus[index]) else { continue }
            outcome.menusRead += 1
            for item in items {
                guard !isPastDeadline() else {
                    outcome.result = .timedOut
                    return outcome
                }
                outcome.itemsRead += 1
                guard let facts = bar.facts(of: item), isCommandN(facts) else { continue }
                outcome.result = .found
                outcome.title = facts.title
                return outcome
            }
        }
        return outcome
    }
}

/// What the probe needs from an app's menu bar.
protocol MenuBarReading {
    associatedtype Element
    /// The top menus, left to right (the Apple menu first); nil when the app has no menu bar to read.
    func topMenus() -> [Element]?
    /// The direct items of a top menu: the items of its menu, not those of their submenus.
    func directItems(of topMenu: Element) -> [Element]?
    /// The shortcut and title of one item.
    func facts(of item: Element) -> AXNewItemMenuProbe.MenuItemFacts?
}

/// An app's menu bar read through Accessibility, each call bounded by the time left until `deadline`.
private struct AXMenuBar: MenuBarReading {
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

    func facts(of item: AXUIElement) -> AXNewItemMenuProbe.MenuItemFacts? {
        bound(item)
        let names = [kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXTitleAttribute] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(item, names, AXCopyMultipleAttributeOptions(rawValue: 0), &values)
                == .success,
              let array = values as? [AnyObject], array.count == 3 else { return nil }
        // An attribute the item lacks (a separator has no shortcut) comes back as an error value, not a string.
        return AXNewItemMenuProbe.MenuItemFacts(
            commandCharacter: array[0] as? String,
            commandModifiers: (array[1] as? NSNumber)?.intValue,
            title: array[2] as? String
        )
    }

    /// Lets one call to `element` wait only for the time left.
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

/// Resumes a continuation once: with the read's outcome, or with the deadline's, whichever comes first.
private final class ResumeOnce: Sendable {
    private let continuation: OSAllocatedUnfairLock<CheckedContinuation<AXNewItemMenuProbe.ReadOutcome, Never>?>

    init(_ continuation: CheckedContinuation<AXNewItemMenuProbe.ReadOutcome, Never>) {
        self.continuation = OSAllocatedUnfairLock(initialState: continuation)
    }

    func resume(_ outcome: AXNewItemMenuProbe.ReadOutcome) {
        let pending = continuation.withLock { current -> CheckedContinuation<AXNewItemMenuProbe.ReadOutcome, Never>? in
            defer { current = nil }
            return current
        }
        pending?.resume(returning: outcome)
    }
}
