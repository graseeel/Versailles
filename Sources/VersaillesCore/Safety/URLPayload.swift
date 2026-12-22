import Foundation

/// What an address carries away besides where it goes: an encoded block, or a long text the person never said.
///
/// The words of the request do not count, however the address writes them ("receita+de+bolo", "receita%20de%20bolo",
/// "receita-de-bolo"): searching for what the person asked is no leak. What is left is judged by its look:
///
/// - Encoded: letters mixed with digits, capitals inside a word, letters with no vowel. Cut in pieces by "+", "-" or a
///   space it is still encoded, because the pieces are added up.
/// - In parts: short values, short steps of a path or labels of the host, each too small to tell, are added up too, with a
///   higher limit, because an ordinary address has several of its own.
/// - Plain words: a problem only when they are many and the session has read the screen, as when a page asks to have an
///   e-mail copied into a link. A model that adds two or three words to a search is not that.
enum URLPayload {
    /// A part of the address shorter than this carries too little to ask about.
    private static let longPart = 32
    /// Encoded characters, the person's own words set aside, that make a block: 12 bytes of base64.
    private static let encodedBlock = 16
    /// The same two limits for what several parts carry together, and how long a word is to count as encoded there: the
    /// numbers of a date or of a place do not.
    private static let longTogether = 48
    private static let encodedTogether = 24
    private static let encodedWordTogether = 6
    /// A path with fewer steps than this is an ordinary one.
    private static let longPath = 8

    /// - Parameters:
    ///   - requestText: The person's own words for this turn; nil when unknown, and then nothing was said.
    ///   - screenWasRead: Whether text of the screen may have reached whoever wrote the address.
    ///   - secretsAreNear: A password manager or a terminal is in front, or was a moment ago.
    static func carriesData(_ url: URL, requestText: String?, screenWasRead: Bool, secretsAreNear: Bool = false) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        let said = words(of: requestText ?? "").map(normalized)
        if secretsAreNear, carriesUnknownValue(components, said: said) { return true }
        let open = [components.percentEncodedQuery, components.percentEncodedFragment].compactMap { $0 }.flatMap(pieces)
        let path = pieces(of: components.percentEncodedPath)
        if screenWasRead {
            let values = (components.percentEncodedQueryItems ?? []).map { $0.value ?? $0.name }
            // The site itself ("example", "com", "br") is where the address goes.
            let host = Array((components.host ?? "").split(separator: ".").map(String.init).dropLast(2))
            if carriesTogether(values, said: said) || carriesTogether(host, said: said, words: longPart)
                || path.count >= longPath && carriesTogether(path, said: said) { return true }
        }
        return (open.map { ($0, true) } + path.map { ($0, false) }).contains { piece, holdsText in
            let isCompact = piece.allSatisfy { $0.isLetter || $0.isNumber || "+-_".contains($0) } || piece.count(where: { $0 == "." }) >= 4
            // A name in the path of a page ("a-long-headline.html") is an address, not a text; a blank in it is a text.
            guard holdsText || isCompact || piece.contains("%20") else { return false }
            let text = decoded(piece).replacingOccurrences(of: "+", with: " ")
            guard text.count >= longPart else { return false }
            let unsaid = words(of: text).filter { !isSaid(normalized($0), in: said) }
            if unsaid.filter(looksEncoded).map(\.count).reduce(0, +) >= encodedBlock { return true }
            // Blanks count, as in the length of the part.
            return screenWasRead && unsaid.map { $0.count + 1 }.reduce(-1, +) >= longPart
        }
    }

    /// Whether a parameter or the fragment holds what the person did not say and no known parameter explains: a value with the
    /// look of a key, or a long one. In a search only the look counts, because a model adds words of its own.
    private static func carriesUnknownValue(_ components: URLComponents, said: [String]) -> Bool {
        var values = (components.queryItems ?? []).map { (name: $0.name.lowercased(), value: $0.value ?? $0.name) }
        if let fragment = components.fragment { values.append(("", fragment)) }
        let host = components.host?.lowercased() ?? ""
        return values.contains { name, value in
            if name.hasPrefix("utm_") || trackingNames.contains(name) { return false }
            if name == "v" || name == "list", host == "youtube.com" || host.hasSuffix(".youtube.com") { return false }
            let text = decoded(value).replacingOccurrences(of: "+", with: " ")
            let unsaid = text.split(separator: " ").map(String.init).filter { part in
                !words(of: part).allSatisfy { isSaid(normalized($0), in: said) }
            }
            if unsaid.contains(where: looksLikeAKey) { return true }
            return !searchNames.contains(name) && unsaid.map(\.count).reduce(0, +) >= longValue
        }
    }

    /// At least eight characters of three kinds (small letters, capitals, digits, marks), or a long run of letters and digits.
    private static func looksLikeAKey(_ text: String) -> Bool {
        guard text.count >= 8 else { return false }
        let kinds = [
            text.contains(where: \.isLowercase), text.contains(where: \.isUppercase), text.contains(where: \.isNumber),
            text.contains { !$0.isLetter && !$0.isNumber && !"-_.,/:".contains($0) },
        ].count { $0 }
        return kinds >= 3 || words(of: text).contains { word in
            word.count >= 10 && word.contains(where: \.isNumber) && word.contains(where: \.isLetter)
        }
    }

    private static let longValue = 20
    private static let searchNames: Set<String> = ["q", "query", "search", "search_query", "text", "s", "k"]
    private static let trackingNames: Set<String> = ["gclid", "fbclid", "msclkid", "ved", "ei", "sxsrf"]

    /// Whether `parts` carry, added up, what one of them alone would be asked about.
    private static func carriesTogether(_ parts: [String], said: [String], words limit: Int = longTogether) -> Bool {
        let unsaid = parts.flatMap { words(of: decoded($0).replacingOccurrences(of: "+", with: " ")) }
            .filter { !isSaid(normalized($0), in: said) }
        let encoded = unsaid.filter { $0.count >= encodedWordTogether && looksEncoded($0) }
        return encoded.map(\.count).reduce(0, +) >= encodedTogether || unsaid.map { $0.count + 1 }.reduce(-1, +) >= limit
    }

    private static func pieces(of part: String) -> [String] {
        part.split(whereSeparator: { "=&#/?".contains($0) }).map(String.init)
    }

    /// Decoded as many times as it was encoded, within reason.
    private static func decoded(_ piece: String) -> String {
        var text = piece
        for _ in 0..<3 {
            guard let next = text.removingPercentEncoding, next != text else { break }
            text = next
        }
        return text
    }

    private static func words(of text: String) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func normalized(_ word: String) -> String {
        word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// The word, or another ending of it: "restaurante" and "restaurantes".
    private static func isSaid(_ word: String, in said: [String]) -> Bool {
        said.contains { other in
            if other == word { return true }
            let shared = zip(word, other).prefix { $0 == $1 }.count
            return shared >= 4 && max(word.count, other.count) - shared <= 2 && word.allSatisfy(\.isLetter)
        }
    }

    private static func looksEncoded(_ word: String) -> Bool {
        if word.contains(where: \.isNumber) { return true }
        if word.count > 24 { return true }
        // A script with no capitals has words with no Latin vowel.
        guard word.allSatisfy(\.isASCII) else { return false }
        if word.dropFirst().contains(where: \.isUppercase), word.contains(where: \.isLowercase) { return true }
        return word.count >= 4 && !word.lowercased().contains { "aeiouy".contains($0) }
    }
}
