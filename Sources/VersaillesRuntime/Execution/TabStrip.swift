import Foundation
import VersaillesCore

/// The tabs of the window in front, read from its accessibility snapshot: the strip of a browser or a file window,
/// and the tabs inside a window (sheets, settings). No extra reading of the tree, and no app by name.
///
/// A tab is an element of the tab role or subrole, or a radio button of a tab group. Containment is read from
/// the preorder and the depth of the snapshot, which hold when a holder between two elements was left out.
package struct TabStrip {
    /// In the order on screen.
    package var tabs: [ScreenElement]
    /// Inside a web page: the page's own tabs, never the browser's.
    package var isInPage: Bool

    package static func strips(in snapshot: AccessibilitySnapshot) -> [TabStrip] {
        struct Holder {
            var depth: Int
            var id: ElementID
            var rawRole: String?
        }
        var holders: [Holder] = []
        var order: [ElementID] = []
        var found: [ElementID: TabStrip] = [:]
        for element in snapshot.elements {
            while let last = holders.last, last.depth >= element.depth { holders.removeLast() }
            let group = holders.last { $0.rawRole == "AXTabGroup" }
            if isTab(element, childOfTabGroup: holders.last?.rawRole == "AXTabGroup") {
                // Without a tab group, the tabs that follow one another under the same holder are one strip.
                let key = group?.id ?? element.parent ?? holders.last?.id ?? ElementID(rawValue: "")
                if found[key] == nil {
                    order.append(key)
                    found[key] = TabStrip(tabs: [], isInPage: holders.contains { $0.rawRole == "AXWebArea" })
                }
                found[key]?.tabs.append(element)
            }
            holders.append(Holder(depth: element.depth, id: element.id, rawRole: element.rawRole))
        }
        return order.compactMap { found[$0] }.map { strip in
            TabStrip(tabs: inScreenOrder(strip.tabs), isInPage: strip.isInPage)
        }
    }

    /// A plain radio button is a tab only as a direct child of a tab group: deeper ones are the options of a panel.
    static func isTab(_ element: ScreenElement, childOfTabGroup: Bool) -> Bool {
        element.role == .tab || element.subrole == "AXTabButton" || (childOfTabGroup && element.role == .radio)
    }

    /// Left to right, or top to bottom for a strip that stands upright.
    private static func inScreenOrder(_ tabs: [ScreenElement]) -> [ScreenElement] {
        let xs = tabs.compactMap { $0.frame?.minX }
        let ys = tabs.compactMap { $0.frame?.minY }
        guard xs.count == tabs.count, let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max()
        else { return tabs }
        let upright = bottom - top > right - left
        return tabs.sorted { a, b in
            let one = a.frame?.origin ?? Point(x: 0, y: 0), two = b.frame?.origin ?? Point(x: 0, y: 0)
            return upright ? (one.y, one.x) < (two.y, two.x) : (one.x, one.y) < (two.x, two.y)
        }
    }

    /// The window's own strip: outside any page, the topmost, then the one with more tabs. `inPageCounts` lets a
    /// page's tabs stand for the window's, in an app whose whole window is a page.
    static func main(of strips: [TabStrip], inPageCounts: Bool) -> TabStrip? {
        let outside = strips.filter { !$0.isInPage }
        let pool = outside.isEmpty && inPageCounts ? strips : outside
        return pool.min { a, b in
            let one = a.tabs.compactMap { $0.frame?.minY }.min() ?? .infinity
            let two = b.tabs.compactMap { $0.frame?.minY }.min() ?? .infinity
            return one == two ? a.tabs.count > b.tabs.count : one < two
        }
    }

    /// The strips that can be trusted: a reading cut in the middle of one does not say which tab is the last, nor
    /// how many there are.
    static func read(in snapshot: AccessibilitySnapshot) -> [TabStrip] {
        var strips = strips(in: snapshot)
        if snapshot.truncated, let cut = snapshot.elements.last {
            strips.removeAll { strip in strip.tabs.contains { $0.id == cut.id || $0.id == cut.parent } }
        }
        return strips
    }

    // MARK: - names

    /// The words of a title or of an asked name as they are compared.
    static func words(_ text: String) -> [String] {
        TextNormalizer.words(TextNormalizer.normalize(text))
    }

    /// How well `tab` answers to `name`: 2 when the name is in its title as said (spaces aside, so "you tube" is
    /// "YouTube"), 1 when the title has every word of it, 0 when it does not answer.
    static func score(_ tab: ScreenElement, name: [String]) -> Int {
        [tab.title, tab.label, tab.help].compactMap { $0.map { score(title: $0, name: name) } }.max() ?? 0
    }

    static func score(title text: String, name: [String]) -> Int {
        let wanted = name.joined()
        let small: Set<String> = ["de", "da", "do", "das", "dos", "a", "o", "e", "the", "of"]
        let content = name.filter { !small.contains($0) }
        let title = words(text)
        guard !title.isEmpty, !wanted.isEmpty else { return 0 }
        for start in title.indices {
            var joined = ""
            for word in title[start...] {
                joined += word
                if joined == wanted { return 2 }
                guard wanted.hasPrefix(joined) else { break }
            }
        }
        return !content.isEmpty && content.allSatisfy(title.contains) ? 1 : 0
    }

    /// The tabs that answer best to `name`, those of the window before a page's.
    static func tabs(named name: String, in strips: [TabStrip]) -> [ScreenElement] {
        let asked = words(name)
        for inPage in [false, true] {
            let scored = strips.filter { $0.isInPage == inPage }.flatMap(\.tabs).map { ($0, score($0, name: asked)) }
            guard let best = scored.map(\.1).max(), best > 0 else { continue }
            return scored.filter { $0.1 == best }.map(\.0)
        }
        return []
    }

    static func isSelected(_ tab: ScreenElement) -> Bool { tab.isSelected || tab.value == "1" }

    /// Whether the tab pressed, `asked`, is now the one in front: the same app, and a selected tab with its title, or
    /// in its place with a title that only grew or shrank (a count, a note about sound or memory).
    static func isInFront(_ asked: ScreenElement, in snapshot: AccessibilitySnapshot) -> Bool {
        guard asked.app == nil || asked.app?.pid == snapshot.app.pid else { return false }
        let before = names(asked)
        return strips(in: snapshot).flatMap(\.tabs).contains { tab in
            guard isSelected(tab) else { return false }
            let inPlace = tab.frame != nil && tab.frame?.origin == asked.frame?.origin
            return names(tab).contains { now in
                before.contains { then in now == then || inPlace && (now.starts(with: then) || then.starts(with: now)) }
            }
        }
    }

    private static func names(_ tab: ScreenElement) -> [[String]] {
        [tab.title, tab.label].compactMap { $0.map(words) }.filter { !$0.isEmpty }
    }
}

/// Resolves a request about one tab (`TabTarget`) on the snapshot of the window in front.
extension ScreenIntentResolver {
    /// The tab's own press; with no strip in a browser, Command and its number; a site that no tab answers to
    /// opens; anything else is the planner's.
    func selectTab(_ target: TabTarget, on snapshot: AccessibilitySnapshot?) -> ScreenIntentResolution {
        guard let snapshot else { return .needsPlanner }
        let strips = TabStrip.read(in: snapshot)
        if case let .named(name, site) = target {
            let matches = TabStrip.tabs(named: name, in: strips)
            // On Windows, two behind with the same name take the first in screen order: leaving it to the planner
            // there said "done" over a tab still behind. On the Mac a tie goes to the planner.
            let fallback = system == .windows ? matches.first(where: { !TabStrip.isSelected($0) }) : nil
            if let chosen = Self.onlyOne(matches) ?? fallback {
                return .actions([Self.pressTab(chosen)])
            }
            // Tabs that were not read do not prove there is no such tab: nothing is opened.
            if matches.isEmpty, let site, Self.readsEveryTab(strips, in: snapshot) { return .actions([.openURL(site)]) }
            return .needsPlanner
        }
        let isBrowser = KnownApplications.isBrowser(snapshot.app.bundleID)
        guard let strip = TabStrip.main(of: strips, inPageCounts: !isBrowser) else {
            // Command-1 to 8 are the browser's tabs, Command-9 its last one; elsewhere they mean other things.
            let digit: String? = switch target {
            case let .position(number) where (1...8).contains(number): String(number)
            case .last: "9"
            default: nil
            }
            guard isBrowser, let digit, let combo = try? KeyCombo(key: digit, modifiers: [.command]) else {
                return .needsPlanner
            }
            return .actions([.press(combo)])
        }
        // Tabs of a page that are out of sight may be after the last one read.
        if strip.isInPage, snapshot.offscreenLeftOut == true, target == .last || target == .secondToLast {
            return .needsPlanner
        }
        let index: Int = switch target {
        case let .position(number): number - 1
        case .secondToLast: strip.tabs.count - 2
        case .last, .named: strip.tabs.count - 1
        }
        guard strip.tabs.indices.contains(index) else { return .needsPlanner }
        return .actions([Self.pressTab(strip.tabs[index])])
    }

    /// The tab asked for by name comes to the front; the close runs after, once it is confirmed there. Two that
    /// answer are never guessed between: what a close takes away may not come back.
    func closeTab(named name: String, on snapshot: AccessibilitySnapshot?) -> ScreenIntentResolution {
        guard let snapshot else { return .needsPlanner }
        // In a browser a page's own tab is never what a close is about: Command-W takes the browser's tab.
        let isBrowser = KnownApplications.isBrowser(snapshot.app.bundleID)
        let strips = TabStrip.strips(in: snapshot).filter { !isBrowser || !$0.isInPage }
        let matches = TabStrip.tabs(named: name, in: strips)
        guard matches.count == 1, let close = try? KeyCombo(key: "w", modifiers: [.command]) else { return .needsPlanner }
        return .actions([Self.pressTab(matches[0]), .press(close)])
    }

    /// Whether the window has no tab besides those in `strips`. A browser's own strip is all there is to read, and one that
    /// shows none was not read. Elsewhere the tabs may be inside a page, and what was left out of it may hold some.
    private static func readsEveryTab(_ strips: [TabStrip], in snapshot: AccessibilitySnapshot) -> Bool {
        let hasOwnStrip = strips.contains { !$0.isInPage }
        if KnownApplications.isBrowser(snapshot.app.bundleID) { return hasOwnStrip }
        if !snapshot.truncated, snapshot.offscreenLeftOut != true { return true }
        return hasOwnStrip && !snapshot.elements.contains { $0.rawRole == "AXWebArea" }
    }

    /// The only tab, or the only one that is not in front already.
    private static func onlyOne(_ matches: [ScreenElement]) -> ScreenElement? {
        if matches.count == 1 { return matches[0] }
        let behind = matches.filter { !TabStrip.isSelected($0) }
        return behind.count == 1 ? behind[0] : nil
    }

    private static func pressTab(_ tab: ScreenElement) -> Action {
        .performElementAction(tab.id, name: "AXPress")
    }
}
