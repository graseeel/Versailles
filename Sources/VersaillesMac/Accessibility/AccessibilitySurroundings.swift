import VersaillesCore

/// What stands around a control: the groups that hold it, up to its row or item, and the texts in each.
///
/// The same walk reads the recorded screen and the live tree, so a rebuilt control is accepted only between the same
/// neighbors: the "Delete" of the row that moved into the place of another has other texts around it.
enum AccessibilitySurroundings {
    struct Level: Equatable {
        var rawRole: String
        /// The holder's own name. A row the reader named by its texts has none when read on its own.
        var name: String?
        var words: [String]
    }

    static let maximumLevels = 5
    /// Elements read around one control, all levels together. A larger group is not told apart: no replacement.
    static let maximumNodes = 80

    /// The walk stops below these: what they hold is the list or the page, not the item.
    private static let containers: Set<String> = [
        "AXApplication", "AXWindow", "AXSheet", "AXWebArea", "AXScrollArea", "AXList", "AXTable", "AXOutline",
    ]

    /// Nil when something could not be read: that is doubt, and doubt is no replacement.
    static func levels<Node>(
        of node: Node,
        parent: (Node) -> Node?,
        read: (Node) -> ScreenElement?,
        children: (Node) -> [Node],
        isSame: (Node, Node) -> Bool
    ) -> [Level]? {
        var levels: [Level] = []
        var current = node
        var left = maximumNodes
        for _ in 0..<maximumLevels {
            guard let holder = parent(current), let held = read(holder) else { return nil }
            if containers.contains(held.rawRole) { break }
            var words: [String] = []
            // Whether something around says what this item is, and not only what can be done with it.
            var saysWhat = false
            var stack = Array(children(holder).reversed())
            while let next = stack.popLast() {
                if isSame(next, node) { continue }
                guard left > 0, let element = read(next) else { return nil }
                left -= 1
                if isVisible(element.frame) {
                    let own = texts(of: element)
                    words += own
                    if !own.isEmpty, isContent(element) { saysWhat = true }
                }
                stack.append(contentsOf: children(next).reversed())
            }
            let name = [held.title, held.label].lazy.compactMap(lasting).first
            // A wrapper that adds nothing is not a level: the two readings need not agree on how many there are.
            if name != nil || words != levels.last?.words {
                levels.append(Level(rawRole: held.rawRole, name: name, words: words))
            }
            if held.rawRole == "AXRow" || held.subrole == "AXDocumentArticle" || saysWhat { break }
            current = holder
        }
        return levels
    }

    /// The walk over a recorded screen, where elements name their parent and are listed in reading order.
    static func levels(of id: ElementID, on screen: [ScreenElement]) -> [Level]? {
        var places: [ElementID: Int] = [:], below: [ElementID: [ElementID]] = [:]
        for (index, element) in screen.enumerated() {
            places[element.id] = index
            if let parent = element.parent { below[parent, default: []].append(element.id) }
        }
        return levels(
            of: id,
            parent: { places[$0].flatMap { screen[$0].parent } },
            read: { places[$0].map { screen[$0] } },
            children: { below[$0] ?? [] },
            isSame: ==)
    }

    /// Whether the live neighbors are the recorded ones. Nothing around to compare is not a match.
    static func isSame(recorded: [Level]?, live: [Level]?) -> Bool {
        guard let recorded, let live, recorded.count == live.count,
              live.contains(where: { $0.name != nil || !$0.words.isEmpty }) else { return false }
        return zip(recorded, live).allSatisfy { was, now in
            was.rawRole == now.rawRole && was.words == now.words && (now.name == nil || now.name == was.name)
        }
    }

    private static func isContent(_ element: ScreenElement) -> Bool {
        element.role == .staticText || element.role == .link || element.role == .cell || element.rawRole == "AXHeading"
    }

    /// What an element says, without what changes by itself and without typed values.
    private static func texts(of element: ScreenElement) -> [String] {
        // A row's or a cell's label may be one the reader made from its texts, which are read anyway.
        let isRow = element.role == .row || element.role == .cell
        var texts = [element.title, isRow ? nil : element.label]
        if isContent(element) { texts.append(element.value) }
        return texts.compactMap(lasting)
    }

    /// Nil for a clock, a count, a percentage, an age: they change while the item stays.
    private static func lasting(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), text.contains(where: \.isLetter) else {
            return nil
        }
        let count = /(há )?\d+([.,:]\d+)? ?(mil |mi |k )?(de )?(s|seg|segundos?|min|minutos?|h|horas?|d|dias?|visualizações|views?|curtidas|likes|comentários|comments|mensagens|messages|assistindo|watching)( atrás| ago)?/
        return text.lowercased().wholeMatch(of: count) == nil ? text : nil
    }

    private static func isVisible(_ frame: Rect?) -> Bool {
        guard let frame else { return false }
        return frame.size.width > 0 && frame.size.height > 0
    }
}
