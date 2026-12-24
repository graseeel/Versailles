import VersaillesCore

/// Whether a window in front is the one that was there a moment ago.
///
/// - **By what it is, when that is known.** A title changes by itself, with a page that loads, a message that comes, a clock or a song,
///   and two windows may have the same one. Another tab is another page in the same window, so there the tab is asked
///   (`Observer.isStillSelected`).
/// - **By its title when it is not**, leaving out what counts in it (`PageName.lastingTitle`).
enum FrontWindow {
    /// Nil when the window does not say it all: it is not known which one it is, or it is the same and may show another page.
    static func isTheSame(_ now: AccessibilitySnapshot, as before: AccessibilitySnapshot) -> Bool? {
        guard now.app.pid == before.app.pid else { return false }
        guard let identity = now.windowIdentity, let known = before.windowIdentity else { return nil }
        guard identity == known else { return false }
        return showsPages(before) ? nil : true
    }

    /// The tab in front, of the window itself and not of a page in it.
    static func tab(of screen: AccessibilitySnapshot) -> ScreenElement? {
        TabStrip.strips(in: screen).filter { !$0.isInPage }.flatMap(\.tabs).first(where: TabStrip.isSelected)
    }

    static func hasTheSameTitle(_ now: AccessibilitySnapshot, as before: AccessibilitySnapshot) -> Bool {
        now.windowTitle.map { PageName.lastingTitle(of: $0, in: now.app) } == before.windowTitle.map { PageName.lastingTitle(of: $0, in: before.app) }
    }

    private static func showsPages(_ screen: AccessibilitySnapshot) -> Bool {
        KnownApplications.isBrowser(screen.app.bundleID) || screen.elements.contains { $0.rawRole == "AXWebArea" } || !TabStrip.strips(in: screen).isEmpty
    }
}
