import Foundation
import VersaillesCore
import VersaillesPlatform

/// Whether a control found again on a later screen, by role, name and place, still belongs to the same item.
///
/// A list has one "Archive" per row. When a row leaves, the ones below move up, and the "Archive" that is now in the
/// planned place belongs to another message. Role, name and place cannot tell; the row's own texts can.
///
/// It is the same item when it keeps a text without digits that no other item like it has, on both screens. The rest
/// may change: a counter, a percentage, "2 min ago", "typing…". Without such a text the answer is no: the step is cut
/// and planned again from the screen in front, which costs a round; the other mistake acts on something the person did
/// not ask for. A screen where nothing at all changed raises no doubt.
enum TargetIdentity {
    /// `after` was already found on `now` by role, name and place. `written`: the fields this same answer typed into
    /// since `earlier`, with nothing but typing and waiting in between.
    static func isSameItem(
        _ before: ScreenElement, on earlier: AccessibilitySnapshot,
        _ after: ScreenElement, on now: AccessibilitySnapshot, written: [ScreenElement] = []
    ) -> Bool {
        // The name rules of the final check before acting: a text, a link or a cell without a name is its value.
        guard ElementIdentity.mismatch(approved: before, live: after) == nil else { return false }
        let isAnotherPage = now.isAnotherPage(than: earlier)
        if !isAnotherPage, earlier.windowTitle == now.windowTitle, earlier.elements == now.elements { return true }

        let old = Screen(earlier, target: before), new = Screen(now, target: after)
        let repeated = old.hasTwins || new.hasTwins
        // Alone on the screen, what is around it may read alike on two pages of a site ("Order 1001", "Order 1002"):
        // the address tells them apart.
        if isAnotherPage, !repeated { return false }
        if !repeated, isUnnamed(before), old.textsInsideTarget != new.textsInsideTarget { return false }
        guard let (was, item) = items(old, new, repeated: repeated) else { return false }
        // Nothing around it to compare, and one of its kind on the screen: its name and place are enough.
        guard let was, let item else { return !repeated }
        if was.names.isEmpty, !repeated { return true }

        let names = was.names.union(item.names)
        let elsewhereBefore = old.namesInOtherItems(names, than: was), elsewhereNow = new.namesInOtherItems(names, than: item)
        let ownBefore = was.names.subtracting(elsewhereBefore), ownNow = item.names.subtracting(elsewhereNow)
        // A text that went from one item to another says the list moved, even if a word that belongs to the place and
        // not to the item ("selected") stayed.
        let moved = ownBefore.intersection(elsewhereNow).union(ownNow.intersection(elsewhereBefore))
        if ownBefore.intersection(ownNow).count > moved.count { return true }
        if moved.isEmpty, ownBefore.isEmpty, ownNow.isEmpty, old.everyItemStayed(was, on: new, item) { return true }
        return wroteIn(was, item, old: old, new: new, written: written)
    }

    /// Whether another control of the screen has its role and name.
    static func isRepeated(_ element: ScreenElement, on snapshot: AccessibilitySnapshot) -> Bool {
        Screen(snapshot, target: element).hasTwins
    }

    /// What the reader hid (an address, a card) reads the same for everyone.
    static func isHidden(_ text: String) -> Bool { text.contains("<redacted") || text.contains("<hidden") }

    static func isUnnamed(_ element: ScreenElement) -> Bool {
        [element.title, element.label, element.placeholder, element.help].allSatisfy { clean($0) == nil }
    }

    static func clean(_ text: String?) -> String? {
        guard let text, let first = text.utf8.first, let last = text.utf8.last else { return nil }
        // Almost every text: nothing to trim at either end.
        if first > 32, first < 127, last > 32, last < 127 { return text }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The item of the target on each screen, found the same way on both. Nil when only one of them has a row; an item
    /// that is nil has nothing to compare.
    private static func items(_ old: Screen, _ new: Screen, repeated: Bool) -> (Item?, Item?)? {
        let rows = (old.row, new.row)
        if let oldRow = rows.0, let newRow = rows.1 { return (old.item(in: oldRow, .row), new.item(in: newRow, .row)) }
        guard rows.0 == nil, rows.1 == nil else { return nil }
        guard repeated else {
            // One of its kind: the nearest group that says something in words.
            guard let was = old.nearestGroup() else { return (nil, nil) }
            return (was, new.nearestGroup() ?? Item.nothing)
        }
        // The side where the control is alone cannot tell where the item ends: as far out as on the other side.
        let levels = old.hasTwins ? old.itemLevels : new.itemLevels
        if levels > 0, new.hasTwins ? new.itemLevels == levels : true,
           let was = old.holder(levels), let item = new.holder(levels), !was.isWordless || !item.isWordless {
            return (was, item)
        }
        return (old.band(), new.band())
    }

    /// Typing in an item's own field neither moves nor replaces the item: what changed in it is what was typed.
    private static func wroteIn(_ was: Item, _ item: Item, old: Screen, new: Screen, written: [ScreenElement]) -> Bool {
        written.contains { field in
            func isField(_ other: ScreenElement) -> Bool {
                other.role == field.role && clean(other.title) == clean(field.title) && clean(other.label) == clean(field.label)
                    && clean(other.placeholder) == clean(field.placeholder)
                    && PlannerRoundPolicy.isSamePlace(other.frame, field.frame)
            }
            guard let before = was.members.first(where: { isField(old.elements[$0]) }),
                  item.members.contains(where: { isField(new.elements[$0]) }) else { return false }
            let typedOver = clean(old.elements[before].value).map { [$0] } ?? []
            return was.names.subtracting(typedOver).isSubset(of: item.names)
        }
    }

    /// What names the item of a control: a row, a group of a web page, or what is written at its height.
    private struct Item {
        enum Kind { case row, group, band }
        var kind: Kind
        var holder: Int?
        var members: [Int] = []
        /// Its texts with letters and no digits, without the control's own name.
        var names: Set<String> = []
        var isWordless = true

        static let nothing = Item(kind: .band)
    }

    /// One reading of the screen, asked about one control. Elements are handled by their position in the reading: this
    /// runs before every step that points at something, on screens of thousands of elements.
    private struct Screen {
        let elements: [ScreenElement]
        let target: ScreenElement
        /// What holds each element, or -1.
        private let parents: [Int]
        /// Whether what holds comes before what is held, all along.
        private let inOrder: Bool
        /// The other controls with the target's role and name.
        private let twins: [Int]
        /// How many of those, the target included, each element holds; counted up to two.
        private let alikeInside: [Int: Int]
        /// The target, then what holds it, outwards.
        private let lineage: [Int]

        init(_ snapshot: AccessibilitySnapshot, target: ScreenElement) {
            let elements = snapshot.elements
            self.elements = elements
            self.target = target
            let parents = Self.parents(of: elements)
            self.parents = parents
            inOrder = parents.indices.allSatisfy { parents[$0] < $0 }

            let role = target.role, title = clean(target.title), label = clean(target.label), placeholder = clean(target.placeholder)
            // Two texts without a name are alike only when they say the same.
            let value = [.staticText, .link, .cell, .menuItem].contains(role) && isUnnamed(target) ? clean(target.value) : nil
            twins = elements.indices.filter {
                elements[$0].role == role && elements[$0].id != target.id && clean(elements[$0].label) == label
                    && clean(elements[$0].title) == title && clean(elements[$0].placeholder) == placeholder
                    && (value == nil || clean(elements[$0].value) == value)
            }
            let own = elements.firstIndex { $0.id == target.id }
            var inside: [Int: Int] = [:]
            for one in (own.map { [$0] } ?? []) + twins {
                Self.climb(from: one, parents) { holder in
                    let count = inside[holder, default: 0]
                    if count < 2 { inside[holder] = count + 1 }
                    return count < 2
                }
            }
            alikeInside = inside
            var line: [Int] = []
            if let own { Self.climb(from: own, parents) { line.append($0); return true } }
            lineage = line
        }

        var hasTwins: Bool { !twins.isEmpty }

        /// The reader lists an element after what holds it, so the holder is among the last ones still open; only for
        /// another order is everything looked up by name.
        private static func parents(of elements: [ScreenElement]) -> [Int] {
            var parents = [Int](repeating: -1, count: elements.count), open: [Int] = []
            var places: [ElementID: Int]?
            for index in elements.indices {
                guard let parent = elements[index].parent else {
                    open = [index]
                    continue
                }
                if let last = open.lastIndex(where: { elements[$0].id == parent }) {
                    parents[index] = open[last]
                    open.removeSubrange((last + 1)...)
                } else {
                    let known = places ?? Dictionary(elements.indices.map { (elements[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
                    places = known
                    parents[index] = known[parent] ?? -1
                }
                open.append(index)
            }
            return parents
        }

        /// Visits an element and what holds it, outwards, while `visit` says so. Ends on a malformed tree with a cycle.
        private static func climb(
            from start: Int, _ parents: [Int], _ visit: (Int) -> Bool
        ) {
            var index = start, left = 256
            while left > 0, visit(index), parents[index] >= 0 {
                index = parents[index]
                left -= 1
            }
        }

        /// The nearest thing around an element, itself included, that `isIt` accepts.
        private func nearest(from start: Int, _ isIt: (Int) -> Bool) -> Int? {
            var found: Int?
            Self.climb(from: start, parents) {
                if isIt($0) { found = $0 }
                return found == nil
            }
            return found
        }

        // MARK: Finding the item

        /// The row that holds the target, or the cell when there is no row (a grid): the nearest one, itself included.
        /// The reader drops parents without a visible frame, so a row can also be known by its place.
        var row: Int? {
            for role in [ElementRole.row, .cell] {
                if let row = lineage.first(where: { elements[$0].role == role }) { return row }
                guard let center = target.frame?.center else { continue }
                let around = elements.indices.filter { elements[$0].role == role && elements[$0].frame?.contains(center) == true }
                if let row = around.min(by: { area($0) < area($1) }) { return row }
            }
            return nil
        }

        /// How far out the largest thing is that holds the target and no other like it.
        var itemLevels: Int { (lineage.firstIndex { alikeInside[$0] == 2 } ?? lineage.count) - 1 }

        func holder(_ levels: Int) -> Item? {
            lineage.indices.contains(levels) ? item(in: lineage[levels], .group) : nil
        }

        func nearestGroup() -> Item? {
            for holder in lineage.dropFirst() where [.group, .other].contains(elements[holder].role) {
                let item = item(in: holder, .group)
                if !item.names.isEmpty { return item }
            }
            return nil
        }

        func item(in holder: Int, _ kind: Item.Kind) -> Item {
            var members = subtree(of: holder)
            if members.count == 1, let frame = elements[holder].frame {
                // No children known: what is drawn inside it.
                let depth = elements[holder].depth
                members += elements.indices.filter {
                    $0 != holder && elements[$0].depth > depth && elements[$0].frame.map { frame.contains($0.center) } == true
                }
            }
            return item(kind, holder, members)
        }

        /// A page without groups: what is written at the height of the target.
        func band() -> Item {
            guard let frame = target.frame else { return .nothing }
            return item(.band, nil, elements.indices.filter { isBeside($0, frame) && elements[$0].id != target.id })
        }

        private func item(_ kind: Item.Kind, _ holder: Int?, _ members: [Int]) -> Item {
            var item = Item(kind: kind, holder: holder, members: members)
            for member in members {
                eachWord(of: member) {
                    item.isWordless = false
                    if isName($0) { item.names.insert($0) }
                }
            }
            return item
        }

        /// As tall as a line or so: a page-sized group is at every height.
        private func isBeside(_ other: Int, _ frame: Rect) -> Bool {
            guard let place = elements[other].frame else { return false }
            return place.minY < frame.maxY && place.maxY > frame.minY && place.size.height <= frame.size.height * 3
        }

        // MARK: Other items

        /// Which of `names` another item like `item` has too.
        func namesInOtherItems(_ names: Set<String>, than item: Item) -> Set<String> {
            guard !names.isEmpty, item.kind == .row || hasTwins else { return [] }
            let own = item.kind == .band ? [] : Set(item.members)
            var left = names
            for index in elements.indices {
                eachWord(of: index) {
                    if left.contains($0), !own.contains(index), isInAnotherItem(index, than: item) { left.remove($0) }
                }
                if left.isEmpty { break }
            }
            return names.subtracting(left)
        }

        private func isInAnotherItem(_ index: Int, than item: Item) -> Bool {
            switch item.kind {
            case .band:
                return twins.contains { twin in twin != index && elements[twin].frame.map { isBeside(index, $0) } == true }
            case .group:
                return nearest(from: index) { alikeInside[$0] != nil }.map { alikeInside[$0] == 1 } ?? false
            case .row:
                guard let row = item.holder else { return false }
                let role = elements[row].role
                if let other = nearest(from: index, { elements[$0].role == role }) {
                    // Not a row around this one.
                    return other != row && !lineage.contains(other)
                }
                guard let center = elements[index].frame?.center, elements[row].frame?.contains(center) != true else { return false }
                return elements.indices.contains {
                    elements[$0].role == role && $0 != row && elements[$0].frame?.contains(center) == true
                }
            }
        }

        /// Items whose only name of their own has a number ("Order 1001"): a number alone may be a counter, so it only
        /// counts when no item left, came or moved, and each one still says something no other does.
        ///
        /// Both readings are walked side by side, each item followed by what it holds, as the reader lists them; any
        /// other shape is in doubt.
        func everyItemStayed(_ was: Item, on new: Screen, _ item: Item) -> Bool {
            guard was.kind == item.kind, was.kind != .band, elements.count == new.elements.count else { return false }
            let isItem = Self.itemTest(was, self), isItemNow = Self.itemTest(item, new)
            var items = 0
            var texts: [String: (item: Int, times: Int)] = [:]
            for index in elements.indices {
                guard isItem(index) == isItemNow(index), elements[index].role == new.elements[index].role else { return false }
                if isItem(index) {
                    guard PlannerRoundPolicy.isSamePlace(elements[index].frame, new.elements[index].frame) else { return false }
                    items += 1
                }
                guard items > 0 else { continue }
                var said: [String] = []
                eachWord(of: index, all: true) { said.append($0) }
                guard !said.isEmpty else { continue }
                new.eachWord(of: index, all: true) {
                    if said.contains($0), $0.contains(where: \.isLetter), !isHidden($0) {
                        texts[$0] = (items, (texts[$0]?.times ?? 0) + 1)
                    }
                }
            }
            return items > 1 && Set(texts.values.lazy.filter { $0.times == 1 }.map(\.item)).count == items
        }

        private static func itemTest(_ item: Item, _ screen: Screen) -> (Int) -> Bool {
            if item.kind == .row, let holder = item.holder {
                let role = screen.elements[holder].role
                return { screen.elements[$0].role == role }
            }
            // The outermost holder of each one alike.
            var holders: Set<Int> = []
            for one in screen.lineage.prefix(1) + screen.twins {
                var last: Int?
                climb(from: one, screen.parents) {
                    guard screen.alikeInside[$0] == 1 else { return false }
                    last = $0
                    return true
                }
                if let last { holders.insert(last) }
            }
            return { holders.contains($0) }
        }

        // MARK: Texts

        /// What the target holds, without itself: the value of an unnamed field is what someone is writing.
        var textsInsideTarget: [String] {
            var texts: [String] = []
            guard let own = lineage.first else { return texts }
            for index in subtree(of: own).dropFirst() { eachWord(of: index, all: true) { texts.append($0) } }
            return texts
        }

        /// An element and all it holds, in the order of the reading.
        private func subtree(of root: Int) -> [Int] {
            var isInside = [Bool](repeating: false, count: parents.count), found = [root], grew = true
            isInside[root] = true
            // Once is enough when what holds comes first; otherwise until a pass finds nothing more.
            while grew {
                grew = false
                for index in parents.indices where !isInside[index] && parents[index] >= 0 && isInside[parents[index]] {
                    isInside[index] = true
                    found.append(index)
                    grew = true
                }
                if inOrder { break }
            }
            return found
        }

        /// The words an element shows. The state of a control (a slider, a check box) and a text being written are not
        /// what it is; the name of a file in a list is often the value of a text field.
        ///
        /// The name of a button says what it does, not whose it is: the target's own words are left out unless `all`,
        /// or it is a text, a link or a row, which name themselves.
        private func eachWord(of index: Int, all: Bool = false, _ visit: (String) -> Void) {
            let role = elements[index].role
            var isContent = false, showsValue = false
            switch role {
            case .staticText, .link, .cell, .row, .menuItem, .image: (isContent, showsValue) = (true, true)
            case .tab: isContent = true
            case .textField, .group, .other: showsValue = true
            default: break
            }
            if !all, !isContent, index == lineage.first { return }
            if let title = clean(elements[index].title) { visit(title) }
            if let label = clean(elements[index].label) { visit(label) }
            if showsValue, let value = clean(elements[index].value) { visit(value) }
        }

        private func isName(_ text: String) -> Bool {
            text.contains(where: \.isLetter) && !text.contains(where: \.isNumber) && !isHidden(text)
        }

        private func area(_ index: Int) -> Double {
            elements[index].frame.map { $0.size.width * $0.size.height } ?? .infinity
        }
    }
}
