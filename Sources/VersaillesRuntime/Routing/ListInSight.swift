import VersaillesCore

/// Which items of a page's list the person can see. On a page scrolled part of the way, some went past its top edge,
/// and some are behind a header or a bar that stays in place: the tree lists them like the others.
///
/// An item is in sight when the middle of what is clicked is inside the page's visible area with nothing drawn over it.
struct ListInSight {
    enum Place {
        case inSight
        /// Past the top edge, or behind something that stays in place.
        case hidden
        /// Below the fold: still to come, with nothing over it.
        case below
        /// Something is over it, and how much of the list that covers is not known.
        case unclear
    }

    /// The place of each item, in the order given.
    let places: [Place]

    /// Nil when the list is in no page, or the page has no size.
    init?(_ items: [ScreenElement], in snapshot: AccessibilitySnapshot) {
        let elements = snapshot.elements
        guard let page = elements.firstIndex(where: { $0.rawRole == "AXWebArea" }) else { return nil }
        let holders = Self.holders(of: elements)
        guard var area = elements[page].frame else { return nil }
        // Some browsers give the page its whole length: what shows is the part inside the area that scrolls.
        for holder in Self.chain(from: page, holders) where ["AXScrollArea", "AXWindow"].contains(elements[holder].rawRole) {
            guard let frame = elements[holder].frame, frame.size.width > 0, frame.size.height > 0 else { continue }
            guard let shown = area.intersection(frame) else { return nil }
            area = shown
        }
        guard area.size.width > 0, area.size.height > 0 else { return nil }

        let indexes = Dictionary(elements.indices.map { (elements[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
        let own = items.compactMap { indexes[$0.id] }
        guard own.count == items.count, let first = own.min(), let last = own.max() else { return nil }
        let around = Set(own.flatMap { Self.chain(from: $0, holders) }).union(own)
        let parts = Self.pageLevel(elements, holders)

        var covers: [Rect] = []
        var loose: [(index: Int, frame: Rect)] = []
        var bars: [Rect] = []
        for (index, element) in elements.enumerated() where index != page && !around.contains(index) {
            guard let frame = element.frame, frame.size.width > 0, frame.size.height > 0,
                  frame.maxY > area.minY, frame.minY < area.maxY else { continue }
            let isBox = Self.boxes.contains(element.role)
            if isBox, frame.size.height <= area.size.height / 2 {
                if parts.contains(index) { covers.append(frame) } else if frame.size.width >= 0.8 * area.size.width { bars.append(frame) }
            } else if !isBox, parts.contains(index) || index < first || index > last {
                loose.append((index, frame))
            }
        }
        covers += Self.atTheEdges(bars, of: area)

        places = zip(items, own).map { item, index in
            guard let frame = item.frame else { return .unclear }
            let middle = frame.center
            if middle.y < area.minY { return .hidden }
            if middle.y > area.maxY { return .below }
            if covers.contains(where: { $0.contains(middle) }) { return .hidden }
            // With no box around them, the controls of a header show that it is there and not where it ends. The first
            // item may have a text or a picture of its own before it, and the last one after it.
            let isCovered = loose.contains { other in
                guard other.frame.contains(Point(x: other.frame.center.x, y: middle.y)),
                      other.frame.minX < frame.maxX, other.frame.maxX > frame.minX else { return false }
                return parts.contains(other.index) || Self.controls.contains(elements[other.index].role)
                    || (other.index < first ? index != first : index != last)
            }
            return isCovered ? .unclear : .inSight
        }
    }

    private static let boxes: Set<ElementRole> = [.group, .toolbar, .list, .menuBar, .scrollArea, .other]
    private static let controls: Set<ElementRole> = [.button, .textField, .textArea, .comboBox, .popUpButton, .checkbox, .radio]

    /// Boxes as wide as the page that start at its top edge, or under one that does, and the same from the bottom. In the
    /// flow of a page no item is inside a box that does not hold it.
    private static func atTheEdges(_ boxes: [Rect], of area: Rect) -> [Rect] {
        var kept: [Rect] = []
        var top = area.minY, bottom = area.maxY
        for box in boxes.sorted(by: { $0.minY < $1.minY }) where box.minY <= top + 2 {
            kept.append(box)
            top = max(top, box.maxY)
        }
        for box in boxes.sorted(by: { $0.maxY > $1.maxY }) where box.maxY >= bottom - 2 {
            kept.append(box)
            bottom = min(bottom, box.minY)
        }
        return kept
    }

    /// The element that holds each one: the parent it names, or by the order and the depth when that was left out.
    private static func holders(of elements: [ScreenElement]) -> [Int?] {
        let indexes = Dictionary(elements.indices.map { (elements[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
        var open: [Int] = []
        return elements.indices.map { index in
            while let last = open.last, elements[last].depth >= elements[index].depth { open.removeLast() }
            defer { open.append(index) }
            return elements[index].parent.flatMap { indexes[$0] } ?? open.last
        }
    }

    private static func chain(from index: Int, _ holders: [Int?]) -> [Int] {
        var chain: [Int] = []
        var next = holders[index]
        while let holder = next, chain.count < 64 {
            chain.append(holder)
            next = holders[holder]
        }
        return chain
    }

    /// A page's header, menu, footer or dialog, and what is in it.
    private static func pageLevel(_ elements: [ScreenElement], _ holders: [Int?]) -> Set<Int> {
        let parts = Set(elements.indices.filter { boxes.contains(elements[$0].role) && OrdinalTargeting.isPageLevelPart(elements[$0]) })
        guard !parts.isEmpty else { return [] }
        return parts.union(elements.indices.filter { !parts.isDisjoint(with: chain(from: $0, holders)) })
    }
}
