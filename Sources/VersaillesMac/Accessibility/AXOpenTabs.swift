import ApplicationServices
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// The open tabs a browser lists in its own menu bar, under the command that searches them (`TabSearch.titles`). For one that
/// draws its strip itself and shows Accessibility none of it.
///
/// Nothing opens on screen: AppKit has a menu brought up to date when its items are asked for. Only the menu that holds the
/// command is read to its end, and all of it is over by `limit`. The titles are compared and forgotten.
public struct AXOpenTabs: OpenTabsReading {
    public init() {}

    public func openTabs(of app: AppRef, within limit: Duration) async -> [String] {
        guard app.pid > 0, AXIsProcessTrusted() else { return [] }
        let pid = app.pid, deadline = ContinuousClock.now.advanced(by: limit)
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Self.titles(in: AXCommandMenuBar(pid: pid, deadline: deadline)) { ContinuousClock.now >= deadline })
            }
        }
    }

    static func titles<Bar: CommandMenuBar>(in bar: Bar, isPastDeadline: () -> Bool) -> [String] {
        let search = Set(TabSearch.titles.map(ScreenIntentResolver.normalizedName))
        // The Apple menu is the system's, and the one of the tabs is among the last.
        for menu in (bar.topMenus() ?? []).dropFirst().reversed() {
            guard !isPastDeadline() else { return [] }
            guard let items = bar.directItems(of: menu), let command = items.firstIndex(where: { item in
                !isPastDeadline() && bar.title(of: item).map { search.contains(ScreenIntentResolver.normalizedName($0)) } == true
            }) else { continue }
            return items[(command + 1)...].compactMap { isPastDeadline() ? nil : bar.title(of: $0) }.filter { !$0.isEmpty }
        }
        return []
    }
}
