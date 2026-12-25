import Foundation
import VersaillesCore

// Two requests the screen answers without a model, by generic mechanisms only (never a site or an app by name):
// - "clica no primeiro resultado" / "click the second video": the Nth item of the page's main list;
// - "pesquisa receita de bolo" with no site named: the page's own search field.
// Both act locally only when nothing is ambiguous. Otherwise they say so, and the normal route (the Jev, with a
// shorter list for an ordinal) decides.

/// "o primeiro resultado", "the second video", "a última foto": which item of a list the person means, by position.
public struct OrdinalReference: Hashable, Sendable {
    public enum Noun: String, Hashable, Sendable {
        case result, video, link, photo, item
        /// An e-mail or a message: a row of the list when the page shows no link for it.
        case message
    }

    /// The position of "último"/"last": counted from the end of the list.
    public static let last = -1

    /// 1-based, or `last`.
    public var position: Int
    public var noun: Noun

    public init(position: Int, noun: Noun) {
        self.position = position
        self.noun = noun
    }

    /// The reference, when the whole request is "[verb] [the] <ordinal> <thing>" or "[verb] [the] <thing> number N",
    /// in Portuguese or English, with courtesy words around it. Nil for anything else ("fecha o primeiro vídeo",
    /// "clica no resultado", two requests in one).
    public static func parse(_ text: String) -> OrdinalReference? {
        var words = core(of: text)
        // "Coloca o vídeo 3", "volta pra música 2": of what plays, to put it on. "Coloca a segunda foto" is to put it somewhere.
        if let verb = words.first, putVerbs.contains(verb) {
            words = core(of: words.dropFirst().joined(separator: " "))
            guard words.contains(where: playedNouns.contains), !verb.hasPrefix("vol") || words.contains(where: { Int($0) != nil }) else { return nil }
        }
        if words.count >= 2, let noun = nouns[words[0]] {
            // "o vídeo número 3", "result number 2".
            let numbered = words.count >= 3 && ["numero", "number"].contains(words[1])
            let at = numbered ? 2 : 1
            if let position = Int(words[at]) ?? (numbered ? nil : ordinalWords[words[at]]), (1...20).contains(position) || position == last,
               ends(words.dropFirst(at + 1)) {
                return OrdinalReference(position: position, noun: noun)
            }
        }
        guard words.count >= 2, let position = ordinal(words[0]), let noun = nouns[words[1]] else { return nil }
        words.removeFirst(2)
        guard ends(words[...]) else { return nil }
        return OrdinalReference(position: position, noun: noun)
    }

    /// "O segundo", "abre o último": a position with nothing named. Only the request before says of what.
    public static func position(alone text: String) -> Int? {
        var words = core(of: text)
        while let first = words.first, ["e", "and", "agora", "now"].contains(first) { words.removeFirst() }
        while let first = words.first, fillerWords.contains(first) || verbs.contains(first) { words.removeFirst() }
        return words.count == 1 ? ordinal(words[0]) : nil
    }

    /// "O terceiro da lista", "abre o último", "the third on the page": a position with nothing named, in the list that is in front.
    static func position(inTheList text: String) -> Int? {
        if let position = position(alone: text) { return position }
        var words = core(of: text)
        // Whatever is done with it: "coloca o terceiro da lista", "roda o último da página".
        if let verb = words.first, putVerbs.contains(verb) || playVerbs.contains(verb) { words = core(of: words.dropFirst().joined(separator: " ")) }
        if words.count > 2, words[1] == "1" { words.remove(at: 1) }
        return words.count > 1 && ends(words.dropFirst()) ? ordinal(words[0]) : nil
    }

    /// "A 3", "toca o 2", "número 3", "play number 3": one of a list by its number, of the first ten. Anywhere else a number with neither the
    /// article nor "número" is any word ("toca 3"); what `answers` which of them needs none.
    public static func number(alone text: String, answers: Bool = false) -> Int? {
        var words = LocalTargetWords.trimCourtesy(TextNormalizer.words(TextNormalizer.normalize(text)))
        if let first = words.first, putVerbs.contains(first) || ["toca", "toque", "tocar", "play"].contains(first) { words.removeFirst() }
        var isMarked = answers
        for mark in [["o", "a", "the"], ["numero", "number"]] {
            guard let first = words.first, mark.contains(first) else { continue }
            words.removeFirst()
            isMarked = true
        }
        // "The one": the number words are read as digits.
        guard isMarked, words.count == 1, let number = Int(words[0]), (1...10).contains(number),
              number > 1 || !text.lowercased().contains("the one") else { return nil }
        return number
    }

    /// The words without courtesy, the verb and the articles in front.
    private static func core(of text: String) -> [String] {
        var words = LocalTargetWords.trimCourtesy(TextNormalizer.words(TextNormalizer.normalize(text)))
        // "e-mail" is read as two words.
        if let at = words.indices.dropLast().first(where: { words[$0] == "e" && ["mail", "mails"].contains(words[$0 + 1]) }) {
            words.replaceSubrange(at...(at + 1), with: ["email"])
        }
        guard !words.isEmpty else { return [] }
        if verbs.contains(words[0]) { words.removeFirst() }
        var fillers = 0
        while let first = words.first, fillerWords.contains(first), fillers < 3 {
            words.removeFirst()
            fillers += 1
        }
        return words
    }

    /// "Abre", "clica", "toca", "coloca", "open": what goes before the thing to open or to play.
    static func isVerb(_ word: String) -> Bool { verbs.contains(word) || putVerbs.contains(word) }

    private static func ends(_ rest: ArraySlice<String>) -> Bool {
        let rest = rest.first == "ai" ? rest.dropFirst() : rest
        return rest.isEmpty || trailingPlaces.contains(Array(rest)) || PlayByName.saysWhere(Array(rest))
    }

    private static let verbs: Set<String> = [
        "clica", "clique", "clicar", "abre", "abra", "abrir", "toca", "toque", "tocar", "entra", "entre", "entrar",
        "seleciona", "selecione", "selecionar", "escolhe", "escolha", "aperta", "aperte", "vai", "va", "assiste",
        "assista", "click", "open", "play", "select", "choose", "pick", "tap", "press", "go", "watch",
    ]
    /// What is put on is played: "coloca o segundo vídeo".
    private static let putVerbs: Set<String> = ["coloca", "coloque", "colocar", "bota", "bote", "botar", "poe", "ponha", "put", "volta", "volte", "voltar"]
    private static let playVerbs: Set<String> = ["roda", "rode", "rodar", "assistir", "mostra", "mostre", "ver", "show", "start"]
    private static let playedNouns: Set<String> = ["video", "musica", "song"]
    private static let fillerWords: Set<String> = [
        "no", "na", "em", "o", "a", "ao", "pro", "pra", "para", "on", "the", "to", "in", "into",
    ]
    private static let nouns: [String: Noun] = [
        "resultado": .result, "result": .result, "video": .video, "link": .link, "item": .item,
        "foto": .photo, "imagem": .photo, "photo": .photo, "picture": .photo, "image": .photo,
        "musica": .item, "song": .item,
        // "The second one": the number words are read as digits.
        "one": .item, "1": .item,
        "noticia": .result, "artigo": .result, "article": .result, "story": .result,
        "email": .message, "mensagem": .message, "message": .message,
    ]
    private static let trailingPlaces: Set<[String]> = {
        let here = ["da", "dessa", "desta", "nessa", "nesta", "na"].flatMap { of in ["lista", "pagina", "busca", "pesquisa", "tela"].map { [of, $0] } }
        return Set(here + ["on", "in", "from", "of"].flatMap { of in ["the", "this"].flatMap { the in ["page", "list", "screen"].map { [of, the, $0] } } })
    }()
    private static let ordinalWords: [String: Int] = [
        "primeiro": 1, "primeira": 1, "segundo": 2, "segunda": 2, "terceiro": 3, "terceira": 3,
        "quarto": 4, "quarta": 4, "quinto": 5, "quinta": 5, "sexto": 6, "sexta": 6, "setimo": 7, "setima": 7,
        "oitavo": 8, "oitava": 8, "nono": 9, "nona": 9, "decimo": 10, "decima": 10,
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8,
        "ninth": 9, "tenth": 10,
        "ultimo": last, "ultima": last, "last": last,
    ]

    /// "primeiro", "first", "1º", "2o", "3rd".
    private static func ordinal(_ word: String) -> Int? {
        if let value = ordinalWords[word] { return value }
        let digits = word.prefix { $0.isNumber }
        guard let number = Int(digits), (1...10).contains(number) else { return nil }
        return ["º", "ª", "o", "a", "st", "nd", "rd", "th"].contains(String(word.dropFirst(digits.count))) ? number : nil
    }
}

/// How an ordinal closes on the screen in front.
public enum OrdinalTargetResolution: Hashable, Sendable {
    /// One clear item: click it locally.
    case target(ElementID)
    /// More than one reading is possible, or the screen does not show enough to be sure: the Jev chooses among
    /// `candidates` (a clean list in reading order: no ad, no page link such as "skip to content" or a cookie banner).
    case ambiguous(candidates: [ElementID], reason: OrdinalAmbiguity)
    /// The list has fewer items than the position asked ("o quinto" of three): there is nothing to choose.
    case tooFew(available: Int)
    /// No list on the screen: the normal route decides.
    case noCandidates
}

public enum OrdinalAmbiguity: String, Hashable, Sendable {
    /// An item marked as an ad (sponsored, promoted) sits at or above the asked one.
    case advertisement
    /// Items side by side in rows: "the first" has no single reading order.
    case grid
    /// Two lists of comparable weight: the person may mean either.
    case competingLists
    /// The page does not show a list the way a results list looks (a title with its source line under it, an even
    /// spacing), the tree was cut, or "video" has no sign of media: not sure enough to click alone.
    case unclear
}

/// Picks the Nth item of the page's main list from the accessibility snapshot: the links whose text reads like a
/// title, in the column that holds most of them, in reading order (rows first, then left to right), keeping only
/// the larger titles when the list mixes titles with smaller links (source, channel) under them.
///
/// A list of videos or photos is read by its pictures first: large links or images repeated at one size, each with
/// the title beside or under it (`mediaItems`). There the title, the picture and the lines around are one item.
///
/// Pure: no accessibility call, no clock. The rule is "local only without doubt". An ad at or above the asked item,
/// a grid, two lists alike, a list that does not look like results, a cut tree: all go to the Jev with a clean
/// list (no ad, no page-level link). A list shorter than the position asked is said, not guessed.
public struct OrdinalTargeting: Sendable {
    /// Candidates handed to the Jev when the target is not clear.
    public var maxCandidates = 12

    public init(maxCandidates: Int = 12) {
        self.maxCandidates = maxCandidates
    }

    struct Candidate {
        /// What is clicked.
        var element: ScreenElement
        /// Where the item sits in the list: the picture of a media item, the link of any other.
        var frame: Rect
        var text: String
        var index: Int
        /// The picture of a media item.
        var picture: ScreenElement?
        /// The title of a media item, when it has one.
        var title: ScreenElement?
        /// The words end with the length the page reads after the title, and not with a time the title itself says.
        var isReadOut = false
        /// A length is on its picture, on a line of its own or after its title.
        var hasLength = false
        /// A video by its own length, or by that of most of the cards made like it.
        var isSure = true
        /// Of the same make, and by its words a channel or a playlist.
        var isGroup = false
        /// Its title, where the words of the element are not that: a card that is one link has all that is on it for a name.
        var shown: String?
        /// Whose it is may be the end of `shown`: the page has it all in one text.
        var isInOneText = false

        /// The picture and the title together: what is next to it belongs to the item.
        var extent: Rect {
            guard let other = title?.frame else { return frame }
            let x = min(frame.minX, other.minX), y = min(frame.minY, other.minY)
            return Rect(x: x, y: y, width: max(frame.maxX, other.maxX) - x, height: max(frame.maxY, other.maxY) - y)
        }

        /// Where a click means this item.
        var areas: [Rect] { [frame, element.frame, picture?.frame, title?.frame].compactMap { $0 } }
    }

    public func resolve(_ reference: OrdinalReference, on snapshot: AccessibilitySnapshot) -> OrdinalTargetResolution {
        items(reference, on: snapshot).resolution
    }

    /// Why the screen did not settle the item asked for, for the log. Nil when it did.
    func giveUp(_ reference: OrdinalReference, on snapshot: AccessibilitySnapshot) -> OrdinalGiveUp? {
        let (resolution, list, cause) = items(reference, on: snapshot)
        if case .target = resolution { return nil }
        let places = ListInSight(list.map(\.element), in: snapshot)?.places ?? []
        return OrdinalGiveUp(
            cause: cause ?? .noList, position: reference.position, noun: reference.noun, items: list.count,
            timed: Self.timedTitles(in: snapshot).count, columns: Self.columns(list).count,
            ads: Self.advertisementIndexes(in: list, snapshot: snapshot).count,
            hidden: places.count { $0 == .hidden }, unclear: places.count { $0 == .unclear },
            isCut: snapshot.truncated, leftOut: snapshot.offscreenLeftOut == true)
    }

    /// The areas of the items a click may mean for this reference: the one chosen, or those left to choose from.
    func clickAreas(_ reference: OrdinalReference, on snapshot: AccessibilitySnapshot) -> [Rect] {
        let (resolution, list, _) = items(reference, on: snapshot)
        let chosen: Set<ElementID>
        switch resolution {
        case let .target(id): chosen = [id]
        case let .ambiguous(candidates, _): chosen = Set(candidates)
        case .tooFew, .noCandidates: return []
        }
        return list.filter { chosen.contains($0.element.id) }.flatMap(\.areas)
    }

    private func items(
        _ reference: OrdinalReference, on snapshot: AccessibilitySnapshot
    ) -> (resolution: OrdinalTargetResolution, list: [Candidate], cause: OrdinalGiveUp.Cause?) {
        var cause: OrdinalGiveUp.Cause?
        // Titles a page reads out with each one's length are videos or songs, drawn with or without a picture the
        // tree shows. The length says so, so their spacing need not.
        let headed = Self.readTitles(in: snapshot), timed = headed.filter { !$0.isGroup }
        // Videos among results or headlines, or behind a menu, are not what "o primeiro resultado" counts: nothing here tells what is.
        if [.result, .item].contains(reference.noun), Self.isOfAnotherList(on: snapshot) { return (.noCandidates, [], .competingLists) }
        // One that may be a video, or may be an ad, before the asked one: the model reads the whole page.
        if reference.noun == .video || [.result, .item].contains(reference.noun) && Self.playable(in: snapshot).count > 1,
           Self.isInDoubt(reference.position, on: snapshot) { return (.noCandidates, [], .blockAbove) }
        if reference.noun == .video && !timed.isEmpty || [.result, .item].contains(reference.noun) && timed.count >= 2 {
            return (closeGrid(reference, headed, isTimed: true, on: snapshot, &cause)
                ?? close(reference, timed, isStructured: true, isTimed: true, on: snapshot, &cause), timed, cause)
        }
        let media = Self.mediaItems(in: snapshot)
        let cards = [.video, .result, .item].contains(reference.noun) ? Self.videoCards(in: snapshot) : []
        if let resolution = closeGrid(reference, cards, isTimed: false, on: snapshot, &cause) {
            return (resolution, cards.filter { !$0.isGroup }, cause)
        }
        func byPictures() -> (OrdinalTargetResolution, [Candidate], OrdinalGiveUp.Cause?) {
            (close(reference, media, isStructured: true, on: snapshot, &cause), media, cause)
        }
        // Pictures with no sign of video among them are banners or photos, not the list asked for.
        if reference.noun == .photo { return media.isEmpty ? (.noCandidates, [], .noList) : byPictures() }
        // A mail program lists its messages as rows with no link in them.
        if reference.noun == .message {
            let rows = Self.messageRows(in: snapshot)
            if !rows.isEmpty { return (close(reference, rows, isStructured: true, on: snapshot, &cause), rows, cause) }
        }
        if reference.noun == .video, !cards.isEmpty || Self.haveMediaSignal(media, snapshot: snapshot) {
            return byPictures()
        }
        let all = Self.readingOrder(Self.titleLinks(in: snapshot))
        // Titles are drawn larger than the source or channel links under them.
        let (titles, twoLevels) = Self.larger(all)
        let byTitles = close(reference, titles, isStructured: twoLevels, on: snapshot, &cause)
        if case .target = byTitles { return (byTitles, titles, nil) }
        // Cards that all carry a title are a results list too, however the links alone look.
        if reference.noun != .video, !media.isEmpty, media.allSatisfy({ $0.title != nil }) || titles.isEmpty {
            return byPictures()
        }
        return (byTitles, titles, cause)
    }

    /// Whether the page shows videos that are not its list (`videosAreTheList`).
    static func isOfAnotherList(on snapshot: AccessibilitySnapshot) -> Bool { playable(in: snapshot).count > 1 && !videosAreTheList(in: snapshot) }

    /// The asked item of one list: the main column of `found`, local only without doubt. `cause` says why it was not.
    private func close(
        _ reference: OrdinalReference, _ found: [Candidate], isStructured: Bool, isTimed: Bool = false,
        on snapshot: AccessibilitySnapshot, _ cause: inout OrdinalGiveUp.Cause?
    ) -> OrdinalTargetResolution {
        guard !found.isEmpty else {
            cause = .noList
            return .noCandidates
        }
        let ordered = Self.readingOrder(found)
        // A row of cards further down the page does not change which one is the first.
        if isTimed, let start = Self.clearStart(of: ordered, for: reference) {
            var ignored: OrdinalGiveUp.Cause?
            let resolution = close(reference, column: start, isStructured: isStructured, isTimed: isTimed, on: snapshot, &ignored)
            if case .target = resolution { return resolution }
        }
        func ambiguous(_ reason: OrdinalAmbiguity, _ why: OrdinalGiveUp.Cause) -> OrdinalTargetResolution {
            cause = why
            return self.ambiguous(reference, Self.withoutAds(ordered, in: snapshot), reason)
        }
        if Self.isGrid(ordered) { return ambiguous(.grid, .grid) }
        // The main list is the column holding most items. A second column of comparable weight makes it unclear.
        let columns = Self.columns(ordered).sorted { $0.count > $1.count }
        if columns.count > 1, columns[1].count >= 2, columns[1].count * 2 > columns[0].count {
            return ambiguous(.competingLists, .competingLists)
        }
        return close(reference, column: Self.readingOrder(columns[0]), isStructured: isStructured, isTimed: isTimed, on: snapshot, &cause)
    }

    /// The asked one of videos laid out in rows and columns, which have one order: along each row, from the top. Nil when they are not laid
    /// out so as far as the asked one, or some of the cards may be something else.
    private func closeGrid(
        _ reference: OrdinalReference, _ layout: [Candidate], isTimed: Bool, on snapshot: AccessibilitySnapshot, _ cause: inout OrdinalGiveUp.Cause?
    ) -> OrdinalTargetResolution? {
        guard layout.allSatisfy(\.isSure), let grid = Self.grid(of: layout) else { return nil }
        var why: OrdinalGiveUp.Cause?
        let videos = grid.items.filter { !$0.isGroup }
        let resolution = close(reference, column: videos, isStructured: true, isTimed: isTimed, isGrid: true, on: snapshot, &why)
        // Of the first rows alone, neither the end of the list nor how many it has is known.
        if !grid.isWhole {
            guard reference.position != OrdinalReference.last, case .target = resolution else { return nil }
        }
        cause = why
        return resolution
    }

    /// The rows of cards of one make from the top: as many in each as in the fullest, at the same places across and with their tops together.
    /// `isWhole` when that is all of them; the last row may have fewer. Nil when the first row is no such row, or most of the page is laid out
    /// in another way. One or two drawn bigger over the rows come before them; from a bigger one beside or among the rows on, no order is sure.
    private static func grid(of layout: [Candidate]) -> (items: [Candidate], isWhole: Bool)? {
        // By their pictures, the cards of the size most have. With about as many of another, nobody can tell which are meant.
        var cards = layout, heads: [Candidate] = [], end = Double.infinity
        if layout.allSatisfy({ $0.picture != nil }) {
            let frames = layout.map(\.frame), made = frames.map { frame in frames.count { alike($0, frame) } }
            guard let most = made.indices.max(by: { made[$0] < made[$1] }).map({ frames[$0] }) else { return nil }
            cards = layout.filter { alike($0.frame, most) }
            guard (layout.count - cards.count) * 2 <= cards.count, let top = cards.map(\.frame.minY).min() else { return nil }
            let own = Set(cards.map(\.element.id)), widest = cards.map(\.frame.size.width).max() ?? 0
            let bigger = layout.filter { !own.contains($0.element.id) && $0.frame.size.width > widest }
            heads = readingOrder(bigger.filter { $0.extent.maxY <= top + 8 })
            end = bigger.filter { $0.extent.maxY > top + 8 }.map(\.frame.minY).min() ?? .infinity
        }
        var rows: [[Candidate]] = []
        for card in readingOrder(cards) {
            if let first = rows.last?.first, sameRow(first.frame, card.frame) { rows[rows.count - 1].append(card) } else { rows.append([card]) }
        }
        guard let fullest = rows.max(by: { $0.count < $1.count }), fullest.count > 1 else { return nil }
        func isLaidOut(_ row: [Candidate]) -> Bool {
            zip(row, fullest).allSatisfy { abs($0.frame.minX - $1.frame.minX) <= 24 && abs($0.frame.minY - row[0].frame.minY) <= 12 }
        }
        let full = rows.prefix { $0.count == fullest.count && isLaidOut($0) && $0[0].frame.maxY <= end + 8 }, rest = rows.dropFirst(full.count)
        let isWhole = end == .infinity && (rest.isEmpty || rest.count == 1 && rest.allSatisfy(isLaidOut))
        let inRows = rows.filter { $0.count == fullest.count && isLaidOut($0) }.count * fullest.count
        guard !full.isEmpty, isWhole || (cards.count - inRows) * 2 <= inRows else { return nil }
        return (heads + (full + (isWhole ? Array(rest) : [])).flatMap { $0 }, isWhole)
    }

    private static func alike(_ lhs: Rect, _ rhs: Rect) -> Bool {
        func isNear(_ lhs: Double, _ rhs: Double) -> Bool { min(lhs, rhs) >= 0.75 * max(lhs, rhs) }
        return isNear(lhs.size.width, rhs.size.width) && isNear(lhs.size.height, rhs.size.height)
    }

    private func ambiguous(_ reference: OrdinalReference, _ list: [Candidate], _ reason: OrdinalAmbiguity) -> OrdinalTargetResolution {
        // "Last" chooses from the end of a long list.
        let kept = reference.position == OrdinalReference.last
            ? Array(list.suffix(max(1, maxCandidates))) : Array(list.prefix(max(1, maxCandidates)))
        return .ambiguous(candidates: kept.map(\.element.id), reason: reason)
    }

    /// The list without its ads: what the Jev is shown.
    private static func withoutAds(_ list: [Candidate], in snapshot: AccessibilitySnapshot) -> [Candidate] {
        let ads = advertisementIndexes(in: list, snapshot: snapshot)
        let kept = list.enumerated().filter { !ads.contains($0.offset) }.map(\.element)
        return kept.isEmpty ? list : kept
    }

    /// The items from the top that are one under another, each alone in its row, when the asked one is among them and no
    /// other column of the page has more items. Nil when that is the whole list, or when counting from the end.
    private static func clearStart(of ordered: [Candidate], for reference: OrdinalReference) -> [Candidate]? {
        guard reference.position != OrdinalReference.last, let first = ordered.first else { return nil }
        func isInColumn(_ item: Candidate) -> Bool { abs(item.frame.minX - first.frame.minX) <= 24 }
        let start = ordered.prefix { item in
            isInColumn(item) && !ordered.contains { $0.element.id != item.element.id && sameRow($0.frame, item.frame) }
        }
        guard start.count < ordered.count, start.count >= max(2, reference.position),
              let most = columns(ordered).map(\.count).max(), ordered.count(where: isInColumn) >= most else { return nil }
        return Array(start)
    }

    private func close(
        _ reference: OrdinalReference, column: [Candidate], isStructured: Bool, isTimed: Bool, isGrid: Bool = false,
        on snapshot: AccessibilitySnapshot, _ cause: inout OrdinalGiveUp.Cause?
    ) -> OrdinalTargetResolution {
        var list = column
        func ambiguous(_ list: [Candidate], _ reason: OrdinalAmbiguity, _ why: OrdinalGiveUp.Cause) -> OrdinalTargetResolution {
            cause = why
            return self.ambiguous(reference, list, reason)
        }
        func clean(_ list: [Candidate]) -> [Candidate] { Self.withoutAds(list, in: snapshot) }
        if !isGrid, zip(list, list.dropFirst()).contains(where: { Self.sameRow($0.frame, $1.frame) }) {
            return ambiguous(clean(list), .grid, .grid)
        }
        // One item alone is no list to count in.
        if list.count < 2 { return ambiguous(clean(list), .unclear, .oneItem) }
        var ads = Self.advertisementIndexes(in: list, snapshot: snapshot)
        // Ads that each carry their own mark are not counted ("o primeiro resultado" is the first after them). A mark
        // above an item may head a block of ads whose others say nothing: then nothing is counted here.
        if [.result, .video].contains(reference.noun), !ads.isEmpty, Self.marksAreOfTheirOwnItems(ads, in: list, snapshot: snapshot) {
            list = list.enumerated().filter { !ads.contains($0.offset) }.map(\.element)
            ads = []
            if list.isEmpty {
                cause = .onlyAds
                return .noCandidates
            }
        }
        // Scrolled part of the way, the person counts what they see: not what went past the top, nor what a header or a
        // bar that stays in place covers. With nothing hidden, the items below the fold count too.
        let whole = list
        let places = ListInSight(list.map(\.element), in: snapshot)?.places ?? []
        // What may be covered matters down to the asked item: something over the fifth one leaves the first where it is.
        if let doubt = places.firstIndex(of: .unclear),
           reference.position == OrdinalReference.last || places[..<doubt].count(where: { $0 == .inSight }) < reference.position {
            return ambiguous(clean(list), .unclear, .covered)
        }
        let isScrolled = places.contains(.hidden)
        if isScrolled {
            let kept = places.indices.filter { places[$0] == .inSight }
            guard !kept.isEmpty else { return ambiguous(clean(list), .unclear, .nothingInSight) }
            // An unmarked ad may follow a mark that is out of sight.
            if ads.contains(where: { places[$0] == .hidden }) { return ambiguous(clean(kept.map { list[$0] }), .advertisement, .adOutOfSight) }
            list = kept.map { whole[$0] }
            ads = Set(kept.indices.filter { ads.contains(kept[$0]) })
        }
        let isLast = reference.position == OrdinalReference.last
        let position = isLast ? list.count : reference.position
        // The rest of the page was not read: neither the last item nor how many there are is known.
        if snapshot.offscreenLeftOut == true, isLast || position > list.count {
            return ambiguous(clean(list), .unclear, .restNotRead)
        }
        if isScrolled, position > list.count { return ambiguous(clean(list), .unclear, .pastWhatIsInSight) }
        guard position <= list.count else {
            let available = list.count - ads.count
            guard available > 0 else { return ambiguous(list, .advertisement, .onlyAds) }
            cause = .tooFew
            return .tooFew(available: available)
        }
        // An ad at or above the asked place: the asked item is not the one the person sees as "the Nth result".
        // Counted from the end, only an ad in that very place matters.
        if ads.contains(where: { isLast ? $0 == position - 1 : $0 < position }) {
            return ambiguous(clean(list), .advertisement, .adAbove)
        }
        // A truncated tree may lack the markers, the first items or the ad above them. The cut takes the end of
        // the tree: with a title of the list read after the asked one, all of that one and what precedes it is here.
        if snapshot.truncated,
           !((isTimed || isGrid) && !isLast && whole.contains { $0.index > list[position - 1].index }) {
            return ambiguous(clean(list), .unclear, .cut)
        }
        // Without a title-and-source structure nothing tells a result from a page link ("Skip to content", a cookie
        // banner): the Jev reads them.
        guard isStructured else { return ambiguous(clean(list), .unclear, .noStructure) }
        guard isTimed || isGrid || Self.spacingIsEven(whole) else { return ambiguous(clean(list), .unclear, .unevenSpacing) }
        let target = list[position - 1]
        // A block of related questions or searches above it: whether its lines count is not clear.
        if Self.hasAsideBlock(above: target, in: list, snapshot: snapshot) { return ambiguous(clean(list), .unclear, .blockAbove) }
        if reference.noun == .video, !isTimed, !isGrid, !Self.hasDuration(target, in: whole, snapshot: snapshot),
           !Self.videoCards(in: snapshot).contains(where: { $0.element.id == target.element.id && $0.isSure && !$0.isGroup }) {
            return ambiguous(clean(list), .unclear, .noDuration)
        }
        return .target(target.element.id)
    }

    /// Rows of one size under one another, each with two lines of text or more: the messages of a mail program. A
    /// sidebar of folders has one line a row.
    static func messageRows(in snapshot: AccessibilitySnapshot) -> [Candidate] {
        let byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var texts: [ElementID: [(y: Double, text: String)]] = [:]
        for element in snapshot.elements where element.role == .staticText {
            guard let frame = element.frame,
                  let text = LocalTargetWords.visibleText(element) ?? element.value, !text.isEmpty else { continue }
            var parent = element.parent
            for _ in 0..<4 {
                guard let id = parent, let ancestor = byID[id] else { break }
                if ancestor.role == .row { texts[id, default: []].append((frame.minY, text)); break }
                parent = ancestor.parent
            }
        }
        return snapshot.elements.enumerated().compactMap { index, element in
            guard element.role == .row, element.isEnabled, let frame = element.frame, frame.size.height > 0,
                  let lines = texts[element.id], Set(lines.map(\.y)).count >= 2,
                  !isInPageLevelPart(element, byID: byID) else { return nil }
            return Candidate(element: element, frame: frame, text: lines.map(\.text).joined(separator: " "), index: index)
        }
    }

    // MARK: - Candidates

    /// Words of the role of an ancestor that mark a part of the page that is not its content.
    static let pageLevelParts = ["navigation", "banner", "contentinfo", "complementary", "dialog", "alert", "toolbar", "menu", "tablist"]

    /// Enabled links with a frame whose own text reads like a title (three words or fifteen characters): navigation
    /// ("Início", "Entrar") and bare thumbnails are left out, and so is anything inside a navigation, banner, footer,
    /// side, dialog or toolbar part of the page (a cookie banner, "skip to content"). The same text twice in one
    /// row is one item.
    static func titleLinks(in snapshot: AccessibilitySnapshot) -> [Candidate] {
        ScreenLists.of(snapshot).once(.titleLinks) { findTitleLinks(in: snapshot) }
    }

    private static func findTitleLinks(in snapshot: AccessibilitySnapshot) -> [Candidate] {
        let byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [Candidate] = [], placed: [[String]: [Rect]] = [:]
        for (index, element) in snapshot.elements.enumerated() {
            guard element.role == .link, element.isEnabled, let frame = element.frame,
                  frame.size.width > 0, frame.size.height > 0,
                  let text = LocalTargetWords.visibleText(element) else { continue }
            let words = PageText.of(text).words
            guard words.count >= 3 || text.count >= 15 else { continue }
            guard !isInPageLevelPart(element, byID: byID) else { continue }
            if placed[words]?.contains(where: { sameRow($0, frame) }) == true { continue }
            placed[words, default: []].append(frame)
            result.append(Candidate(element: element, frame: frame, text: text, index: index))
        }
        return result
    }

    /// The items of a list of videos or photos: large links or images outside the page's own parts, two or more of
    /// one size in a column or a row, each with the title beside or under it. Empty when the page has no such list.
    static func mediaItems(in snapshot: AccessibilitySnapshot) -> [Candidate] {
        ScreenLists.of(snapshot).once(.media) { pictures(in: snapshot).repeated }
    }

    /// Those of a size that repeats, and those of a size of their own. `pressable`: a button or a group that takes a press may be the card too.
    private static func pictures(in snapshot: AccessibilitySnapshot, pressable: Bool = false) -> (repeated: [Candidate], alone: [Candidate]) {
        let byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var blocks: [(element: ScreenElement, frame: Rect, index: Int)] = []
        for (index, element) in snapshot.elements.enumerated() {
            let isPressed = element.role == .link || pressable && (element.role == .button || element.role == .group && element.actions.contains("AXPress"))
            guard isPressed || element.role == .image, element.isEnabled, let frame = element.frame, frame.size.width >= 100, frame.size.height >= 56,
                  frame.size.height >= 80 || !isPressed || !reads(asTitle: element),
                  !isInPageLevelPart(element, byID: byID) else { continue }
            blocks.append((element, frame, index))
        }
        // An image drawn inside a link is that link, and what holds a link or an image is no card of its own.
        blocks = blocks.filter { block in
            block.element.role == .link || !blocks.contains { other in
                other.element.id != block.element.id && (block.element.role == .image ? other.element.role != .image && other.frame.contains(block.frame.center)
                    : other.index > block.index && other.frame.size.height <= block.frame.size.height && block.frame.contains(other.frame.center))
            }
        }
        let all = blocks.map(\.frame)
        let isRepeated = all.indices.map { place in
            all.indices.contains { other in
                other != place && alike(all[other], all[place]) && (abs(all[other].minX - all[place].minX) <= 24 || sameRow(all[other], all[place]))
            }
        }
        guard isRepeated.count(where: { $0 }) >= 2 else { return ([], []) }
        let pictures = Set(blocks.indices.filter { isRepeated[$0] }.map { blocks[$0].element.id })
        let titles = titleLinks(in: snapshot).filter { !pictures.contains($0.element.id) }, frames = titles.map(\.frame), places = blocks.map(\.frame)
        func item(_ block: (element: ScreenElement, frame: Rect, index: Int)) -> Candidate {
            let near = frames.indices.filter { title in
                titles[title].element.id != block.element.id && (isUnder(frames[title], block.frame) || isBeside(frames[title], block.frame)
                    // Under another picture, it is the title of that one.
                    && !places.contains { $0 != block.frame && isUnder(frames[title], $0) })
            }
            let title = near.min { (frames[$0].minY, frames[$0].minX) < (frames[$1].minY, frames[$1].minX) }.map { titles[$0] }
            return Candidate(
                element: title?.element ?? block.element, frame: block.frame,
                text: title?.text ?? LocalTargetWords.visibleText(block.element) ?? "",
                index: block.index, picture: block.element, title: title?.element
            )
        }
        return (blocks.indices.filter { isRepeated[$0] }.map { item(blocks[$0]) }, blocks.indices.filter { !isRepeated[$0] }.map { item(blocks[$0]) })
    }

    /// Beside the picture, within its height.
    private static func isBeside(_ title: Rect, _ picture: Rect) -> Bool {
        title.center.y >= picture.minY && title.center.y <= picture.maxY
            && max(title.minX - picture.maxX, picture.minX - title.maxX) >= -8
            && max(title.minX - picture.maxX, picture.minX - title.maxX) <= 60
    }

    /// Right under it, within its width.
    static func isUnder(_ title: Rect, _ picture: Rect) -> Bool {
        title.minY - picture.maxY >= -8 && title.minY - picture.maxY <= 80 && title.center.x >= picture.minX && title.minX <= picture.maxX
    }

    private static func reads(asTitle element: ScreenElement) -> Bool {
        guard let text = LocalTargetWords.visibleText(element) else { return false }
        return PageText.of(text).words.count >= 3 || text.count >= 15
    }

    static func isPageLevelPart(_ element: ScreenElement) -> Bool {
        let evidence = PageText.of([element.role.rawValue, element.rawRole, element.subrole].compactMap { $0 }.joined(separator: " ")).words.joined()
        return pageLevelParts.contains { evidence.contains($0) }
    }

    static func isInPageLevelPart(_ element: ScreenElement, byID: [ElementID: ScreenElement]) -> Bool {
        var parent = element.parent
        var depth = 0
        while let id = parent, depth < 8, let ancestor = byID[id] {
            if isPageLevelPart(ancestor) { return true }
            parent = ancestor.parent
            depth += 1
        }
        return false
    }

    /// The larger titles when the candidates mix titles with smaller links under them (two or more of each).
    static func larger(_ candidates: [Candidate]) -> (list: [Candidate], filtered: Bool) {
        guard let smallest = candidates.map(\.frame.size.height).min(), smallest > 0 else { return (candidates, false) }
        let tall = candidates.filter { $0.frame.size.height >= smallest * 1.2 }
        guard tall.count >= 2, candidates.count - tall.count >= 2 else { return (candidates, false) }
        return (tall, true)
    }

    /// Top to bottom by rows, then left to right inside a row, then tree order. A row is the items whose frames
    /// overlap the first one's by more than half: a card that sits one point higher is still in its row.
    static func readingOrder(_ candidates: [Candidate]) -> [Candidate] {
        ReadingOrder.sorted(candidates, frame: { $0.frame }, index: { $0.index })
    }

    /// Groups by left edge, within a small tolerance.
    static func columns(_ candidates: [Candidate], tolerance: Double = 24) -> [[Candidate]] {
        var columns: [(left: Double, items: [Candidate])] = []
        for candidate in candidates.sorted(by: { $0.frame.minX < $1.frame.minX }) {
            if let last = columns.indices.last, candidate.frame.minX - columns[last].left <= tolerance {
                columns[last].items.append(candidate)
            } else {
                columns.append((candidate.frame.minX, [candidate]))
            }
        }
        return columns.map(\.items)
    }

    /// Two frames overlap vertically by more than half of the shorter one.
    static func sameRow(_ lhs: Rect, _ rhs: Rect) -> Bool {
        let overlap = min(lhs.maxY, rhs.maxY) - max(lhs.minY, rhs.minY)
        return overlap > 0.5 * min(lhs.size.height, rhs.size.height)
    }

    /// Items of alike size side by side in different columns: a grid, however few items it has. (A sidebar link is
    /// another size.)
    static func isGrid(_ candidates: [Candidate]) -> Bool {
        let columns = columns(candidates)
        guard columns.count > 1 else { return false }
        func alike(_ lhs: Double, _ rhs: Double) -> Bool { min(lhs, rhs) >= 0.75 * max(lhs, rhs) }
        for (index, column) in columns.enumerated() {
            for other in columns[(index + 1)...] {
                for lhs in column {
                    for rhs in other where sameRow(lhs.frame, rhs.frame)
                        && alike(lhs.frame.size.width, rhs.frame.size.width)
                        && alike(lhs.frame.size.height, rhs.frame.size.height) {
                        return true
                    }
                }
            }
        }
        return false
    }

    /// The distance between the first two items is the one the rest keep: a link above the list ("skip to
    /// content", a banner's button) breaks it. Lists under four items are not judged by it.
    static func spacingIsEven(_ list: [Candidate]) -> Bool {
        guard list.count >= 4 else { return true }
        let gaps = zip(list, list.dropFirst()).map { $1.frame.minY - $0.frame.minY }
        let rest = gaps.dropFirst().sorted()
        let median = rest[rest.count / 2]
        guard median > 0 else { return true }
        return gaps[0] >= 0.65 * median && gaps[0] <= 1.35 * median
    }

    // MARK: - What belongs to an item

    /// Elements that are not list items, by the item they sit next to: the nearest item whose column they overlap
    /// within 60 points, or every item whose frame they touch (a group around several).
    static func owned(by list: [Candidate], snapshot: AccessibilitySnapshot) -> [Int: [ScreenElement]] {
        let items = Set(list.map(\.element.id))
        let extents = extents(of: list, snapshot: snapshot)
        var owned: [Int: [ScreenElement]] = [:]
        guard let top = extents.map(\.minY).min(), let bottom = extents.map(\.maxY).max() else { return owned }
        let byHeight = FramesByHeight(extents)
        for element in snapshot.elements where !items.contains(element.id) {
            guard let frame = element.frame, frame.size.width > 0, frame.size.height > 0, frame.maxY >= top - 60, frame.minY <= bottom + 60 else { continue }
            var best: (index: Int, gap: Double)?
            var touching: [Int] = []
            for index in byHeight.near(frame.minY - 60, frame.maxY + 60) {
                let item = extents[index]
                guard frame.maxX > item.minX - 40, frame.minX < item.maxX + 40 else { continue }
                let gap = max(0, frame.minY - item.maxY, item.minY - frame.maxY)
                if gap == 0 { touching.append(index) }
                if best == nil || gap < best!.gap || (gap == best!.gap && index > best!.index) { best = (index, gap) }
            }
            // Side by side, what is drawn within the width of one is not of its neighbour, however near.
            func isWithin(_ index: Int) -> Bool { frame.maxX > extents[index].minX && frame.minX < extents[index].maxX }
            func isNeighbour(_ index: Int, of other: Int) -> Bool { index != other && !isWithin(index) && isWithin(other) && sameRow(extents[index], extents[other]) }
            if touching.count > 1 { touching = touching.filter { index in !touching.contains { isNeighbour(index, of: $0) } } }
            if touching.isEmpty, let near = best, !isWithin(near.index),
               let own = extents.indices.first(where: { isNeighbour(near.index, of: $0) }) {
                best = (own, max(0, frame.minY - extents[own].maxY, extents[own].minY - frame.maxY))
            }
            if !touching.isEmpty {
                for index in touching { owned[index, default: []].append(element) }
            } else if let best, best.gap <= 60 {
                owned[best.index, default: []].append(element)
            }
        }
        return owned
    }

    /// Where each item is, with the lines that follow the title of a card one right after another: the last of them may be nearer to the picture
    /// of the card below.
    static func extents(of list: [Candidate], snapshot: AccessibilitySnapshot) -> [Rect] {
        func isCard(_ item: Candidate) -> Bool {
            guard let picture = item.picture?.frame, let title = item.title?.frame, item.frame == picture else { return false }
            return title.minY >= picture.maxY - 8
        }
        guard list.contains(where: isCard) else { return list.map(\.extent) }
        let own = Set(list.flatMap { [$0.element.id, $0.picture?.id].compactMap { $0 } })
        let lines = snapshot.elements.filter { [.staticText, .link].contains($0.role) && !own.contains($0.id) }.compactMap(\.frame)
            .filter { $0.size.width > 0 && $0.size.height > 0 && $0.size.height <= 48 }.sorted { $0.minY < $1.minY }
        return list.map { item in
            var extent = item.extent
            guard isCard(item) else { return extent }
            var low = 0, high = lines.count
            while low < high {
                let middle = (low + high) / 2
                if lines[middle].minY < extent.maxY - 48 { low = middle + 1 } else { high = middle }
            }
            for line in lines[low...] {
                guard line.minY - extent.maxY <= 10 else { break }
                if line.minX >= extent.minX - 8, line.minX < extent.maxX, line.maxY > extent.maxY { extent.size.height = line.maxY - extent.minY }
            }
            return extent
        }
    }

    // MARK: - Advertisements

    /// Words a page uses to mark an ad, in the languages the app is used in. Generic: no site's own wording.
    static let adMarkers: Set<String> = [
        "patrocinado", "patrocinada", "patrocinados", "anuncio", "anuncios", "publicidade", "promovido", "promovida",
        "sponsored", "ad", "ads", "advertisement", "promoted",
        "publicidad", "anunciado", "annonce", "sponsorise", "anzeige", "gesponsert", "annuncio", "sponsorizzato",
        "publi",
    ]
    /// The markers said in two words.
    static let adPhrases = ["parceria paga", "paid partnership"]

    /// The items that are ads: one that starts with a marker in its own first words, sits inside an element marked
    /// so, or has a marker next to it (above it, under it, or as a source line "Anúncio · site"). Under or above:
    /// the marker belongs to the item it is nearest to.
    static func advertisementIndexes(in list: [Candidate], snapshot: AccessibilitySnapshot) -> Set<Int> {
        guard !list.isEmpty else { return [] }
        let byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var ads = Set<Int>()
        for (index, item) in list.enumerated() {
            if isOneText(item) ? isPlainlyAnAd(item) : PageText.of(item.text).words.prefix(3).contains(where: { adMarkers.contains($0) }) { ads.insert(index) }
            var parent = item.element.parent
            var depth = 0
            while let id = parent, depth < 6, let element = byID[id] {
                if isMarker(element) { ads.insert(index); break }
                parent = element.parent
                depth += 1
            }
        }
        for (index, elements) in owned(by: list, snapshot: snapshot) where elements.contains(where: isMarker) {
            ads.insert(index)
        }
        return ads
    }

    /// A card that has all of its words in one name: the title, whose it is, how many saw it.
    private static func isOneText(_ item: Candidate) -> Bool { item.picture != nil && item.title == nil }

    /// The mark comes first, with no more than a length before it, or last, after whose it is.
    private static func isPlainlyAnAd(_ card: Candidate) -> Bool {
        let shown = card.shown ?? card.text
        return PageText.of(card.text).words.first.map(adMarkers.contains) == true
            || adMarks(in: card.text).first.map { separateWords(of: card.text)[..<$0].allSatisfy { $0.allSatisfy(\.isNumber) } } == true
            || adMarks(in: shown).last == separateWords(of: shown).count - 1
    }

    private static func separateWords(of text: String) -> [Substring] { text.split { !$0.isLetter && !$0.isNumber } }

    /// The mark is anywhere else among them. It may be a word of the title after all.
    static func mayBeAnAd(_ card: Candidate) -> Bool {
        guard isOneText(card), !isPlainlyAnAd(card) else { return false }
        return !adMarks(in: card.text).isEmpty || card.shown.flatMap { PageText.of($0).words.last }.map(adMarkers.contains) == true
    }

    /// Which of the words are a mark: written as a label is, with a capital, and led by no word that makes it a thing spoken of ("um Anúncio").
    private static func adMarks(in text: String) -> [Int] {
        let raw = separateWords(of: text), words = raw.map { TextNormalizer.words(TextNormalizer.normalize(String($0))).joined() }
        return raw.indices.filter { place in
            guard raw[place].first?.isUppercase == true, place == 0 || !leadsAThing.contains(words[place - 1]) else { return false }
            return adMarkers.contains(words[place]) || place + 1 < words.count && adPhrases.contains(words[place] + " " + words[place + 1])
        }
    }
    private static let leadsAThing: Set<String> = ["o", "a", "os", "as", "um", "uma", "do", "de", "no", "em", "the", "an", "of"]

    /// A short text (four words at most) carrying an ad marker, or a longer line that starts with one
    /// ("Anúncio · loja.exemplo.com › formas").
    static func isMarker(_ element: ScreenElement) -> Bool {
        // A static text read on the Mac has its words in its value.
        guard let text = LocalTargetWords.visibleText(element) ?? (element.role == .staticText ? element.value : nil)
        else { return false }
        let words = PageText.of(text).words
        guard !words.isEmpty else { return false }
        let line = words.joined(separator: " ") + " "
        if adPhrases.contains(where: { line.hasPrefix($0 + " ") }) { return true }
        if words.count <= 4, words.contains(where: { adMarkers.contains($0) }) { return true }
        return words.prefix(2).contains { adMarkers.contains($0) }
    }

    /// Whether every ad found is marked by its own words, or by a mark that starts no higher than it does.
    static func marksAreOfTheirOwnItems(_ ads: Set<Int>, in list: [Candidate], snapshot: AccessibilitySnapshot) -> Bool {
        let markers = snapshot.elements.filter { element in
            isMarker(element) && !list.contains { $0.element.id == element.id }
        }
        return markers.allSatisfy { marker in
            guard let frame = marker.frame else { return true }
            // Beside the list's column: of something else.
            let beside = list.allSatisfy { frame.maxX <= $0.extent.minX - 40 || frame.minX >= $0.extent.maxX + 40 }
            return beside || ads.contains { frame.minY >= list[$0].frame.minY - 2 && frame.minY <= list[$0].extent.maxY + 60 }
        }
    }

    /// Headings of blocks that are no results, in the column of the list and above the item.
    static let asideHeadings = [
        "as pessoas tambem perguntam", "pessoas tambem perguntam", "as pessoas tambem pesquisaram",
        "pesquisas relacionadas", "perguntas relacionadas", "people also ask", "people also search for",
        "related searches", "related questions",
    ]

    static func hasAsideBlock(above target: Candidate, in list: [Candidate], snapshot: AccessibilitySnapshot) -> Bool {
        snapshot.elements.contains { element in
            guard let frame = element.frame, frame.minY < target.frame.minY,
                  frame.maxX > target.extent.minX, frame.minX < target.extent.maxX,
                  let text = LocalTargetWords.visibleText(element) ?? element.value else { return false }
            return asideHeadings.contains(PageText.of(text).words.joined(separator: " "))
        }
    }

    // MARK: - Video

    /// A length on the item or next to it, drawn ("10:32") or said in words. Among the words of its title, or of what its picture is called, only
    /// where most of the others have one there too.
    static func hasDuration(_ item: Candidate, in list: [Candidate], snapshot: AccessibilitySnapshot, owned: [Int: [ScreenElement]]? = nil) -> Bool {
        guard let position = list.firstIndex(where: { $0.element.id == item.element.id }) else { return false }
        func name(_ item: Candidate) -> String? { item.picture.flatMap(LocalTargetWords.visibleText) }
        func isRead(_ text: String, _ all: [String]) -> Bool {
            let said = PageText.of(text)
            return said.endsWithLength && readsLengths(all) || said.length != nil && areLengths(all)
        }
        if isRead(item.text, list.map(\.text)) { return true }
        if let own = name(item), isALength(own) || isRead(own, list.compactMap(name)) { return true }
        let own = ((owned ?? self.owned(by: list, snapshot: snapshot))[position] ?? []).filter { $0.id != item.picture?.id }
            .compactMap { LocalTargetWords.visibleText($0) ?? ($0.role == .staticText ? $0.value : nil) }
        return own.contains { isALength($0) || showsAClock($0) }
    }

    /// Whether a time among the words of these, made alike, is the length of each: "10:30" may be in any title, so most have one, and they are
    /// no hours of the day.
    private static func areLengths(_ texts: [String]) -> Bool {
        let having = texts.compactMap { PageText.of($0).length }
        return having.count > 1 && having.count * 2 >= texts.count && !PageText.areHours(having)
    }

    private static func showsAClock(_ text: String) -> Bool {
        text.contains(":") && text.range(of: #"\b\d{1,2}:\d{2}\b"#, options: .regularExpression) != nil
    }

    /// Links inside a heading whose name ends with a length said in words ("… 1 hora e 5 minutos"), on screen and
    /// outside the page's own parts. Those below the fold have no height and are left out.
    static func timedTitles(in snapshot: AccessibilitySnapshot) -> [Candidate] { readTitles(in: snapshot).filter { !$0.isGroup } }

    /// The titles the page reads out with their length, those made like them, and the cards beside them that have it drawn. Empty when the
    /// pictures of the page show more videos than its titles do.
    static func readTitles(in snapshot: AccessibilitySnapshot) -> [Candidate] {
        ScreenLists.of(snapshot).once(.titles) { findReadTitles(in: snapshot) }
    }

    private static func findReadTitles(in snapshot: AccessibilitySnapshot) -> [Candidate] {
        let byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let headed: [Candidate] = snapshot.elements.enumerated().compactMap { index, element in
            guard element.role == .link, element.isEnabled, let frame = element.frame,
                  frame.size.width > 0, frame.size.height > 0,
                  element.parent.flatMap({ byID[$0] })?.rawRole == "AXHeading",
                  let text = LocalTargetWords.visibleText(element),
                  !isInPageLevelPart(element, byID: byID) else { return nil }
            return Candidate(element: element, frame: frame, text: text, index: index, title: element)
        }
        // "Pão em vinte minutos" ends in a time that is of the title: those around it are not read out with one.
        let texts = headed.map { PageText.of($0.text) }, frames = headed.map(\.frame)
        let timed = headed.indices.filter { title in
            texts[title].endsWithLength && readsLengths(frames.indices.filter { isInLine(frames[$0], frames[title]) }.map { texts[$0] })
        }.map { headed[$0] }
        guard let lowest = timed.map(\.frame.minY).max() else { return [] }
        let own = Set(timed.map(\.element.id)), cards = videoCards(in: snapshot)
        let drawn = cards.filter { $0.hasLength && $0.title?.role == .link && !own.contains($0.element.id) }
        guard drawn.count <= timed.count else { return [] }
        let drawnTitles = Set(drawn.map(\.element.id))
        // A title built the same way, above or between them, is an item of that list too: a live stream has no
        // length. A channel or a playlist is built that way as well, and says so.
        let others = headed.filter { item in
            !own.contains(item.element.id)
                && (drawnTitles.contains(item.element.id) ? timed.contains { isInLine($0, item) }
                    : item.frame.minY < lowest && timed.contains { abs($0.frame.minX - item.frame.minX) <= 24 } || timed.contains { sameRow($0.frame, item.frame) })
                && !isInAnotherList(item, among: headed, beside: timed)
        }
        let all = readingOrder(timed + others), owned = others.isEmpty ? [:] : owned(by: all, snapshot: snapshot)
        return all.indices.map { place in
            var item = all[place]
            item.isReadOut = own.contains(item.element.id)
            item.isGroup = !item.isReadOut && !drawnTitles.contains(item.element.id) && isGroup(item.text, beside: owned[place] ?? [])
            return item
        }.sorted { $0.index < $1.index }
    }

    /// A row with more in it than the list has columns is another list, though some of it stands under them: a shelf of shorts among the videos.
    private static func isInAnotherList(_ item: Candidate, among all: [Candidate], beside list: [Candidate]) -> Bool {
        guard let left = list.map(\.frame.minX).min(), let right = list.map(\.frame.maxX).max() else { return false }
        let row = all.filter { sameRow($0.frame, item.frame) && $0.frame.minX >= left - 24 && $0.frame.minX < right }, own = Set(list.map(\.element.id))
        return !row.contains { own.contains($0.element.id) } && row.contains { one in !list.contains { abs($0.frame.minX - one.frame.minX) <= 24 } }
    }

    /// The cards that a length shows to be videos, drawn on the picture, said as its name or written among the words of the card, and those made
    /// like them in the same rows and columns: a live one has no length.
    static func videoCards(in snapshot: AccessibilitySnapshot) -> [Candidate] {
        ScreenLists.of(snapshot).once(.cards) {
            let cards = videoCards(among: pictures(in: snapshot), in: snapshot)
            // A card may be a button, or a box that takes a press, and no link.
            return cards.isEmpty ? videoCards(among: pictures(in: snapshot, pressable: true), in: snapshot) : cards
        }
    }

    private static func videoCards(among found: (repeated: [Candidate], alone: [Candidate]), in snapshot: AccessibilitySnapshot) -> [Candidate] {
        guard !found.repeated.isEmpty else { return [] }
        // One of a size of its own is of the list by a length drawn on it, when it is bigger than the others: what the page puts first.
        let widest = found.repeated.map(\.frame.size.width).max() ?? 0
        let media = readingOrder(found.repeated + found.alone.filter { $0.frame.size.width > widest }), isAlone = Set(found.alone.map(\.element.id))
        let names = media.map { $0.picture.flatMap(LocalTargetWords.visibleText) ?? "" }, frames = media.map(\.frame)
        let areNamed = readsLengths(names), areReadOut = readsLengths(media.compactMap { $0.title == nil ? nil : $0.text })
        func areWritten(_ texts: [String]) -> [Bool] {
            var known: [(size: Size, are: Bool)] = []
            return texts.indices.map { place in
                guard PageText.of(texts[place]).length != nil else { return false }
                if let same = known.first(where: { $0.size == frames[place].size }) { return same.are }
                let are = areLengths(texts.indices.filter { !texts[$0].isEmpty && alike(frames[$0], frames[place]) }.map { texts[$0] })
                known.append((frames[place].size, are))
                return are
            }
        }
        let inName = areWritten(names), inTitle = areWritten(media.map { $0.title == nil ? "" : $0.text })
        let owned = owned(by: media, snapshot: snapshot)
        var cards = media.indices.map { place in
            var card = media[place]
            let own = (owned[place] ?? []).filter { $0.id != card.picture?.id }
            card.isReadOut = areReadOut && card.title != nil && endsWithLength(card.text) || inTitle[place]
            card.hasLength = card.isReadOut || isALength(names[place]) || areNamed && endsWithLength(names[place]) || inName[place] || own.contains { element in
                // On the Mac a drawn text has its words in its value. A line under the title that has a time in it may only say when.
                let isOnThePicture = element.role != .link && element.frame.map { card.frame.contains($0.center) } == true
                return [LocalTargetWords.visibleText(element), element.role == .staticText ? element.value : nil].compactMap { $0 }
                    .contains { isALength($0) || isOnThePicture && labelsALength($0) }
            }
            card.isGroup = !card.hasLength && isGroup(card.text, beside: owned[place] ?? [])
            (card.title, card.shown, card.isInOneText) = title(of: card, named: names[place], isLengthInName: inName[place], among: own)
            return card
        }
        // Along the rows and down the columns, from one that is a video to the whole of the grid.
        let proven = cards.filter(\.hasLength)
        var reached = Set(cards.indices.filter { cards[$0].hasLength }), edge = Array(reached)
        while !edge.isEmpty {
            edge = cards.indices.filter { card in !reached.contains(card) && edge.contains { isInLine(frames[$0], frames[card]) && alike(frames[$0], frames[card]) } }
            reached.formUnion(edge)
        }
        cards = cards.indices.filter { place in
            reached.contains(place) && (cards[place].hasLength || !isAlone.contains(cards[place].element.id) && !isInAnotherList(cards[place], among: cards, beside: proven))
        }.map { cards[$0] }
        // A few among many of the same make: the others are there, and may be anything.
        let areMost = proven.count * 2 >= cards.count { !$0.isGroup }
        let whole = cards.indices.filter { cards[$0].isInOneText }, titles = PageText.withoutCounts(whole.map { cards[$0].shown ?? "" })
        for (place, title) in zip(whole, titles) { cards[place].shown = title }
        for place in cards.indices { cards[place].isSure = cards[place].hasLength || areMost }
        return cards
    }

    /// The title of a card, what is shown of it when that is not the text of the card, and whether whose it is may be in the same text. With no
    /// link of its own, it is the first of the texts drawn in the card or under it, or else all that the card is called, less the length.
    private static func title(
        of card: Candidate, named name: String, isLengthInName: Bool, among own: [ScreenElement]
    ) -> (title: ScreenElement?, shown: String?, isInOneText: Bool) {
        if card.title != nil { return (card.title, card.isReadOut ? PageText.of(card.text).withoutLength : nil, false) }
        let words = isALength(name) ? "" : PageText.of(name).words.joined(separator: " ")
        let drawn = own.filter { element in
            guard element.role == .staticText || element.rawRole == "AXHeading", let frame = element.frame, let text = LocalTargetWords.visibleText(element) ?? element.value,
                  frame.minX >= card.frame.minX - 8, frame.minX < card.frame.maxX, frame.minY >= card.frame.minY, frame.minY - card.frame.maxY <= 80 else { return false }
            let said = PageText.of(text)
            return (said.words.count >= 3 || text.count >= 15) && !said.isALength && !labelsALength(text) && (words.isEmpty || words.contains(said.words.joined(separator: " ")))
        }
        if let title = drawn.min(by: { ($0.frame?.minY ?? 0, $0.frame?.minX ?? 0) < ($1.frame?.minY ?? 0, $1.frame?.minX ?? 0) }) {
            return (title, PlayByName.onOneLine(LocalTargetWords.visibleText(title) ?? title.value ?? ""), false)
        }
        return (nil, words.isEmpty ? nil : isLengthInName ? PageText.of(name).withoutLength : PlayByName.onOneLine(name), isLengthInName)
    }

    /// One under another or side by side.
    private static func isInLine(_ lhs: Candidate, _ rhs: Candidate) -> Bool { isInLine(lhs.frame, rhs.frame) }

    private static func isInLine(_ lhs: Rect, _ rhs: Rect) -> Bool { abs(lhs.minX - rhs.minX) <= 24 || sameRow(lhs, rhs) }

    /// Whether a page reads each of these titles out with its length: most end so, or two do to the second. A title that ends in a round time
    /// by itself is one among others that do not.
    private static func readsLengths(_ said: [String]) -> Bool { readsLengths(said.map(PageText.of)) }

    private static func readsLengths(_ said: [PageText]) -> Bool {
        let titles = said.filter { !$0.words.isEmpty && !$0.isALength }, ends = titles.filter(\.endsWithLength)
        return !ends.isEmpty && (ends.count * 2 >= titles.count || ends.count { $0.lengthParts > 1 } > 1)
    }

    /// The videos and songs in sight, in reading order: the titles read out with a length and the cards with one on their picture, with what is
    /// made like them. No ads. Empty when the page has no such list, whatever words are on it.
    static func playable(in snapshot: AccessibilitySnapshot) -> [Candidate] {
        ScreenLists.of(snapshot).once(.playable) { findPlayable(in: snapshot) }
    }

    private static func findPlayable(in snapshot: AccessibilitySnapshot) -> [Candidate] {
        let titles = timedTitles(in: snapshot), own = Set(titles.map(\.element.id))
        let cards = videoCards(in: snapshot).filter { !$0.isGroup && !own.contains($0.element.id) && (titles.isEmpty || $0.hasLength) }
        let list = readingOrder(titles + (titles.isEmpty ? cards : cards.map { card in
            // Beside titles, a card is where its title is.
            var card = card
            card.frame = card.title?.frame ?? card.frame
            return card
        }))
        guard !list.isEmpty else { return [] }
        let ads = advertisementIndexes(in: list, snapshot: snapshot)
        let places = ListInSight(list.map(\.element), in: snapshot)?.places
        return list.indices.filter { index in
            !ads.contains(index) && places.map { [.inSight, .unclear].contains($0[index]) } != false
        }.map { list[$0] }
    }

    /// The short lines drawn in the card of each item, inside it or right under it: whose it is, among others. A text with a number
    /// says how many saw it, or when. Two cards side by side never share a line.
    static func lines(of list: [Candidate], snapshot: AccessibilitySnapshot) -> [[String]] {
        let own = Set(list.flatMap { [$0.element.id, $0.picture?.id, $0.title?.id].compactMap { $0 } })
        let extents = list.map(\.extent), byHeight = FramesByHeight(extents)
        var lines = list.map { _ in [String]() }
        for element in snapshot.elements where [.link, .staticText].contains(element.role) && !own.contains(element.id) {
            guard let frame = element.frame, frame.size.width > 0, frame.size.height > 0,
                  let text = LocalTargetWords.visibleText(element) ?? element.value,
                  element.role == .link || !text.contains(where: \.isNumber),
                  PageText.of(text).words.count <= 6 else { continue }
            let near = byHeight.near(frame.minY - 60, frame.minY + 4).filter { index in
                let card = extents[index]
                return frame.minX >= card.minX - 8 && frame.minX <= max(card.maxX, card.minX + 60)
                    && frame.minY >= card.minY - 4 && frame.minY <= card.maxY + 60
            }
            // The one it is under, when two are near.
            guard let index = near.max(by: { extents[$0].minY < extents[$1].minY }), !lines[index].contains(text) else { continue }
            lines[index].append(text)
        }
        return lines
    }

    /// Whether a title names a channel or a list and not one video: by its own words, or by a short line beside it
    /// (a count of subscribers, the button to subscribe, "Playlist").
    private static func isGroup(_ title: String, beside elements: [ScreenElement]) -> Bool {
        let own = PageText.of(title).words
        if own.first == "mix" || own.first == "canal" || own.first == "channel" || own.contains("playlist") {
            return true
        }
        let marks: Set<String> = ["inscritos", "subscribers", "inscrever", "subscribe", "playlist", "mix"]
        return elements.contains { element in
            guard let text = LocalTargetWords.visibleText(element) ?? element.value else { return false }
            let words = PageText.of(text).words
            return words.count <= 6 && words.contains { marks.contains($0) }
        }
    }

    /// A title followed by its length. The length alone ("5 minutos") is no title.
    static func endsWithLength(_ text: String) -> Bool { PageText.of(text).endsWithLength }

    /// Nothing but a length: "10:32", "1:02:11", "10 minutos e 32 segundos".
    static func isALength(_ text: String) -> Bool { PageText.of(text).isALength }

    /// A length with a word or two around it, as a label on a picture has it: "Duração: 10:32", "10:32 HD".
    private static func labelsALength(_ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace)
        return words.count <= 3 && words.contains { isALength(String($0)) } || (1...2).contains { isALength(words.dropFirst($0).joined(separator: " ")) }
    }

    /// A duration ("10:32") or the word video on one of the items or next to it. Without one, "the first video" may be an
    /// article.
    private static func haveMediaSignal(_ list: [Candidate], snapshot: AccessibilitySnapshot) -> Bool {
        let owned = list.isEmpty ? [:] : owned(by: list, snapshot: snapshot)
        return list.indices.contains { place in
            // A duration drawn on a picture is often a static text, whose words are its value.
            ([list[place].text] + ([list[place].picture].compactMap { $0 } + (owned[place] ?? [])).compactMap {
                LocalTargetWords.visibleText($0) ?? ($0.role == .staticText ? $0.value : nil)
            }).contains { text in PageText.of(text).words.contains { ["video", "videos", "watch"].contains($0) } || showsAClock(text) }
        }
    }
}

/// Reading order of frames: rows from the top, left to right inside a row, elements without a frame last.
enum ReadingOrder {
    static func sorted<T>(_ items: [T], frame: (T) -> Rect?, index: (T) -> Int) -> [T] {
        let framed = items.filter { frame($0) != nil }.sorted {
            let l = frame($0)!, r = frame($1)!
            return (l.minY, l.minX, index($0)) < (r.minY, r.minX, index($1))
        }
        var result: [T] = []
        var row: [T] = []
        func flush() {
            result += row.sorted {
                (frame($0)!.minX, index($0)) < (frame($1)!.minX, index($1))
            }
            row = []
        }
        for item in framed {
            if let anchor = row.first, !OrdinalTargeting.sameRow(frame(anchor)!, frame(item)!) { flush() }
            row.append(item)
        }
        flush()
        return result + items.filter { frame($0) == nil }.sorted { index($0) < index($1) }
    }
}

// MARK: - Search field

/// "pesquisa receita de bolo" with no site named, on the page in front: type the person's words into the page's
/// own search field and press Return. No model, no site table.
///
/// The field is an `AXSearchField`, or a one-line text field whose label, title or placeholder has a search word
/// (a whole word, in one of the system's languages, never a prefix: "Procurador" and "such as" are not search),
/// and nothing about an address, a message or a password. Never a field of a toolbar (the browser's address bar),
/// never one without a frame. Exactly one such field, and empty, or nothing is done here: typing would add to old
/// words, and two fields would be a guess. And only for a request to search content: "procura o botão salvar" is a
/// look at the screen, not a search.
public struct SearchFieldTargeting: Sendable {
    public init() {}

    /// The steps for `utterance` on `snapshot`, or nil when it is not a search, names another site, or the page has
    /// no single empty search field.
    public func actions(for utterance: String, on snapshot: AccessibilitySnapshot) -> [Action]? {
        guard let query = query(in: utterance, on: snapshot), let field = field(on: snapshot),
              let submit = try? KeyCombo(key: "return") else { return nil }
        return [.typeText(text: query, into: .element(field.id)), .press(submit)]
    }

    /// The query in the person's own spelling: the words after the search verb, without "por"/"for" and courtesy,
    /// and without the name of the site in front when it is said. Nil when another site is named (a capitalized name
    /// or an address after "no"/"on" that is not the page in front), or when more than one request is said.
    func query(in utterance: String, on snapshot: AccessibilitySnapshot) -> String? {
        guard JevOnlyClauses.split(utterance).count == 1 else { return nil }
        let trim = CharacterSet(charactersIn: " ,;.!?").union(.whitespacesAndNewlines)
        var tokens = utterance.split(whereSeparator: \.isWhitespace).map { String($0).trimmingCharacters(in: trim) }
            .filter { !$0.isEmpty }
        func word(_ token: String) -> String { TextNormalizer.normalize(token) }
        while tokens.count >= 2, LocalTargetWords.leadingCourtesy.contains([word(tokens[0]), word(tokens[1])]) {
            tokens.removeFirst(2)
        }
        while let first = tokens.first, LocalTargetWords.leadingCourtesy.contains([word(first)]) { tokens.removeFirst() }
        guard let verb = tokens.first, Self.searchVerbs.contains(word(verb)) else { return nil }
        tokens.removeFirst()
        var hadLead = false
        if let lead = tokens.first, ["por", "for", "sobre", "about"].contains(word(lead)) {
            tokens.removeFirst()
            hadLead = true
        }
        while tokens.count >= 2, LocalTargetWords.trailingCourtesy.contains([word(tokens[tokens.count - 2]), word(tokens[tokens.count - 1])]) {
            tokens.removeLast(2)
        }
        while let last = tokens.last, LocalTargetWords.trailingCourtesy.contains([word(last)]) { tokens.removeLast() }

        // "no"/"on" and a name at the end: the page in front is searched only when the name is the page's own (whole
        // words of its title or app). Any other name, written how it may, could be another site, or a word of the
        // query: not guessed here.
        let front = TextNormalizer.words(TextNormalizer.normalize(
            [snapshot.windowTitle, snapshot.app.name].compactMap { $0 }.joined(separator: " ")
        ))
        if let at = tokens.lastIndex(where: { Self.sitePrepositions.contains(word($0)) }) {
            let tail = Array(tokens[(at + 1)...])
            if !tail.isEmpty, tail.count <= 4 {
                let named = TextNormalizer.words(TextNormalizer.normalize(tail.joined(separator: " ")))
                guard !named.isEmpty, Self.contains(front, phrase: named) else { return nil }
                tokens.removeSubrange(at...)
            }
        }
        // "… nas minhas mensagens": where to look is not what to type. The model sees which field that is.
        guard Self.isContentQuery(tokens.map(word), hadLead: hadLead),
              !SearchSites.isOfOneInFront(tokens.map(word), after: word(verb), isClear: hadLead, spelled: { tokens[$0] }),
              !SearchSites.pointsAtTheScreen(tokens.flatMap { TextNormalizer.words(word($0)) }) else { return nil }
        let query = SearchSites.withoutTheArticle(tokens.joined(separator: " ").trimmingCharacters(in: trim), asked: [word(verb)])
        return query.isEmpty ? nil : query
    }

    /// Whole-word run of `phrase` inside `words`.
    private static func contains(_ words: [String], phrase: [String]) -> Bool {
        guard !phrase.isEmpty, words.count >= phrase.count else { return false }
        return (0...(words.count - phrase.count)).contains { Array(words[$0..<($0 + phrase.count)]) == phrase }
    }

    /// Whether the words after a search verb are content to search for. "procura o botão de salvar", "search the
    /// page for the checkout button", "busca isso" ask to find something on the screen: they start with an article,
    /// a pronoun or "aí", or name an element of the screen in their first words. After "por"/"for" the article is
    /// allowed ("search for the best pizza").
    static func isContentQuery(_ words: [String], hadLead: Bool) -> Bool {
        guard let first = words.first else { return false }
        if !hadLead, nonQueryStarts.contains(first) { return false }
        return !words.prefix(3).contains { screenNouns.contains($0) }
    }

    private static let nonQueryStarts: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "uns", "umas", "esse", "essa", "esses", "essas", "este", "esta", "isso", "isto",
        "aquele", "aquela", "ai", "aqui", "meu", "minha", "the", "this", "that", "these", "those", "it", "my", "an", "here",
    ]
    private static let screenNouns: Set<String> = [
        "botao", "botoes", "button", "buttons", "link", "links", "aba", "abas", "tab", "tabs", "campo", "campos", "field",
        "opcao", "opcoes", "option", "icone", "icon", "janela", "window", "pagina", "page", "tela", "screen", "menu",
        "checkbox", "barra", "toolbar",
    ]

    /// The single empty search field of the snapshot, or nil. A field of a toolbar (the address bar) or without a
    /// frame (off the screen) is no candidate.
    func field(on snapshot: AccessibilitySnapshot) -> ScreenElement? {
        let byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let fields = snapshot.elements.filter {
            Self.isSearchField($0) && $0.frame != nil && !OrdinalTargeting.isInPageLevelPart($0, byID: byID)
        }
        guard fields.count == 1, Self.isEmpty(fields[0].value) else { return nil }
        return fields[0]
    }

    static func isSearchField(_ element: ScreenElement) -> Bool {
        guard element.isEnabled else { return false }
        let roleEvidence = TextNormalizer.normalize([element.rawRole, element.subrole].compactMap { $0 }.joined(separator: " "))
        let compactRole = roleEvidence.replacingOccurrences(of: " ", with: "")
        if compactRole.contains("secure") { return false }
        let searchRole = compactRole.contains("axsearchfield")
        guard searchRole || element.role == .textField || element.role == .comboBox else { return false }
        // What the field says it is for: its label, title and placeholder. Its help text only excludes ("such as"
        // in a help line must not make a name field a search field).
        let own = TextNormalizer.words(TextNormalizer.normalize(
            [element.label, element.title, element.placeholder].compactMap { $0 }.joined(separator: " ")
        ))
        let everything = TextNormalizer.words(TextNormalizer.normalize(
            [element.label, element.title, element.placeholder, element.help].compactMap { $0 }.joined(separator: " ")
        ))
        if everything.contains(where: { word in excludedPrefixes.contains { word.hasPrefix($0) } }) { return false }
        let phrase = everything.joined(separator: " ")
        if excludedPhrases.contains(where: { phrase.contains($0) }) { return false }
        if searchRole { return true }
        if own.contains(where: { searchWords.contains($0) }) { return true }
        // "Pesquisa", "Busca": a noun is search only when it is nearly all the label ("Pesquisa de satisfação" is not).
        return own.count <= 2 && own.contains { searchNouns.contains($0) }
    }

    /// A button that says only "Buscar", "Search": it shows the app's search field.
    static func isSearchButton(_ element: ScreenElement) -> Bool {
        guard element.role == .button || element.role == .menuItem || element.role == .popUpButton else { return false }
        let words = TextNormalizer.words(TextNormalizer.normalize(element.label ?? element.title ?? ""))
        return words.count == 1 && (searchWords.contains(words[0]) || searchNouns.contains(words[0]))
    }

    /// Whole words: "search", "pesquisar", "buscar", "procurar", "rechercher", "suchen", "cercare", "zoeken".
    private static let searchWords: Set<String> = [
        "search", "pesquisar", "pesquise", "buscar", "busque", "procurar", "procure", "rechercher", "recherchez",
        "suchen", "cercare", "zoeken",
    ]
    private static let searchNouns: Set<String> = [
        "pesquisa", "busca", "procura", "buscador", "recherche", "suche", "ricerca", "cerca", "zoek",
    ]
    /// An address bar, a message box or a secret is never a site's search field. Prefixes here: the safe side.
    private static let excludedPrefixes = [
        "endereco", "address", "adress", "url", "direccion", "adresse", "indirizz",
        "mensagem", "message", "comentario", "comment", "responder", "reply", "escrev", "write", "compose", "chat",
        "enviar", "send", "senha", "password", "passcode",
    ]
    /// "Search or enter the name of a website": a browser's address bar, whatever its label.
    private static let excludedPhrases = [
        "nome do site", "nome do website", "nome del sito", "nombre del sitio", "nom du site", "website name", "site name",
        "web address", "website address",
    ]

    static let searchVerbs: Set<String> = [
        "pesquisa", "pesquise", "pesquisar", "procura", "procure", "procurar", "busca", "busque", "buscar", "search",
    ]
    private static let sitePrepositions: Set<String> = ["no", "na", "em", "on", "in", "at"]

    /// Nothing typed: no value, blanks, or a hidden value of length zero.
    private static func isEmpty(_ value: String?) -> Bool {
        guard let value else { return true }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "<hidden len=0>"
    }
}

// MARK: - Shared

/// What the screen closes alone, with the origin the safety gate judges it by.
public struct LocalScreenTarget: Hashable, Sendable {
    public var actions: [Action]
    /// `.planner` for an ordinal click: the target was picked by its place on the page, not named by the person, so
    /// the gate checks it against the request like any step chosen on the screen (a "Comprar" link first in the list
    /// is not "asked for"). `.fastPath` for a search: the person's own words, typed into the page's search field.
    public var origin: ActionOrigin

    public init(actions: [Action], origin: ActionOrigin) {
        self.actions = actions
        self.origin = origin
    }
}

/// The steps for a request the screen closes alone: a clear ordinal, or a search in the page's own field.
/// Nil leaves the request to the normal route.
public enum LocalScreenTargets {
    public static func resolve(_ utterance: String, on snapshot: AccessibilitySnapshot?) -> LocalScreenTarget? {
        guard let snapshot else { return nil }
        if let reference = reference(in: utterance, on: snapshot) {
            guard case let .target(id) = OrdinalTargeting().resolve(reference, on: snapshot) else { return nil }
            return LocalScreenTarget(actions: [.click(target: .element(id), button: .left, count: 1)], origin: .planner)
        }
        return SearchFieldTargeting().actions(for: utterance, on: snapshot)
            .map { LocalScreenTarget(actions: $0, origin: .fastPath) }
    }

    /// What an ordinal asks for. "O terceiro da lista", with nothing named, is of the videos where that is what the page lists.
    /// With videos on the page that are not its list, what may be of anything else is the model's, with all of the screen.
    private static func reference(in utterance: String, on snapshot: AccessibilitySnapshot) -> OrdinalReference? {
        // "Quero ver o segundo vídeo", "dá play no segundo".
        if OrdinalReference.parse(utterance) == nil, OrdinalReference.position(inTheList: utterance) == nil, let plain = AskedToWatch.plain(utterance) {
            return reference(in: plain, on: snapshot)
        }
        if let reference = OrdinalReference.parse(utterance) {
            guard [.result, .item].contains(reference.noun), OrdinalTargeting.isOfAnotherList(on: snapshot) else { return reference }
            // "A segunda música" says of what. With songs in rows of their own, it is one of those, and no clip.
            guard PageText.of(utterance).words.contains(where: PlayByName.namesMedia), !OrdinalTargeting.hasTimedRows(in: snapshot) else { return nil }
            return OrdinalReference(position: reference.position, noun: .video)
        }
        guard let position = OrdinalReference.position(inTheList: utterance), OrdinalTargeting.videosAreTheList(in: snapshot),
              OrdinalTargeting.playable(in: snapshot).allSatisfy(\.isSure) else { return nil }
        return OrdinalReference(position: position, noun: .video)
    }

    /// Why an ordinal was left to the model. Nil when the screen settles it, and for any other request.
    static func ordinalGiveUp(for utterance: String, on snapshot: AccessibilitySnapshot?) -> OrdinalGiveUp? {
        guard let snapshot, let reference = reference(in: utterance, on: snapshot) else { return nil }
        return OrdinalTargeting().giveUp(reference, on: snapshot)
    }

    /// For an ordinal past the end of the list: how many items it has ("o quinto" of three). Nil otherwise.
    public static func ordinalItemsAvailable(for utterance: String, on snapshot: AccessibilitySnapshot?) -> Int? {
        guard let snapshot, let reference = reference(in: utterance, on: snapshot),
              case let .tooFew(available) = OrdinalTargeting().resolve(reference, on: snapshot) else { return nil }
        return available
    }

    /// Where a click may mean one of the items an ordinal is about: the title or the picture of each. Nil when the
    /// request is no ordinal; empty when the screen shows no such item.
    static func ordinalClickAreas(for utterance: String, on snapshot: AccessibilitySnapshot?) -> [Rect]? {
        guard let snapshot else { return OrdinalReference.parse(utterance) == nil ? nil : [] }
        return reference(in: utterance, on: snapshot).map { OrdinalTargeting().clickAreas($0, on: snapshot) }
    }

    /// For an ordinal the screen cannot settle: the few candidates the Jev should choose from. Nil otherwise.
    public static func ordinalCandidates(for utterance: String, on snapshot: AccessibilitySnapshot?) -> [ElementID]? {
        guard let snapshot, let reference = reference(in: utterance, on: snapshot),
              case let .ambiguous(candidates, _) = OrdinalTargeting().resolve(reference, on: snapshot),
              !candidates.isEmpty else { return nil }
        return candidates
    }
}

enum LocalTargetWords {
    static let leadingCourtesy: Set<[String]> = [
        ["por", "favor"], ["please"], ["agora"], ["now"], ["entao"], ["ok"],
    ]
    static let trailingCourtesy: Set<[String]> = [
        ["por", "favor"], ["please"], ["agora"], ["now"], ["pra", "mim"], ["for", "me"], ["ai"],
    ]

    static func trimCourtesy(_ words: [String]) -> [String] {
        var words = words
        var changed = true
        while changed {
            changed = false
            for phrase in leadingCourtesy where words.starts(with: phrase) && words.count > phrase.count {
                words.removeFirst(phrase.count)
                changed = true
            }
            for phrase in trailingCourtesy where words.count > phrase.count && Array(words.suffix(phrase.count)) == phrase {
                words.removeLast(phrase.count)
                changed = true
            }
        }
        return words
    }

    /// The text a person reads on the element: label, then title. Never the value.
    static func visibleText(_ element: ScreenElement) -> String? {
        for candidate in [element.label, element.title] {
            guard let candidate else { continue }
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }
}

// MARK: - A position said alone

/// What the request before was about, for a position said alone ("o segundo"): kept only while the requests are
/// searches, lists and positions.
final class LastList: @unchecked Sendable {
    private let lock = NSLock()
    private var noun: OrdinalReference.Noun?

    /// Takes in the request now being routed; for a position said alone, what it points at.
    func take(for text: String, opened actions: [Action]) -> (reference: OrdinalReference, isAlone: Bool)? {
        lock.withLock {
            if let position = OrdinalReference.position(alone: text) {
                return noun.map { (OrdinalReference(position: position, noun: $0), true) }
            }
            if let reference = OrdinalReference.parse(text) {
                noun = reference.noun
                return (reference, false)
            }
            noun = Self.searches(text, opened: actions) ? .result : nil
            return nil
        }
    }

    private static func searches(_ text: String, opened actions: [Action]) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(NextOrder.split(text)?.head ?? text))
        return words.prefix(6).contains(where: SearchFieldTargeting.searchVerbs.contains)
            || actions.contains { action in
                guard case let .openURL(url) = action else { return false }
                return URLComponents(url: url, resolvingAgainstBaseURL: false)?.query != nil
            }
    }
}
