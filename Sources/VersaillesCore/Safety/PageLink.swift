import Foundation

/// A link that says "Post" or "Enviar" and only goes to another page, where what is sent is still to be written. What tells it
/// from a control that sends is its own address: a button has none.
public enum PageLink {
    /// Whether `address`, what a link says of itself, is another page than `page`, the one in front. In doubt it is not: with no
    /// address of the page to compare with, with a place in the page ("#"), or with a file that would be brought in.
    public static func opensAnotherPage(_ address: URL?, from page: URL?) -> Bool {
        guard let address, let page, let target = place(address), let current = place(page),
              !address.absoluteString.contains("#"), address.user == nil, address.password == nil,
              !HarmlessClick.startsADownload(address),
              // The address bar may show the site alone: nobody knows then which of its pages this is.
              !page.path.isEmpty else { return false }
        // The same page with other words after the "?" may be how it sends.
        return target != current
    }

    /// Whether the address of `element` matters: a link whose name says that it sends or publishes.
    public static func saysItSends(_ element: ScreenElement?) -> Bool {
        guard let element, element.role == .link else { return false }
        return RiskClassifier.classifyClickLike(context: SafetyContext(target: TargetContext(element: element), now: .distantPast)).1 == [.send]
    }

    /// The site and the page in it, of an ordinary web address.
    private static func place(_ url: URL) -> [String]? {
        guard ["http", "https"].contains(url.scheme?.lowercased()), var host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return [host] + url.path.split(separator: "/").map(String.init)
    }
}
