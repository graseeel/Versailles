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
              !page.path.isEmpty, !saysItActs(address) else { return false }
        // The same page with other words after the "?" may be how it sends.
        return target != current
    }

    /// Whether the address is an order about something ("/posts/12/publish", "?action=delete"), or carries the proof a site asks
    /// for before it obeys. "/publish" alone says nothing of what: it is a page to write on, like "/submit" and "/compose/post".
    private static func saysItActs(_ address: URL) -> Bool {
        let query = URLComponents(url: address, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if query.contains(where: { item in
            let name = item.name.lowercased()
            return ["action", "method"].contains(name.trimmingCharacters(in: ["_"])) || ["token", "csrf", "xsrf", "nonce"].contains(where: name.contains)
                || isAnOrder(name) || item.value.map(isAnOrder) == true
        }) { return true }
        let path = address.path.split { "/:".contains($0) }.map { String($0.prefix { !".;".contains($0) }) }
        // What it is about may come last: "/posts/publish/12".
        guard let order = path.last(where: { !$0.contains(where: \.isNumber) }), isAnOrder(order) else { return false }
        return path.count > 1 || !query.isEmpty || !publishing.contains(verb(of: order))
    }

    private static func isAnOrder(_ piece: String) -> Bool { orders.contains(verb(of: piece)) }
    /// "publicar-agora", "publish_now", "publishPost": what a piece does is its first word. "how-to-publish" is a page.
    private static func verb(of piece: String) -> String {
        var first = ""
        for character in piece {
            if "-_".contains(character) || character.isUppercase && first.last?.isLowercase == true { break }
            first.append(character)
        }
        return SafetyTextAnalysis.normalized(first)
    }
    private static let publishing = ActionVerbs.forms(["publicar", "enviar"]).union(["publish", "send"])
    /// Not "post", "reply", "comment" and "submit", which are also the names of what is written and of where.
    private static let orders = publishing.union(ActionVerbs.forward).union(ActionVerbs.delete).union(ActionVerbs.destroy)
        .union(ActionVerbs.forms(["confirmar", "aceitar", "aprovar", "autorizar"])).union(["unpublish", "resend", "confirm", "accept", "approve", "authorize"])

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
