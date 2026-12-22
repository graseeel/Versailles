import Foundation
import VersaillesCore

/// The name of a list row or cell that has none of its own, read from the texts inside it.
///
/// A row in Notes has no title, description or value: the note's title, its date and a preview are texts
/// inside it, and the title is the last of them in the tree but the first on screen (M12, reteste 05:26,
/// 21/12/2026). So the texts are taken in the order a person reads them: top to bottom, then left to right on
/// one line, and an emphasized text (bold or larger), when the reader knows one, before all the others. Tree
/// order only breaks ties between texts without a frame. Nothing here is specific to one app.
public enum ListRowName {
    /// Texts whose tops differ by at most this many points share a line, and are then read left to right.
    public static let sameLineTolerance = 4.0
    /// Descendants looked at per row, so a row that holds a whole subtree stays cheap.
    public static let maximumDescendants = 64

    /// One text inside a row, as the reader saw it.
    public struct Text: Equatable, Sendable {
        public var text: String
        public var frame: Rect?
        /// Bold or larger than the other texts. Readers that cannot tell leave it false.
        public var isEmphasized: Bool

        public init(text: String, frame: Rect?, isEmphasized: Bool = false) {
            self.text = text
            self.frame = frame
            self.isEmphasized = isEmphasized
        }
    }

    /// Whether `element` is a row or a cell that nothing of its own names.
    public static func needsName(_ element: ScreenElement) -> Bool {
        (element.role == .row || element.role == .cell) && ConfirmationQuestion.name(of: element) == nil
    }

    /// The texts in reading order: emphasized first, then top to bottom and left to right; texts without a
    /// frame last, in the order given.
    public static func ordered(_ texts: [Text]) -> [Text] {
        let framed = texts.enumerated().compactMap { index, text -> (Int, Text, Rect)? in
            guard let frame = text.frame, frame.origin.x.isFinite, frame.origin.y.isFinite else { return nil }
            return (index, text, frame)
        }
        let unframed = texts.filter { text in
            guard let frame = text.frame else { return true }
            return !(frame.origin.x.isFinite && frame.origin.y.isFinite)
        }
        // Top first, tree order on a tie; then each run of texts whose tops are close is one line, read left
        // to right. Grouping after the sort keeps the order a strict one even with the tolerance.
        let byTop = framed.sorted { lhs, rhs in
            lhs.2.origin.y != rhs.2.origin.y ? lhs.2.origin.y < rhs.2.origin.y : lhs.0 < rhs.0
        }
        var lines: [[(Int, Text, Rect)]] = []
        for item in byTop {
            if let top = lines.last?.first?.2.origin.y, item.2.origin.y - top <= sameLineTolerance {
                lines[lines.count - 1].append(item)
            } else {
                lines.append([item])
            }
        }
        let reading = lines.flatMap { line in
            line.sorted { lhs, rhs in
                lhs.2.origin.x != rhs.2.origin.x ? lhs.2.origin.x < rhs.2.origin.x : lhs.0 < rhs.0
            }.map(\.1)
        } + unframed
        return reading.filter(\.isEmphasized) + reading.filter { !$0.isEmphasized }
    }

    /// The first non-blank text in reading order.
    public static func name(from texts: [Text]) -> String? {
        ordered(texts).lazy.map(\.text).first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Names for every row and cell of `elements` that has no name of its own, keyed by id.
    ///
    /// The texts are the descendants that show text (`staticText`); when a row holds none, any named
    /// descendant counts. Secure fields never name anything.
    public static func names(in elements: [ScreenElement]) -> [ElementID: String] {
        guard elements.contains(where: needsName) else { return [:] }
        var children: [ElementID: [Int]] = [:]
        for (index, element) in elements.enumerated() {
            if let parent = element.parent { children[parent, default: []].append(index) }
        }
        var names: [ElementID: String] = [:]
        for element in elements where needsName(element) {
            let descendants = descendantIndexes(of: element.id, in: elements, children: children)
            let candidates = descendants.map { elements[$0] }.filter { !isSecure($0) }
            let texts = candidates.filter { $0.role == .staticText }
            let pool = texts.isEmpty ? candidates : texts
            let named = pool.compactMap { candidate -> Text? in
                ConfirmationQuestion.name(of: candidate).map { Text(text: $0, frame: candidate.frame) }
            }
            if let name = name(from: named) { names[element.id] = name }
        }
        return names
    }

    /// `elements` with each nameless row and cell labeled by `names(in:)`.
    public static func labeled(_ elements: [ScreenElement]) -> [ScreenElement] {
        let names = names(in: elements)
        guard !names.isEmpty else { return elements }
        return elements.map { element in
            guard let name = names[element.id] else { return element }
            var named = element
            named.label = name
            return named
        }
    }

    /// Breadth first, so the texts closest to the row are kept when the cap cuts a deep subtree.
    private static func descendantIndexes(
        of id: ElementID,
        in elements: [ScreenElement],
        children: [ElementID: [Int]]
    ) -> [Int] {
        var result: [Int] = []
        var seen = Set<Int>()
        var queue = children[id] ?? []
        var position = 0
        while position < queue.count, result.count < maximumDescendants {
            let index = queue[position]
            position += 1
            // A malformed tree with a cycle still ends.
            guard seen.insert(index).inserted, elements[index].id != id else { continue }
            result.append(index)
            queue.append(contentsOf: children[elements[index].id] ?? [])
        }
        // Back to the order of the snapshot, which is the tree's: the tie-break for texts without a frame.
        return result.sorted()
    }

    private static func isSecure(_ element: ScreenElement) -> Bool {
        [element.rawRole, element.subrole ?? ""].contains { $0.localizedCaseInsensitiveContains("secure") }
    }
}
