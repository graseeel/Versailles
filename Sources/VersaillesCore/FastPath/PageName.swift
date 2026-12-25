import Foundation

/// Whether the page in front, or a tab, is the one a person calls by a name ("fecha o <name>").
///
/// Stricter than choosing a tab to go to: a page that only mentions the name is another page, and what is closed may
/// not come back. No site is named here: the name's own site, when one is known, comes from the caller.
public enum PageName {
    /// What a page title puts between its parts ("Cats - Site", "Home / Site").
    static let marks = [" - ", " – ", " — ", " | ", " · ", " • ", " / "]

    /// The page's part of a browser's window title, which some browsers end with their own name (and a profile's after it).
    /// Nil when the title does not carry the application's name.
    public static func pageTitle(of window: String, in app: AppRef) -> String? {
        let name = words(app.name)
        guard !name.isEmpty else { return nil }
        var parts = [window]
        for dash in [" - ", " – ", " — "] { parts = parts.flatMap { $0.components(separatedBy: dash) } }
        guard let end = parts.indices.dropFirst().last(where: { index in
            let words = words(parts[index])
            return !words.isEmpty && (words.allSatisfy(name.contains) || words.starts(with: name))
        }) else { return nil }
        return parts[..<end].joined(separator: " - ")
    }

    /// The words of a window's title that stay while its page does: with no count of messages, no clock and nothing of what the
    /// browser says of the tab's sound. "Order 2" and "Order 3" are still two.
    public static func lastingTitle(of window: String, in app: AppRef) -> [String] {
        let page = (pageTitle(of: window, in: app) ?? window).replacingOccurrences(of: counters, with: " ", options: .regularExpression)
        return parts(of: page).flatMap(words)
    }

    /// Whether a page called `title` is the one called `name`: the whole title, or its last part, where a page writes its
    /// site. Its first part counts only for a name that is no known site: an article about a site is not that site.
    public static func isNamed(_ title: String, _ name: [String], isSite: Bool) -> Bool {
        let wanted = name.joined()
        guard !wanted.isEmpty else { return false }
        let parts = parts(of: title)
        let named = parts.map { withoutCount(words($0)).joined() }
        guard let last = named.last else { return false }
        return last == wanted || (!isSite && named[0] == wanted) || named.joined() == wanted
    }

    /// Whether `address` is of the site called `name`: the host of the site known by that name, or, with none known, a
    /// host whose own name it is ("example" for www.example.com). A subdomain is another site.
    public static func isAddress(_ address: URL, of name: [String], site: URL?) -> Bool {
        guard let host = address.host().map(plainHost) else { return false }
        if let known = site?.host().map(plainHost) { return host == known }
        return ownName(of: host) == name.joined()
    }

    /// Whether the page in front of `screen`, a browser's window, is the one called `name`.
    public static func isInFront(_ name: [String], site: URL?, on screen: AccessibilitySnapshot) -> Bool {
        guard KnownApplications.isBrowser(screen.app.bundleID) else { return false }
        if let title = screen.windowTitle,
           isNamed(pageTitle(of: title, in: screen.app) ?? title, name, isSite: site != nil) { return true }
        return address(on: screen).map { isAddress($0, of: name, site: site) } ?? false
    }

    /// Whether the browser of `screen` shows a document with pages of its own: a PDF, or a text in an editor.
    static func isADocument(_ screen: AccessibilitySnapshot) -> Bool {
        if screen.windowTitle?.lowercased().contains(".pdf") == true { return true }
        guard let address = address(on: screen) else { return false }
        return address.pathExtension.lowercased() == "pdf" || address.host() == "docs.google.com"
    }

    /// The names the page in front goes by, each as a set of words: what "fecha o <name>" has to match for the gate.
    static func names(title: String?, address: URL?, app: AppRef?) -> Set<Set<String>> {
        var names: Set<Set<String>> = []
        if let title, let app {
            let page = pageTitle(of: title, in: app) ?? title
            names.insert(Set(withoutCount(words(page))))
            if let last = parts(of: page).last { names.insert(Set(words(last))) }
        }
        if let host = address?.host().map(plainHost), let own = ownName(of: host) { names.insert([own]) }
        return names.subtracting([[]])
    }

    /// The words of each part of a page's title ("Cats", "Site" of "(3) Cats - Site").
    public static func titleParts(of title: String) -> [[String]] { parts(of: title).map { withoutCount(words($0)) } }

    // MARK: - pieces

    /// "(3)", "[12+]", "24:59", "1:02:03", "45%".
    private static let counters = #"[(\[]\s*\d[\d.,]*\+?\s*[)\]]|\b\d{1,3}(:\d{2}){1,2}\b|\b\d+([.,]\d+)?\s?%"#

    /// What the address field of a browser's own bar says, when it holds an address nobody is typing over.
    static func address(on screen: AccessibilitySnapshot) -> URL? {
        var pageDepth: Int?
        for element in screen.elements {
            if let depth = pageDepth {
                if element.depth > depth { continue }
                pageDepth = nil
            }
            if element.rawRole == "AXWebArea" { pageDepth = element.depth; continue }
            guard [.textField, .comboBox].contains(element.role), !element.isFocused, let value = element.value,
                  !value.contains(where: \.isWhitespace), let url = WebAddress.url(from: value, saidSite: false) else { continue }
            return url
        }
        return nil
    }

    private static func parts(of title: String) -> [String] {
        var parts = [title]
        for mark in marks { parts = parts.flatMap { $0.components(separatedBy: mark) } }
        parts.removeAll { words($0).isEmpty }
        // "Cats - Site - Audio playing": what the browser says of the tab is not the page's title.
        while parts.count > 1, let last = parts.last, isBrowserNote(words(last)) { parts.removeLast() }
        return parts
    }

    /// A tab's sound or memory ("Audio playing", "Uso de memória", "1.2 GB").
    private static func isBrowserNote(_ words: [String]) -> Bool {
        !Set(words).isDisjoint(with: ["audio", "memory", "memoria"])
            || ["mb", "gb"].contains { unit in words.last?.hasSuffix(unit) == true && words[0].first?.isNumber == true }
    }

    private static func words(_ text: String) -> [String] { TextNormalizer.words(TextNormalizer.normalize(text)) }

    /// "(3) Inbox" is "Inbox".
    private static func withoutCount(_ words: [String]) -> [String] {
        words.count > 1 ? Array(words.drop { $0.allSatisfy(\.isNumber) }) : words
    }

    private static func plainHost(_ host: String) -> String {
        let host = host.lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// "example" of example.com and of example.com.br; nil with a subdomain, which names something else.
    private static func ownName(of host: String) -> String? {
        let labels = host.split(separator: ".").map(String.init)
        let secondLevel: Set<String> = ["com", "co", "org", "net", "gov", "edu"]
        if labels.count == 2 { return labels[0] }
        return labels.count == 3 && labels[2].count == 2 && secondLevel.contains(labels[1]) ? labels[0] : nil
    }
}
