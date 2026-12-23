import Foundation
import VersaillesCore

/// "coloca a música Easy On Me da Adele": something to play, named. The video search of the site table is opened and
/// the result that carries the name is pressed, or the first real one when none does (a name heard wrong, which the site
/// already searched with its spelling corrected), with no model. Anything less clear is the model's.
struct PlayByName: Equatable {
    /// What is searched, in the person's own words.
    let query: String
    /// The search results of the table's video site.
    let page: URL
    /// The site's name, as its own result pages write it in their title.
    let site: String
    /// The words say it is something played ("a música …") or where ("no <site>"). Without either, "toca X" may also
    /// mean the thing called X on screen.
    let namesTheKind: Bool

    /// The mark of the step that opens the search: the loop waits for the results behind it.
    static let rationale = "play by name"
    /// The longest the results are waited for, between short readings.
    static let resultsWait: Duration = .milliseconds(5_000)
    static let pollInterval: Duration = .milliseconds(150)
    /// How long the video pressed has to start by itself before its own play button is pressed.
    static let startWait: Duration = .milliseconds(1_500)
    static let resultsNote = "The search results for what was asked are already open. Do not open the search again: press the result that is it and make sure it plays."

    static func read(_ transcript: Transcript, front: AppRef?, windowTitle: String? = nil) -> PlayByName? {
        guard OrdinalReference.parse(transcript.text) == nil,
              JevOnlyClauses.split(transcript.text).count == 1,
              PlaybackRequest.orderAfterPlaying(transcript.text) == nil else { return nil }
        let words = transcript.text.split(whereSeparator: \.isWhitespace)
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"")) }
            .filter { !$0.isEmpty }
        let folded = words.map(Self.folded)
        var index = 0
        while index < folded.count, leadIns.contains(folded[index]) { index += 1 }
        guard index < folded.count, verbs.contains(folded[index]) else { return nil }
        index += 1
        if folded[index - 1] == "put", index < folded.count, folded[index] == "on" { index += 1 }
        var end = folded.count

        // "… no <site>": only the video site is searched here; another site or a player app is the model's.
        var site = SearchSites.standard.first(where: \.playsVideo)
        var placed = false
        if let preposition = folded[index..<end].lastIndex(where: { places.contains($0) }), preposition + 1 < end {
            let name = folded[(preposition + 1)...].filter { !["o", "a", "the"].contains($0) }.joined(separator: " ")
            if let named = SearchSites.standard.first(where: { $0.names.map(Self.folded).contains(name) }) {
                guard named.playsVideo else { return nil }
                (site, placed, end) = (named, true, preposition)
            } else if playerNames.contains(name) {
                return nil
            }
        }
        // The person listens where the player in front is, an application or a page of a music service.
        if !placed, playerBundles.contains(front?.bundleID?.lowercased() ?? "") || showsMusicService(windowTitle) {
            return nil
        }
        guard let site,
              PlaybackRequest.asks(transcript.text, opened: placed ? [.openURL(site.home)] : []) else { return nil }

        // "põe pra tocar X" and "coloca X pra tocar": how it was asked is no part of the name.
        if index + 1 < end, ["pra", "para"].contains(folded[index]), folded[index + 1] == "tocar" { index += 2 }
        while end > index, endings.contains(folded[end - 1]) { end -= 1 }
        if end - 2 >= index, ["pra", "para"].contains(folded[end - 2]), folded[end - 1] == "tocar" {
            end -= 2
            while end > index, endings.contains(folded[end - 1]) { end -= 1 }
        }
        var indefinite = false
        while index < end, determiners.contains(folded[index]) || indefiniteArticles.contains(folded[index]) {
            indefinite = indefinite || indefiniteArticles.contains(folded[index])
            index += 1
        }
        var named = false
        while index < end, mediaNouns.contains(folded[index]) || (named && ["chamada", "chamado"].contains(folded[index])) {
            named = true
            index += 1
        }
        // "uma música" is any one; "uma música da Adele" says whose.
        if indefinite {
            guard index < end, ["do", "da", "de", "of", "by"].contains(folded[index]) else { return nil }
            index += 1
        }
        guard index < end else { return nil }
        let rest = folded[index..<end]
        // Words that point ("essa", "a próxima", "mais alto"), the person's own things and "a primeira música" are no
        // name to search.
        guard !rest.allSatisfy({ pointing.contains($0) }),
              !pointing.contains(folded[index]) || end - index > 2,
              !possessives.contains(folded[index]),
              !(ordinals.contains(folded[index]) && rest.dropFirst().allSatisfy({ mediaNouns.contains($0) }))
        else { return nil }
        let query = words[index..<end].joined(separator: " ")
        return site.searchURL(for: query).map {
            PlayByName(query: query, page: $0, site: site.names[0], namesTheKind: named || placed)
        }
    }

    /// Whether these local actions are no more than this request: nothing, or opening this same search, which the
    /// grammar does by itself when the site is named.
    func covers(_ actions: [Action]) -> Bool {
        actions.isEmpty || actions == [.openURL(page)]
    }

    /// "toca Enviar" with an "Enviar" on screen is that control.
    func isOnScreen(_ snapshot: AccessibilitySnapshot) -> Bool {
        let wanted = Set(Self.terms(query))
        return snapshot.elements.contains { element in
            element.subrole != ScreenElement.floatingPlayerSubrole
                && [.button, .link, .menuItem, .checkbox].contains(element.role)
                && [element.title, element.label].compactMap({ $0 }).contains { Set(Self.terms($0)) == wanted }
        }
    }

    // MARK: - Choosing

    /// How many of the first results are looked at.
    static let considered = 6

    /// Whether the window in front is the result page asked for: its title is the words searched and then the
    /// site's name. The page that was there before, even of the same song, does not read so.
    func showsResults(_ snapshot: AccessibilitySnapshot) -> Bool {
        let title = Self.spoken(snapshot.windowTitle ?? "")
        return title.contains(" " + Self.spoken(query).dropFirst() + Self.spoken(site).dropFirst())
    }

    /// The first results of the page: the titles it reads out with a length, or else its pictures with titles
    /// (`OrdinalTargeting`, as "o primeiro vídeo" is found). Ads, channels, lists and mixes are not results.
    func results(on snapshot: AccessibilitySnapshot) -> [OrdinalTargeting.Candidate] {
        let timed = OrdinalTargeting.timedTitles(in: snapshot)
        let items = OrdinalTargeting.readingOrder(timed.isEmpty ? OrdinalTargeting.mediaItems(in: snapshot) : timed)
        let ads = OrdinalTargeting.advertisementIndexes(in: items, snapshot: snapshot)
        let terms = Set(Self.terms(query))
        return Array(items.enumerated()
            .filter { !ads.contains($0.offset) && $0.element.title != nil && !isCollection($0.element.text, terms: terms) }
            .map(\.element)
            .prefix(Self.considered))
    }

    /// The result that carries most of the name; on a tie, one that is no other version nobody asked for (karaoke,
    /// cover, live), and then the first. Nil when none carries two thirds of the words asked: the model chooses.
    func choice(on snapshot: AccessibilitySnapshot) -> ScreenElement? {
        let terms = Set(Self.terms(query))
        guard !terms.isEmpty else { return nil }
        var best: (element: ScreenElement, score: Int, plain: Bool)?
        for item in results(on: snapshot) {
            let score = terms.intersection(Self.terms(item.text)).count
            let plain = !isOtherVersion(item.text)
            if score > best?.score ?? 0 || score == best?.score && plain && best?.plain == false {
                best = (item.element, score, plain)
            }
        }
        guard let best, best.score * 3 >= terms.count * 2 else { return nil }
        return best.element
    }

    /// The first result of the search itself, for a name no title carries: something with a length of its own, in the
    /// main column of the page. Never an ad, a short, a channel, a list (unless asked for), nor anything under the
    /// heading of another block. Nil when that is not clear: the model chooses.
    func firstResult(on snapshot: AccessibilitySnapshot) -> ScreenElement? {
        let timed = OrdinalTargeting.timedTitles(in: snapshot)
        let items = OrdinalTargeting.readingOrder(timed.isEmpty ? OrdinalTargeting.mediaItems(in: snapshot) : timed)
        guard let left = OrdinalTargeting.columns(items).max(by: { $0.count < $1.count })?.first?.frame.minX else { return nil }
        let ads = OrdinalTargeting.advertisementIndexes(in: items, snapshot: snapshot)
        let owned = OrdinalTargeting.owned(by: items, snapshot: snapshot)
        let terms = Set(Self.terms(query))
        let first = items.indices.first { index in
            let item = items[index]
            return !ads.contains(index) && item.title != nil && abs(item.frame.minX - left) <= 24
                && !isCollection(item.text, terms: terms)
                && !isShort(item.text, beside: owned[index] ?? [])
                && OrdinalTargeting.hasDuration(item, in: items, snapshot: snapshot)
                // Side by side with another one: a shelf of the page, not its list.
                && !items.contains { $0.element.id != item.element.id && OrdinalTargeting.sameRow($0.frame, item.frame) }
        }
        guard let first, !isUnderAnotherBlock(items[first], in: items, snapshot: snapshot),
              // A tree cut short may lack the mark of an ad, unless something after this item was read.
              !snapshot.truncated || items.contains(where: { $0.index > items[first].index }) else { return nil }
        return items[first].element
    }

    /// Marked as a short by its own words or by a line of its own beside it.
    private func isShort(_ title: String, beside elements: [ScreenElement]) -> Bool {
        if !Self.shortMarks.isDisjoint(with: Self.allWords(title)) { return true }
        return elements.contains { element in
            let words = Self.allWords(LocalTargetWords.visibleText(element) ?? element.value ?? "")
            return words.count <= 4 && !Self.shortMarks.isDisjoint(with: words)
        }
    }

    /// Whether the nearest heading above the item, in its column, opens a block that is not what was searched ("people
    /// also watched", "for you", "latest from …").
    private func isUnderAnotherBlock(
        _ item: OrdinalTargeting.Candidate, in items: [OrdinalTargeting.Candidate], snapshot: AccessibilitySnapshot
    ) -> Bool {
        if OrdinalTargeting.hasAsideBlock(above: item, in: items, snapshot: snapshot) { return true }
        return snapshot.elements.contains { element in
            guard let frame = element.frame, frame.minY < item.frame.minY,
                  frame.maxX > item.extent.minX, frame.minX < item.extent.maxX,
                  [.staticText, .other].contains(element.role) else { return false }
            let line = Self.spoken(LocalTargetWords.visibleText(element) ?? element.value ?? "")
            return Self.otherBlocks.contains { line.hasPrefix(" " + $0 + " ") }
        }
    }

    /// The words of a result for the pill: its title without the length read after it, on one line.
    static func shownTitle(_ element: ScreenElement) -> String {
        let text = (LocalTargetWords.visibleText(element) ?? "")
            .components(separatedBy: .controlCharacters).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard OrdinalTargeting.endsWithLength(text),
              let length = text.range(of: writtenLength, options: [.regularExpression, .caseInsensitive]) else { return text }
        return String(text[..<length.lowerBound])
    }

    /// A karaoke, cover or live version, by what its title says, when the name asked for does not say so.
    private func isOtherVersion(_ title: String) -> Bool {
        let text = Self.spoken(title), asked = Self.spoken(query)
        return Self.versionMarks.contains { text.contains(" " + $0 + " ") && !asked.contains(" " + $0 + " ") }
    }

    // MARK: - After the press

    /// The page's own play button, only while the window in front is still the pressed video's: the same
    /// application, and a title that is the result's (less its length) followed by the site's name. Never one of
    /// the floating video window, which plays something else; and only when there is just one.
    func playButton(
        on snapshot: AccessibilitySnapshot, pressed video: ScreenElement, in app: AppRef
    ) -> ScreenElement? {
        guard snapshot.app == app, isPage(of: video, snapshot.windowTitle) else { return nil }
        let buttons = ScreenIntentResolver.buttons(in: snapshot.elements, named: ScreenControlVocabulary.play)
            .filter { button in
                button.subrole != ScreenElement.floatingPlayerSubrole
                    && button.frame.map { $0.size.width > 0 && $0.size.height > 0 } == true
            }
        return buttons.count == 1 ? buttons[0] : nil
    }

    private func isPage(of video: ScreenElement, _ windowTitle: String?) -> Bool {
        // A browser writes the number of unread notices before the title: "(9) …".
        let title = Self.spoken((windowTitle ?? "").replacingOccurrences(
            of: #"^\s*\(\d+\+?\)"#, with: "", options: .regularExpression))
        let words = Self.allWords(LocalTargetWords.visibleText(video) ?? "")
        return words.indices.contains { last in
            let rest = words[(last + 1)...].joined(separator: " ")
            guard rest.isEmpty || rest.range(of: Self.spokenLength, options: .regularExpression) != nil else {
                return false
            }
            return title.hasPrefix(" " + words[...last].joined(separator: " ") + Self.spoken(site))
        }
    }

    /// A list, a mix or a channel by what its title says, unless the name asked for says so too.
    private func isCollection(_ title: String, terms: Set<String>) -> Bool {
        !Self.collectionWords.isDisjoint(with: Set(Self.terms(title)).subtracting(terms))
    }

    /// Reads the results as they arrive: the choice is pressed on the second reading in a row that has it, wherever
    /// the page put it meanwhile.
    struct Watch {
        enum Reading: Equatable {
            case waiting
            case chosen(ScreenElement)
            /// No title carries the name: the first result of the search.
            case first(ScreenElement)
            /// The results are there, the same for a while, and none can be taken.
            case none
        }

        /// Why nothing was chosen so far, for the log: no page of these results, none read on it, none with the
        /// name, or the choice not yet the same twice.
        enum Miss: String {
            case title, empty, nomatch, moving
        }

        /// Readings with the same results and none of them the one asked, before they are taken as all there is.
        static let settledReadings = 4
        /// Readings in a row with the same results before the first of them is taken.
        static let equalReadings = 2
        /// Readings in a row with the same first result, on a page whose others keep changing, before it is taken.
        static let sameFirstReadings = 3

        let request: PlayByName
        private(set) var miss = Miss.empty
        private var last: String?
        private var others: [String] = []
        private var same = 0
        private var firstLabel: String?
        private var sameFirst = 0

        init(_ request: PlayByName) { self.request = request }

        mutating func read(_ snapshot: AccessibilitySnapshot) -> Reading {
            guard request.showsResults(snapshot) else {
                (last, others, same) = (nil, [], 0)
                (firstLabel, sameFirst) = (nil, 0)
                miss = .title
                return .waiting
            }
            guard let found = request.choice(on: snapshot) else {
                last = nil
                let shown = request.results(on: snapshot).map(\.text)
                miss = shown.isEmpty ? .empty : .nomatch
                same = shown == others ? same + 1 : 1
                others = shown
                let first = request.firstResult(on: snapshot)
                let label = first.map(PlayByName.shownTitle)
                sameFirst = label != nil && label == firstLabel ? sameFirst + 1 : 1
                firstLabel = label
                if let first, same >= Self.equalReadings && sameFirst >= Self.equalReadings || sameFirst >= Self.sameFirstReadings {
                    return .first(first)
                }
                return !shown.isEmpty && same >= Self.settledReadings ? .none : .waiting
            }
            (firstLabel, sameFirst) = (nil, 0)
            let label = found.title ?? found.label ?? ""
            defer { last = label }
            miss = .moving
            return last == label ? .chosen(found) : .waiting
        }
    }

    // MARK: - Words

    private static let verbs: Set<String> = [
        "coloca", "coloque", "colocar", "toca", "toque", "tocar", "bota", "bote", "botar", "poe", "ponha", "play", "put",
    ]
    private static let leadIns: Set<String> = ["versailles", "por", "favor", "pode", "please", "e", "ai", "entao"]
    private static let places: Set<String> = ["no", "na", "pelo", "pela", "on", "in"]
    private static let playerNames: Set<String> = [
        "spotify", "deezer", "soundcloud", "netflix", "musica", "music", "apple music", "podcasts", "tv", "vlc",
    ]
    private static let playerBundles: Set<String> = [
        "com.spotify.client", "com.apple.music", "com.apple.podcasts", "com.apple.tv", "org.videolan.vlc",
        "com.apple.quicktimeplayerx", "com.deezer.deezer-desktop",
    ]
    private static let musicServices = ["spotify", "deezer", "soundcloud", "apple music"]
    private static let determiners: Set<String> = ["o", "a", "os", "as", "the"]
    private static let indefiniteArticles: Set<String> = ["um", "uma", "uns", "umas", "algum", "alguma", "an", "some"]
    private static let mediaNouns: Set<String> = [
        "musica", "musicas", "cancao", "video", "videos", "clipe", "clip", "song", "songs",
    ]
    /// Words that point at something on the screen or in the player instead of naming it.
    private static let pointing: Set<String> = [
        "esse", "essa", "este", "esta", "isso", "isto", "aquele", "aquela", "this", "that", "it", "de", "novo", "again",
        "proximo", "proxima", "anterior", "qualquer", "outra", "outro", "next", "previous", "que", "tocar", "play",
        "mais", "menos", "alto", "alta", "baixo", "baixa", "do", "da", "desde", "o", "a", "comeco", "inicio", "louder", "pra", "para",
    ]
    private static let possessives: Set<String> = ["meu", "minha", "meus", "minhas", "my"]
    private static let ordinals: Set<String> = [
        "primeiro", "primeira", "segundo", "segunda", "terceiro", "terceira", "ultimo", "ultima", "first", "second",
        "third", "last",
    ]
    private static let endings: Set<String> = ["ai", "mim", "pra", "para", "por", "favor", "please", "agora", "now"]
    private static let versionMarks = ["karaoke", "cover", "live", "ao vivo"]
    /// A length said in words and nothing else ("3 minutos e 46 segundos"), as a results page ends its titles.
    private static let spokenLength: String = {
        let part = "[0-9]+ (?:hora|horas|minuto|minutos|segundo|segundos|hour|hours|minute|minutes|second|seconds)"
        return "^" + part + "(?: (?:e |and )?" + part + ")*$"
    }()
    /// The same at the end of a title as it is written, with what parts it from the title.
    private static let writtenLength: String = {
        let part = #"[0-9]+\s+(?:horas?|minutos?|segundos?|hours?|minutes?|seconds?)"#
        return #"[\s,;:.\-–—|(]*\b"# + part + #"(?:,?\s+(?:e\s+|and\s+)?"# + part + #")*[\s.)]*$"#
    }()
    private static let shortMarks: Set<String> = ["shorts"]
    private static let otherBlocks = [
        "as pessoas tambem", "pessoas tambem", "people also", "para voce", "for you", "ultimos de", "ultimos videos de",
        "latest from", "recomendados", "recomendado", "recommended", "relacionados", "related", "videos relacionados",
        "ja assistidos", "previously watched", "outras pessoas",
    ]
    private static let collectionWords: Set<String> = ["mix", "playlist", "canal", "channel"]
    private static let fillers: Set<String> = ["o", "a", "os", "as", "de", "da", "do", "the", "of", "e", "and"]

    private static func showsMusicService(_ windowTitle: String?) -> Bool {
        let title = spoken(windowTitle ?? "")
        return musicServices.contains { title.contains(" " + $0 + " ") }
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
    }

    private static func allWords(_ text: String) -> [String] {
        folded(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The words of a title, spaced on both sides so that a run of them can be looked for.
    private static func spoken(_ text: String) -> String {
        " " + allWords(text).joined(separator: " ") + " "
    }

    private static func terms(_ text: String) -> [String] {
        allWords(text).filter { !fillers.contains($0) }
    }
}
