import Foundation
import VersaillesCore

/// "coloca a música Easy On Me da Adele": something to play, named. The one the page in front already lists is pressed
/// (`ShownByName`). With none there, the video search of the site table is opened and the result that carries the name is pressed,
/// or the first real one when none does (a name heard wrong, which the site already searched with its spelling corrected), with
/// no model. Anything less clear is the model's.
struct PlayByName: Equatable {
    /// What is searched, in the person's own words.
    let query: String
    /// The search results of the table's video site. Nil when none is to be opened: the words only point at what is there.
    private(set) var page: URL?
    /// The site's name, as its own result pages write it in their title.
    let site: String
    /// The words say it is something played ("a música …") or where ("no <site>"). Without either, "toca X" may also
    /// mean the thing called X on screen.
    let namesTheKind: Bool
    /// "Esse vídeo do …", "… ali", "… que está aparecendo": it is in view, and nothing else will do.
    let isPointed: Bool
    /// "No <site>" was said: another site's page is not where it is.
    let isPlaced: Bool
    /// Said as one thing ("o vídeo do …"): with several in view, the person knows which. "Toca <artista>" and "as músicas da …" take any.
    let asksWhich: Bool
    /// "As músicas da …", "these videos by …": the first of those in view will do when nothing is to be searched.
    let isPlural: Bool
    /// "… da geladeira": one word that says whose it is or what it is about is looked for inside the titles too.
    let looksInside: Bool
    /// "A música Oceano ali": the name without its last word, which may only say where. The page tells, when it lists just that.
    let nameBeforeThePlace: String?
    /// "O de baixo": where it is among those in view, when that is all that was said of it.
    let place: ItemRequest.Place?
    /// With a capital, as a name is. "O mais curto" and "o vídeo oficial" may only describe one of those in view.
    let isWritten: Bool

    /// The mark of the step that opens the search: the loop waits for the results behind it.
    static let rationale = "play by name"
    /// The mark of the step that presses what the page in front lists: the loop waits for it to play.
    static let shownRationale = "play what is shown"
    /// The longest the results are waited for, between short readings.
    static let resultsWait: Duration = .milliseconds(5_000)
    static let pollInterval: Duration = .milliseconds(150)
    /// The longest the page in front is read for what it lists, before the search opens without it.
    static let pageWait: Duration = .milliseconds(400)
    /// How long the video pressed has to start by itself before its own play button is pressed.
    static let startWait: Duration = .milliseconds(1_500)
    static let resultsNote = "The search results for what was asked are already open. Do not open the search again: press the result that is it and make sure it plays."

    static func read(_ transcript: Transcript, front: AppRef?, windowTitle: String? = nil) -> PlayByName? {
        if let play = readAsSaid(transcript, front: front, windowTitle: windowTitle) { return play }
        // "Quero ver o do KamiKit", "roda o vídeo da Ana": the one in view, and no search. "Abre o vídeo da Ana" may be a file.
        guard let plain = AskedToWatch.plain(transcript.text) else { return nil }
        var asked = transcript
        asked.text = plain
        var play = readAsSaid(asked, front: front, windowTitle: windowTitle)
        play?.page = nil
        return play
    }

    private static func readAsSaid(_ transcript: Transcript, front: AppRef?, windowTitle: String?) -> PlayByName? {
        // "Toca o terceiro da lista" is one of those in view: nothing is called so.
        guard OrdinalReference.parse(transcript.text) == nil, OrdinalReference.position(inTheList: transcript.text) == nil,
              JevOnlyClauses.split(transcript.text).count == 1,
              PlaybackRequest.orderAfterPlaying(transcript.text) == nil else { return nil }
        // "Abre o de baixo", "toca o vídeo de cima": one of those in view by where it is, with no name to search for.
        if let place = ShownByName.Offer.place(askedFor: transcript.text) {
            let saysVideo = allWords(transcript.text).contains(where: namesMedia)
            return PlayByName(query: "", page: nil, site: "", namesTheKind: saysVideo, asksWhich: true, place: place)
        }
        let words = transcript.text.split(whereSeparator: \.isWhitespace)
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"")) }
            .filter { !$0.isEmpty }
        let folded = words.map(Self.folded)
        var index = 0
        while index < folded.count, leadIns.contains(folded[index]) || ["voce", "vc", "ce", "tu"].contains(folded[index]) && folded.dropFirst(index + 1).first.map(asking.contains) == true { index += 1 }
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
        guard let site else { return nil }

        // "põe pra tocar X" and "coloca X pra tocar": how it was asked is no part of the name.
        if index + 1 < end, ["pra", "para"].contains(folded[index]), folded[index + 1] == "tocar" { index += 2 }
        // "Bota aí pra mim aquele vídeo do …": nor what comes between the verb and the thing. "Por Supuesto" is a name.
        if let thing = folded[index..<end].firstIndex(where: { !endings.contains($0) }), thing > index,
           !["pra", "para", "por"].contains(folded[thing - 1]), words[index].first?.isLowercase == true,
           [determiners, indefiniteArticles, demonstratives, mediaNouns].contains(where: { $0.contains(folded[thing]) }) { index = thing }
        while end > index, endings.contains(folded[end - 1]) { end -= 1 }
        if end - 2 >= index, ["pra", "para"].contains(folded[end - 2]), folded[end - 1] == "tocar" {
            end -= 2
            while end > index, endings.contains(folded[end - 1]) { end -= 1 }
        }
        // "Toca de novo essa música", "play the song again": that it was played before is no name. "Outra Vez" and "Começar de Novo" are.
        if index < end, words[index].first?.isLowercase == true, let again = Self.again.first(where: { folded[index..<end].starts(with: $0) }),
           index + again.count < end, !whose.contains(folded[index + again.count]) { index += again.count }
        if let again = Self.again.first(where: { end - index > $0.count && folded[index..<end].suffix($0.count).elementsEqual($0) }),
           folded[index..<(end - again.count)].allSatisfy({ determiners.contains($0) || demonstratives.contains($0) || mediaNouns.contains($0) }) { end -= again.count }
        // "… a partir do minuto 2", "… from 1:30": a time of what plays is no name. "From the Start" is one.
        guard !(index..<end).contains(where: {
            words[$0].first?.isUppercase != true && FastPathEngine.isATimeOfTheMedia(words[$0..<end].joined(separator: " "))
        }) else { return nil }
        // "… que está aparecendo", "… ali em cima", "… aqui": where it is, which is no part of its name either.
        let place = Self.placeInView(words, folded, index..<end)
        // "Coloca o vídeo do … que está na tela" puts nothing on the screen; "coloca a apresentação na tela" does.
        guard PlaybackRequest.asks(place.flatMap { $0.kind == .screen ? nil : words[..<$0.start].joined(separator: " ") } ?? transcript.text,
                                   opened: placed ? [.openURL(site.home)] : []) else { return nil }
        var stop = place?.start ?? end
        while stop > index, endings.contains(folded[stop - 1]) { stop -= 1 }
        let named = Self.name(words, folded, index..<stop)
        let isPlace = place.map { Self.isPlace($0.kind, of: named, upTo: stop) } == true
        let isPointed = named.isPointed || isPlace
        // "Na tela" is of no name, whether it points or not.
        let isWhole = place != nil && !isPlace && place?.kind != .screen
        if !isWhole { end = stop }
        index = named.start
        var isKind = named.isKind
        if named.isPointed || named.isFar, end - index > 1, mediaNouns.contains(folded[end - 1]) || folded[end - 1] == "one" {
            isKind = isKind || folded[end - 1] != "one"
            end -= 1
        }
        // "uma música" is any one; "uma música da Adele" says whose.
        if named.isIndefinite, !named.isWhose { return nil }
        guard index < end else { return nil }
        let rest = folded[index..<end]
        // "The video on the right", "the other one", "toca novamente": which of those there, or once more. As a name it has a capital.
        let isWritten = words[index].first?.isUppercase == true
        func says(_ word: String) -> Bool {
            pointing.contains(word) || !isWritten && (nameless.contains(word) || rest.count > 1 && (mediaNouns.contains(word) || word == "one"))
        }
        // "Aquela que está na tela da Adele": what is said of where it is, before whose it is, is the model's to read.
        if !isWritten, ["que", "that"].contains(folded[index]), beingInView.contains(where: rest.contains) { return nil }
        // Words that point ("essa", "a próxima", "mais alto"), the person's own things and "a primeira música" are no
        // name to search.
        guard !rest.allSatisfy(says),
              !pointing.contains(folded[index]) || end - index > 2,
              !possessives.contains(folded[index]),
              !(ordinals.contains(folded[index]) && rest.dropFirst().allSatisfy({ mediaNouns.contains($0) }))
        else { return nil }
        let query = words[index..<end].joined(separator: " ")
        guard let page = site.searchURL(for: query) else { return nil }
        // "O vídeo do casamento", "aquele vídeo do casamento", "that video of the wedding" may be the person's own: one word that says whose or
        // of what is looked for in view and searched nowhere. "Aquela música da …" was heard before, "aquele vídeo do Porta" is of somebody
        // known, and "as músicas da …" are of somebody who has them: those are searched for.
        let own = isWritten || named.isMusic ? rest : rest.drop(while: determiners.contains)
        let isOneWord = named.isWhose && !named.isIndefinite && own.count == 1
        let isSomebodys = (named.isFar || named.isPlural) && (isWritten || named.isMusic)
        // "O episódio 5", "o clipe 3": which of them, for the page in view to tell. No search knows of what.
        let isByNumber = FastPathEngine.isOneByNumber(query) || isKind && rest.count == 1 && Int(rest[index]).map((1...20).contains) == true
        return PlayByName(
            query: query, page: isPointed || isByNumber || isOneWord && !isSomebodys ? nil : page, site: site.names[0], namesTheKind: isKind || placed,
            isPointed: isPointed, isPlaced: placed,
            asksWhich: !named.isPlural && (isPointed || (named.isDefinite || named.isFar) && (isKind || named.isWhose)),
            isPlural: named.isPlural, looksInside: isOneWord,
            nameBeforeThePlace: isWhole && stop > index ? words[index..<stop].joined(separator: " ") : nil, isWritten: isWritten)
    }

    /// The answer to "Qual deles?", as the name of one of them: "o do KamiKit", "esse da Adele aí".
    init(answer: String) {
        let words = Self.answerWords(answer)
        let start = Self.name(words, words, words.startIndex..<words.endIndex).start
        self.init(query: words[start...].joined(separator: " "), page: nil, site: "", namesTheKind: true, isPointed: true,
                  isPlaced: false, asksWhich: true)
    }

    /// The words of an answer without the verb and the courtesy, and without where it is after a name: "coloca o do Djavan ali em cima".
    static func answerWords(_ answer: String) -> [String] {
        let words = allWords(answer).filter { !verbs.contains($0) && !endings.contains($0) }
        guard let place = placeInView(words, words, words.startIndex..<words.endIndex),
              name(words, words, words.startIndex..<place.start).start < place.start else { return words }
        return Array(words[..<place.start])
    }

    init(query: String, page: URL?, site: String, namesTheKind: Bool, isPointed: Bool = false, isPlaced: Bool = false, asksWhich: Bool = false,
         isPlural: Bool = false, looksInside: Bool = false, nameBeforeThePlace: String? = nil, isWritten: Bool = false, place: ItemRequest.Place? = nil) {
        (self.query, self.page, self.site, self.namesTheKind) = (query, page, site, namesTheKind)
        (self.isPointed, self.isPlaced, self.asksWhich) = (isPointed, isPlaced, asksWhich)
        (self.isPlural, self.looksInside, self.nameBeforeThePlace, self.isWritten) = (isPlural, looksInside, nameBeforeThePlace, isWritten)
        self.place = place
    }

    /// What comes before the name itself: "o", "uma", "esse vídeo ali do", "that one by".
    private struct Opening {
        var start: Int
        var isPointed = false, isDefinite = false, isIndefinite = false, isKind = false, isMusic = false, isPlural = false
        /// "Aquela música …", "that song …": known, and not necessarily in view.
        var isFar = false
        /// "… do KamiKit", "… by Adele": the name is whose it is, or what it is about.
        var isWhose = false
    }

    /// The words at the end that say where the thing is.
    private enum PlaceKind: Equatable {
        /// "… que está aparecendo", "… ali em cima": whatever comes before.
        case clause
        /// "… na tela", which may also be where to put it.
        case screen
        /// "… ali", "… here": the end of many a name.
        case word(String)
    }

    /// Whether a place at the end is where the thing is, and no part of its name: "Estou Aqui", "Wish You Were Here" and "a música vou estar
    /// ali" are names. After "esse", after whose it is, after "o vídeo …" or with nothing named, it is a place.
    private static func isPlace(_ kind: PlaceKind, of named: Opening, upTo stop: Int) -> Bool {
        switch kind {
        case .clause: true
        case .screen: named.isPointed || named.isFar
        case let .word(word):
            named.isPointed || named.isWhose || named.start >= stop
                || (named.isFar || named.isKind && named.isDefinite && !named.isMusic) && !["aqui", "here"].contains(word)
        }
    }

    private static func name(_ words: [String], _ folded: [String], _ range: Range<Int>) -> Opening {
        var opening = Opening(start: range.lowerBound)
        func word(_ offset: Int = 0) -> String? { opening.start + offset < range.upperBound ? folded[opening.start + offset] : nil }
        while let one = word() {
            // "Toca Esse Cara Sou Eu" and "Aquele Abraço" are names: what points goes before a thing or whose it is.
            if demonstratives.contains(one) {
                guard let next = word(1) else { break }
                if !(mediaNouns.contains(next) || whose.contains(next) || next == "one" || placeWords.contains(next)) {
                    if word(2).map(whose.contains) == true, words[opening.start + 1].first?.isLowercase == true {
                        // "Aquele som do …", "that clip of …": any thing at all, not written as a name.
                        opening.start += 1
                    } else if word(2) == nil || !["this", "that", "these", "those"].contains(one) || !mediaNouns.contains(folded[range.upperBound - 1]) { break }
                }
                if farDemonstratives.contains(one) { opening.isFar = true } else { opening.isPointed = true }
                opening.isPlural = opening.isPlural || isPlural(one)
            } else if determiners.contains(one) {
                opening.isDefinite = true
                opening.isPlural = opening.isPlural || isPlural(one)
            } else if indefiniteArticles.contains(one) {
                opening.isIndefinite = true
            } else { break }
            opening.start += 1
        }
        while let one = word() {
            let isOne = one == "one" && opening.start > range.lowerBound
            if mediaNouns.contains(one) || isOne {
                opening.isKind = opening.isKind || !isOne
                opening.isMusic = opening.isMusic || musicNouns.contains(one)
                opening.isPlural = opening.isPlural || isPlural(one)
            } else if placeWords.contains(one), opening.isPointed || opening.isFar || opening.isKind, word(1).map(whose.contains) == true {
                opening.isPointed = opening.isPointed || one != "ai"
            } else if !(opening.isKind && ["chamada", "chamado"].contains(one)) { break }
            opening.start += 1
        }
        // "Toca do Djavan" too, but not "De Volta pro Aconchego".
        if let one = word(), whose.contains(one), word(1) != nil,
           opening.start > range.lowerBound || word(2) == nil || words[opening.start].first?.isLowercase == true {
            opening.isWhose = true
            opening.start += 1
        }
        return opening
    }

    /// "Os", "essas", "músicas", "these": more than one, and any of them.
    private static func isPlural(_ word: String) -> Bool { word == "these" || word == "those" || word.hasSuffix("s") && word != "this" }

    /// "Ali", "na tela", "que está aparecendo", "over there": where a thing in view is, and nothing else.
    static func saysWhere(_ words: [String]) -> Bool {
        let all = ["it"] + words
        return !words.isEmpty && placeInView(all, all, all.startIndex..<all.endIndex)?.start == 1
    }

    /// Where the words at the end that say where it is begin.
    private static func placeInView(_ words: [String], _ folded: [String], _ range: Range<Int>) -> (start: Int, kind: PlaceKind)? {
        func rest(after index: Int, isAll set: Set<String>) -> Bool { folded[(index + 1)..<range.upperBound].allSatisfy(set.contains) }
        // "Que eu estou aqui" says who is there, and not that a thing is in view.
        if let that = range.dropFirst().first(where: {
            ["que", "that"].contains(folded[$0]) && rest(after: $0, isAll: inView) && folded[($0 + 1)..<range.upperBound].contains(where: beingInView.contains)
        }) { return (that, .clause) }
        let end = range.upperBound
        if range.count > 2, folded[end - 1] == "tela", folded[end - 2] == "da" { return (end - 2, .clause) }
        // A name is written with a capital: "Muhammad Ali".
        if var start = range.first(where: {
            placeWords.contains(folded[$0]) && words[$0].first?.isLowercase == true && rest(after: $0, isAll: placeDetails)
        }), folded[start] != "la" || start + 1 < end {
            let kind = start + 1 < end ? PlaceKind.clause : .word(folded[start])
            while start > range.lowerBound, ["bem", "logo", "over", "right", "up", "down"].contains(folded[start - 1]) { start -= 1 }
            return (start, kind)
        }
        let screen = [["na", "tela"], ["on", "the", "screen"]].first { range.count > $0.count && folded[range].suffix($0.count).elementsEqual($0) }
        return screen.flatMap { words[end - 1].first?.isLowercase == true ? (end - $0.count, .screen) : nil }
    }

    /// Whether these local actions are no more than this request: nothing, or opening this same search, which the
    /// grammar does by itself when the site is named.
    func covers(_ actions: [Action]) -> Bool {
        guard case let .openURL(url)? = actions.first, actions.count == 1 else { return actions.isEmpty }
        // The grammar searches the site named with the words as they came ("esse vídeo do …").
        return url == page || isPlaced && url.query() != nil && (page == nil || page?.host() == url.host())
    }

    /// Whether what `snapshot` lists may be it: any page, or the site's own when it was named.
    func mayBeListed(on snapshot: AccessibilitySnapshot) -> Bool {
        !isPlaced || Self.spoken(snapshot.windowTitle ?? "").contains(Self.spoken(site))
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
                && OrdinalTargeting.hasDuration(item, in: items, snapshot: snapshot, owned: owned)
                // Side by side with another one: a shelf of the page, not its list.
                && !items.contains { $0.element.id != item.element.id && OrdinalTargeting.sameRow($0.frame, item.frame) }
        }
        guard let first, !isUnderAnotherBlock(items[first], in: items, snapshot: snapshot),
              // A tree cut short may lack the mark of an ad, unless something after this item was read.
              !snapshot.truncated || items.contains(where: { $0.index > items[first].index }) else { return nil }
        return items[first].element
    }

    /// Whether `result` says anything like what was asked for, in its title or in its card (`ShownByName.resembles`).
    func resembles(_ result: ScreenElement, on snapshot: AccessibilitySnapshot) -> Bool {
        let item = ShownByName(snapshot).items.first { $0.element.id == result.id }
        return ShownByName.resembles(item ?? .init(element: result, title: Self.shownTitle(result), lines: []), query)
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
    static func shownTitle(_ element: ScreenElement) -> String { shownTitle(LocalTargetWords.visibleText(element) ?? "") }

    static func onOneLine(_ words: String) -> String {
        words.components(separatedBy: .controlCharacters).joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func shownTitle(_ words: String) -> String {
        let text = onOneLine(words), said = PageText.of(text)
        return said.endsWithLength ? said.withoutLength ?? text : text
    }

    /// A karaoke, cover or live version, by what its title says, when the name asked for does not say so.
    func isOtherVersion(_ title: String) -> Bool {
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
    private static let leadIns: Set<String> = asking.union(["versailles", "por", "favor", "please", "e", "ai", "entao"])
    /// "Você pode tocar …", and not "você toca violão?".
    private static let asking: Set<String> = ["pode", "podia", "poderia", "consegue"]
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
        "musica", "musicas", "cancao", "cancoes", "video", "videos", "clipe", "clipes", "clip", "clips", "song", "songs",
    ]
    private static let musicNouns: Set<String> = ["musica", "musicas", "cancao", "cancoes", "song", "songs"]
    private static let demonstratives: Set<String> = [
        "esse", "essa", "esses", "essas", "este", "esta", "estes", "estas", "aquele", "aquela", "aqueles", "aquelas",
        "this", "that", "these", "those",
    ]
    private static let farDemonstratives: Set<String> = ["aquele", "aquela", "aqueles", "aquelas", "that", "those"]
    private static let whose: Set<String> = ["do", "da", "de", "dos", "das", "of", "by", "from"]
    private static let placeWords: Set<String> = ["ali", "aqui", "ai", "la", "here", "there"]
    /// What may come after a place: "ali em cima", "aqui na tela", "aí do lado".
    private static let placeDetails: Set<String> = [
        "em", "no", "na", "do", "da", "de", "cima", "baixo", "embaixo", "lado", "meio", "canto", "direita", "esquerda", "tela",
        "on", "the", "screen", "left", "right", "top", "bottom", "side",
    ]
    /// All that is said of a thing in view: "que está aparecendo na tela", "que eu estou vendo ali", "that is showing on the screen".
    private static let inView: Set<String> = placeWords.union(placeDetails).union([
        "esta", "ta", "estao", "tao", "aparece", "aparecem", "aparecendo", "apareceu", "mostrando", "eu", "estou", "to", "vendo", "vejo",
        "minha", "frente", "agora", "is", "are", "i", "am", "im", "can", "see", "seeing", "showing", "shown", "up", "my", "now",
    ])
    /// What says that a thing is in view, and not only where somebody is.
    private static let beingInView: Set<String> = [
        "esta", "ta", "estao", "tao", "aparece", "aparecem", "aparecendo", "apareceu", "mostrando", "vendo", "vejo", "is", "are", "see", "seeing", "showing", "shown",
    ]
    /// Once more: right after the verb, or after the thing.
    private static let again: [[String]] = [["de", "novo"], ["outra", "vez"], ["mais", "uma", "vez"], ["novamente"], ["again"], ["once", "more"]]
    /// With nothing else, words that tell a place, another one, once more or the sound itself: no name, unless written as one.
    private static let nameless: Set<String> = placeWords.union(placeDetails).union([
        "at", "in", "corner", "canto", "direito", "esquerdo", "other", "another", "novamente", "vez", "uma", "once", "more", "tudo", "everything",
        "audio", "som", "sound",
    ])
    /// Words that point at something on the screen or in the player instead of naming it.
    private static let pointing: Set<String> = [
        "esse", "essa", "este", "esta", "isso", "isto", "aquele", "aquela", "this", "that", "it", "de", "novo", "again",
        "proximo", "proxima", "anterior", "qualquer", "outra", "outro", "next", "previous", "que", "tocar", "play",
        "mais", "menos", "alto", "alta", "baixo", "baixa", "do", "da", "desde", "o", "a", "comeco", "inicio", "louder", "pra", "para",
        "esquerda", "direita", "cima", "meio", "lado", "fim", "final", "left", "right", "top", "bottom", "middle",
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

    static func namesMedia(_ word: String) -> Bool { mediaNouns.contains(word) }

    /// "Esse aqui", "o outro": an answer that names nothing.
    static func isNameless(_ words: [String]) -> Bool { words.allSatisfy { pointing.contains($0) || nameless.contains($0) || mediaNouns.contains($0) || $0 == "one" } }

    static func terms(_ text: String) -> [String] {
        allWords(text).filter { !fillers.contains($0) }
    }
}
