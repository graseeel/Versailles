import Foundation
import WinSDK
import VersaillesCore
import VersaillesRuntime
import CWinNative

/// One direct item of a classic Windows menu.
struct WindowsMenuItem: Decodable, Sendable {
    var title: String
    var enabled: Bool
    var command: UInt32
    var accelerator: String?
    var items: [WindowsMenuItem]?
}

struct WindowsMenu: Decodable, Sendable {
    var title: String
    var items: [WindowsMenuItem]?
}

/// Presses an item of an app's menu by title. Classic menus are read with GetMenu and sent with WM_COMMAND;
/// a menu that Windows does not expose this way is left to the UIA adapter.
public struct WindowsMenuCommand: MenuCommandPressing, Sendable {
    struct Item: Sendable {
        var title: String
        var enabled: Bool
        var command: UInt32
        var accelerator: String?
        var items: [Item]
    }

    struct Menu: Sendable {
        var title: String
        var items: [Item]
    }

    enum PressAnswer: Sendable {
        case done
        case refused
        case unclear
    }

    private let read: @Sendable (AppRef) -> [Menu]?
    private let press: @Sendable (AppRef, UInt32) -> PressAnswer

    public init() {
        self.init(read: Self.readClassic, press: Self.pressClassic)
    }

    init(read: @escaping @Sendable (AppRef) -> [Menu]?,
         press: @escaping @Sendable (AppRef, UInt32) -> PressAnswer) {
        self.read = read
        self.press = press
    }

    public func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async -> MenuCommandOutcome {
        await pressMenuItem(titledAnyOf: titles, inSubmenuTitledAnyOf: [], in: app, timeout: timeout)
    }

    public func pressMenuItem(titledAnyOf titles: [String], inSubmenuTitledAnyOf submenus: [String],
                              in app: AppRef, timeout: Duration) async -> MenuCommandOutcome {
        guard app.pid > 0, !titles.isEmpty else { return .notPressed }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        return await Task.detached(priority: .userInitiated) { [read, press] in
            Self.press(titles: titles, submenus: submenus, in: app, menus: read(app),
                       isPastDeadline: { ContinuousClock.now >= deadline }, press: press)
        }.value
    }

    public func offersMenuItem(beginningWithAnyOf beginnings: [String], in app: AppRef, timeout: Duration) async -> Bool {
        guard app.pid > 0, !beginnings.isEmpty else { return false }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        return await Task.detached(priority: .userInitiated) { [read] in
            Self.offers(beginnings: beginnings, menus: read(app), isPastDeadline: { ContinuousClock.now >= deadline })
        }.value
    }

    static func press(titles: [String], submenus: [String], in app: AppRef, menus: [Menu]?,
                      isPastDeadline: () -> Bool, press: (AppRef, UInt32) -> PressAnswer) -> MenuCommandOutcome {
        let wanted = Set(titles.map(ScreenIntentResolver.normalizedName).filter { !$0.isEmpty })
        guard let menus, !wanted.isEmpty else { return .notPressed }
        let holders = Set(submenus.map(ScreenIntentResolver.normalizedName).filter { !$0.isEmpty })
        var sawDisabled = false
        for menu in menus {
            if isPastDeadline() { return .notPressed }
            let candidates = holders.isEmpty ? menu.items : Self.items(inSubmenu: holders, among: menu.items, isPastDeadline: isPastDeadline)
            if let outcome = pressItem(candidates, wanted: wanted, app: app, isPastDeadline: isPastDeadline,
                                       press: press, sawDisabled: &sawDisabled) {
                return outcome
            }
        }
        return .notPressed
    }

    private static func items(inSubmenu holders: Set<String>, among candidates: [Item], isPastDeadline: () -> Bool) -> [Item] {
        for item in candidates {
            if isPastDeadline() { return [] }
            if holders.contains(ScreenIntentResolver.normalizedName(item.title)) { return item.items }
            let nested = items(inSubmenu: holders, among: item.items, isPastDeadline: isPastDeadline)
            if !nested.isEmpty { return nested }
        }
        return []
    }

    private static func pressItem(_ items: [Item], wanted: Set<String>, app: AppRef,
                                  isPastDeadline: () -> Bool, press: (AppRef, UInt32) -> PressAnswer,
                                  sawDisabled: inout Bool) -> MenuCommandOutcome? {
        for item in items {
            if isPastDeadline() { return .notPressed }
            guard wanted.contains(ScreenIntentResolver.normalizedName(item.title)) else { continue }
            guard item.enabled else {
                sawDisabled = true
                continue
            }
            switch press(app, item.command) {
            case .done: return .pressed
            case .refused: return .notPressed
            case .unclear: return .unconfirmed
            }
        }
        return nil
    }

    static func offers(beginnings: [String], menus: [Menu]?, isPastDeadline: () -> Bool) -> Bool {
        let wanted = beginnings.map(ScreenIntentResolver.normalizedName).filter { !$0.isEmpty }
        guard let menus, !wanted.isEmpty else { return false }
        for menu in menus {
            for item in menu.items {
                if isPastDeadline() { return false }
                let title = ScreenIntentResolver.normalizedName(item.title)
                if wanted.contains(where: title.hasPrefix) { return item.enabled }
            }
        }
        return false
    }

    private static func window(_ app: AppRef) -> WindowInfo? {
        largestVisibleWindow(pid: app.pid)
    }

    static func readClassic(_ app: AppRef) -> [Menu]? {
        guard let window = window(app), let text = nativeString(versailles_win_menu_bar(window.handle)) else { return nil }
        return (try? JSONDecoder().decode([WindowsMenu].self, from: Data(text.utf8)))?.map { menu in
            Menu(title: menu.title, items: menu.items?.map(Self.item) ?? [])
        }
    }

    private static func item(_ item: WindowsMenuItem) -> Item {
        Item(title: item.title, enabled: item.enabled, command: item.command, accelerator: item.accelerator,
             items: item.items?.map(Self.item) ?? [])
    }

    private static func pressClassic(_ app: AppRef, command: UInt32) -> PressAnswer {
        guard let window = window(app) else { return .refused }
        switch versailles_win_press_menu_command(window.handle, command) {
        case 0: return .done
        case 3: return .unclear
        default: return .refused
        }
    }
}
