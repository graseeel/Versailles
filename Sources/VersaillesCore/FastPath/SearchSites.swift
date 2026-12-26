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
    /// Its results are videos that play when pressed: where something named is played when no place is said.
    public var playsVideo: Bool
    /// The hosts its pages are on; "*.domain" is every name under it.
    public var hosts: [String]
    /// What its pages call themselves in a window title besides `names`, as Wikipedia's home page does.
    public var titles: [String]
    /// When not empty, only a search said to be of one of these is the site's, unless it was just opened by request.
    public var onlyFor: Set<String>
    /// When not empty, only the pages under these first parts of the path are the site: its host has other services too.
    public var paths: Set<String>
    /// A shop: a phone, an address and hours are said of what it sells, and orders, sellers and sizes are on its pages.
    public var sells: Bool
    /// It has a home for each country or language, and what is searched is searched in the one in front.
    public var hasManyHomes: Bool
    /// Whether the model is told its search page. Its fixed text has little room, and the grammar already searches by name.
    public var isTold: Bool

    public init(
        names: [String], home: String, page: Page, playsVideo: Bool = false,
        hosts: [String] = [], titles: [String] = [], onlyFor: Set<String> = [],
        paths: Set<String> = [], sells: Bool = false, hasManyHomes: Bool = false, isTold: Bool = true
    ) {
        self.names = names
        (self.hosts, self.titles, self.onlyFor) = (hosts, titles, onlyFor)
        (self.paths, self.sells, self.hasManyHomes) = (paths, sells, hasManyHomes)
        // A table row is fixed text: a wrong address is a mistake of the table, caught by its tests.
        self.home = URL(string: home) ?? URL(fileURLWithPath: "/")
        self.page = page
        self.playsVideo = playsVideo
        self.isTold = isTold
    }

    /// Whether `address` is a page of the site.
    public func isAt(_ address: URL) -> Bool {
        isOnItsHost(address) && (paths.isEmpty || paths.contains(address.path().split(separator: "/").first.map(String.init) ?? ""))
    }

    /// Whether `address` is on a host of the site, in it or in another service there.
    func isOnItsHost(_ address: URL) -> Bool {
        guard let host = address.host()?.lowercased() else { return false }
        return hosts.contains { $0.hasPrefix("*.") ? host.hasSuffix($0.dropFirst()) : host == $0 }
    }

    /// The search page for `query` on the home of the site that `address` is at: the shop of another country, the encyclopedia
    /// in another language.
    public func searchURL(for query: String, from address: URL?) -> URL? {
        guard let page = searchURL(for: query) else { return nil }
        guard hasManyHomes, let address, isAt(address), let host = address.host()?.lowercased(),
              var parts = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return page }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        // The door to all of them ("wikipedia.org") is none of them.
        guard !hosts.contains("*." + bare) else { return page }
        parts.host = hosts.contains("www." + bare) ? "www." + bare : host
        return parts.url ?? page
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
    /// The countries where the shop has a home of its own, by the end of its address.
    private static let amazonHomes = [
        "com.br", "com", "com.mx", "ca", "co.uk", "ie", "de", "fr", "es", "it", "nl", "com.be", "se", "pl", "com.tr", "ae", "sa", "eg", "in",
        "co.jp", "sg", "com.au", "co.za",
    ]

    #if os(Windows) || os(Linux)
    public static let standard = table + [
        SearchSite(
            names: ["YouTube Music", "You Tube Music", "YT Music"], home: "https://music.youtube.com",
            page: .queryItem(base: "https://music.youtube.com/search", name: "q"), hosts: ["music.youtube.com"], isTold: false
        ),
    ]
    #else
    public static let standard = table
    #endif

    /// The table. Addresses are the sites' own search pages (checked by hand on 20/12/2026).
    private static let table: [SearchSite] = [
        SearchSite(
            names: ["YouTube", "You Tube"], home: "https://www.youtube.com",
            page: .queryItem(base: "https://www.youtube.com/results", name: "search_query"), playsVideo: true,
            hosts: ["youtube.com", "www.youtube.com", "m.youtube.com"]
        ),
        SearchSite(
            names: ["Google"], home: "https://www.google.com",
            page: .queryItem(base: "https://www.google.com/search", name: "q"),
            hosts: ["google.com", "www.google.com", "google.com.br", "www.google.com.br"], paths: ["", "webhp", "search"]
        ),
        SearchSite(
            names: ["Wikipédia"], home: "https://pt.wikipedia.org",
            page: .queryItem(base: "https://pt.wikipedia.org/w/index.php", name: "search"),
            hosts: ["wikipedia.org", "*.wikipedia.org"],
            titles: ["Wikipédia, a enciclopédia livre", "Wikipedia, the free encyclopedia"], hasManyHomes: true
        ),
        SearchSite(
            names: ["Mercado Livre", "Mercadolivre"], home: "https://www.mercadolivre.com.br",
            page: .pathSlug(base: "https://lista.mercadolivre.com.br/"),
            hosts: ["mercadolivre.com.br", "*.mercadolivre.com.br"], sells: true
        ),
        SearchSite(
            names: ["Amazon"], home: "https://www.amazon.com.br",
            page: .queryItem(base: "https://www.amazon.com.br/s", name: "k"),
            hosts: amazonHomes.flatMap { ["amazon." + $0, "www.amazon." + $0] }, titles: ["Amazon.com. Spend less. Smile more."],
            sells: true, hasManyHomes: true
        ),
        SearchSite(
            names: ["GitHub", "Git Hub"], home: "https://github.com",
            page: .queryItem(base: "https://github.com/search", name: "q"),
            hosts: ["github.com", "www.github.com", "gist.github.com"],
            onlyFor: ["repositorio", "repositorios", "repo", "repos", "repository", "repositories", "codigo fonte", "source code",
                      "pull request", "pull requests"]
        ),
    ]
}

extension SearchSites {
    /// Services that are pages, by names that sound like an app of the Mac or hold its name ("Gmail" and Mail, "Google Fotos"
    /// and Fotos): the page opens, unless an app of that whole name is installed.
    private static let services: [(names: [String], home: String)] = [
        (["gmail", "g mail"], "https://mail.google.com"),
        (["google maps", "google mapas"], "https://maps.google.com"),
        (["google fotos", "google photos"], "https://photos.google.com"),
        (["google agenda", "google calendar", "google calendario"], "https://calendar.google.com"),
    ]

    static func service(named words: [String]) -> URL? {
        let name = words.joined(separator: " ")
        return services.first { $0.names.contains(name) }.flatMap { URL(string: $0.home) }
    }

    /// "Pesquisa receita de pão de queijo", "pesquisa a receita de…": the order and what to look for. Not the noun: "pesquisa
    /// de satisfação", "pesquisa eleitoral saiu hoje", "a pesquisa mostrou…". A verb said of it tells about it.
    static func isASearchOrder(_ text: String) -> Bool {
        let words = CalledByName.words(text)
        guard let verb = words.first, ["pesquisa", "pesquise", "pesquisar"].contains(verb), words.count > 1, !text.contains("?"),
              !isAStudy(text), !nonQueryStarts.contains(words[1]), !judged.contains(words[1]) else { return false }
        // "Pesquisa como se faz pão": the question is what to look for.
        if ["como", "quem", "qual", "quais", "quando", "onde", "quanto", "quantos", "quantas", "por"].contains(words[1]) { return true }
        return !words.dropFirst().contains { CalledByName.isPast($0) || saidOfAStudy.contains($0) } && !text.lowercased().contains(" é ")
    }
    private static let judged: Set<String> = ["nova", "boa", "ruim", "boba", "seria", "falsa", "longa", "dificil", "legal", "interessante", "nenhuma", "e", "que"]
    private static let saidOfAStudy: Set<String> = [
        "mostra", "aponta", "indica", "revela", "diz", "sugere", "conclui", "sai", "saem", "vai", "vao", "tem", "sao", "esta", "estao", "fica", "faz",
        "da", "leva", "demora", "ajuda", "precisa", "pode", "deve", "serve", "comeca", "termina", "gente", "ele", "ela", "eles", "elas", "eu", "voce",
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
        // After "entra no <site> e pesquisa X", a second order ("… e clica no primeiro") ends what is searched: it is
        // left over, as written. A request that names the site later stays whole when it has more to do.
        let breaks = Set(alignment.clauseStarts().compactMap { $0 > start ? $0 - start : nil })
        guard enterVerbs.contains(words[start]),
              let order = NextOrder.start(in: Array(words[start...]), breaks: breaks) else {
            return clause(words: words, from: start, alignment: alignment)?.request
        }
        guard let head = clause(words: Array(words[..<(start + order.joiner)]), from: start, alignment: alignment),
              let remainder = alignment.originalText(
                wordRange: (head.remainderStart ?? start + order.verb)..<words.count) else { return nil }
        var found = head.request
        found.remainder = remainder.trimmingCharacters(in: CharacterSet(charactersIn: " ,;.!?").union(.whitespacesAndNewlines))
        return found
    }

    /// One order about a site; `remainderStart` is where what it leaves to the model begins.
    private static func clause(
        words: [String], from start: Int, alignment: OriginalAlignment
    ) -> (request: SiteRequest, remainderStart: Int?)? {
        let rest = Array(words[start...])
        guard let verb = rest.first, !rest.contains(where: sequencers.contains) else { return nil }

        func original(_ range: Range<Int>) -> String {
            let shifted = (range.lowerBound + start)..<(range.upperBound + start)
            let text = alignment.originalText(wordRange: shifted) ?? words[shifted].joined(separator: " ")
            return text.trimmingCharacters(in: CharacterSet(charactersIn: " ,;.!?").union(.whitespacesAndNewlines))
        }
        func search(
            _ site: SearchSite, _ spokenRange: Range<Int>, remainder: Range<Int>?
        ) -> (request: SiteRequest, remainderStart: Int?)? {
            let queryRange = queryCore(spokenRange, in: rest)
            guard !queryRange.isEmpty, let page = site.searchURL(for: withoutTheArticle(original(queryRange), asked: rest)) else { return nil }
            return (SiteRequest(action: .openURL(page), remainder: remainder.map(original)),
                    remainder.map { $0.lowerBound + start })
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
            guard index < rest.count else { return (SiteRequest(action: .openURL(found.site.home), remainder: nil), nil) }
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

// MARK: - Said to nobody else

extension SearchSites {
    private static let searchLeadIns: Set<String> = [
        "pode", "poderia", "consegue", "voce", "vc", "por", "favor", "me", "can", "could", "you", "please", "e", "agora", "entao", "ai",
        "ok", "and", "then", "now",
    ]
    private static let asking: Set<String> = ["pode", "poderia", "consegue", "can", "could"]
    /// Verbs of looking for information, which nobody does with their hands.
    private static let lookUpVerbs: Set<String> = ["pesquisa", "pesquise", "pesquisar", "googla"]
    private static let web: Set<String> = ["internet", "web"]
    /// Shops said by name that have no row in the table: the model searches them.
    private static let shops: [[String]] = [
        ["casas", "bahia"], ["lojas", "americanas"], ["americanas"], ["olx"], ["shopee"], ["magalu"], ["magazine", "luiza"], ["ebay"], ["etsy"],
    ]
    /// "Pesquisa eleitoral", "pesquisa feita na USP", "pesquisa mostra queda no Brasil": the study, not the order. A closed
    /// class: many things to look for end like an adjective ("pousada", "tutorial", "personal trainer").
    static func isAStudy(_ text: String) -> Bool {
        let tokens = LiveSpeechTokens(text).tokens, words = tokens.map(\.word)
        // A name is no adjective: "pesquisa Toyota Prateada".
        return words.count > 1 && words[0] == "pesquisa" && studied.contains(words[1]) && text[tokens[1].range].first?.isUppercase != true
    }
    private static let studied: Set<String> = [
        "feita", "realizada", "divulgada", "publicada", "encomendada", "conduzida", "apresentada", "coordenada", "financiada", "patrocinada",
        "registrada", "baseada", "citada", "aplicada", "aprofundada", "detalhada", "concluida", "dirigida", "desenvolvida", "produzida",
        "eleitoral", "cientifica", "academica", "clinica", "medica", "historica", "politica", "economica", "estatistica", "nacional",
        "internacional", "regional", "mundial", "federal", "anual", "mensal", "semanal", "global", "recente", "interna", "externa", "inedita",
        "qualitativa", "quantitativa", "experimental", "ambiental", "social",
        "mostra", "mostrou", "aponta", "apontou", "indica", "indicou", "revela", "revelou", "diz", "sugere", "conclui", "concluiu",
    ]
    static let days: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
    ]

    /// Whether `text` says to search for something and where: "pesquisa receita de pão no Google", "look up flights on Kayak".
    /// The place is a site of the table, the internet, or, with a verb that only looks things up, any name written as one.
    /// "Procura a chave na gaveta" has none.
    static func searchesSomewhere(_ text: String) -> Bool {
        let places = sitePrepositions.union(["nos", "nas"])
        let said = LiveSpeechTokens(text).tokens, tokens = Array(said.drop { searchLeadIns.contains($0.word) })
        // "Pode pesquisar … no Google?" asks for it; "você procura emprego na Amazon?" asks somebody.
        guard !text.contains("?") || said.dropLast(tokens.count).contains(where: { asking.contains($0.word) }) else { return false }
        let words = tokens.map(\.word)
        guard let verb = words.first, words.count > 3 else { return false }
        let looksUp = verb == "look" && ["up", "for"].contains(words[1])
        guard looksUp || searchVerbs.contains(verb) && verb != "google" else { return false }
        // "search Google for bread recipes"
        if verb == "search", let found = site(at: 1, in: words), words.count > found.count + 2, words[found.count + 1] == "for" { return true }
        let start = looksUp || queryIntroducers.contains(words[1]) ? 2 : 1
        let onlyLooksUp = lookUpVerbs.contains(verb) || (["look", "search"].contains(verb) && start == 2)
        // "Busca o fogão nas Casas Bahia", "busca as crianças no Magazine Luiza": somebody goes there.
        let picksUp = ["busca", "busque", "buscar"].contains(verb) && ["o", "a", "os", "as"].contains(words[1])
        for index in words.indices where index >= start && places.contains(words[index]) && index + 1 < words.count {
            var name = index + 1
            if ["the", "a", "o"].contains(words[name]), name + 1 < words.count { name += 1 }
            var end: Int
            if let found = site(at: name, in: words) {
                end = name + found.count
                // "no Google Shopping", "on Google Maps".
                while index > start, end < words.count, end < name + 3, text[tokens[end].range].first?.isUppercase == true { end += 1 }
            } else if web.contains(words[name]) {
                end = name + 1
            } else if let shop = shops.first(where: { words[name...].starts(with: $0) }), !picksUp {
                end = name + shop.count
            } else if onlyLooksUp, index > start, !isAStudy(text), words[index] != "in", words.count - name <= 3, !days.contains(words[name]),
                      tokens[name...].allSatisfy({ text[$0.range].contains(where: \.isUppercase) }) {
                end = words.count
            } else {
                continue
            }
            // What is searched stands on one side of the place only.
            let after = Array(words[end...])
            if index > start ? after.isEmpty || querySofteners.contains(after) : !after.isEmpty { return true }
        }
        return false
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
    /// Marks the one step of a search opened in the browser; the app shell shows "Pesquisei no navegador" on the pill.
    public static let browserSearchRationale = "versailles.browser-search"

    /// The page for a request that only asks to search the web and names no site ("pesquisa lançamento do
    /// Skydive da OpenAI"), or nil when the request is anything else. The search page is the table's own
    /// `Google` row, so no address is written twice.
    public static func webSearchPage(forUtterance text: String) -> URL? {
        let words = TextNormalizer.words(TextNormalizer.normalize(text))
        return webSearchQuery(words: words, original: text).flatMap { webSearchPage(for: withoutTheArticle($0, asked: words)) }
    }

    /// The web search page for these words.
    public static func webSearchPage(for query: String) -> URL? {
        standard.first { $0.names.contains("Google") }?.searchURL(for: query)
    }

    /// The site of the table whose page has this window title: its name is the first or one of the last parts ("Jazz -
    /// YouTube", "(3) YouTube - Navegador"). A page that only writes about the site is another page.
    public static func site(ofPageTitled title: String?) -> SearchSite? {
        guard let title else { return nil }
        var parts = [title]
        for separator in [" - ", " – ", " — ", " | ", " · ", ": "] { parts = parts.flatMap { $0.components(separatedBy: separator) } }
        let named = parts.map { Array(TextNormalizer.words(TextNormalizer.normalize($0)).drop { $0.allSatisfy(\.isNumber) }) }
        for part in [named.first].compactMap({ $0 }) + named.suffix(2) {
            if let own = standard.first(where: { $0.titles.contains { TextNormalizer.words(TextNormalizer.normalize($0)) == part } }) { return own }
            guard let found = site(at: 0, in: part) else { continue }
            // "Amazon.com.br", "Mercado Livre Brasil": the rest of the address, or the country.
            if part.dropFirst(found.count).allSatisfy(["com", "br", "org", "brasil", "brazil"].contains) { return found.site }
        }
        return nil
    }

    /// The site of the table whose page is in front of a browser: by the address its bar shows, else by the title.
    public static func site(inFrontOf screen: AccessibilitySnapshot) -> SearchSite? {
        guard KnownApplications.isBrowser(screen.app.bundleID) else { return nil }
        if let address = PageName.address(on: screen), address.host() != nil { return standard.first { $0.isAt(address) } }
        return site(ofPageTitled: screen.windowTitle.map { PageName.pageTitle(of: $0, in: screen.app) ?? $0 })
    }

    /// Whether the site in front takes a search that names no place: not when the person says the web or Google, nor what is
    /// plainly no site's. One that is only for some things needs them said, or to have just been opened by request.
    public static func takes(_ site: SearchSite, query: String, utterance: String, justOpened: Bool = false) -> Bool {
        // Google is the web.
        guard !site.names.contains("Google") else { return true }
        let said = TextNormalizer.words(TextNormalizer.normalize(utterance))
        guard !saysElsewhere(said) else { return false }
        // What is said to be its own is, whatever it is about: "a weather API repository".
        let isItsOwn = said.indices.contains { index in
            site.onlyFor.contains(said[index]) || index + 1 < said.count && site.onlyFor.contains(said[index] + " " + said[index + 1])
        }
        return isItsOwn || (site.onlyFor.isEmpty || justOpened) && !isOfTheWeb(query, inAShop: site.sells)
    }

    /// The search page for these words on the site in front: where it is open, in its own country or language.
    public static func searchPage(of site: SearchSite, for query: String, on screen: AccessibilitySnapshot) -> URL? {
        site.searchURL(for: query, from: PageName.address(on: screen))
    }

    /// Whether the page in front is another service on the host of a site of the table, as maps beside a search: it has a search of
    /// its own, which is not the site's.
    public static func isBesideASite(_ screen: AccessibilitySnapshot) -> Bool {
        guard KnownApplications.isBrowser(screen.app.bundleID), let address = PageName.address(on: screen) else { return false }
        return standard.contains { $0.isOnItsHost(address) } && !standard.contains { $0.isAt(address) }
    }

    /// "Na internet", "no Google", "googla …", "search the web for …".
    private static func saysElsewhere(_ words: [String]) -> Bool {
        let places: [[String]] = [
            ["na", "internet"], ["na", "web"], ["no", "navegador"], ["on", "the", "web"], ["on", "the", "internet"], ["in", "the", "browser"],
            ["no", "google"], ["pelo", "google"], ["on", "google"],
        ]
        // "Search Google Pixel case" is of the phone.
        let openings: [[String]] = [["google"], ["search", "google", "for"], ["search", "the", "web"], ["search", "the", "internet"]]
        return words.contains("googla") || openings.contains(where: words.starts(with:)) || places.contains { holds(words, $0) }
    }

    /// Whether what is searched is nowhere in one site: the weather, the way to a place, what is near, or the phone, the address and
    /// the hours of a place. The search has to open with it, or to close with it said of what comes before: "capa de telefone" and
    /// "weather station" are things, and "Where Is My Mind" is a title. `inAShop`: there a phone and an address are of what it sells.
    public static func isOfTheWeb(_ query: String, inAShop: Bool = false) -> Bool {
        let spelled = LiveSpeechTokens(query)
        let words = spelled.words
        func isName(_ index: Int) -> Bool { words.indices.contains(index) && query[spelled.tokens[index].range.lowerBound].isUppercase }
        func isATitle(_ said: Range<Int>) -> Bool { isName(said.lowerBound) && isName(said.upperBound - 1) }
        func ends(of phrases: [[String]], at index: Int) -> [Int] {
            phrases.filter { words[index...].starts(with: $0) }.map { index + $0.count }
        }
        func opens(_ phrases: [[String]], if fits: (Range<Int>) -> Bool = { _ in true }) -> Bool {
            words.indices.prefix { $0 == 0 || leadIns.contains(words[$0 - 1]) || words[$0 - 1].allSatisfy(\.isNumber) }.contains { index in
                ends(of: phrases, at: index).contains { fits(index..<$0) }
            }
        }
        func closes(_ phrases: [[String]], if fits: (Range<Int>) -> Bool = { _ in true }) -> Bool {
            words.indices.dropFirst().contains { index in
                !joining.contains(words[index - 1]) && ends(of: phrases, at: index).contains { end in
                    (end == words.count || saidOfIt.contains(words[end])) && fits(index..<end)
                }
            }
        }

        // "Weather in Porto", "weather Porto", "Porto weather": not "weather station", nor the band "Weather Report".
        if opens(weather) || opens([["weather"], ["forecast"]], if: { said in
            let next = said.upperBound
            return next == words.count || !isATitle(said.lowerBound..<(next + 1)) && (afterWeather.contains(words[next]) || isName(next))
        }) || closes([["weather"], ["forecast"], ["weather", "forecast"]], if: { (0..<$0.lowerBound).contains(where: isName) }) { return true }
        // "Where is my mind", "how to get to 100 subscribers", "how to get to sleep": no place.
        if opens(ways, if: { said in
            guard said.upperBound < words.count, !isATitle(said) else { return false }
            return !noPlaces.contains(words[said.upperBound]) && !words[said.upperBound].allSatisfy(\.isNumber)
        }) { return true }
        if opens([["nearby"]]) || closes(near, if: { !isATitle($0) }) { return true }
        // "A farmácia mais próxima" is nearest to them; "o planeta mais próximo do Sol" is not.
        if words.dropLast().last == "mais", ["proximo", "proxima", "proximos", "proximas"].contains(words.last ?? "") { return true }
        if ["nearest", "closest"].contains(words.first { $0 != "the" } ?? ""), !words.contains("to") { return true }
        guard !inAShop else { return false }
        return opens(ofAPlace)
            || opens([["phone", "number"], ["opening", "hours"]], if: { $0.upperBound == words.count || ["of", "for", "at"].contains(words[$0.upperBound]) })
            || closes([["endereco"], ["horario", "de", "funcionamento"], ["phone", "number"], ["opening", "hours"]])
    }

    /// "Como chegar no End no Minecraft", "where is the End in Minecraft": the way may be inside something else, and then a site of videos
    /// has it.
    public static func isAWayInsideSomething(_ query: String) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(query))
        guard let way = ways.first(where: { words.starts(with: $0) }) else { return false }
        let places = words.indices.dropFirst(way.count).filter {
            ["em", "no", "na", "nos", "nas", "ao", "in", "on"].contains(words[$0]) && $0 + 1 < words.count && !times.contains(words[$0 + 1])
        }
        return places.count > (way.last == "chegar" ? 1 : 0)
    }

    private static func phrases(_ texts: [String]) -> [[String]] { texts.map { $0.split(separator: " ").map(String.init) } }
    /// What may come before: "qual o telefone da farmácia", "what is the weather in Porto", "10 day forecast".
    private static let leadIns: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "qual", "quais", "e", "se", "como", "esta", "ta", "vai", "ser", "sobre",
        "the", "what", "s", "is", "are", "how", "day", "days",
    ]
    /// After these the phrase is said of the thing before them: "quadro com horário de funcionamento".
    private static let joining: Set<String> = ["de", "do", "da", "dos", "das", "com", "sem", "para", "pra", "por", "e", "of", "for", "with", "and"]
    /// What may still come after a phrase that closes a search: "perto de mim aberta agora", "near me that delivers".
    private static let saidOfIt: Set<String> = days.union([
        "aberto", "aberta", "abertos", "abertas", "24", "agora", "hoje", "amanha", "que", "com",
        "open", "now", "today", "tonight", "tomorrow", "this", "next", "that", "with",
    ])
    private static let weather = phrases([
        "previsao do tempo", "previsao de chuva", "vai chover", "tempo hoje", "tempo amanha", "clima hoje", "clima amanha", "clima em",
        "clima de hoje", "clima de amanha", "weather forecast",
    ])
    private static let afterWeather = saidOfIt.union(["in", "for", "at", "on", "is", "like", "near", "report", "will"])
    private static let ways = phrases(["como chegar", "rota para", "rota pra", "onde fica", "directions to", "where is", "how to get to"])
    private static let noPlaces: Set<String> = [
        "my", "your", "his", "her", "our", "their", "he", "she", "it", "everybody", "everyone", "sleep", "know", "level", "rank", "nivel",
    ]
    private static let near = phrases([
        "perto de mim", "perto daqui", "perto de casa", "perto do trabalho", "aqui perto", "por perto", "proximo de mim", "proxima de mim",
        "near me", "nearby", "near here", "close to me",
    ])
    private static let ofAPlace = phrases([
        "endereco de", "endereco do", "endereco da", "telefone do", "telefone da", "horario de funcionamento", "que horas abre", "que horas fecha",
        "address of",
    ])

    private static func holds(_ words: [String], _ phrase: [String]) -> Bool {
        words.indices.contains { words[$0...].starts(with: phrase) }
    }

    /// What is typed in the site. In one that takes only what is said to be its own, the words that say so are no part of
    /// what is looked for: "o repositório do X" and "the X repository" look for X.
    public static func siteQuery(_ query: String, on site: SearchSite) -> String {
        guard !site.onlyFor.isEmpty else { return query }
        var tokens = query.split(whereSeparator: \.isWhitespace).map(String.init)
        func word(_ index: Int) -> String { tokens.indices.contains(index) ? TextNormalizer.normalize(tokens[index]) : "" }
        /// How many tokens at `index` say it is a repository, or the source of something: "código-fonte" is one, "source code" two.
        func ofIts(_ index: Int) -> Int {
            if ["repositorio", "repo", "repository", "codigo fonte"].contains(word(index)) { return 1 }
            return ["codigo fonte", "source code"].contains(word(index) + " " + word(index + 1)) ? 2 : 0
        }
        let naming: Set<String> = ["chamado", "chamada", "called", "named"], of: Set<String> = ["do", "da", "dos", "das", "of", "for"]
        let lead = queryDeterminers.contains(word(0)) ? 1 : 0
        var end = lead + ofIts(lead)
        if end == lead, ["projeto", "codigo", "project", "code"].contains(word(lead)) {
            // Loose, it may be part of what is looked for: "projeto de lei", "código de conduta", "project management".
            let next = word(lead + 1)
            let isSaidOfIt = naming.contains(next) || lead > 0 && (of.contains(next) || next == "de" && ["um", "uma"].contains(word(lead + 2))
                || ["projeto", "codigo"].contains(word(lead)) && next != "de")
            if isSaidOfIt { end += 1 }
        }
        if end > lead {
            while of.contains(word(end)) || word(end) == "de" || naming.contains(word(end)) { end += 1 }
            if end < tokens.count { tokens.removeFirst(end) }
        }
        // "The X repository", "X source code"; not "open source code".
        if let count = [1, 2].first(where: { tokens.count > $0 && ofIts(tokens.count - $0) == $0 }), word(tokens.count - count - 1) != "open" {
            tokens.removeLast(count)
            if tokens.count > 1, queryDeterminers.contains(word(0)) { tokens.removeFirst() }
        }
        return tokens.joined(separator: " ")
    }

    /// "Na internet", "on the web": the person said where to search.
    public static func saysTheWeb(_ utterance: String) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(utterance))
        return theWeb.contains { phrase in words.indices.contains { words[$0...].starts(with: phrase) } }
    }

    /// Whether the browser's window is a search engine's: its home page or a page of its results, by the title.
    public static func isSearchEnginePage(title: String?, in app: AppRef) -> Bool {
        guard let title else { return false }
        var parts = [PageName.pageTitle(of: title, in: app) ?? title]
        for separator in PageName.marks { parts = parts.flatMap { $0.components(separatedBy: separator) } }
        let named = parts.map { TextNormalizer.words(TextNormalizer.normalize($0)) }.filter { !$0.isEmpty }
        return (named.suffix(2) + named.prefix(1)).contains { part in
            searchEngines.contains(part) || part.suffix(2) == ["at", "duckduckgo"]
        }
    }
    /// What the engines call themselves in a window title.
    private static let searchEngines: Set<[String]> = [
        ["google"], ["pesquisa", "google"], ["google", "search"], ["pesquisa", "do", "google"], ["busca", "google"], ["bing"],
        ["microsoft", "bing"], ["duckduckgo"], ["brave", "search"], ["yahoo", "search"], ["yahoo", "search", "results"], ["ecosia"],
        ["startpage"], ["startpage", "search", "results"], ["kagi"], ["kagi", "search"],
    ]

    /// What to search on the web, in the person's own words; nil unless the request is clearly that and nothing more.
    ///
    /// "Pesquisa", "search for" and "look up" ask for it by themselves. "Procura", "busca" and "find" are also said of
    /// things on the screen, so an article or the name of a kind of thing after them leaves the request to the model
    /// ("procura o contrato"). For any verb it does too when the words point at a place here ("nesta página", "na
    /// pasta", "nas minhas mensagens"), name a site of the table (`request(words:original:)` reads those) or ask for a second step.
    ///
    /// `onSite`: a site of the table is in front, so "procura um fone" and "busca a Marina" may be the site's.
    static func webSearchQuery(words: [String], original: String?, onSite: Bool = false) -> String? {
        guard let verb = words.first else { return nil }
        let looksUp = verb == "look" && words.dropFirst().first == "up"
        guard searchVerbs.contains(verb) || looksUp else { return nil }
        var isClear = !lookingVerbs.contains(verb)
        var lower = looksUp ? 2 : 1
        var upper = words.count

        func skip(_ phrases: [[String]]) -> Bool {
            guard let phrase = phrases.first(where: { words[lower..<upper].starts(with: $0) }) else { return false }
            lower += phrase.count
            return true
        }
        func trim(_ phrases: [[String]]) -> Bool {
            guard let phrase = phrases.first(where: { upper - lower > $0.count && Array(words[lower..<upper].suffix($0.count)) == $0 }) else {
                return false
            }
            upper -= phrase.count
            return true
        }
        while skip(forMe) {}
        if skip(theWeb) { isClear = true }
        if skip(queryIntroducers.map { [$0] }) { isClear = true }
        while true {
            if trim(theWeb) { isClear = true } else if !trim(querySofteners + forMe) { break }
        }
        let rest = Array(words[lower..<upper])
        guard let first = rest.first, !nonQueryStarts.contains(first), !rest.contains(where: sequencers.contains),
              !pointsAtTheScreen(rest), !rest.contains("aqui"), !rest.contains("here") else { return nil }
        let spelled = OriginalAlignment(words: words, original: original)
        if isOfOneInFront(rest, after: verb, isClear: isClear, spelled: { spelled.originalText(wordRange: (lower + $0)..<(lower + $0 + 1)) }) { return nil }
        if articles.contains(first), !isClear || rest.dropFirst().first.map(placeNouns.contains) == true {
            // On a site: "um fone", or a name written as one. Never a place or a thing of the screen.
            let isAny = ["um", "uma", "uns", "umas"].contains(first) || verb == "find" && ["a", "an"].contains(first)
            let named = spelled.originalText(wordRange: (lower + 1)..<min(lower + 2, upper))
            guard onSite, rest.count > 1, !placeNouns.contains(rest[1]),
                  isAny || named?.first?.isUppercase == true || ["repositorio", "repo", "projeto", "repository", "project"].contains(rest[1])
                    || ["codigo fonte", "source code"].contains(rest.dropFirst().prefix(2).joined(separator: " ")),
                  !rest.contains(where: { thingNouns.contains($0) }), !["la", "ali", "there"].contains(rest[rest.count - 1]) else { return nil }
        }
        if !isClear, joiningEmail(rest).prefix(2).contains(where: { placeNouns.contains($0) || thingNouns.contains($0) }) { return nil }
        for index in rest.indices.dropFirst() where sitePrepositions.contains(rest[index - 1]) && site(at: index, in: rest) != nil {
            return nil
        }
        // "… no Finder o contrato": where to search is said first. "… o nome dele": of someone the words do not name.
        if sitePrepositions.contains(first) || rest.last.map(pointersBack.contains) == true { return nil }
        // A second step: "… e abre o primeiro", "… e me diz o preço".
        for (index, word) in rest.enumerated() where connectors.contains(word) && index + 1 < rest.count {
            // "como abrir e fechar arquivo": two infinitives side by side are one thing searched, not a second order.
            if index > 0, isInfinitive(rest[index - 1]), isInfinitive(rest[index + 1]) { continue }
            if secondSteps.contains(rest[index + 1]) || ["me", "ai"].contains(rest[index + 1]) { return nil }
        }
        // "…, abre o primeiro", "…. Não, …".
        let tokens = (original ?? "").split(whereSeparator: \.isWhitespace)
        for (token, next) in zip(tokens, tokens.dropFirst()) where token.last.map(",;.!?".contains) == true {
            guard let word = TextNormalizer.words(TextNormalizer.normalize(String(next))).first else { continue }
            let isStillTheOpening = TextNormalizer.words(TextNormalizer.normalize(String(next))).first == verb
            if !isStillTheOpening, secondSteps.contains(word) || takeBacks.contains(word) { return nil }
        }
        let text = spelled.originalText(wordRange: lower..<upper) ?? rest.joined(separator: " ")
        let query = text.trimmingCharacters(in: CharacterSet(charactersIn: " ,;.!?").union(.whitespacesAndNewlines))
        return query.isEmpty ? nil : query
    }

    /// Whether what comes after the verb of a search is of one of the things in front, which only the screen has: nothing to type, there or on
    /// the web. `isClear`: the words ask for a search by themselves ("pesquisa", "procura por"). `spelled`: a word as it was written.
    package static func isOfOneInFront(_ rest: [String], after verb: String, isClear: Bool, spelled: (Int) -> String?) -> Bool {
        let isClear = isClear || !lookingVerbs.contains(verb)
        return saysOnlyWhichOne(rest, inEnglish: ["find", "search", "look"].contains(verb), mayGoOn: !isClear, spelled: spelled)
            || !isClear && pointsAtOneInFront(rest)
    }

    /// Whether the words say which one and not one of what: "um mais barato", "algo igual a esse", "a red one", "one that fits". A name is a
    /// thing, whatever it means: "um Galaxy". `mayGoOn`: more may come after it, "um azul com desconto".
    private static func saysOnlyWhichOne(_ rest: [String], inEnglish: Bool, mayGoOn: Bool, spelled: (Int) -> String?) -> Bool {
        func isName(_ index: Int) -> Bool { spelled(index)?.first?.isUppercase == true }
        // "One" is a number once normalized.
        func isTheOne(_ index: Int) -> Bool { rest[index] == "ones" || rest[index] == "1" && spelled(index) == "one" }
        func isAny(_ index: Int) -> Bool { !isName(index) && (anyOne.contains(rest[index]) || inEnglish && ["a", "an"].contains(rest[index])) }
        var start = 0
        while start < rest.count, isAny(start) || start == 0 && isTheOne(0) { start += 1 }
        let saysAny = start > 0, isBare = saysAny && rest[start - 1] != "a" && rest[start - 1] != "an"
        // "Algo sobre vulcões", "something about jazz": there is more to look for than which one.
        if start < rest.count, saysAny, ["sobre", "about", "de", "of"].contains(rest[start]), ["algo", "coisa", "something", "anything"].contains(rest[start - 1]) {
            return false
        }
        if !saysAny, ["o", "a", "os", "as", "the"].contains(rest[0]) { start = 1 }
        let head = start..<(rest[start...].firstIndex(where: endsTheHead.contains) ?? rest.count)
        guard !head.contains(where: isName) else { return false }
        // "Pesquisa os melhores do ano" says of what. In "um igual a esse" what comes after only points.
        guard mayGoOn || head.upperBound == rest.count || pointsAtOneInFront(rest) else { return false }
        if let last = head.last, isTheOne(last) { return true }
        // With no article the words have to compare: "fone azul" and "mais fones" are looked for, "mais barato" is of one in front.
        guard saysAny || head.first.map({ degrees.contains(rest[$0]) || comparing.contains(rest[$0]) }) == true else { return false }
        // "A light" is a thing: in English nothing is called by a quality alone.
        guard isBare || !inEnglish || head.isEmpty || head.contains(where: { degrees.contains(rest[$0]) || comparing.contains(rest[$0]) }) else { return false }
        var index = head.lowerBound
        while index < head.upperBound {
            if degrees.contains(rest[index]) {
                // "Um mais resistente": after the article, whatever comes next is said of it.
                guard saysAny || index + 1 < head.upperBound && isAQuality(rest[index + 1]) else { return false }
                index += 2
            } else if isAQuality(rest[index]) { index += 1 } else { return false }
        }
        return true
    }

    /// `query` without the article that only the sentence asks for: "sobre o Arthur Morgan" looks for "Arthur Morgan". One that is of the name is
    /// written with a capital, "O Globo", "The Last of Us", and before what is no name it stays as it was said: "o preço do dólar", "a que horas abre".
    /// "O cortiço" may be the book, written as it was heard. `asked`: the words of the request, whose verb tells the language: the "a" of "find a
    /// Bigger Bang" is another article, and so is the "the" of "pesquisa the Office".
    public static func withoutTheArticle(_ query: String, asked request: [String]) -> String {
        let words = query.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        let isEnglish = request.first { searchVerbs.contains($0) || playVerbs.contains($0) || $0 == "look" }
            .map(["find", "search", "look", "google", "play", "put"].contains) == true
        guard words.count == 2, (isEnglish ? ["the"] : ["o", "a", "os", "as"]).contains(words[0]),
              let next = words[1].split(whereSeparator: \.isWhitespace).first, next.count > 1, next.contains(where: \.isUppercase) else { return query }
        return String(words[1])
    }

    /// "O Pedro na natação", "a Dona Célia": with its article, a name may be of somebody who is there.
    package static func namesSomebody(_ query: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        return words.count > 1 && ["o", "a"].contains(words[0].lowercased()) && words[1].first?.isUppercase == true
    }

    /// "Uma capa pra esse celular", "a song like this": of something in front that the words do not name. "Os jogos desta semana" is not.
    private static func pointsAtOneInFront(_ rest: [String]) -> Bool {
        rest.indices.dropFirst().contains { index in
            guard ofThese.contains(rest[index]) || these.contains(rest[index]) && beforeThese.contains(rest[index - 1]) else { return false }
            return !rest[(index + 1)...].prefix(2).contains(where: times.contains)
        }
    }

    /// Whether what is looked for is a part of what the page shows, which nobody searches the site for: a review, a comment, an order, a
    /// seller, a size. With no article only in a shop: "comentários da rodada" may be looked for anywhere else.
    public static func isOfThePage(_ query: String, on site: SearchSite) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(query))
        let start = words.prefix { anyOne.contains($0) || ["a", "an"].contains($0) }.count
        guard start > 0 || site.sells else { return false }
        let head = words[start...].prefix { !endsTheHead.contains($0) }.filter { !isAQuality($0) && !degrees.contains($0) }
        // In Portuguese the thing comes first, in English last: "a size 10 shoe" is a shoe. A video may be a review.
        return head.first.map(partsOfAPage.contains) == true
            || head.last.map { partsOfAPageInEnglish.contains($0) && !(site.playsVideo && $0.hasPrefix("review")) } == true
    }

    private static let partsOfAPage: Set<String> = [
        "avaliacao", "avaliacoes", "comentario", "comentarios", "pedido", "pedidos", "vendedor", "vendedora", "vendedores", "tamanho", "tamanhos",
    ]
    private static let partsOfAPageInEnglish: Set<String> = ["review", "reviews", "comment", "comments", "order", "orders", "seller", "sellers", "size", "sizes"]
    /// Before no thing, any one of those there are.
    private static let anyOne: Set<String> = [
        "um", "uma", "uns", "umas", "outro", "outra", "outros", "outras", "algum", "alguma", "alguns", "algumas", "qualquer", "algo", "coisa",
        "another", "some", "any", "something", "anything",
    ]
    private static let degrees: Set<String> = ["mais", "menos", "more", "less", "most", "least"]
    private static let comparing: Set<String> = [
        "maior", "maiores", "menor", "menores", "melhor", "melhores", "pior", "piores",
        "bigger", "smaller", "larger", "cheaper", "better", "worse", "newer", "older", "lighter", "heavier", "darker", "longer", "shorter", "taller",
        "wider", "thinner", "thicker", "nicer", "prettier", "simpler", "faster", "softer", "stronger", "quieter",
    ]
    private static func isAQuality(_ word: String) -> Bool {
        comparing.contains(word) || qualities.contains(word) || word.allSatisfy(\.isNumber)
    }
    /// What is said of a thing and names none. Left out is what is also the name of one: "um baixo", "um seguro", "an orange".
    private static let qualities: Set<String> = {
        let endingInO = [
            "barat", "baratinh", "car", "nov", "novinh", "seminov", "usad", "velh", "antig", "modern", "pequen", "medi", "larg", "estreit", "curt",
            "comprid", "long", "alt", "fin", "gross", "pesad", "rapid", "vermelh", "amarel", "pret", "branc", "rox", "dourad", "pratead", "escur",
            "clar", "colorid", "bonit", "fei", "parecid", "igualzinh", "identic", "gratuit", "feminin", "masculin", "automatic", "eletric", "muit", "pouc",
        ]
        return Set(endingInO.flatMap { stem in ["o", "a", "os", "as"].map { stem + $0 } } + [
            "azul", "azuis", "verde", "verdes", "cinza", "cinzas", "rosa", "marrom", "marrons", "laranja", "bege", "lilas", "transparente", "transparentes",
            "grande", "grandes", "enorme", "enormes", "leve", "leves", "simples", "gratis", "igual", "iguais", "similar", "similares", "semelhante", "semelhantes",
            "diferente", "diferentes", "original", "originais", "recente", "recentes", "infantil", "infantis", "bom", "boa", "bons", "boas", "ruim", "ruins",
            "bem", "super", "tao", "so",
            "cheap", "expensive", "big", "small", "large", "little", "tiny", "huge", "long", "short", "tall", "wide", "thin", "thick", "light", "heavy", "dark",
            "new", "used", "old", "good", "best", "bad", "nice", "pretty", "simple", "free", "same", "similar", "different", "identical",
            "red", "blue", "green", "yellow", "black", "white", "gray", "grey", "pink", "purple", "brown",
            "very", "much", "bit", "really", "slightly", "even",
        ])
    }()
    /// Where what is looked for ends and what is said of it begins.
    private static let endsTheHead = endsAThing.union([
        "ate", "acima", "abaixo", "entre", "como", "onde", "under", "over", "below", "above", "between", "like", "than", "which", "where",
    ])
    private static let these: Set<String> = [
        "esse", "essa", "esses", "essas", "este", "esta", "estes", "estas", "isso", "isto", "aquele", "aquela", "aquilo", "this", "that", "these", "those",
    ]
    private static let beforeThese: Set<String> = [
        "pra", "para", "com", "de", "em", "a", "ao", "por", "que", "for", "with", "of", "from", "like", "to", "as", "than",
    ]
    private static let ofThese: Set<String> = [
        "desse", "dessa", "desses", "dessas", "deste", "desta", "destes", "destas", "disso", "disto", "daquele", "daquela", "daquilo",
    ]

    /// Verbs of `searchVerbs` that are also said of what is on the screen.
    private static let lookingVerbs: Set<String> = ["procura", "procure", "procurar", "busca", "busque", "buscar", "find"]

    /// Whether a search in these words is for the web wherever it is said: by its verb ("pesquisa", "search for", "look up",
    /// "googla") or because it says so ("procura … na internet"). When not, a page with a search of its own may be meant.
    static func asksForTheWeb(words: [String]) -> Bool {
        words.first.map(lookingVerbs.contains) == false || saysTheWeb(words.joined(separator: " "))
    }

    static func isInfinitive(_ word: String) -> Bool {
        word.count > 3 && ["ar", "er", "ir"].contains(where: word.hasSuffix)
    }

    /// "Na página", "nesta janela", "in the folder": a place in front, two words at most after the preposition. A shop is
    /// one only when it is this one ("nesta loja"): "tênis na loja da marca" is a search.
    package static func pointsAtTheScreen(_ words: [String], on system: HostSystem = .current) -> Bool {
        words.indices.contains { index in
            let before = words[max(0, index - 2)..<index]
            if ["loja", "store", "shop"].contains(words[index]) {
                return before.last.map(["nesta", "nessa", "this"].contains) == true
            }
            let isPlace = placeNouns.contains(words[index]) || system == .windows && pcNames.contains(words[index])
            return isPlace && before.contains(where: placePrepositions.contains)
        } || pointsAtTheirOwn(joiningEmail(words))
    }

    /// "Nos meus contratos", "in my library", "neste portal", "this receipt": something of the person, or in front, that the web
    /// does not have. Not when ("neste mês", "this summer"), nor where the person lives ("na minha rua", "in my town").
    private static func pointsAtTheirOwn(_ words: [String]) -> Bool {
        // How to do something with one's own things is asked of the web: "how to block ads in my browser".
        let asksHow = words.first.map(["como", "how", "why"].contains) == true
        return words.indices.contains { index in
            let word = words[index], before = words[max(0, index - 2)..<index]
            if ["email", "emails"].contains(word), !asksHow, before.contains(where: placePrepositions.contains),
               !before.contains(where: ["um", "uma", "a", "an"].contains) { return true }
            // "Dentro dos meus": the preposition is one word further back.
            let isTheirs = possessives.contains(word) && !asksHow
                && (before.first == "dentro" || before.last.map { placePrepositions.contains($0) || $0 == "through" } == true)
            guard isTheirs || pointingHere.contains(word) else { return false }
            let rest = words[(index + 1)...]
            // The desktop of the Mac, in Portuguese.
            if rest.starts(with: ["area", "de", "trabalho"]) { return true }
            let thing = rest.prefix(1) + rest.dropFirst().prefix { !endsAThing.contains($0) }.prefix(3)
            guard let first = thing.first, let last = thing.last, !["is", "was"].contains(first) else { return false }
            // In English the thing is the last word: "in my home folder", "this holiday season".
            if ["my", "this", "these"].contains(word) { return !thing.contains(where: times.contains) && !life.contains(last) }
            return !thing.prefix(2).contains { times.contains($0) || life.contains($0) }
        }
    }

    /// The words with "e-mail" back in one piece: once normalized it is two.
    private static func joiningEmail(_ words: [String]) -> [String] {
        words.reduce(into: []) { joined, word in
            if ["mail", "mails"].contains(word), joined.last == "e" { joined[joined.count - 1] = "e" + word } else { joined.append(word) }
        }
    }

    private static let forMe: [[String]] = [["pra", "mim"], ["para", "mim"], ["for", "me"], ["ai"]]
    private static let theWeb: [[String]] = [
        ["na", "internet"], ["na", "web"], ["no", "navegador"], ["on", "the", "web"], ["on", "the", "internet"],
        ["in", "the", "browser"], ["the", "web"], ["the", "internet"],
    ]
    private static let articles: Set<String> = ["o", "a", "os", "as", "um", "uma", "uns", "umas", "the", "an"]
    /// Words that point at something said or shown, or that make a noun of the verb ("pesquisa de satisfação").
    static let nonQueryStarts: Set<String> = [
        "isso", "isto", "aquilo", "esse", "essa", "esses", "essas", "este", "esta", "estes", "estas", "aquele", "aquela",
        "ele", "ela", "meu", "minha", "meus", "minhas", "this", "that", "these", "those", "it", "my", "de", "da", "do",
    ]
    private static let pointersBack: Set<String> = [
        "dele", "dela", "deles", "delas", "disso", "disto", "daquilo", "dessa", "desse", "it", "him", "them", "this", "that",
    ]
    private static let placePrepositions: Set<String> = [
        "na", "no", "nas", "nos", "em", "nesta", "neste", "nessa", "nesse", "desta", "deste", "dessa", "desse", "naquela",
        "naquele", "dentro", "in", "on", "within", "inside",
    ]
    private static let possessives: Set<String> = ["meu", "minha", "meus", "minhas", "my"]
    private static let pointingHere: Set<String> = ["neste", "nesta", "nestes", "nestas", "nesse", "nessa", "nesses", "nessas", "this", "these"]
    /// What comes after these is no longer the name of the thing.
    private static let endsAThing: Set<String> = articles.union(placePrepositions).union(connectors).union(sequencers).union([
        "de", "do", "da", "dos", "das", "com", "sem", "por", "pra", "para", "que", "of", "from", "for", "with", "to", "at", "by", "about", "that",
        "hoje", "ontem", "amanha", "agora", "today", "yesterday", "tomorrow", "now", "last", "next",
    ])
    private static let times: Set<String> = days.union([
        "semana", "semanas", "mes", "meses", "ano", "anos", "dia", "dias", "hora", "horas", "manha", "tarde", "noite", "madrugada", "fim", "final",
        "inicio", "comeco", "momento", "tempo", "epoca", "periodo", "temporada", "semestre", "trimestre", "bimestre", "decada", "seculo", "data",
        "feriado", "feriados", "ferias", "quinzena", "virada", "instante", "verao", "inverno", "outono", "primavera", "natal", "pascoa", "carnaval", "reveillon", "aniversario",
        "eleicao", "eleicoes", "copa", "segunda", "terca", "quarta", "quinta", "sexta", "sabado", "domingo",
        "janeiro", "fevereiro", "marco", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro",
        "week", "weeks", "weekend", "weekends", "fortnight", "month", "months", "year", "years", "day", "days", "hour", "hours", "morning", "afternoon", "evening",
        "night", "moment", "time", "season", "semester", "quarter", "term", "decade", "century", "summer", "winter", "spring", "fall", "autumn",
        "holiday", "holidays", "christmas", "easter", "halloween", "thanksgiving", "birthday", "election", "elections",
    ])
    /// Where the person lives, what they have there, their body, and what fits them: "no meu tamanho".
    private static let life: Set<String> = [
        "bairro", "cidade", "regiao", "estado", "pais", "mundo", "rua", "area", "zona", "vizinhanca", "municipio", "predio", "condominio", "casa",
        "apartamento", "quarto", "sala", "cozinha", "banheiro", "quintal", "jardim", "garagem", "carro", "moto", "vida", "familia", "casamento", "festa",
        "escola", "faculdade", "corpo", "cabeca", "cabelo", "rosto", "pele", "olho", "olhos", "ouvido", "boca", "dente", "dentes", "garganta", "pescoco",
        "ombro", "braco", "mao", "maos", "dedo", "peito", "costas", "barriga", "perna", "pernas", "joelho", "tornozelo", "pe", "pes", "unha", "unhas",
        "tamanho", "orcamento", "idade", "idioma",
        "neighborhood", "neighbourhood", "city", "town", "region", "state", "country", "county", "world", "street", "house", "home", "apartment", "room",
        "bedroom", "bathroom", "kitchen", "yard", "backyard", "garden", "garage", "car", "life", "family", "wedding", "party", "school", "college", "body",
        "head", "hair", "face", "skin", "eye", "eyes", "ear", "ears", "mouth", "tooth", "teeth", "throat", "neck", "shoulder", "arm", "hand", "hands",
        "finger", "chest", "back", "stomach", "leg", "legs", "knee", "ankle", "foot", "feet", "toe", "nail", "nails", "size", "budget", "age", "language",
    ]
    /// Where things are on this computer.
    private static let placeNouns: Set<String> = [
        "pagina", "tela", "janela", "site", "campo", "barra", "app", "aplicativo", "pasta", "pastas", "arquivo", "arquivos",
        "documento", "documentos", "nota", "notas", "conversa", "conversas", "mensagem", "mensagens", "email", "emails", "mail",
        "aba", "abas", "lista", "menu", "computador", "mac", "texto", "planilha", "historico", "favoritos", "agenda",
        "page", "screen", "window", "folder", "folders", "file", "files", "document", "documents", "note", "notes",
        "conversation", "chat", "message", "messages", "inbox", "tab", "tabs", "list", "computer", "text", "spreadsheet",
        "history", "bookmarks",
    ]
    /// On Windows, the other names "this computer" goes by there, as "no Mac" above.
    private static let pcNames: Set<String> = ["pc", "windows"]
    /// Things people look for with their eyes.
    private static let thingNouns: Set<String> = [
        "botao", "botoes", "link", "links", "icone", "opcao", "opcoes", "foto", "fotos", "imagem", "contato", "contatos",
        "button", "buttons", "icon", "option", "options", "photo", "photos", "contact", "contacts",
    ]
    private static let secondSteps: Set<String> = enterVerbs.union(playVerbs).union(searchVerbs)
        .union(ActionVerbs.open).union(ActionVerbs.send).union(ActionVerbs.forward).union(ActionVerbs.pay)
        .union(ActionVerbs.delete).union(ActionVerbs.close).union(ActionVerbs.copy).union(ActionVerbs.paste)
        .union(ActionVerbs.forms(["clicar", "apertar", "digitar", "escrever", "anotar", "salvar", "mostrar", "resumir", "ler",
                                  "traduzir", "comparar", "selecionar", "escolher", "rolar", "voltar", "adicionar", "criar"]))
        .union(["ve", "veja", "diz", "diga", "fala", "fale", "faz", "faca", "conta", "le", "leia", "click", "press", "tap",
                "type", "write", "save", "show", "tell", "read", "summarize", "translate", "compare", "select", "choose",
                "pick", "scroll", "add", "create"])
        .subtracting(["text", "post", "comment", "order", "book", "release", "transfer", "message", "comenta"])
    /// The person changes their mind: what counts is for the model to tell.
    private static let takeBacks: Set<String> = ["nao", "alias", "melhor", "quer", "digo", "cancela", "no", "actually"]
}

extension FastPathEngine {
    /// Whether a search asks for the web by its own words, whatever page is in front (`SearchSites.asksForTheWeb`).
    public func asksForTheWeb(_ transcript: Transcript) -> Bool {
        SearchSites.asksForTheWeb(words: body(of: transcript).words)
    }
}
