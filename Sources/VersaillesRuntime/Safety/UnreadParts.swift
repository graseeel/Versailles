import VersaillesCore

/// Pages inside the page in which nothing was read. The fields of a card are often in one that belongs to another site; so are the
/// advertisements and the counters all over a page, which say nothing of the button a step presses.
enum UnreadParts {
    /// Whether one of them is with `element`: in the dialog around it, in its form, or right beside it.
    static func areWith(_ element: ScreenElement?, in snapshot: AccessibilitySnapshot) -> Bool {
        let elements = snapshot.elements, frames = silentFrames(elements)
        guard !frames.isEmpty else { return false }
        // Not known to be anywhere: it may be with any of them.
        guard let element, let place = elements.firstIndex(where: { $0.id == element.id }) else { return true }
        let around = holders(of: place, in: elements)
        if let dialog = around.first(where: { DialogText.isDialog(elements[$0]) }) { return frames.contains { holders(of: $0, in: elements).contains(dialog) } }

        func groups(_ holders: [Int]) -> [Int] { holders.prefix { elements[$0].rawRole != "AXWebArea" && ![.window, .scrollArea].contains(elements[$0].role) } }
        // A form is the smallest group with a field and a button. One taller than the window is the page by another name.
        let isField = writing.contains(element.role)
        let form = groups(around).first { holder in
            elements[(holder + 1)...].prefix { $0.depth > elements[holder].depth }.contains {
                $0.id != element.id && (isField ? $0.role == .button : writing.contains($0.role))
            }
        }
        let window = around.last.flatMap { elements[$0].frame?.size.height } ?? .infinity
        let mine = Set(groups(around).prefix(ComposerNeighborhood.groupLevels))
        return frames.contains { frame in
            let isNear = element.frame.flatMap { mine in elements[frame].frame.map { ComposerNeighborhood.gap(mine, $0) <= ComposerNeighborhood.groupGap } } ?? true
            let itsHolders = holders(of: frame, in: elements)
            if let form { return itsHolders.contains(form) && (isNear || elements[form].frame.map { $0.size.height <= window } ?? true) }
            let others = groups(itsHolders).prefix(ComposerNeighborhood.groupLevels)
            return isNear && (mine.isEmpty || others.isEmpty || !mine.isDisjoint(with: others))
        }
    }

    /// Where they are in `elements`. One too small to be seen only counts visits.
    static func silentFrames(_ elements: [ScreenElement]) -> [Int] {
        var pages: [Int] = [], silent: [Int] = []
        for (index, element) in elements.enumerated() {
            pages.removeAll { elements[$0].depth >= element.depth }
            guard element.rawRole == "AXWebArea" else { continue }
            defer { pages.append(index) }
            if pages.isEmpty || element.frame.map({ $0.size.width < 10 || $0.size.height < 10 }) == true { continue }
            let isRead = elements[(index + 1)...].prefix { $0.depth > element.depth }.contains { inside in
                [inside.title, inside.label, inside.value, inside.placeholder].contains { $0?.contains(where: \.isLetter) == true }
            }
            if !isRead { silent.append(index) }
        }
        return silent
    }

    /// What holds an element, from the inside out. Containment is the preorder and the depth, which hold when a holder in between was
    /// left out.
    static func holders(of place: Int, in elements: [ScreenElement]) -> [Int] {
        var depth = elements[place].depth, holders: [Int] = []
        for index in elements[..<place].indices.reversed() where elements[index].depth < depth {
            holders.append(index)
            depth = elements[index].depth
        }
        return holders
    }

    private static let writing: Set<ElementRole> = [.textField, .textArea, .comboBox]
}
