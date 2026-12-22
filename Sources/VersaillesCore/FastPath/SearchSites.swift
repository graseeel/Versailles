import Foundation

/// A site that a request can search by its spoken name: "pesquisa X no <site>", "entra no <site> e coloca X".
///
/// One row of a small data table (`SearchSites.standard`). No site has code of its own: to teach the app a
/// new site, add a row. The page that opens goes through the same safety checks as any other `open-url`.
public struct SearchSite: Sendable, Hashable {
    /// How the site's search page takes the text.
    public enum Page: Sendable, Hashable {
        /// `base?name=text`, with the text encoded as a query value.
        case queryItem(base: String, name: String)
        /// `base` followed by the words joined with hyphens: the address form of sites that put the search in
        /// the path.
        case pathSlug(base: String)
    }

    /// What people say for the site, as written: accents and case are ignored when matching, and a
    /// recognizer sometimes splits one name in two words, so those spellings are listed too.
    public var names: [String]
    /// The page "entra no <site>" opens.
    public var home: URL
    public var page: Page

    public init(names: [String], home: String, page: Page) {
        self.names = names
        // A table row is fixed text: a wrong address is a mistake of the table, caught by its tests.
        self.home = URL(string: home) ?? URL(fileURLWithPath: "/")
        self.page = page
    }

    /// The site's search page for `query`, or nil when the text leaves nothing to search.
    public func searchURL(for query: String) -> URL? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        switch page {
        case let .queryItem(base, name):
            guard var components = URLComponents(string: base) else { return nil }
            components.queryItem(name, text)
            return components.url
        case let .pathSlug(base):
            var allowed = CharacterSet.urlPathAllowed
            // The text can never leave its path segment, start a query or a fragment.
            allowed.remove(charactersIn: "/?#%")
            let slug = text.split(whereSeparator: \.isWhitespace).joined(separator: "-")
            guard let encoded = slug.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            return URL(string: base + encoded)
        }
    }
}

private extension URLComponents {
    mutating func queryItem(_ name: String, _ value: String) {
        queryItems = [URLQueryItem(name: name, value: value)]
        // `URLQueryItem` leaves "+" as it is, which a search page reads as a space.
        percentEncodedQuery = percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }
}

/// The sites the fast path searches by name, and how a request that names one is read.
public enum SearchSites {
    /// The table. Addresses are the sites' own search pages (checked by hand on 20/12/2026).
    public static let standard: [SearchSite] = [
        SearchSite(
            names: ["YouTube", "You Tube"], home: "https://www.youtube.com",
            page: .queryItem(base: "https://www.youtube.com/results", name: "search_query")
        ),
        SearchSite(
            names: ["Google"], home: "https://www.google.com",
            page: .queryItem(base: "https://www.google.com/search", name: "q")
        ),
        SearchSite(
            names: ["Wikipédia"], home: "https://pt.wikipedia.org",
            page: .queryItem(base: "https://pt.wikipedia.org/w/index.php", name: "search")
        ),
        SearchSite(
            names: ["Mercado Livre", "Mercadolivre"], home: "https://www.mercadolivre.com.br",
            page: .pathSlug(base: "https://lista.mercadolivre.com.br/")
        ),
        SearchSite(
            names: ["Amazon"], home: "https://www.amazon.com.br",
            page: .queryItem(base: "https://www.amazon.com.br/s", name: "k")
        ),
        SearchSite(
            names: ["GitHub", "Git Hub"], home: "https://github.com",
            page: .queryItem(base: "https://github.com/search", name: "q")
        ),
    ]
}

// MARK: - Reading a request

/// What a request that names a site comes to.
struct SiteRequest {
    /// The page to open: the site's home, or its search results.
    var action: Action
    /// What is left for the model, in the person's own words; nil when nothing is.
    var remainder: String?
}

extension SearchSites {
    static let enterVerbs: Set<String> = ["entra", "entre", "entrar", "vai", "va", "acessa", "acesse", "abre", "abra", "go", "open"]
    /// Words that may sit between "entra" and the site: "entra no", "vai para a", "go to the".
    static let enterArticles: Set<String> = ["no", "na", "o", "a", "em", "ao", "para", "pra", "to", "the", "on", "in"]
    /// Verbs that ask for something to be played or put: the search runs locally, the choice stays with the model.
    static let playVerbs: Set<String> = ["coloca", "coloque", "toca", "toque", "poe", "ponha", "bota", "bote", "play", "put"]
    /// Verbs that only ask for the search: nothing is left for the model.
    static let searchVerbs: Set<String> = [
        "pesquisa", "pesquise", "pesquisar", "procura", "procure", "procurar", "busca", "busque", "buscar",
        "search", "find", "google", "googla",
    ]
    /// Words before the site's name when it comes after the verb or the text: "no", "na", "pelo", "on".
    static let sitePrepositions: Set<String> = ["no", "na", "em", "pelo", "pela", "on", "in"]
    /// "pesquisa por X", "search for X": the word that introduces the text is not part of it.
    static let queryIntroducers: Set<String> = ["por", "for", "sobre", "about"]
    /// Words that mean another step follows: a request that has one is the model's.
    static let sequencers: Set<String> = ["depois", "then", "entao"]
    static let connectors: Set<String> = ["e", "and"]

    /// Every spoken name of every site, as normalized words, the longest first.
    private static let knownNames: [(site: SearchSite, words: [String])] = {
        standard.flatMap { site in
            site.names.map { (site, TextNormalizer.words(TextNormalizer.normalize($0))) }
        }
        .filter { !$0.words.isEmpty }
        .sorted { $0.words.count > $1.words.count }
    }()

    /// The site whose name is spoken at `index`, and how many words the name takes.
    private static func site(at index: Int, in words: [String]) -> (site: SearchSite, count: Int)? {
        for entry in knownNames where index + entry.words.count <= words.count {
            if Array(words[index..<(index + entry.words.count)]) == entry.words { return (entry.site, entry.words.count) }
        }
        return nil
    }

    /// Whether `words` (normalized) are exactly the spoken name of a site of the table.
    static func isKnownSite(words: [String]) -> Bool {
        site(at: 0, in: words)?.count == words.count
    }

    /// The site of the table whose spoken name is exactly `words` (normalized), or nil.
    static func site(named words: [String]) -> SearchSite? {
        guard let found = site(at: 0, in: words), found.count == words.count else { return nil }
        return found.site
    }

    /// The site request in a whole utterance: "entra no <site> e coloca X", "pesquisa X no <site>".
    static func request(words: [String], original: String?) -> SiteRequest? {
        guard !words.isEmpty else { return nil }
        return request(words: words, from: 0, alignment: OriginalAlignment(words: words, original: original))
    }

    /// The site request that the words from `start` on make up, or nil when they are anything else.
    ///
    /// - "entra no <site>": the home page. "… e pesquisa X": the search page, and nothing is left.
    /// - "… e coloca X" and "coloca X no <site>": the search page, and the "coloca X" clause stays with the
    ///   model, which chooses what to play from the page.
    /// - "pesquisa X no <site>" and "pesquisa no <site> X": the search page, and nothing is left.
    ///
    /// Any other thing said after the site, or a site that is not in the table, is the model's.
    static func request(words: [String], from start: Int, alignment: OriginalAlignment) -> SiteRequest? {
        let rest = Array(words[start...])
        guard let verb = rest.first, !rest.contains(where: sequencers.contains) else { return nil }

        func original(_ range: Range<Int>) -> String {
            let shifted = (range.lowerBound + start)..<(range.upperBound + start)
            let text = alignment.originalText(wordRange: shifted) ?? words[shifted].joined(separator: " ")
            return text.trimmingCharacters(in: CharacterSet(charactersIn: " ,;.!?").union(.whitespacesAndNewlines))
        }
        func search(_ site: SearchSite, _ spokenRange: Range<Int>, remainder: Range<Int>?) -> SiteRequest? {
            let queryRange = queryCore(spokenRange, in: rest)
            guard !queryRange.isEmpty, let page = site.searchURL(for: original(queryRange)) else { return nil }
            return SiteRequest(action: .openURL(page), remainder: remainder.map(original))
        }

        // "entra no <site>", then optionally "e coloca X" or "e pesquisa X".
        if enterVerbs.contains(verb) {
            var index = 1
            while index < min(rest.count, 3), enterArticles.contains(rest[index]) { index += 1 }
            // "entra no site da <site>", "go to the page of <site>".
            if index + 2 < rest.count, ["site", "website", "pagina"].contains(rest[index]),
               ["da", "do", "de", "of"].contains(rest[index + 1]) { index += 2 }
            guard let found = site(at: index, in: rest) else { return nil }
            index += found.count
            while index < rest.count, connectors.contains(rest[index]) { index += 1 }
            guard index < rest.count else { return SiteRequest(action: .openURL(found.site.home), remainder: nil) }
            let clauseStart = index
            let action = rest[index]
            guard playVerbs.contains(action) || searchVerbs.contains(action) else { return nil }
            index += 1
            if index < rest.count, queryIntroducers.contains(rest[index]) { index += 1 }
            return search(found.site, index..<rest.count,
                          remainder: playVerbs.contains(action) ? clauseStart..<rest.count : nil)
        }

        // "pesquisa X no <site>", "pesquisa no <site> X": the site sits behind a preposition, the text on one side.
        if searchVerbs.contains(verb), rest.count >= 3 {
            // A sequenced or compound request ("… e abre o primeiro") is the model's.
            if rest.dropFirst().contains(where: connectors.contains) { return nil }
            for index in 1..<rest.count where sitePrepositions.contains(rest[index]) {
                guard let found = site(at: index + 1, in: rest) else { continue }
                var lead = 1
                if lead < rest.count, queryIntroducers.contains(rest[lead]) { lead += 1 }
                var sides: [Range<Int>] = []
                if index > lead { sides.append(lead..<index) }
                let after = index + 1 + found.count
                if after < rest.count { sides.append(after..<rest.count) }
                // The text sits on one side of the site's name only.
                guard sides.count == 1, let side = sides.first else { return nil }
                return search(found.site, side, remainder: nil)
            }
            return nil
        }

        // "coloca X no <site>".
        if playVerbs.contains(verb), rest.count >= 4 {
            for entry in knownNames where rest.count > entry.words.count + 1 {
                let nameStart = rest.count - entry.words.count
                guard Array(rest[nameStart...]) == entry.words,
                      ["no", "na", "em", "on", "in"].contains(rest[nameStart - 1]) else { continue }
                return search(entry.site, 1..<(nameStart - 1), remainder: 0..<rest.count)
            }
        }
        return nil
    }
}

// MARK: - The words to search

extension SearchSites {
    /// Determiners that may open what is to be played ("a música …", "the song …").
    static let queryDeterminers: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "esse", "essa", "este", "esta", "aquele", "aquela", "the", "this", "that",
    ]
    /// Words that name the media rather than say which one ("a música Lua Clara", "o vídeo de …").
    static let queryMediaNouns: Set<String> = MediaCommands.mediaNouns.union(["clipe", "album", "playlist", "show"])
    /// Words between the media and its name ("a música chamada …", "the song called …").
    static let queryNaming: Set<String> = ["chamada", "chamado", "intitulada", "intitulado", "called", "named", "titled"]
    /// Words that only point at where the thing is ("… ali", "… que está ali", "… that is there"): never searched.
    static let queryPointers: Set<String> = ["ali", "aqui", "ai", "la", "there", "here"]
    /// The words of a clause that only says where the thing is ("que está ali", "que aparece aqui na tela").
    static let queryPointerClause: Set<String> = queryPointers.union([
        "que", "esta", "ta", "tem", "aparece", "apareceu", "fica", "na", "no", "nessa", "nesta", "tela", "pagina",
        "that", "is", "s", "on", "the", "screen", "page",
    ])
    /// Words that only soften the request at its end ("… agora", "… por favor", "… pra mim").
    static let querySofteners: [[String]] = [["agora"], ["now"], ["please"], ["por", "favor"], ["pra", "mim"], ["para", "mim"]]

    /// The part of `range` that names what to search, without what only describes or points at it.
    ///
    /// "a música Lua Clara que está ali" searches "Lua Clara": a leading determiner with a media noun ("a música",
    /// "the song", "o vídeo chamado"), and a trailing pointer ("ali", "que está ali", "here") are not the name. A
    /// determiner alone stays ("o Rappa"), and so does everything when nothing else would be left.
    static func queryCore(_ range: Range<Int>, in words: [String]) -> Range<Int> {
        var lower = range.lowerBound
        var upper = range.upperBound
        // The end first: "… que está ali agora".
        trimming: while upper - lower > 1 {
            // "que está ali", "que aparece aqui na tela", "that is there": a clause of pointer words only.
            if let start = (lower + 1..<upper).last(where: { ["que", "that"].contains(words[$0]) }),
               words[start..<upper].allSatisfy(queryPointerClause.contains),
               words[start..<upper].contains(where: { queryPointers.contains($0) || ["tela", "screen", "pagina", "page"].contains($0) }) {
                upper = start
                continue
            }
            if queryPointers.contains(words[upper - 1]) {
                upper -= 1
                continue
            }
            for softener in querySofteners where upper - lower > softener.count {
                if Array(words[(upper - softener.count)..<upper]) == softener {
                    upper -= softener.count
                    continue trimming
                }
            }
            break
        }
        // Then the start: "a música", "o vídeo chamado", "the song called".
        // Only after an article ("a música Lua Clara"): "vídeos de gato" or "música clássica" are the search.
        var start = lower
        if start < upper, queryDeterminers.contains(words[start]) {
            start += 1
            if start < upper, queryMediaNouns.contains(words[start]) {
                start += 1
                if start < upper, queryNaming.contains(words[start]) { start += 1 }
                if start < upper { lower = start }
            }
        }
        return lower..<upper
    }
}

// MARK: - A search with no site

extension SearchSites {
    /// Marks the one step of a search opened in the browser because the screen could not be read; the app shell
    /// shows "Pesquisei no navegador" on the pill for it.
    public static let browserSearchRationale = "versailles.browser-search"

    /// Words that point the search at the screen in front rather than at the web.
    static let screenReferences: Set<String> = [
        "pagina", "tela", "janela", "aqui", "site", "campo", "barra", "app", "aplicativo", "page", "screen", "window", "here",
    ]

    /// The page for a request that only asks to search the web and names no site ("pesquisa lançamento do
    /// Skydive da OpenAI"), or nil when the request is anything else. The search page is the table's own
    /// `Google` row, so no address is written twice.
    ///
    /// Clearly a search only: it starts with a search verb, has text to search, names no site of the table (those
    /// are `request(words:original:)`'s) and carries no second step ("… e abre o primeiro", "… depois …").
    static func webSearchPage(words: [String], original: String?) -> URL? {
        guard let verb = words.first, searchVerbs.contains(verb), words.count >= 2 else { return nil }
        let rest = Array(words.dropFirst())
        guard !rest.contains(where: sequencers.contains) else { return nil }
        let actions = enterVerbs.union(playVerbs).union(searchVerbs)
        for (index, word) in rest.enumerated() where connectors.contains(word) {
            if index + 1 < rest.count, actions.contains(rest[index + 1]) { return nil }
        }
        // A search aimed at what is on the screen ("procura voos na página", "pesquisa aqui") is the screen's, and
        // with the screen unreadable it is not a web search.
        guard !rest.contains(where: screenReferences.contains) else { return nil }
        // A site of the table spoken after a preposition ("… no youtube") is a site request, not this.
        for index in rest.indices where site(at: index, in: rest) != nil { return nil }
        var lead = 1
        if lead < words.count, queryIntroducers.contains(words[lead]) { lead += 1 }
        guard lead < words.count else { return nil }
        let alignment = OriginalAlignment(words: words, original: original)
        let text = (alignment.originalText(wordRange: lead..<words.count) ?? words[lead...].joined(separator: " "))
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,;.!?").union(.whitespacesAndNewlines))
        return standard.first { $0.names.contains("Google") }?.searchURL(for: text)
    }

    /// The same, for a whole utterance as the router receives it.
    public static func webSearchPage(forUtterance text: String) -> URL? {
        webSearchPage(words: TextNormalizer.words(TextNormalizer.normalize(text)), original: text)
    }
}
