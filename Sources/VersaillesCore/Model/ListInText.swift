import Foundation

/// A list in a text, the way people write one: in a sentence ("Compras: arroz, feijão e leite.") or in lines of its own.
///
/// What is done with it here is done with the very words that are there: no model is asked, and nothing is lost or made up. Nil for any other
/// text, and wherever it is not sure which one is meant or what is in it: a sentence has commas for many other things, and a signature short lines.
public struct ListInText: Hashable, Sendable {
    /// Its name, as it is: "Compras: ", or the line above its marks.
    private var head = ""
    public private(set) var items: [String]
    /// What keeps the items apart in a sentence: ", " and " e ". Nil in lines.
    private var joints: [String]?
    /// What each line has before its item: "- ", "2. ", or nothing.
    private var marks: [String] = []
    /// The dot at the end of the sentence.
    private var end = ""
    /// All of the text before it and after it, which stays.
    private var before = "", after = ""
    /// A name with ":" is before it.
    private var isNamed = false
    /// More marks are further down with no blank line between them, or other words right under it.
    private var isParted = false, isFollowed = false
    /// Where it is in the text, in UTF-16 units, and whether the cursor is in it.
    public private(set) var place = 0..<0, isHere = false

    /// The one that is meant. `place`: what is selected in `text`, or where the cursor is, in UTF-16 units; nil when nobody knows.
    public init?(_ text: String, near place: Range<Int>? = nil) {
        guard !text.contains("\u{FFFC}"), let meant = Self.meant(in: text, near: place), var list = meant.list else { return nil }
        let units = Array(text.utf16)
        list.before = String(decoding: units[..<meant.place.lowerBound], as: UTF16.self) + list.before
        list.after += String(decoding: units[meant.place.upperBound...], as: UTF16.self)
        (list.place, list.isHere) = (meant.place, place.map { meant.holds($0) || !$0.isEmpty && $0.clamped(to: meant.place) == meant.place } == true)
        self = list
    }

    /// The one that is all of `own`, a stretch of `text` that whoever asks knows to be a list, whatever is around it.
    public init?(in text: String, at own: Range<Int>, near place: Range<Int>? = nil) {
        let units = Array(text.utf16)
        guard own.upperBound <= units.count, var list = Self(String(decoding: units[own], as: UTF16.self)) else { return nil }
        list.before = String(decoding: units[..<own.lowerBound], as: UTF16.self) + list.before
        list.after += String(decoding: units[own.upperBound...], as: UTF16.self)
        let under = Self.lines(of: text).first { $0.place.lowerBound > own.upperBound }.flatMap { $0.isBlank ? $0.place : nil }
        (list.place, list.isHere) = (own, place.map { Found(place: own, list: nil, next: under).holds($0) } == true)
        self = list
    }

    private init(items: [String]) { self.items = items }

    /// Whether `text` has a list, or some short lines where the cursor is. One that `init` is not sure of is for a model that reads all of the text.
    public static func isIn(_ text: String, near place: Range<Int>? = nil) -> Bool {
        let (lists, loose) = all(in: text)
        return !lists.isEmpty || place.map { place in loose.contains { $0.holds(place) } } == true
    }

    // MARK: - Which one

    /// One of the lists of a text, and where it is. With nil for `list` nobody can tell what is in it.
    private struct Found {
        var place: Range<Int>, list: ListInText?
        /// It has a mark in each line, a name with ":", or nothing else around it: no other words look like this.
        var isSure = true
        /// The empty line under it, where the next one goes.
        var next: Range<Int>?

        func holds(_ other: Range<Int>) -> Bool {
            other.lowerBound >= place.lowerBound && other.upperBound <= place.upperBound || other.isEmpty && next.map { $0.lowerBound <= other.lowerBound && other.upperBound <= $0.upperBound } == true
        }
    }

    /// The one the cursor is in. With the cursor in none of them, the only one there is: a sentence with commas is not known to be another.
    private static func meant(in text: String, near place: Range<Int>?) -> Found? {
        let lists = all(in: text).lists
        if let place {
            var there = lists.filter { $0.holds(place) }
            // Selected, with more around it.
            if there.isEmpty, !place.isEmpty { there = lists.filter { place.clamped(to: $0.place) == $0.place } }
            // Commas in a letter that has a list too may be only commas.
            if !there.isEmpty { return there.count == 1 && (there[0].isSure || lists.count == 1) ? there[0] : nil }
            if linesOfTheirs(in: text, around: place) != nil { return nil }
        }
        let sure = lists.filter(\.isSure)
        return sure.count == 1 ? sure[0] : nil
    }

    /// The short lines with no mark that `place` is among, one under the other, or on the empty one below them: what they write there may be a list too.
    /// A greeting, a goodbye with a name under it, and a line that goes on in the next one are none.
    public static func linesOfTheirs(in text: String, around place: Range<Int>) -> Range<Int>? {
        let lines = lines(of: text)
        for block in runs(of: lines.indices.filter { !lines[$0].isBlank && !lines[$0].hasMark }) where block.count > 1 {
            let whole = lines[block.lowerBound].place.lowerBound..<lines[block.upperBound - 1].place.upperBound
            let next = block.upperBound < lines.count && lines[block.upperBound].isBlank ? lines[block.upperBound].place : nil
            guard Found(place: whole, list: nil, next: next).holds(place) else { continue }
            return lines[block].allSatisfy { line in
                line.item.split(whereSeparator: \.isWhitespace).count <= 8 && line.item.last.map { !",:;?".contains($0) } == true && !WritingRequest.isAGoodbye(line.item)
            } ? whole : nil
        }
        return nil
    }

    // MARK: - Reading

    private struct Line {
        var text: String, place: Range<Int>, mark: String, item: String
        var isBlank: Bool { text.allSatisfy(\.isWhitespace) }
        var hasMark: Bool { mark.contains { !$0.isWhitespace } }
        var isName: Bool { !hasMark && item.hasSuffix(":") }
        var indent: String { String(text.prefix(while: \.isWhitespace)) }
    }

    private static func lines(of text: String) -> [Line] {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { line in
            let (mark, item) = marked(String(line))
            return Line(text: String(line), place: line.startIndex.utf16Offset(in: text)..<line.endIndex.utf16Offset(in: text), mark: mark, item: item)
        }
    }

    /// Every list of `text`, from the top, and the short lines that say nothing of being one.
    private static func all(in text: String) -> (lists: [Found], loose: [Found]) {
        let lines = lines(of: text), written = lines.indices.filter { !lines[$0].isBlank }
        var lists: [Found] = [], loose: [Found] = []
        /// `list`, from the line `first` to the line `last`.
        func add(_ list: ListInText?, _ first: Int, _ last: Int, isSure: Bool = true, isLoose: Bool = false) {
            let place = lines[first].place.lowerBound..<lines[last].place.upperBound
            let under = last + 1 < lines.count ? lines[last + 1] : nil
            var list = list
            list?.isFollowed = under?.isBlank == false
            let found = Found(place: place, list: list, isSure: isSure, next: under?.isBlank == true ? under?.place : nil)
            if isLoose { loose.append(found) } else { lists.append(found) }
        }
        /// A sentence in one line, alone in the text or not.
        func readSentence(_ index: Int, isNamed: Bool = false) {
            guard let list = sentence(lines[index].text, isNamed: isNamed) else { return }
            // "Local: Rua Augusta, centro" has a name and a comma too.
            add(list, index, index, isSure: list.isNamed && (list.items.count > 2 || list.joints?.last.map(joins) == true) || written == [index])
        }
        for paragraph in runs(of: written) {
            let above = written.last { $0 < paragraph.lowerBound }.map { lines[$0].isName } == true
            if lines[paragraph].contains(where: \.hasMark) {
                let marked = runs(of: paragraph.filter { lines[$0].hasMark })
                for run in marked {
                    let over = run.lowerBound > paragraph.lowerBound ? run.lowerBound - 1 : nil, next = run.upperBound < paragraph.upperBound ? lines[run.upperBound] : nil
                    let isNamed = over.map { lines[$0].isName } ?? above
                    // "— Clarice", under what she said: one line with a mark is a list only below a name.
                    guard run.count > 1 || isNamed || lines.count(where: \.hasMark) > 1 else { continue }
                    // One further in than another, two sorts of marks, a line that goes on with the last one: nobody knows what is in it.
                    var told = Array(lines[run])
                    while told.last?.item.isEmpty == true { told.removeLast() }
                    let goesOn = next.map { $0.text.first?.isWhitespace == true || $0.item.first(where: \.isLetter)?.isLowercase == true } == true
                    guard run.count > 1 || isNamed, !told.isEmpty, Set(told.map(\.indent)).count == 1, Set(told.map { sort(of: $0.mark) }).count == 1, !told.contains(where: \.item.isEmpty), !goesOn else {
                        add(nil, run.lowerBound, run.upperBound - 1)
                        continue
                    }
                    var list = ListInText(items: told.map(\.item))
                    (list.marks, list.isNamed, list.isParted) = (told.map(\.mark), isNamed, marked.count > 1)
                    // What is right above them is its name, with ":" or not: "Mercado", "24/12".
                    list.head = over.map { lines[$0].text + "\n" } ?? ""
                    add(list, over ?? run.lowerBound, run.upperBound - 1)
                }
                for index in paragraph where !lines[index].hasMark { readSentence(index) }
                continue
            }
            // "Compras:", and what is under it, with a blank line between them or not.
            let names = paragraph.filter { lines[$0].isName }, starts = (above ? [paragraph.lowerBound - 1] : []) + names
            for index in paragraph.lowerBound..<(above ? paragraph.lowerBound : names.first ?? paragraph.upperBound) { if !starts.isEmpty { readSentence(index) } }
            for (start, stop) in zip(starts, starts.dropFirst() + [paragraph.upperBound]) where start + 1 < stop {
                let under = start + 1..<stop, told = Array(lines[under]), first = start < paragraph.lowerBound ? under.lowerBound : start
                if told.count == 1, sentence(told[0].text, isNamed: true) != nil {
                    readSentence(under.lowerBound, isNamed: true)
                } else if areItems(told[...]), haveOneCase(told[...]) {
                    var list = ListInText(items: told.map(\.item))
                    (list.marks, list.isNamed) = (told.map(\.mark), true)
                    if first == start { list.head = lines[start].text + "\n" }
                    add(list, first, stop - 1)
                } else if isAnItem(told[0].item, most: 5), !told[0].item.contains(where: { ",;:".contains($0) }), !WritingRequest.isAGoodbye(told[0].item) {
                    add(nil, first, stop - 1)
                } else {
                    for index in under { readSentence(index) }
                }
            }
            guard starts.isEmpty else { continue }
            let told = lines[paragraph], isAll = written.count == paragraph.count
            guard told.count > 1, told.allSatisfy({ isAnItem($0.item, most: 5) && !$0.item.contains(where: { ",;:".contains($0) }) && !WritingRequest.isAGoodbye($0.item) }) else {
                for index in paragraph { readSentence(index) }
                continue
            }
            // Short lines with something else in the text may be a signature or an address.
            guard isAll else {
                add(nil, paragraph.lowerBound, paragraph.upperBound - 1, isLoose: true)
                continue
            }
            var list = ListInText(items: told.map(\.item))
            list.marks = told.map(\.mark)
            // The first line may be its name, in capitals or not.
            add(areItems(told) && haveOneCase(told.dropFirst()) ? list : nil, paragraph.lowerBound, paragraph.upperBound - 1)
        }
        return (lists.sorted { $0.place.lowerBound < $1.place.lowerBound }, loose)
    }

    /// The numbers that follow one another, together.
    private static func runs(of numbers: [Int]) -> [Range<Int>] {
        numbers.reduce(into: []) { runs, number in
            if let last = runs.last, last.upperBound == number { runs[runs.count - 1] = last.lowerBound..<number + 1 } else { runs.append(number..<number + 1) }
        }
    }

    /// Short lines, none of them further in than another, and no goodbye.
    private static func areItems(_ lines: ArraySlice<Line>) -> Bool {
        Set(lines.map(\.indent)).count == 1
            && lines.allSatisfy { isAnItem($0.item, most: 5) && !$0.item.contains(where: { ",;:".contains($0) }) && !WritingRequest.isAGoodbye($0.item) }
    }
    /// "leite / arroz / Davi": the last one may be who writes.
    private static func haveOneCase(_ lines: ArraySlice<Line>) -> Bool { Set(lines.map { isCapital($0.item) }).count <= 1 }

    /// "Compras: arroz, feijão e leite.": the end of a line, after a colon, or all of the line.
    private static func sentence(_ line: String, isNamed: Bool) -> ListInText? {
        let whole = TextPlacement.withoutBlanks(line)
        guard !whole.isEmpty, let place = line.range(of: whole) else { return nil }
        let colon = whole.range(of: ": ", options: .backwards)
        var told = whole[(colon?.upperBound ?? whole.startIndex)...]
        let signs = told.reversed().prefix { ".!\u{2026}".contains($0) }.count, end = String(told.suffix(signs))
        told = told.dropLast(signs)
        // "Vou lá. Arroz, feijão e leite": where a sentence ends inside of it, nobody knows where the list begins.
        guard told.range(of: "[.!?\u{2026}]\\s|\\?", options: .regularExpression) == nil else { return nil }
        var found: [String] = [], between: [String] = [], rest = told
        while let sign = rest.range(of: "[,;]\\s+", options: .regularExpression) {
            found.append(String(rest[..<sign.lowerBound]))
            between.append(String(rest[sign]))
            rest = rest[sign.upperBound...]
        }
        // "Rice, beans, and milk", and "arroz, feijão e leite".
        let joint = "\\s+(e|and|ou|or|&)\\s+"
        if let last = between.last, let word = rest.range(of: "^(e|and|ou|or|&)\\s+", options: .regularExpression) {
            between[between.count - 1] = last + rest[word]
            rest = rest[word.upperBound...]
        } else if let word = rest.range(of: joint, options: .regularExpression), rest[word.upperBound...].range(of: joint, options: .regularExpression) == nil {
            found.append(String(rest[..<word.lowerBound]))
            between.append(String(rest[word]))
            rest = rest[word.upperBound...]
        }
        found.append(String(rest))
        let isJoined = between.last.map(joins) == true, isNamed = isNamed || colon != nil
        // "Rua das Flores, 120", and "Ana, Bruno e Carla às dez, sala 2": no things one after the other.
        guard found.allSatisfy({ isAnItem($0, most: 4) && $0.contains(where: \.isLetter) && !WritingRequest.isAGoodbye($0) }),
              !found.contains(where: { $0.range(of: joint, options: .regularExpression) != nil }) else { return nil }
        // With no name before it: three things, and an "e" before the last one, or only words.
        // "Local: escritório" is one thing and its name.
        guard found.count >= (isNamed ? 2 : 3), isNamed || isJoined || found.allSatisfy({ !$0.contains(" ") }), !found.contains(where: isAClause),
              !found.dropFirst().contains(where: tellsOfBefore) else { return nil }
        var list = ListInText(items: found)
        (list.head, list.joints, list.end, list.isNamed) = (String(whole[..<told.startIndex]), between, end, isNamed)
        (list.before, list.after) = (String(line[..<place.lowerBound]), String(line[place.upperBound...]))
        return list
    }

    /// "Chego às dez, levo o bolo e o suco": a verb and what it is done to, which has its article. "Lavar o carro" is a thing to do.
    private static func isAClause(_ item: String) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(item))
        guard words.count > 1, ["o", "a", "os", "as", "um", "uma", "the", "an"].contains(words[1]) else { return false }
        return !isInfinitive(words[0])
    }
    private static func isInfinitive(_ word: String) -> Bool { ["ar", "er", "ir"].contains(where: word.hasSuffix) }
    /// "Fui à feira, comprei pão e dormi".
    private static func tellsOfBefore(_ item: String) -> Bool {
        guard let verb = TextNormalizer.words(TextNormalizer.normalize(item)).first else { return false }
        return CalledByName.isPast(verb) || verb.count >= 5 && ["ei", "amos", "emos", "imos"].contains(where: verb.hasSuffix)
    }

    private static func joins(_ joint: String) -> Bool { joint.contains(where: \.isLetter) || joint.contains("&") }

    /// "- [ ] leite" has "- [ ] " before "leite".
    private static func marked(_ line: String) -> (mark: String, item: String) {
        let bullet = "[-*+\u{2022}\u{2023}\u{25E6}\u{25AA}\u{B7}\u{2013}\u{2014}]"
        return split(line, "^\\s*((\(bullet)\\s+)?(\\[[ xX]?\\]|[\u{2610}\u{2611}\u{2705}])\\s*|\(bullet)(\\s+|$)|\\d{1,3}[.)](\\s+|$))?")
    }
    private static func split(_ line: String, _ mark: String) -> (mark: String, item: String) {
        let mark = line.range(of: mark, options: .regularExpression)
        return (mark.map { String(line[$0]) } ?? "", TextPlacement.withoutBlanks(String(line[(mark?.upperBound ?? line.startIndex)...])))
    }
    /// The sort of a mark, whatever its number is, ticked or not.
    private static func sort(of mark: String) -> String {
        TextPlacement.withoutBlanks(unticked(mark)).replacingOccurrences(of: "\\d+", with: "1", options: .regularExpression)
    }

    /// A thing, with how much of it, and no clause of a sentence: "2 kg de arroz", and not "que horas você chega".
    private static func isAnItem(_ text: String, most: Int) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(text))
        guard let first = words.first, words.count <= (first.first?.isNumber == true ? most + 2 : most), let last = text.last else { return false }
        return !".!?:;,\u{2026}".contains(last) && !clauses.contains(first)
    }
    private static let clauses: Set<String> = [
        "que", "mas", "porque", "pois", "se", "quando", "eu", "ele", "ela", "voce", "vc", "nao", "me", "te", "tudo", "but", "that", "because", "if", "when", "i", "he", "she",
        "you", "we", "they", "not", "so",
    ]

    // MARK: - What is of them all

    /// "Comprar pão, leite e arroz", "suco de uva, limão e manga": a sentence says once what is of all of them. A verb of getting things surely is,
    /// and where only the first one is longer nobody knows.
    private enum Lead { case none, known(String), unknown }
    private var lead: Lead {
        guard joints != nil else { return .none }
        let told = items.map { TextNormalizer.words(TextNormalizer.normalize($0)) }, others = told.dropFirst()
        guard told[0].count > 1, let first = items[0].firstIndex(where: \.isWhitespace) else { return .none }
        func isATask(_ words: [String]) -> Bool { words.count > 1 && (Self.getting.contains(words[0]) || Self.isInfinitive(words[0])) }
        if isATask(told[0]) {
            // "Lavar o carro, buscar a Bia e pagar a luz": each one has its own.
            if others.allSatisfy(isATask) { return .none }
            return Self.getting.contains(told[0][0]) && !others.contains(where: isATask) ? .known(String(items[0][...first])) : .unknown
        }
        return others.allSatisfy { $0.count < told[0].count } && (!isNamed || told[0].contains(where: Self.linking.contains)) ? .unknown : .none
    }
    private static let getting = ActionVerbs.forms(["comprar", "levar", "trazer", "pegar", "buscar", "pedir", "encomendar"]).union([
        "traz", "traga", "comprei", "levei", "trouxe", "peguei", "busquei", "pedi", "encomendei", "buy", "get", "bring", "take", "order", "bought", "got", "brought",
    ])
    private static let linking: Set<String> = ["de", "do", "da", "com", "para", "pra", "pro", "of", "with", "for"]

    /// "Levar gelo, carvão e pão na sexta": what is said at the end may be of all of them too.
    private var mayEndForAll: Bool {
        guard joints != nil else { return false }
        let told = items.map { !Self.closing.isDisjoint(with: TextNormalizer.words(TextNormalizer.normalize($0)).dropFirst()) }
        return told.last == true && !told.dropLast().contains(true)
    }
    private static let closing: Set<String> = ["pra", "para", "pro", "ate", "hoje", "amanha", "no", "na", "em", "for", "by", "at", "on", "today", "tomorrow", "tonight"]

    // MARK: - More of it

    /// Whether one of `things` is in it already.
    public func has(_ things: [String]) -> Bool { !Set(items.map(Self.plain)).isDisjoint(with: things.map(Self.plain)) }

    /// All of the text, with `new` at the end of the list, or at its start: "…, leite e macarrão.", or one more line. Nil when it has one of them
    /// already: then it may be where they want it to go. Nil too when that may not be the end they say, `of` a whole text or of a list.
    public func adding(_ new: [String], atTheTop: Bool = false, of whole: WritingRequest.Added.Whole? = nil) -> String? {
        guard !new.isEmpty, !new.contains(where: { Self.plain($0).isEmpty }), !has(new), atTheTop || !mayEndForAll, isItsEnd(atTheTop: atTheTop, of: whole) else { return nil }
        var list = self
        if atTheTop {
            switch lead {
            case .none: break
            case let .known(words): (list.head, list.items[0]) = (head + words, String(items[0].dropFirst(words.count)))
            case .unknown: return nil
            }
        }
        // "Arroz, feijão e leite": there the first word begins the sentence, and another one would.
        let areNames = list.items.allSatisfy(Self.isCapital), added = areNames && (items.count > 1 || joints == nil) ? new.map(Self.capital) : new
        // "Põe Mercado no começo", where nothing else is in capitals: a title, more than a thing to buy.
        guard !atTheTop || !hasNoName && (areNames || !Self.isCapital(list.items[0]) && !new.contains(where: Self.isCapital)) else { return nil }
        list.items = atTheTop ? added + list.items : list.items + added
        if let joints {
            let comma = joints.first { !Self.joins($0) } ?? ", "
            if atTheTop { list.joints = added.map { _ in comma } + joints } else {
                // The "e" goes before the last of them again.
                let last = joints.last.flatMap { Self.joins($0) ? $0 : nil }
                list.joints = joints.dropLast(last == nil ? 0 : 1) + (last == nil ? [] : [comma]) + added.dropLast().map { _ in comma } + [last ?? comma]
            }
        } else {
            list.marks = Self.numbered(atTheTop ? added.map { _ in Self.unticked(marks[0]) } + marks : marks + added.map { _ in Self.unticked(marks[marks.count - 1]) }, from: marks[0])
        }
        return list.text
    }

    /// Whether the end they say is this one. That of the text is, with nothing past the list and no more than a title over it; "no final" alone is
    /// where the cursor is in it, and with only a goodbye below.
    private func isItsEnd(atTheTop: Bool, of whole: WritingRequest.Added.Whole?) -> Bool {
        let above = Self.lines(of: before).filter { !$0.isBlank }.map(\.item), below = Self.lines(of: after).filter { !$0.isBlank }.map(\.item)
        switch whole {
        case .list?: return true
        case .text? where atTheTop: return above.isEmpty && head.isEmpty
        case .text?: return below.isEmpty && (above.isEmpty || above.count == 1 && !isNamed)
        case nil: return isHere || (atTheTop ? above.allSatisfy(WritingRequest.isAGoodbye) : Self.areAGoodbye(below))
        }
    }
    /// "Obrigado", with who writes under it, or only who writes.
    private static func areAGoodbye(_ lines: [String]) -> Bool {
        guard let first = lines.first else { return true }
        let words = lines.map { $0.split(whereSeparator: \.isWhitespace) }
        if WritingRequest.isAGoodbye(first) { return lines.count <= 6 && words[0].count <= 10 && zip(words, lines).dropFirst().allSatisfy { $0.count <= 5 && !$1.contains(":") } }
        return lines.count == 1 && words[0].count <= 3 && !first.contains(where: { ".:;,!?".contains($0) || $0.isNumber }) && words[0].allSatisfy { $0.first?.isUppercase == true }
            && !isInfinitive(TextNormalizer.normalize(String(words[0][0])))
    }

    private static func plain(_ item: String) -> String { TextNormalizer.words(TextNormalizer.normalize(item)).joined(separator: " ") }
    private static func isCapital(_ item: String) -> Bool { item.first { $0.isLetter }?.isUppercase == true }
    private static func capital(_ item: String) -> String { item.prefix(1).uppercased() + item.dropFirst() }
    /// What was not bought yet has no tick.
    private static func unticked(_ mark: String) -> String {
        mark.replacingOccurrences(of: "[x]", with: "[ ]").replacingOccurrences(of: "[X]", with: "[ ]").replacingOccurrences(of: "\u{2611}", with: "\u{2610}")
            .replacingOccurrences(of: "\u{2705}", with: "\u{2610}")
    }
    /// The marks again, counted from where `first` begins, when they are numbers.
    private static func numbered(_ marks: [String], from first: String) -> [String] {
        guard let digits = first.range(of: "\\d+", options: .regularExpression), let start = Int(first[digits]) else { return marks }
        return marks.indices.map { first.replacingCharacters(in: digits, with: "\(start + $0)") }
    }

    private var text: String {
        guard let joints else { return before + head + zip(marks, items).map(+).joined(separator: "\n") + after }
        return before + head + zip(items, joints + [""]).map(+).joined() + end + after
    }

    // MARK: - The same, laid out another way

    /// "compras\nsal\narroz": short lines, and nothing says whether the first one is what the list is called.
    private var hasNoName: Bool { joints == nil && !isNamed && !marks.contains { $0.contains { !$0.isWhitespace } } }

    /// All of the text, with the list as `layout` says; nil where the words of it would not be enough to do it well. `isOwn`: the assistant wrote it,
    /// and a name of its own would be in capitals.
    func laidOut(_ layout: TextLayout, isOwn: Bool = false) -> String? {
        guard items.count > 1, !isParted else { return nil }
        // To stay in lines, or in one, asks nothing of the first of them but its capital.
        let isNumbered = layout.isSorted || layout.shape == .numbers || layout.shape == .marks
        if hasNoName, isNumbered && !isOwn || layout.shape != .lines && items.contains(where: Self.isCapital) || layout.isSorted && items.contains(where: Self.isCapital) { return nil }
        // Each tick is of its item, and another mark would lose it.
        guard layout.shape == nil || layout.shape == .lines || !marks.contains(where: { $0 != Self.unticked($0) }) else { return nil }
        var list = self
        if joints != nil, layout.isSorted || layout.shape != .line {
            guard !mayEndForAll else { return nil }
            switch lead {
            case .none: break
            // In lines of their own nobody knows where that goes.
            case let .known(words) where layout.shape == nil: (list.head, list.items[0]) = (head + words, String(items[0].dropFirst(words.count)))
            default: return nil
            }
        }
        if layout.isSorted {
            // "Arroz, feijão e leite" begins with the word that begins the sentence.
            guard joints == nil || !list.head.isEmpty || list.items.allSatisfy(Self.isCapital) || !Self.isCapital(list.items[0]) else { return nil }
            let items = list.items, order = items.indices.sorted { items[$0].compare(items[$1], options: [.caseInsensitive, .diacriticInsensitive, .numeric]) == .orderedAscending }
            (list.items, list.marks) = (order.map { items[$0] }, joints == nil ? order.map { marks[$0] } : [])
        }
        let indent = marks.first.map { String($0.prefix(while: \.isWhitespace)) } ?? ""
        switch layout.shape {
        case nil: break
        case .line:
            guard joints == nil else { break }
            guard !items.contains(where: { $0.contains { ",;".contains($0) } || $0.last.map(".!?".contains) == true }) else { return nil }
            if !head.isEmpty {
                let name = TextPlacement.withoutBlanks(head)
                list.head = name + (name.hasSuffix(":") ? " " : ": ")
            }
            list.joints = items.dropLast().map { _ in ", " }
        case .lines, .marks, .numbers:
            // Right above other words, the last of them would seem to go on.
            guard joints == nil || !isFollowed else { return nil }
            list.toLines()
            // Each one is on its own line, and only a mark that was asked for is another.
            if layout.shape == .marks { list.marks = list.items.map { _ in indent + "- " } }
            if layout.shape == .numbers { list.marks = list.items.indices.map { indent + "\($0 + 1). " } }
        }
        if list.joints == nil, layout.shape == nil { list.marks = Self.numbered(list.marks, from: marks.first ?? "") }
        return layout.inItsCase(list.text)
    }

    private mutating func toLines() {
        guard joints != nil else { return }
        if !head.isEmpty { head = String(head.reversed().drop(while: \.isWhitespace).reversed()) + "\n" }
        (joints, end, marks) = (nil, end == "." ? "" : end, items.map { _ in "" })
    }

    // MARK: - The same words

    /// Whether `new` has all that `old` says and nothing else: only the order, the lines, the signs, the numbers of the items and the "e" may differ.
    /// Told by the letters, since a word that was glued to another comes apart.
    static func isSame(_ old: String, _ new: String) -> Bool {
        func letters(_ text: String) -> [Character] {
            text.split(whereSeparator: \.isNewline).flatMap { TextNormalizer.words(TextNormalizer.normalize(withoutItsMark(String($0)))) }
                .filter { !["e", "and", "ou", "or"].contains($0) }.joined().sorted()
        }
        return letters(old) == letters(new)
    }

    /// Whether each word of `old` is in `new`, which may have more.
    static func keepsAll(of old: String, in new: String) -> Bool {
        func words(_ text: String) -> [String: Int] {
            text.split(whereSeparator: \.isNewline).flatMap { TextNormalizer.words(TextNormalizer.normalize(withoutItsMark(String($0)))) }
                .filter { !["e", "and", "ou", "or"].contains($0) }.reduce(into: [:]) { $0[$1, default: 0] += 1 }
        }
        let there = words(new)
        return words(old).allSatisfy { there[$0.key, default: 0] >= $0.value }
    }

    /// Whether what `old` has under another thing, further in, is under it in `new` too. More may be there.
    static func keepsLevels(of old: String, in new: String) -> Bool {
        var left = under(new)
        return under(old).allSatisfy { one in left.firstIndex(of: one).map { left.remove(at: $0) } != nil }
    }
    /// Each line that is further in than one above it, with that one.
    private static func under(_ text: String) -> [[String]] {
        var open: [(depth: Int, said: String)] = [], found: [[String]] = []
        for line in text.split(whereSeparator: \.isNewline).map(String.init) where !line.allSatisfy(\.isWhitespace) {
            let depth = line.prefix(while: \.isWhitespace).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }, said = plain(withoutItsMark(line))
            open.removeAll { $0.depth >= depth }
            if let over = open.last { found.append([said, over.said]) }
            open.append((depth, said))
        }
        return found
    }
    /// "1.2. arroz" and "b) arroz" are of a model that counts them its own way.
    private static func withoutItsMark(_ line: String) -> String {
        let (mark, item) = marked(line)
        return mark.contains { !$0.isWhitespace } ? item : split(line, "^\\s*((\\d{1,3}\\.)+\\d{1,3}[.)]?|[a-zA-Z][.)])\\s+").item
    }
}

/// The same words in another shape: one under the other, in the order of the alphabet, with numbers, apart by commas, in capitals.
public struct TextLayout: Hashable, Sendable {
    public enum Shape: Hashable, Sendable { case lines, marks, numbers, line }
    public enum Letters: Hashable, Sendable { case capitals, small }

    public var shape: Shape?
    public var isSorted = false
    public var letters: Letters?

    /// `words`: all that an order says of how the text is to be (`TextIntent.laysOut`), normalized. Nil for what only sounds like it: "um do lado do
    /// outro" is how windows go, and "embaixo do outro" where one thing does.
    init?(_ words: [String]) {
        func says(_ any: String...) -> Bool { !Set(any).isDisjoint(with: words) }
        isSorted = says("alfabetica", "alfabetico", "alfabeticamente", "alphabetical", "alphabetic", "alphabetically")
        letters = says("maiuscula", "maiusculas", "maiusculo", "maiusculos", "uppercase", "caps", "capitals", "capital", "alta") ? .capitals
            : says("minuscula", "minusculas", "minusculo", "minusculos", "lowercase", "baixa") ? .small : nil
        let isEach = says("cada", "each", "every", "por", "per", "propria", "own", "separadas", "separada", "separate")
        // "Põe um embaixo" is of one thing alone.
        let isSeveral = says("outro", "outra", "outros", "outras", "other", "another") && says("um", "uma", "1", "one", "cada", "each", "every", "item", "itens", "items", "todos", "todas", "tudo", "all", "them", "eles", "elas")
        // "On the list" is where something goes.
        let isAList = words.indices.contains { ["lista", "list"].contains(words[$0]) && $0 > 0 && ["em", "numa", "uma", "de", "a", "as", "in", "into"].contains(words[$0 - 1]) }
        shape = if says("numeros", "numerado", "numerada", "numerados", "numeradas", "numbers", "numbered") { .numbers }
            else if says("virgula", "virgulas", "comma", "commas") { .line }
            else if says("topico", "topicos", "bullet", "bullets", "points", "marcador", "marcadores") { .marks }
            else if says("linha", "line") { isEach ? .lines : .line }
            else if isAList || says("linhas", "lines", "coluna", "column") || isSeveral && says("embaixo", "debaixo", "abaixo", "baixo", "under", "below", "underneath") { .lines }
            else { nil }
        if shape == nil, !isSorted, letters == nil { return nil }
    }

    init(shape: Shape? = nil, isSorted: Bool = false) { (self.shape, self.isSorted) = (shape, isSorted) }

    /// `text` laid out so, with its own words and no model; nil when this is not enough to do it. `place`: where the cursor is in it (`ListInText`).
    /// `isOwn`: the assistant wrote it.
    public func of(_ text: String, near place: Range<Int>? = nil, isOwn: Bool = false) -> String? {
        guard shape != nil || isSorted else { return hasAnAddress(text) ? nil : inItsCase(text) }
        return ListInText(text, near: place)?.laidOut(self, isOwn: isOwn)
    }

    /// Whether there is something in `text` to be laid out: two things, two lines, two sentences. Any text has letters.
    public func fits(_ text: String) -> Bool {
        if shape == nil, !isSorted { return text.contains(where: \.isLetter) }
        return TextPlacement.withoutBlanks(text).dropLast().contains { ",;.!?\n\u{2026}".contains($0) || $0.isNewline } || ListInText.isIn(text)
    }

    func inItsCase(_ text: String) -> String? {
        guard let letters else { return text }
        guard !hasAnAddress(text) else { return nil }
        return letters == .capitals ? text.uppercased() : text.lowercased()
    }

    /// An address in capitals may go nowhere.
    private func hasAnAddress(_ text: String) -> Bool { text.contains("://") || text.contains("@") || text.lowercased().contains("www.") }
}
