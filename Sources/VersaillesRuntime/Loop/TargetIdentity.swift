import Foundation
import VersaillesCore
import VersaillesPlatform

/// Whether a control found again on a later screen, by role, name and place, still belongs to the same item.
///
/// A list has one "Archive" per row. When a row leaves, the ones below move up, and the "Archive" that is now in the
/// planned place belongs to another message. Role, name and place cannot tell; the row's own texts can. A control
/// that is the only one of its name on the screen, outside any row, needs no more than those three: a new value
/// elsewhere (a calculator's display, a clock) says nothing about it.
///
/// In doubt the answer is no: the step is cut and planned again from the screen in front, which costs a round; the
/// other mistake acts on something the person did not ask for.
enum TargetIdentity {
    /// `after` was already found on `now` by role, name and place.
    static func isSameItem(
        _ before: ScreenElement, on earlier: AccessibilitySnapshot,
        _ after: ScreenElement, on now: AccessibilitySnapshot
    ) -> Bool {
        // The name rules of the final check before acting: a text, a link or a cell without a name is its value.
        guard ElementIdentity.mismatch(approved: before, live: after) == nil else { return false }
        let old = Screen(earlier), new = Screen(now)

        let oldRow = old.row(of: before), newRow = new.row(of: after)
        guard (oldRow == nil) == (newRow == nil) else { return false }
        let repeated = old.hasTwin(of: before) || new.hasTwin(of: after)
        if let oldRow, let newRow {
            let words = old.texts(in: oldRow, besides: before)
            guard words == new.texts(in: newRow, besides: after) else { return false }
            if !words.isEmpty || !repeated { return true }
        } else if repeated {
            let words = old.wordsAround(before)
            guard words == new.wordsAround(after) else { return false }
            if !words.isEmpty { return true }
        } else {
            // One of its kind. With no name of its own, what it holds is what names it.
            return !isUnnamed(before) || old.texts(inside: before) == new.texts(inside: after)
        }
        // Several alike and nothing next to them to tell which is which: only a screen that says the same things.
        return old.allTexts == new.allTexts
    }

    static func isUnnamed(_ element: ScreenElement) -> Bool {
        [element.title, element.label, element.placeholder, element.help].allSatisfy { clean($0) == nil }
    }

    static func clean(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    /// One reading of the screen, asked who holds what.
    private struct Screen {
        let elements: [ScreenElement]
        private let byID: [ElementID: ScreenElement]
        private let children: [ElementID: [ScreenElement]]

        init(_ snapshot: AccessibilitySnapshot) {
            elements = snapshot.elements
            byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            children = Dictionary(grouping: snapshot.elements.filter { $0.parent != nil }, by: { $0.parent! })
        }

        /// The element, then what holds it, outwards. Ends on a malformed tree with a cycle.
        private func lineage(of element: ScreenElement) -> [ScreenElement] {
            var line = [element], seen: Set<ElementID> = [element.id]
            while let parent = line.last?.parent, let next = byID[parent], seen.insert(parent).inserted { line.append(next) }
            return line
        }

        /// The row that holds the element, or the cell when there is no row (a grid): the nearest one, itself
        /// included. The reader drops parents without a visible frame, so a row can also be known by its place.
        func row(of element: ScreenElement) -> ScreenElement? {
            let line = lineage(of: element)
            for role in [ElementRole.row, .cell] {
                if let row = line.first(where: { $0.role == role }) { return row }
                guard let center = element.frame?.center else { continue }
                let around = elements.filter { $0.role == role && $0.frame?.contains(center) == true }
                if let row = around.min(by: { area($0) < area($1) }) { return row }
            }
            return nil
        }

        func hasTwin(of element: ScreenElement) -> Bool {
            elements.contains { isTwin($0, of: element) }
        }

        private func isTwin(_ other: ScreenElement, of element: ScreenElement) -> Bool {
            // Two texts without a name are alike only when they say the same.
            if [.staticText, .link, .cell, .menuItem].contains(element.role), isUnnamed(element),
               clean(other.value) != clean(element.value) { return false }
            return other.id != element.id && other.role == element.role && clean(other.title) == clean(element.title)
                && clean(other.label) == clean(element.label) && clean(other.placeholder) == clean(element.placeholder)
        }

        /// What names the item of a repeated control outside any row (a web page builds its lists of plain groups):
        /// the largest thing that holds this one and no other like it; without one, what is written at its height.
        func wordsAround(_ element: ScreenElement) -> [String] {
            var item: ScreenElement?
            for holder in lineage(of: element).dropFirst() {
                if subtree(of: holder).contains(where: { isTwin($0, of: element) }) { break }
                item = holder
            }
            if let item {
                let words = texts(in: item, besides: element)
                if !words.isEmpty { return words }
            }
            guard let frame = element.frame else { return [] }
            return elements.filter { other in
                guard other.id != element.id, !isTwin(other, of: element), let place = other.frame else { return false }
                // As tall as a line or so: a page-sized group is at every height.
                return place.size.height <= frame.size.height * 3
                    && place.minY < frame.maxY && place.maxY > frame.minY
            }.flatMap(words(of:))
        }

        func texts(in holder: ScreenElement, besides element: ScreenElement) -> [String] {
            var inside = subtree(of: holder)
            if inside.count == 1, let frame = holder.frame {
                // No children known: what is drawn inside it.
                inside += elements.filter { $0.id != holder.id && $0.frame.map { frame.contains($0.center) } == true
                    && $0.depth > holder.depth }
            }
            return inside.flatMap { $0.id == element.id && $0.id != holder.id ? [] : words(of: $0) }
        }

        /// What the element holds, without itself: the value of an unnamed field is what someone is writing.
        func texts(inside element: ScreenElement) -> [String] {
            subtree(of: element).dropFirst().flatMap(words(of:))
        }

        var allTexts: [String] { elements.flatMap(words(of:)) }

        private func subtree(of root: ScreenElement) -> [ScreenElement] {
            var found = [root], next = 0, seen: Set<ElementID> = [root.id]
            while next < found.count {
                for child in children[found[next].id] ?? [] where seen.insert(child.id).inserted { found.append(child) }
                next += 1
            }
            return found
        }

        /// The words an element shows. The state of a control (a slider, a check box) and a text being written
        /// are not what it is; the name of a file in a list is often the value of a text field.
        private func words(of element: ScreenElement) -> [String] {
            var words = [clean(element.title), clean(element.label)]
            switch element.role {
            case .staticText, .link, .cell, .row, .menuItem, .textField, .image, .group, .other:
                words.append(clean(element.value))
            default:
                break
            }
            return words.compactMap { $0 }
        }

        private func area(_ element: ScreenElement) -> Double {
            element.frame.map { $0.size.width * $0.size.height } ?? .infinity
        }
    }
}
