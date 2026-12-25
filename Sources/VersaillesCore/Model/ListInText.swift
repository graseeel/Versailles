import Foundation

/// A text that ends in a list, the way people write one: in a sentence ("Compras: arroz, feijão e leite.") or in lines of its own.
///
/// What is done with it here is done with the very words that are there: no model is asked, and nothing is lost or made up. Nil for any other
/// text and wherever it is not sure, since a sentence has commas for many other things.
public struct ListInText: Hashable, Sendable {
    /// What comes before the first item, as it is: "Compras: ", or whole lines.
    private var head: String
    public private(set) var items: [String]
    /// What keeps the items apart in a sentence: ", " and " e ". Nil in lines.
    private var joints: [String]?
    /// What each line has before its item: "- ", "2. ", or nothing.
    private var marks: [String] = []
    /// The dot at the end of the sentence.
    private var end = ""
    /// The blanks around all of it, which stay.
    private let before: String, after: String

    public init?(_ text: String) {
        let whole = TextPlacement.withoutBlanks(text)
        guard !whole.isEmpty, let place = text.range(of: whole), !whole.contains("\u{FFFC}") else { return nil }
        (before, after) = (String(text[..<place.lowerBound]), String(text[place.upperBound...]))
        (head, items) = ("", [])
        if !readLines(whole), !readSentence(whole) { return nil }
    }

    // MARK: - Reading

    /// "Compras:\n- arroz\n- feijão": the lines at the end that are short and close no sentence, below a name or nothing.
    private mutating func readLines(_ whole: String) -> Bool {
        let lines = whole.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        guard lines.count > 1 else { return false }
        let told = lines.map(Self.marked), hasMarks = told[told.count - 1].mark.contains { !$0.isWhitespace }
        var start = lines.count
        while start > 0, Self.isAnItem(told[start - 1].item, most: hasMarks ? 12 : 5), hasMarks || !told[start - 1].item.contains(where: { ",;:".contains($0) }), told[start - 1].mark.contains(where: { !$0.isWhitespace }) == hasMarks { start -= 1 }
        // One line alone is an item only right under the name of the list.
        let isNamed = start > 0 && lines[start - 1].hasSuffix(":")
        guard lines.count - start > (isNamed ? 0 : 1), start == 0 || isNamed || hasMarks || lines[start - 1].allSatisfy(\.isWhitespace) else { return false }
        (head, items, marks) = (lines[..<start].map { $0 + "\n" }.joined(), told[start...].map(\.item), told[start...].map(\.mark))
        return true
    }

    /// "Compras: arroz, feijão e leite.": the end of the last line, after a colon, or all of the line.
    private mutating func readSentence(_ whole: String) -> Bool {
        let line = whole.lastIndex(where: \.isNewline).map { whole.index(after: $0) } ?? whole.startIndex
        let colon = whole[line...].range(of: ": ", options: .backwards)
        var told = whole[(colon?.upperBound ?? line)...]
        let signs = told.reversed().prefix { ".!\u{2026}".contains($0) }.count
        (end, told) = (String(told.suffix(signs)), told.dropLast(signs))
        // "Vou lá. Arroz, feijão e leite": where a sentence ends inside of it, nobody knows where the list begins.
        guard told.range(of: "[.!?\u{2026}]\\s|\\?", options: .regularExpression) == nil else { return false }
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
        let isJoined = between.last.map(Self.joins) == true
        guard found.allSatisfy({ Self.isAnItem($0, most: 4) }) else { return false }
        // With no name before it: three things, and an "e" before the last one, or only words.
        // "Local: escritório" is one thing and its name.
        guard found.count >= (colon == nil ? 3 : 2), colon != nil || isJoined || found.allSatisfy({ !$0.contains(" ") }), !found.contains(where: Self.isAClause),
              !found.dropFirst().contains(where: Self.tellsOfBefore) else { return false }
        (head, items, joints) = (String(whole[..<told.startIndex]), found, between)
        return true
    }

    /// "Chego às dez, levo o bolo e o suco": a verb and what it is done to, which has its article. "Lavar o carro" is a thing to do.
    private static func isAClause(_ item: String) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(item))
        guard words.count > 1, ["o", "a", "os", "as", "um", "uma", "the", "an"].contains(words[1]) else { return false }
        return !["ar", "er", "ir"].contains(where: words[0].hasSuffix)
    }
    /// "Fui à feira, comprei pão e dormi".
    private static func tellsOfBefore(_ item: String) -> Bool {
        guard let verb = TextNormalizer.words(TextNormalizer.normalize(item)).first else { return false }
        return CalledByName.isPast(verb) || verb.count >= 5 && ["ei", "amos", "emos", "imos"].contains(where: verb.hasSuffix)
    }

    private static func joins(_ joint: String) -> Bool { joint.contains(where: \.isLetter) || joint.contains("&") }

    /// "- [ ] leite" has "- [ ] " before "leite".
    private static func marked(_ line: String) -> (mark: String, item: String) {
        let mark = line.range(of: "^\\s*(([-*+\u{2022}\u{2023}\u{25E6}\u{25AA}\u{B7}\u{2013}\u{2014}]\\s+)?(\\[[ xX]?\\]|[\u{2610}\u{2611}\u{2705}])\\s*|[-*+\u{2022}\u{2023}\u{25E6}\u{25AA}\u{B7}\u{2013}\u{2014}]\\s+|\\d{1,3}[.)]\\s+)?",
                              options: .regularExpression)
        return (mark.map { String(line[$0]) } ?? "", TextPlacement.withoutBlanks(String(line[(mark?.upperBound ?? line.startIndex)...])))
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

    // MARK: - More of it

    /// The list with `new` at its end, or at its start: "…, leite e macarrão.", or one more line. Nil when it has one of them already: then it may be
    /// where they want it to go.
    public func adding(_ new: [String], atTheTop: Bool = false) -> String? {
        let held = Set(items.map(Self.plain))
        guard !new.isEmpty, new.allSatisfy({ !Self.plain($0).isEmpty && !held.contains(Self.plain($0)) }) else { return nil }
        // "Arroz, feijão e leite": there the first word begins the sentence, and another one would.
        let areNames = items.allSatisfy(Self.isCapital), added = areNames && (items.count > 1 || joints == nil) ? new.map(Self.capital) : new
        // "Põe Mercado no começo", where nothing else is in capitals: a title, more than a thing to buy.
        guard !atTheTop || !mayHaveATitle && (areNames || !Self.isCapital(items[0]) && !new.contains(where: Self.isCapital)) else { return nil }
        var list = self
        list.items = atTheTop ? added + items : items + added
        if let joints {
            let comma = joints.first { !Self.joins($0) } ?? ", "
            if atTheTop { list.joints = added.map { _ in comma } + joints } else {
                // The "e" goes before the last of them again.
                let last = joints.last.flatMap { Self.joins($0) ? $0 : nil }
                list.joints = joints.dropLast(last == nil ? 0 : 1) + (last == nil ? [] : [comma]) + added.dropLast().map { _ in comma } + [last ?? comma]
            }
        } else {
            list.marks = Self.numbered(atTheTop ? added.map { _ in marks[0] } + marks : marks + added.map { _ in Self.unticked(marks[marks.count - 1]) }, from: marks[0])
        }
        return list.text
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

    /// "Compras\nArroz\nFeijão": the first line may be the name of the list, and nothing says so.
    private var mayHaveATitle: Bool { joints == nil && head.isEmpty && !marks.contains { $0.contains { !$0.isWhitespace } } && items.contains(where: Self.isCapital) }

    /// Nil where the words of the list would not be enough to do it well.
    func laidOut(_ layout: TextLayout) -> String? {
        // Only the last line of several is known to be a list.
        guard items.count > 1, !mayHaveATitle || layout.shape == .lines && !layout.isSorted, joints == nil || !head.contains(where: \.isNewline) else { return nil }
        // Each tick is of its item, and another mark would lose it.
        guard layout.shape == nil || layout.shape == .lines || !marks.contains(where: { $0 != Self.unticked($0) }) else { return nil }
        var list = self
        if layout.isSorted {
            // "Arroz, feijão e leite" begins with the word that begins the sentence.
            guard joints == nil || !head.isEmpty || items.allSatisfy(Self.isCapital) || !Self.isCapital(items[0]) else { return nil }
            let order = items.indices.sorted { items[$0].compare(items[$1], options: [.caseInsensitive, .diacriticInsensitive, .numeric]) == .orderedAscending }
            (list.items, list.marks) = (order.map { items[$0] }, joints == nil ? order.map { marks[$0] } : [])
        }
        switch layout.shape {
        case nil: break
        case .line:
            guard joints == nil else { break }
            if !head.isEmpty {
                let name = TextPlacement.withoutBlanks(head)
                guard !name.contains(where: \.isNewline) else { return nil }
                list.head = name + (name.hasSuffix(":") ? " " : ": ")
            }
            list.joints = items.dropLast().map { _ in ", " }
        case .lines, .marks, .numbers:
            list.toLines()
            // Each one is on its own line, and only a mark that was asked for is another.
            if layout.shape == .marks { list.marks = list.items.map { _ in "- " } }
            if layout.shape == .numbers { list.marks = list.items.indices.map { "\($0 + 1). " } }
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
            text.split(whereSeparator: \.isNewline).flatMap { TextNormalizer.words(TextNormalizer.normalize(marked(String($0)).item)) }
                .filter { !["e", "and", "ou", "or"].contains($0) }.joined().sorted()
        }
        return letters(old) == letters(new)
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

    /// `text` laid out so, with its own words and no model; nil when this is not enough to do it.
    public func of(_ text: String) -> String? {
        guard shape != nil || isSorted else { return hasAnAddress(text) ? nil : inItsCase(text) }
        return ListInText(text)?.laidOut(self)
    }

    /// Whether there is something in `text` to be laid out: two things, two lines, two sentences. Any text has letters.
    public func fits(_ text: String) -> Bool {
        if shape == nil, !isSorted { return text.contains(where: \.isLetter) }
        return TextPlacement.withoutBlanks(text).dropLast().contains { ",;.!?\n\u{2026}".contains($0) || $0.isNewline } || (ListInText(text)?.items.count ?? 0) > 1
    }

    func inItsCase(_ text: String) -> String? {
        guard let letters else { return text }
        guard !hasAnAddress(text) else { return nil }
        return letters == .capitals ? text.uppercased() : text.lowercased()
    }

    /// An address in capitals may go nowhere.
    private func hasAnAddress(_ text: String) -> Bool { text.contains("://") || text.contains("@") || text.lowercased().contains("www.") }
}
