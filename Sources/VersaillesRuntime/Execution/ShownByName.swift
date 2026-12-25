import Foundation
import VersaillesCore

/// The videos and songs the page in front already lists, to find the one a request names before any search is opened: by the words of
/// its title and by whose it is (the channel, the artist). Only a list of things that have a length: a page with the name
/// somewhere in a text has none of them.
struct ShownByName {
    struct Item: Equatable, Sendable {
        let element: ScreenElement
        /// Without its length, for the person to read.
        let title: String
        /// The short lines of its card: whose it is, how many saw it, when.
        let lines: [String]
        /// False for a card among others alike of which only a few show that they are videos: it is taken when pointed at.
        var isSure = true
        /// The page has the title and whose it is in one text: its last words may be the name of a channel.
        var isInOneText = false
    }

    enum Finding: Equatable {
        case one(Item)
        /// Two or more that the words fit as well: nobody can tell which was meant.
        case several([Item])
        case none
    }

    let items: [Item]
    /// Whether they are what the page lists: "o de baixo", with nothing named, is of something else where they are not.
    private(set) var isTheList = true
    /// Whether something bigger over them, or the first of them, may be a video or not.
    private(set) var isTopInDoubt = false

    init(_ items: [Item]) { self.items = items }

    init(_ snapshot: AccessibilitySnapshot) {
        items = ScreenLists.of(snapshot).once(.shown) {
            let list = OrdinalTargeting.playable(in: snapshot)
            let lines = OrdinalTargeting.lines(of: list, snapshot: snapshot)
            return zip(list, lines).compactMap { card, lines in
                // "Arroz em 10 minutos" is all of the title where the page reads no length after it.
                let title = card.shown ?? (card.isReadOut ? PlayByName.shownTitle(card.text) : PlayByName.onOneLine(card.text))
                return title.isEmpty ? nil : Item(element: card.element, title: title, lines: lines, isSure: card.isSure, isInOneText: card.isInOneText)
            }
        }
        isTheList = items.isEmpty || OrdinalTargeting.videosAreTheList(in: snapshot)
        isTopInDoubt = OrdinalTargeting.isInDoubt(1, on: snapshot)
    }

    /// The one `play` names. A name heard wrong is found by its sound ("Came Kit" for "KamiKit"), never a short word, which a sound
    /// apart is another one ("gato", "rato").
    func find(_ play: PlayByName) -> Finding {
        if let place = play.place {
            // The highest may be something that is not among them.
            guard play.namesTheKind || isTheList, place == .bottom || !isTopInDoubt else { return .none }
            return Offer.found(at: place, among: items.filter(\.isSure))
        }
        let name = PlayByName.terms(play.query)
        guard !name.isEmpty else { return .none }
        // A karaoke or a cover is not the song that was named, unless it was pointed at. No number is heard as another: "episódio 5" is not the 4.
        let numbers = Set(name.filter { Int($0) != nil })
        let items = items.filter { ($0.isSure || play.isPointed) && numbers.isSubset(of: Self.texts(of: $0).joined()) }
            .filter { play.isPointed || !play.isOtherVersion($0.title) || Set($0.lines.flatMap(PlayByName.terms)).isSuperset(of: name) }
        // One word is in the title of anything: alone, it is looked for inside one only when pointed at, or when it says what the video is about.
        let isAnywhere = name.count > 1 || play.isPointed || play.looksInside && name[0].count > 4
        // "Toca Oceano ali", "toca Kami Kite aqui": the place may be the end of the name. When nothing here is called so, it is where the thing
        // is, and the name without it is all of a title, of a part of it or of a line: "Vou estar ali" is not "Vou estar com você".
        let names = [name] + [play.nameBeforeThePlace.map(PlayByName.terms) ?? []].filter { !$0.isEmpty && $0 != name }
        var found: [(item: Item, distance: Double, name: [String])] = [], doubt = 0.08
        for one in names where found.isEmpty {
            found = items.compactMap { item in Self.distance(one, in: item, isAnywhere: isAnywhere && one == name, saysVideo: play.namesTheKind).map { (item, $0, one) } }
        }
        for one in names where found.isEmpty {
            found = items.compactMap { item in Self.looseDistance(one, to: item).map { (item, $0, one) } }
            doubt = 0.1
        }
        guard let best = found.map(\.distance).min() else { return .none }
        // What is written as it was said is in no doubt with what only sounds like it.
        var kept = found.filter { $0.distance <= (best == 0 ? 0 : best + doubt) }.map(\.item)
        if kept.count == 1 { return .one(kept[0]) }
        let plain = kept.filter { !play.isOtherVersion($0.title) }
        if !plain.isEmpty { kept = plain }
        // The same thing twice, or the thing itself was said and not only whose it is: any of them is it.
        if kept.count == 1 || kept.allSatisfy({ $0.title == kept[0].title }) { return .one(kept[0]) }
        if let thing = kept.first(where: { Self.isTheThing($0, found[0].name) }) { return .one(thing) }
        // "Esses vídeos da …": any of them, and there is no search to open.
        return play.isPlural && play.page == nil ? .one(kept[0]) : .several(kept)
    }

    /// Whether anything said sounds like something `item` shows. With nothing alike, the first result of a search is only a guess.
    static func resembles(_ item: Item, _ query: String) -> Bool {
        let name = PlayByName.terms(query)
        let texts = Self.texts(of: item)
        guard !name.isEmpty else { return true }
        if texts.contains(where: { !Set($0).isDisjoint(with: name) }) { return true }
        let said = (name + [name.joined()]).filter { $0.count >= 4 }.map { NameSound([$0]) }
        return texts.contains { words in
            Self.runs(words).contains { run in
                let sound = NameSound(run)
                return sound.count >= 4 && said.contains { $0.distance(to: sound) <= 0.3 }
            }
        }
    }

    // MARK: - Words and sounds

    /// How far what was said is from what the item shows, when each part of it is there, in the title or in a line of its card: 0 as
    /// written, more by the sound. Nil when any part is missing. Not `isAnywhere`: the name is all of the title, of a part of it or of a line,
    /// or whose "that KamiKit video" is, at the end of a card that has it all in one text.
    private static func distance(_ name: [String], in item: Item, isAnywhere: Bool, saysVideo: Bool) -> Double? {
        let texts = texts(of: item), whole = parts(of: item.title) + texts + (saysVideo ? ends(of: item) : [])
        if isAnywhere ? Set(texts.joined()).isSuperset(of: name) : whole.contains(name) { return 0 }
        let sounds = (isAnywhere ? texts.flatMap(runs) : whole).map { (words: $0, sound: NameSound($0)) }
        // From the end: how far the words from each one on are, in parts of up to three words.
        var rest = [Double?](repeating: nil, count: name.count + 1)
        rest[name.count] = 0
        for start in name.indices.reversed() {
            for end in (start + 1)...min(start + longestRun, name.count) {
                guard let after = rest[end], let near = nearest(Array(name[start..<end]), among: sounds) else { continue }
                rest[start] = min(rest[start] ?? 1, max(near, after))
            }
        }
        return rest[0].map { max($0, 0.01) }
    }

    /// The distance of the run of words that sounds like `part`; nil when none does.
    private static func nearest(_ part: [String], among runs: [(words: [String], sound: NameSound)]) -> Double? {
        if runs.contains(where: { $0.words == part }) { return 0 }
        let said = NameSound(part)
        guard said.count >= 4 else { return nil }
        return runs.compactMap { run -> Double? in
            let sounds = max(said.count, run.sound.count)
            guard run.sound.count >= 4, abs(said.count - run.sound.count) <= 2, !endApart(part, run.words) else { return nil }
            let distance = said.distance(to: run.sound)
            return distance <= (sounds <= 5 ? 0 : sounds == 6 ? 0.1 : 0.12) ? distance : nil
        }.min()
    }

    /// A name further away, in any order ("Kit Games" for "KamiKit"): only against a whole line of the card, as the name of a channel is.
    /// A word that both have says nothing of the others: "Marina Lima" is not "Marina Sena".
    private static func looseDistance(_ name: [String], to item: Item) -> Double? {
        guard name.count <= longestRun else { return nil }
        return (texts(of: item).dropFirst() + ends(of: item)).compactMap { line -> Double? in
            guard line.count <= longestRun else { return nil }
            let shown = line.filter { !name.contains($0) }, sound = NameSound(shown)
            guard sound.count >= 7 else { return nil }
            return orders(name.filter { !line.contains($0) }).filter { !endApart($0, shown) }.map(NameSound.init).filter { $0.count >= 7 }
                .map { $0.distance(to: sound) }.min().flatMap { $0 <= 0.21 ? $0 : nil }
        }.min()
    }

    /// Whether a word of one ends in "a" where the same word of the other ends in another vowel: "Marcelo" and "Marcela", "Fernanda Luz"
    /// and "Fernando Luz" are two people. Parted into other words ("Came Kit", "KamiKit"), only the last one tells.
    private static func endApart(_ said: [String], _ shown: [String]) -> Bool {
        let count = said.count == shown.count ? said.count : 1
        return zip(said.suffix(count), shown.suffix(count)).contains { one, two in
            guard let one = one.last, let two = two.last, "aeiou".contains(one), "aeiou".contains(two) else { return false }
            return (one == "a") != (two == "a")
        }
    }

    private static let longestRun = 3

    /// The title first, then the lines of the card, in normalized words.
    private static func texts(of item: Item) -> [[String]] { ([item.title] + item.lines).map(PlayByName.terms) }

    /// What may be whose it is, in a card with one text for all.
    private static func ends(of item: Item) -> [[String]] {
        guard item.isInOneText else { return [] }
        let title = PlayByName.terms(item.title)
        return (1...longestRun).filter { $0 < title.count }.map { Array(title.suffix($0)) }
    }

    /// "Djavan" and "Oceano" of "Djavan - Oceano (Ao Vivo)".
    private static func parts(of title: String) -> [[String]] {
        title.replacingOccurrences(of: " - ", with: "|").components(separatedBy: CharacterSet(charactersIn: "|–—:()[]•·\"“”")).map(PlayByName.terms)
    }

    /// Every run of one to three words.
    private static func runs(_ words: [String]) -> [[String]] {
        words.indices.flatMap { start in
            (1...longestRun).compactMap { start + $0 <= words.count ? Array(words[start..<(start + $0)]) : nil }
        }
    }

    private static func orders(_ words: [String]) -> [[String]] {
        guard words.count > 1 else { return [words] }
        return words.indices.flatMap { index in
            var rest = words
            let first = rest.remove(at: index)
            return orders(rest).map { [first] + $0 }
        }
    }

    /// Whether the words said are most of the title, less whose it is: "Easy On Me", and not only "Adele".
    private static func isTheThing(_ item: Item, _ name: [String]) -> Bool {
        let words = Set(PlayByName.terms(item.title)).subtracting(item.lines.flatMap(PlayByName.terms))
        return words.intersection(name).count * 2 > words.count
    }
}

// MARK: - Which one

extension ShownByName {
    /// "Qual deles: …?": what was offered, so that a short answer is taken without a model.
    struct Offer: Equatable, Sendable {
        let items: [Item]
        var titles: [String] { items.map(\.title) }

        /// How many are named in the question.
        static let named = 3
        /// What the text model is told was asked: the page's titles are not the assistant's words.
        static let neutralQuestion = "Which of the videos or songs listed on the screen?"

        func question(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
            SpokenMessages.whichToPlay(titles, naming: Self.named, preferredLanguages: preferredLanguages)
        }

        /// The one the answer says, by its place among those offered or by a name, as the screen shows it now. Nil for anything
        /// else: the model reads the answer.
        func picked(by answer: String, on snapshot: AccessibilitySnapshot) -> Item? {
            var left = ShownByName(snapshot).items
            let shown = titles.compactMap { title in left.firstIndex { $0.title == title }.map { left.remove(at: $0) } }
            guard shown.count == titles.count else { return nil }
            if let position = OrdinalReference.position(alone: answer) ?? Self.number(answer) ?? OrdinalReference.parse(answer)?.position {
                // "O último" of a question that names three of ten may be either.
                if position == OrdinalReference.last { return shown.count <= Self.named ? shown.last : nil }
                return shown.indices.contains(position - 1) ? shown[position - 1] : nil
            }
            if let place = Self.place(answer) {
                // All of them side by side: "o de baixo" is another one of those in view.
                return Self.at(place, among: shown) ?? (Self.rows(shown).count == 1 ? Self.at(place, among: ShownByName(snapshot).items) : nil)
            }
            // "O da direita", "esse aqui": a side is no name, whatever the titles say.
            guard Self.sides.isDisjoint(with: PlayByName.terms(answer)), !PlayByName.isNameless(PlayByName.answerWords(answer)) else { return nil }
            guard case let .one(item) = ShownByName(shown).find(PlayByName(answer: answer)) else { return nil }
            return item
        }
    }

    /// What the person is asked about for `play`, when the page lists more than one that fits, or none that sounds like what they pointed at.
    /// Of several things, never which.
    func offer(for play: PlayByName) -> Offer? { offer(for: play, having: find(play)) }

    /// `found`: what `find` said of the same `play`, for who has already asked.
    func offer(for play: PlayByName, having found: Finding) -> Offer? {
        switch found {
        case .one: return nil
        case let .several(items): return play.asksWhich ? Offer(items: items) : nil
        case .none: return play.asksWhich && play.isPointed && !items.isEmpty ? Offer(items: items) : nil
        }
    }
}

extension ShownByName.Offer {
    /// Whether `answer` says one of them by its number, its place or the whole of its title, and is no order of its own.
    func isNamed(by answer: String) -> Bool {
        let said = PlayByName.terms(answer)
        return OrdinalReference.position(alone: answer) != nil || Self.number(answer) != nil || Self.place(answer) != nil
            || titles.contains { PlayByName.terms($0) == said }
    }

    /// Whether `transcript` asks for something else to play, by a name that none of them has: "toca Djavan", asked which of the videos by
    /// somebody else. What may describe one of them ("o mais curto", "o do Davi") is an answer.
    func lacks(whatIsAskedIn transcript: Transcript) -> Bool {
        guard let play = PlayByName.read(transcript, front: nil), play.page != nil, play.isWritten else { return false }
        return ShownByName(items).find(PlayByName(answer: play.query)) == .none
    }

    /// "A 3", "número 2", "pode ser o 2", and "2" alone.
    private static func number(_ answer: String) -> Int? {
        [answer, PlayByName.answerWords(answer).joined(separator: " ")].lazy.compactMap { OrdinalReference.number(alone: $0, answers: true) }.first
    }

    /// "Mais alto", "põe mais baixo", "pra baixo", "a bit lower", "scroll down": how loud, or which way to go, and not where one of them is.
    /// "O mais pra baixo" and "the one down there" are.
    static func isAnAmountOrAWay(_ answer: String) -> Bool {
        var words = TextNormalizer.words(TextNormalizer.normalize(answer))[...]
        while words.count > 1, let last = words.last, ["por", "favor", "please", "ai", "agora", "now", "um", "pouco", "pouquinho"].contains(last) { words.removeLast() }
        guard let last = words.last else { return false }
        let before = words.dropLast().last
        if before == "mais", ["alto", "alta", "baixo", "baixa"].contains(last) { return true }
        guard !words.contains(where: ["o", "a", "os", "as", "esse", "essa", "este", "esta", "aquele", "aquela", "the", "this", "that", "1", "one"].contains) else { return false }
        return ["pra", "para"].contains(before) && ["baixo", "cima"].contains(last) || ["up", "down", "lower", "higher", "louder", "quieter"].contains(last)
    }

    /// "O de baixo", "o vídeo do meio", "pode ser o de cima", "the top one".
    private static func place(_ answer: String) -> ItemRequest.Place? {
        guard !isAnAmountOrAWay(answer) else { return nil }
        let bare = PlayByName.answerWords(answer).filter { !PlayByName.namesMedia($0) }.joined(separator: " ")
        for said in [answer, bare] {
            if case let .which(.place(place))? = ItemAnswer.read(said, for: .like, isOpen: false) { return place }
        }
        return nil
    }

    /// The place, in a request that says nothing else of which: "abre o de baixo", "toca o vídeo de cima", "the bottom one".
    static func place(askedFor text: String) -> ItemRequest.Place? {
        guard !isAnAmountOrAWay(text) else { return nil }
        let words = LocalTargetWords.trimCourtesy(TextNormalizer.words(TextNormalizer.normalize(text)))
        let said = words.first.map(OrdinalReference.isVerb) == true ? Array(words.dropFirst()) : words
        // "Toca baixo" is of an instrument, "coloca lá em cima" says where to put a thing, and "On Top" is a name.
        guard said.count > 1, ["o", "a", "no", "na", "the"].contains(said[0]), let place = place(said.joined(separator: " ")), place != .other else { return nil }
        return place
    }

    /// The one that is there, or all of those side by side there: which of them, only who asked knows.
    static func found(at place: ItemRequest.Place, among items: [ShownByName.Item]) -> ShownByName.Finding {
        if let item = at(place, among: items) { return .one(item) }
        let rows = rows(items)
        guard rows.count > 1, place == .top || place == .bottom else { return .none }
        return .several(place == .top ? rows[0] : rows[rows.count - 1])
    }

    private static let sides: Set<String> = ["esquerda", "direita", "esquerdo", "direito", "lado", "left", "right", "side"]

    /// The only one in the highest or in the lowest row, or the one with as many before it as after. In a grid the words fit several: nil.
    private static func at(_ place: ItemRequest.Place, among items: [ShownByName.Item]) -> ShownByName.Item? {
        let rows = rows(items)
        switch place {
        case .top: return rows.count > 1 && rows[0].count == 1 ? rows[0][0] : nil
        case .bottom: return rows.count > 1 && rows[rows.count - 1].count == 1 ? rows[rows.count - 1][0] : nil
        case .middle:
            let middle = rows.count == 1 ? rows[0] : rows.allSatisfy { $0.count == 1 } ? rows.map { $0[0] } : []
            return middle.count % 2 == 1 && middle.count > 1 ? middle[middle.count / 2] : nil
        case .other: return nil
        }
    }

    /// The items from top to bottom, those side by side together and from left to right. Empty when one has no place.
    private static func rows(_ items: [ShownByName.Item]) -> [[ShownByName.Item]] {
        let placed = items.compactMap { item in item.element.frame.map { (item: item, frame: $0) } }
        guard placed.count == items.count else { return [] }
        var rows: [[(item: ShownByName.Item, frame: Rect)]] = []
        for one in placed.sorted(by: { $0.frame.minY < $1.frame.minY }) {
            if let last = rows.last?.first, OrdinalTargeting.sameRow(last.frame, one.frame) { rows[rows.count - 1].append(one) } else { rows.append([one]) }
        }
        return rows.map { $0.sorted { $0.frame.minX < $1.frame.minX }.map(\.item) }
    }
}
