import VersaillesCore

/// A text as the programs keep it: in the place of each paragraph or link there is a mark, and its words are in an object of
/// its own.
struct TextNode: Sendable, Equatable {
    static let mark: Unicode.Scalar = "\u{FFFC}"

    var object: Accessible
    var text: String
    /// What the marks of `text` stand for, in the same order.
    var held: [TextNode] = []
    /// On lines of its own, as a paragraph is and a link is not.
    var isBlock = false
}

/// What a field holds as one text, the way a person reads it, and which object has each part: a cursor can only be put in the
/// object that has the words. Places in the text are in UTF-16 units, as the rest of the app counts; the programs count characters.
struct FieldText: Sendable, Equatable {
    private struct Part: Equatable {
        var object: Accessible
        /// Characters of the object before this part.
        var offset: Int
        var text: String
        /// Where it is in `whole`.
        var start: Int
        var end: Int { start + text.utf16.count }
        var limit: Int { offset + text.unicodeScalars.count }
    }

    /// Firefox puts it after each character that takes two units of UTF-16, for the places to be the same as in its pages.
    static let filling: Unicode.Scalar = "\u{FEFF}"

    private var parts: [Part] = []
    private var root: (object: Accessible, count: Int)
    /// The ones with characters of two units, for `selected(_:cursor:of:)`.
    private var wide: [Accessible: String] = [:]
    private(set) var whole = ""
    /// False when the program only tells what shows of a longer text.
    var isWhole = true

    static func == (one: FieldText, other: FieldText) -> Bool { one.parts == other.parts && one.whole == other.whole }

    init(_ node: TextNode) {
        root = (node.object, node.text.unicodeScalars.count)
        var breaksLine = false
        add(node, breaksLine: &breaksLine)
    }

    private mutating func add(_ node: TextNode, breaksLine: inout Bool) {
        if node.text.utf16.count != node.text.unicodeScalars.count { wide[node.object] = node.text }
        var offset = 0
        for (index, piece) in node.text.unicodeScalars.split(separator: TextNode.mark, omittingEmptySubsequences: false).enumerated() {
            if !piece.isEmpty || node.held.isEmpty {
                if breaksLine, !parts.isEmpty { whole += "\n" }
                breaksLine = false
                var words = piece[...]
                // The break that ends a paragraph, or that keeps an empty one open, is the line of its own it already has.
                if node.isBlock, index == node.held.count, words.last == "\n" { words.removeLast() }
                for part in words.split(separator: Self.filling, omittingEmptySubsequences: false) {
                    parts.append(Part(object: node.object, offset: offset + words.distance(from: words.startIndex, to: part.startIndex),
                                      text: String(part), start: whole.utf16.count))
                    whole += String(part)
                }
            }
            offset += piece.count + 1
            guard index < node.held.count else { continue }
            let inner = node.held[index]
            breaksLine = breaksLine || inner.isBlock
            add(inner, breaksLine: &breaksLine)
            breaksLine = breaksLine || inner.isBlock
        }
    }

    /// Every object with a part of the text, the ones inside others first: they know better where the cursor is.
    var objects: [Accessible] {
        var seen: Set<Accessible> = []
        return parts.reversed().map(\.object).filter { $0 != root.object && seen.insert($0).inserted } + [root.object]
    }

    private static func units(_ part: Part, _ characters: Int) -> Int {
        part.start + String(part.text.unicodeScalars.prefix(characters)).utf16.count
    }

    /// Whether the cursor has to be known for what the object says is selected to be believed.
    func isWide(_ object: Accessible) -> Bool { wide[object] != nil }

    /// What is selected in an object, as it counts characters. Chrome, asked for it in a text with an emoji, takes away twice
    /// the units that the emoji has more than others; the cursor, at one of the two ends, it tells right.
    func selected(_ told: Range<Int>, cursor: Int?, of object: Accessible) -> Range<Int> {
        guard let text = wide[object], let cursor, ![told.lowerBound, told.upperBound].contains(cursor) else { return told }
        let ends = [told.lowerBound, told.upperBound].map { String(text.unicodeScalars.prefix($0)).utf16.count }
        return ends.contains(cursor) ? ends[0]..<ends[1] : told
    }

    /// Where the cursor is, as the object that has it tells.
    func cursor(at offset: Int, of object: Accessible) -> Int? {
        parts.first { $0.object == object && $0.offset <= offset && offset <= $0.limit }.map { Self.units($0, offset - $0.offset) }
    }

    /// The part of the whole text that is selected, from what each object says is selected of its own words.
    func selection(_ ranges: [Accessible: Range<Int>]) -> Range<Int>? {
        let found = parts.compactMap { part -> Range<Int>? in
            guard let range = ranges[part.object], range.lowerBound < part.limit, range.upperBound > part.offset else { return nil }
            return Self.units(part, max(range.lowerBound - part.offset, 0))..<Self.units(part, min(range.upperBound, part.limit) - part.offset)
        }
        guard let start = found.map(\.lowerBound).min(), let end = found.map(\.upperBound).max(), start < end else { return nil }
        return start..<end
    }

    /// The object to ask for `range` to be selected, and the range as that object counts. Nil across two of them, unless it is
    /// everything, and when it would cut a character in two.
    func target(of range: Range<Int>) -> (object: Accessible, range: Range<Int>)? {
        guard !range.isEmpty else {
            return parts.first { $0.start <= range.lowerBound && range.lowerBound <= $0.end }.flatMap { part in
                Self.characters(of: part, before: range.lowerBound).map { (part.object, part.offset + $0..<part.offset + $0) }
            }
        }
        if let first = parts.first(where: { $0.start <= range.lowerBound && range.lowerBound < $0.end }),
           let last = parts.last(where: { $0.start < range.upperBound && range.upperBound <= $0.end }), first.object == last.object,
           let start = Self.characters(of: first, before: range.lowerBound), let end = Self.characters(of: last, before: range.upperBound) {
            return (first.object, first.offset + start..<last.offset + end)
        }
        return range == 0..<whole.utf16.count ? (root.object, 0..<root.count) : nil
    }

    private static func characters(of part: Part, before place: Int) -> Int? {
        let units = part.text.utf16
        let index = units.index(units.startIndex, offsetBy: place - part.start)
        return index.samePosition(in: part.text.unicodeScalars).map { part.text.unicodeScalars.distance(from: part.text.unicodeScalars.startIndex, to: $0) }
    }
}

extension AccessibilityBus {
    /// What fits in the line of the words around it, with roles of AT-SPI: links, words, icons, pictures and buttons.
    private static let inline: Set<Int> = [26, 27, 29, 43, 62, 88, 116]
    /// Words the programs put in the text itself, with no mark for them.
    private static let plainWords = 116

    /// The text of a field, or nil when some part of it did not answer.
    func fieldText(of object: Accessible) async -> FieldText? {
        guard await role(of: object) == AccessibleKind.document, await text(of: object) == nil else {
            return await textNode(object, isBlock: false).map(FieldText.init)
        }
        // A document of Writer has no text of its own, and tells only of the paragraphs that show.
        let paragraphs = await children(of: object)
        let read = await together(paragraphs) { await self.textNode($0, isBlock: true) }.compactMap { $0 }
        guard !read.isEmpty, read.count == paragraphs.count else { return nil }
        var field = FieldText(TextNode(object: object, text: String(repeating: Character(TextNode.mark), count: read.count), held: read))
        async let before = goesOn(paragraphs[0], 11)
        let after = await goesOn(paragraphs[paragraphs.count - 1], 10)
        field.isWhole = await !(before) && !after
        return field
    }

    /// Whether the text goes on in another object: the relations 10 (to the next) and 11 (from the one before).
    private func goesOn(_ paragraph: Accessible, _ relation: Double) async -> Bool {
        guard let answer = try? await ask(paragraph, Interface.accessible, "GetRelationSet")[0] else { return true }
        return answer.list.contains { $0[0]?.number == relation && $0[1]?.list.isEmpty == false }
    }

    private func textNode(_ object: Accessible, isBlock: Bool, depth: Int = 0) async -> TextNode? {
        guard let text = await text(of: object) else {
            // A picture among the words has none.
            guard depth > 0, let interfaces = try? await ask(object, Interface.accessible, "GetInterfaces")[0] else { return nil }
            return interfaces.list.contains(.text(Interface.text)) ? nil : TextNode(object: object, text: "", isBlock: isBlock)
        }
        let marks = text.unicodeScalars.count { $0 == TextNode.mark }
        guard marks > 0 else { return TextNode(object: object, text: text, isBlock: isBlock) }
        guard depth < 12, marks < 1_000 else { return nil }
        let inside = await together(await children(of: object)) { ($0, await self.role(of: $0)) }.filter { $0.1 != Self.plainWords }
        guard inside.count == marks else { return nil }
        let held = await together(inside) { child, role in
            await self.textNode(child, isBlock: role.map { !Self.inline.contains($0) } ?? false, depth: depth + 1)
        }.compactMap { $0 }
        return held.count == marks ? TextNode(object: object, text: text, held: held, isBlock: isBlock) : nil
    }

    /// What is selected in a field, or where its cursor is; nil when nobody says.
    func selection(in field: FieldText) async -> Range<Int>? {
        let ranges = await together(field.objects) { object -> (Accessible, Range<Int>)? in
            guard let count = try? await self.ask(object, Interface.text, "GetNSelections")[0]?.number, count > 0,
                  let answer = try? await self.ask(object, Interface.text, "GetSelection", [.int(0)]),
                  let one = answer[0]?.number, let other = answer[1]?.number, one >= 0, other >= 0, one != other else { return nil }
            let told = Int(min(one, other))..<Int(max(one, other))
            guard field.isWide(object) else { return (object, told) }
            return (object, field.selected(told, cursor: await self.property(object, Interface.text, "CaretOffset")?.number.map { Int($0) }, of: object))
        }.compactMap { $0 }
        if let selected = field.selection(Dictionary(ranges, uniquingKeysWith: { first, _ in first })) { return selected }
        let cursors = await together(field.objects) { ($0, await self.property($0, Interface.text, "CaretOffset")?.number) }
        return cursors.lazy.compactMap { object, offset in offset.flatMap { $0 >= 0 ? field.cursor(at: Int($0), of: object) : nil } }.first.map { $0..<$0 }
    }

    /// Selects a part of a field, or puts the cursor there, and waits until the program says that it is so.
    func select(_ range: Range<Int>, in field: FieldText) async -> Bool {
        guard let (object, place) = field.target(of: range) else { return false }
        let ends = [BusArgument.int(Int32(place.lowerBound)), .int(Int32(place.upperBound))]
        // Writer moves the cursor and leaves what was selected as it is. Others only change a selection when there is one.
        let ways: [(String, [BusArgument])] = [place.isEmpty ? ("SetCaretOffset", [ends[0]]) : ("SetSelection", [.int(0)] + ends),
                                               place.isEmpty ? ("SetSelection", [.int(0)] + ends) : ("AddSelection", ends)]
        for (method, arguments) in ways {
            guard case .done = await act(object, Interface.text, method, arguments) else { continue }
            for _ in 0..<10 {
                if await selection(in: field) == range { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        return false
    }
}
