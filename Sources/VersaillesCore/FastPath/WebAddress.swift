import Foundation

/// The web address an "open" request names ("example.com", "https://example.com/a"), or nothing.
///
/// Only http and https ever come out, and only for a host that is a domain: dot-separated letters, digits and
/// hyphens ending in a valid top-level domain, with no user name or password in front ("paypal.com@evil.com"
/// is not paypal.com). Without the word "site", a file name must not pass for an address ("notas.md",
/// "script.py", "relatorio.zip"), so the top-level domains that are also common file extensions count only
/// when "site" was said or the scheme was written.
enum WebAddress {
    /// The URL to open for one word of the request, or nil.
    static func url(from word: String, saidSite: Bool) -> URL? {
        let lowered = word.lowercased()
        let explicit = lowered.hasPrefix("https://") || lowered.hasPrefix("http://")
        guard var components = URLComponents(string: explicit ? word : "https://" + word),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              components.user == nil, components.password == nil,
              let host = components.host?.lowercased(),
              isDomain(host, allowFileLike: saidSite || explicit) else { return nil }
        // Host names are not case sensitive; the address is opened the way browsers write it.
        components.host = host
        components.scheme = scheme
        return components.url
    }

    /// The URL for a bare host ("example.com"), as the grammar reads it when only normalized words are left.
    static func url(host: String, saidSite: Bool) -> URL? {
        url(from: host, saidSite: saidSite)
    }

    static func isDomain(_ host: String, allowFileLike: Bool) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 2, host.count <= 253 else { return false }
        for label in labels {
            guard !label.isEmpty, label.count <= 63, !label.hasPrefix("-"), !label.hasSuffix("-"),
                  label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return false }
        }
        guard let tld = labels.last else { return false }
        if fileLike.contains(tld) { return allowFileLike }
        return generic.contains(tld) || countries.contains(tld)
    }

    /// Top-level domains that are also file extensions people open by name.
    private static let fileLike: Set<String> = ["md", "py", "sh", "rs", "pl", "cc", "zip", "mov", "ps", "pm", "so", "ml"]

    private static let generic: Set<String> = [
        "com", "org", "net", "edu", "gov", "mil", "int", "info", "biz", "name", "pro", "aero", "asia", "coop",
        "museum", "travel", "jobs", "mobi", "tel", "cat", "xxx", "post", "app", "dev", "page", "new", "online",
        "site", "tech", "store", "shop", "blog", "cloud", "news", "xyz", "top", "club", "live", "life", "world",
        "today", "space", "website", "fun", "art", "design", "studio", "agency", "email", "digital", "network",
        "solutions", "media", "link", "click", "wiki", "games", "game", "video", "photo", "photos", "social",
        "team", "tools", "works", "zone", "center", "company", "group", "global", "legal", "bank", "money",
    ]

    /// Every two-letter country-code domain (ISO 3166), minus the ones in `fileLike`.
    private static let countries: Set<String> = Set((
        "ac ad ae af ag ai al am ao aq ar as at au aw ax az ba bb bd be bf bg bh bi bj bm bn bo br bs bt bw by bz "
        + "ca cd cf cg ch ci ck cl cm cn co cr cu cv cw cx cy cz de dj dk dm do dz ec ee eg er es et eu fi fj fk "
        + "fm fo fr ga gd ge gf gg gh gi gl gm gn gp gq gr gs gt gu gw gy hk hn hr ht hu id ie il im in io iq ir "
        + "is it je jm jo jp ke kg kh ki km kn kp kr kw ky kz la lb lc li lk lr ls lt lu lv ly ma mc md me mg mh "
        + "mk mm mn mo mp mq mr ms mt mu mv mw mx my mz na nc ne nf ng ni nl no np nr nu nz om pa pe pf pg ph pk "
        + "pn pr pt pw qa re ro ru rw sa sb sc sd se sg si sk sl sm sn sr ss st su sv sx sy sz tc td tf tg th tj "
        + "tk tl tm tn to tr tt tv tw tz ua ug uk us uy uz va vc ve vg vi vn vu wf ws ye yt za zm zw"
    ).split(separator: " ").map(String.init))
}
