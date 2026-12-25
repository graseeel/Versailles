import Foundation
import VersaillesCore
import VersaillesRuntime

/// Finds the menu item whose accelerator is Ctrl+N, without opening the menu.
public struct WindowsNewItemMenuProbe: NewItemMenuProbing, Sendable {
    private let read: @Sendable (AppRef) -> [WindowsMenuCommand.Menu]?

    public init() {
        self.init(read: { WindowsMenuCommand.readClassic($0) })
    }

    init(read: @escaping @Sendable (AppRef) -> [WindowsMenuCommand.Menu]?) {
        self.read = read
    }

    public func commandNMenuItemTitle(in app: AppRef, timeout: Duration) async -> String? {
        guard app.pid > 0 else { return nil }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        return await Task.detached(priority: .userInitiated) { [read] in
            Self.commandNTitle(in: read(app), isPastDeadline: { ContinuousClock.now >= deadline })
        }.value
    }

    static func commandNTitle(in menus: [WindowsMenuCommand.Menu]?, isPastDeadline: () -> Bool) -> String? {
        commandNTitle(in: menus?.flatMap(\.items) ?? [], isPastDeadline: isPastDeadline)
    }

    private static func commandNTitle(in items: [WindowsMenuCommand.Item], isPastDeadline: () -> Bool) -> String? {
        for item in items {
            if isPastDeadline() { return nil }
            if isCommandN(item.accelerator) { return item.title }
            if let title = commandNTitle(in: item.items, isPastDeadline: isPastDeadline) { return title }
        }
        return nil
    }

    static func isCommandN(_ accelerator: String?) -> Bool {
        guard let accelerator else { return false }
        let words = accelerator.split(whereSeparator: { $0 == "+" || $0.isWhitespace }).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        guard words.last == "n", words.contains("ctrl") || words.contains("control") else { return false }
        return !words.contains("shift") && !words.contains("alt") && !words.contains("win") && !words.contains("windows")
    }
}
