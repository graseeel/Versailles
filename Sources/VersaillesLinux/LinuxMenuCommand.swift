import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// What the Window menu does on the Mac for the window in front: the shell does it here, for any program. As keys, F11 is a
/// switch that could enter instead of leaving, and Esc takes few programs out of full screen.
struct LinuxWindowCommand: MenuCommandPressing {
    private let shell = GnomeShell()
    private struct FullScreen: Encodable, Sendable { var id: UInt64, on: Bool, byKey: Bool }

    func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async -> MenuCommandOutcome {
        guard let on = Self.entersFullScreen(titles), let window = try? await shell.state().front, window.pid == app.pid,
              (try? await shell.call(
                "FullScreen", FullScreen(id: window.id, on: on, byKey: KnownApplications.isBrowser(app.bundleID)), as: Bool.self)) == true
        else { return .notPressed }
        return .pressed
    }

    /// Nil when the item is another one: no program has a menu bar to look for it in.
    static func entersFullScreen(_ titles: [String]) -> Bool? {
        [true, false].first { ScreenIntentResolver.fullScreenMenuTitles(enter: $0) == titles }
    }

    func pressMenuItem(
        titledAnyOf titles: [String], inSubmenuTitledAnyOf submenus: [String], in app: AppRef, timeout: Duration
    ) async -> MenuCommandOutcome {
        guard let side = ["Left", "Right"].first(where: titles.contains)?.lowercased(),
              let window = try? await shell.state().front, window.pid == app.pid,
              let symbols = try? LinuxInputDriver.symbols(for: KeyCombo(key: side, modifiers: [.control, .function])),
              (try? await shell.call("Keys", LinuxInputDriver.Keys(symbols: symbols))) != nil else { return .notPressed }
        return .pressed
    }
}
