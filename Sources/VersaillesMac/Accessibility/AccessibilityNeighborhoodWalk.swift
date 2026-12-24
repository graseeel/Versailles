import ApplicationServices
import VersaillesCore
import VersaillesPlatform

/// Reads what stands around one control, however long the rest of the screen is: its dialog; without one, the smallest group with a field
/// and a button, and what is beside the control in the groups that hold it.
///
/// It serves a decision about that control when the reading of the screen was cut, so the answer is whole or it is none.
struct AccessibilityNeighborhoodWalk {
    /// The longest it may take, and the elements it may read: a form or a dialog has far fewer.
    static let nanoseconds: UInt64 = 100_000_000
    static let maximumNodes = 600
    private static let batch = 64

    private struct Entry {
        var element: ScreenElement
        var children: [AccessibilityHandle] = []
    }

    private let control: AccessibilityHandle
    private let app: AppRef
    private let attributes: AXAttributeReader
    private var entries: [AccessibilityHandle: Entry] = [:]
    /// The control and what holds it, from the inside out.
    private var chain: [AccessibilityHandle] = []
    /// What kinds of controls were found beside it.
    private var found: Set<ElementRole> = []

    init(control: AXUIElement, app: AppRef, attributes: AXAttributeReader) {
        self.control = AccessibilityHandle(control)
        self.app = app
        self.attributes = attributes
    }

    /// The elements in the order of the tree, the window first; `control` keeps the id it was approved with. Nil when the time or the
    /// nodes ran out, or something did not answer.
    mutating func read(as approved: ElementID) -> [ScreenElement]? {
        climb() && readAround() ? numbered(approved) : nil
    }

    private mutating func climb() -> Bool {
        var next: AXUIElement? = control.element
        while let element = next {
            guard chain.count < AccessibilityAncestry.maximumDepth, case let .read(values) = attributes.pageElement(element) else { return false }
            if values.rawRole == "AXApplication" { break }
            let handle = AccessibilityHandle(element)
            entries[handle] = Entry(element: screenElement(values), children: chain.suffix(1))
            chain.append(handle)
            next = values.parent
        }
        return chain.count > 1
    }

    private mutating func readAround() -> Bool {
        let holders = chain.dropFirst().compactMap { entries[$0]?.element }
        let dialog = holders.firstIndex(where: Self.isDialog), page = holders.firstIndex(where: Self.isPage) ?? holders.count - 1
        let window = holders.last?.frame?.size.height ?? .infinity
        let other: Set<ElementRole> = entries[control].map { Self.writing.contains($0.element.role) } == true ? [.button] : Self.writing
        var hasForm = false
        for level in 0 ... (dialog ?? page) {
            let holder = chain[level + 1], branch = chain[level]
            let children = attributes.children(of: holder.element).map(AccessibilityHandle.init)
            guard !children.isEmpty else { return false }
            entries[holder]?.children = children.contains(branch) ? children : children + [branch]
            // One taller than the window is the page by another name: only what is beside the control is of its form.
            let isShort = level < page && holders[level].frame.map { $0.size.height <= window } ?? true
            guard read(children.filter { $0 != branch }, whole: dialog != nil || !hasForm && isShort) else { return false }
            hasForm = hasForm || !found.isDisjoint(with: other)
            if dialog == nil, hasForm, level + 1 >= ComposerNeighborhood.groupLevels { break }
        }
        return true
    }

    /// Reads `handles` and what is inside them: everything when `whole`, else only inside what is beside the control.
    private mutating func read(_ handles: [AccessibilityHandle], whole: Bool) -> Bool {
        var queue = handles.map { (handle: $0, isInAFrame: false) }, next = 0
        while next < queue.count {
            let batch = Array(queue[next ..< min(next + Self.batch, queue.count)])
            next += batch.count
            guard entries.count + batch.count <= Self.maximumNodes else { return false }
            for (item, answer) in zip(batch, attributes.sweepElements(batch.map(\.handle.element))) {
                guard case let .read(values) = answer else {
                    // What left the screen while it was read is not missing.
                    if case .gone = answer { continue }
                    return false
                }
                guard entries[item.handle] == nil else { continue }
                let element = screenElement(values)
                found.insert(element.role)
                entries[item.handle] = Entry(element: element)
                // A page inside the page is read until the end: with nothing in it, it counts as not read.
                guard enters(element, whole: whole, isInAFrame: item.isInAFrame) else { continue }
                let children = (values.children ?? []).map(AccessibilityHandle.init)
                entries[item.handle]?.children = children
                queue += children.map { ($0, item.isInAFrame || element.rawRole == "AXWebArea") }
            }
        }
        return true
    }

    private func enters(_ element: ScreenElement, whole: Bool, isInAFrame: Bool) -> Bool {
        // What is inside a text box is what the person wrote.
        if [.textField, .textArea].contains(element.role) { return false }
        guard !isInAFrame, let frame = element.frame, let mine = entries[control]?.element.frame,
              ComposerNeighborhood.gap(frame, mine) > ComposerNeighborhood.groupGap else { return true }
        // Far from the control, a post, a row or a cell says nothing of it.
        return whole && ![.row, .cell].contains(element.role) && element.subrole != "AXDocumentArticle"
    }

    private func screenElement(_ values: AXPageElementValues) -> ScreenElement {
        var element = ScreenElement(draft: values.draft(depth: 0, actions: []), app: app)
        if WrittenFieldReading.isSecure(rawRole: element.rawRole, subrole: element.subrole) { element.value = nil }
        return element
    }

    private func numbered(_ approved: ElementID) -> [ScreenElement] {
        var result: [ScreenElement] = [], placed: Set<AccessibilityHandle> = []
        var stack: [(handle: AccessibilityHandle, parent: ElementID?, depth: Int)] = chain.suffix(1).map { ($0, nil, 0) }
        while let (handle, parent, depth) = stack.popLast() {
            guard let entry = entries[handle], placed.insert(handle).inserted else { continue }
            var element = entry.element
            element.id = handle == control ? approved : ElementID(rawValue: "near-\(result.count + 1)")
            element.parent = parent
            element.depth = depth
            // Out of sight it says nothing, as in the reading of the screen; what is inside it may be in sight.
            let isShown = chain.contains(handle) || AccessibilityTreePruner.hasVisibleFrame(element.frame)
            if isShown { result.append(element) }
            for child in entry.children.reversed() { stack.append((child, isShown ? element.id : parent, depth + 1)) }
        }
        return result
    }

    private static let writing: Set<ElementRole> = [.textField, .textArea, .comboBox]
    private static let dialogs: Set<String> = ["AXDialog", "AXSystemDialog", "AXApplicationAlert", "AXApplicationAlertDialog", "AXApplicationDialog"]

    private static func isDialog(_ element: ScreenElement) -> Bool {
        ["AXSheet", "AXPopover"].contains(element.rawRole) || element.subrole.map(dialogs.contains) == true
    }

    private static func isPage(_ element: ScreenElement) -> Bool { element.rawRole == "AXWebArea" || [.window, .scrollArea].contains(element.role) }
}
