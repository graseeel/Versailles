import VersaillesCore
import VersaillesPlatform

/// What the walk asks of a system's tree.
protocol NeighborhoodTree {
    associatedtype Node: Hashable
    /// One that holds others, up to the window, with what holds it. Nil when it does not answer.
    func climb(_ node: Node) -> (element: ScreenElement, parent: Node?)?
    /// Nil when it does not answer.
    func children(of node: Node) -> [Node]?
    /// In the order given. A secure field comes without its value.
    func read(_ nodes: [Node]) -> [NeighborhoodAnswer<Node>]
    func isInSight(_ node: Node, _ element: ScreenElement) -> Bool
}

enum NeighborhoodAnswer<Node> {
    /// `children` is asked only of what is looked into; nil when it does not answer.
    case read(ScreenElement, children: () -> [Node]?)
    case gone
    case unanswered
}

/// Reads what stands around one control, however long the rest of the screen is: its dialog; without one, the smallest group with a field
/// and a button, and what is beside the control in the groups that hold it.
///
/// It serves a decision about that control when the reading of the screen was cut, so the answer is whole or it is none.
struct AccessibilityNeighborhoodWalk<Tree: NeighborhoodTree> {
    /// The elements it may read: a form or a dialog has far fewer.
    static var maximumNodes: Int { 600 }
    private static var batch: Int { 64 }

    private struct Entry {
        var element: ScreenElement
        var children: [Tree.Node] = []
    }

    private let control: Tree.Node
    private let tree: Tree
    private var entries: [Tree.Node: Entry] = [:]
    /// The control and what holds it, from the inside out.
    private var chain: [Tree.Node] = []
    /// What kinds of controls were found beside it.
    private var found: Set<ElementRole> = []

    init(control: Tree.Node, in tree: Tree) {
        self.control = control
        self.tree = tree
    }

    /// The elements in the order of the tree, the window first; `control` keeps the id it was approved with. Nil when the time or the
    /// nodes ran out, or something did not answer.
    mutating func read(as approved: ElementID) -> [ScreenElement]? {
        climb() && readAround() ? numbered(approved) : nil
    }

    private mutating func climb() -> Bool {
        var next: Tree.Node? = control
        while let node = next {
            guard chain.count < AccessibilityAncestry.maximumDepth, let (element, parent) = tree.climb(node) else { return false }
            if element.rawRole == "AXApplication" { break }
            entries[node] = Entry(element: element, children: chain.suffix(1))
            chain.append(node)
            next = parent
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
            guard let children = tree.children(of: holder), !children.isEmpty else { return false }
            entries[holder]?.children = children.contains(branch) ? children : children + [branch]
            // One taller than the window is the page by another name: only what is beside the control is of its form.
            let isShort = level < page && holders[level].frame.map { $0.size.height <= window } ?? true
            guard read(children.filter { $0 != branch }, whole: dialog != nil || !hasForm && isShort) else { return false }
            hasForm = hasForm || !found.isDisjoint(with: other)
            if dialog == nil, hasForm, level + 1 >= ComposerNeighborhood.groupLevels { break }
        }
        return true
    }

    /// Reads `nodes` and what is inside them: everything when `whole`, else only inside what is beside the control.
    private mutating func read(_ nodes: [Tree.Node], whole: Bool) -> Bool {
        var queue = nodes.map { (node: $0, isInAFrame: false) }, next = 0
        while next < queue.count {
            let batch = Array(queue[next ..< min(next + Self.batch, queue.count)])
            next += batch.count
            guard entries.count + batch.count <= Self.maximumNodes else { return false }
            for (item, answer) in zip(batch, tree.read(batch.map(\.node))) {
                guard case let .read(element, inside) = answer else {
                    // What left the screen while it was read is not missing.
                    if case .gone = answer { continue }
                    return false
                }
                guard entries[item.node] == nil else { continue }
                found.insert(element.role)
                entries[item.node] = Entry(element: element)
                // A page inside the page is read until the end: with nothing in it, it counts as not read.
                guard enters(element, whole: whole, isInAFrame: item.isInAFrame) else { continue }
                guard let children = inside() else { return false }
                entries[item.node]?.children = children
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

    private func numbered(_ approved: ElementID) -> [ScreenElement] {
        var result: [ScreenElement] = [], placed: Set<Tree.Node> = []
        var stack: [(node: Tree.Node, parent: ElementID?, depth: Int)] = chain.suffix(1).map { ($0, nil, 0) }
        while let (node, parent, depth) = stack.popLast() {
            guard let entry = entries[node], placed.insert(node).inserted else { continue }
            var element = entry.element
            element.id = node == control ? approved : ElementID(rawValue: "near-\(result.count + 1)")
            element.parent = parent
            element.depth = depth
            // Out of sight it says nothing, as in the reading of the screen; what is inside it may be in sight.
            let isShown = chain.contains(node) || tree.isInSight(node, element)
            if isShown { result.append(element) }
            for child in entry.children.reversed() { stack.append((child, isShown ? element.id : parent, depth + 1)) }
        }
        return result
    }

    private static var writing: Set<ElementRole> { [.textField, .textArea, .comboBox] }
    private static var dialogs: Set<String> { ["AXDialog", "AXSystemDialog", "AXApplicationAlert", "AXApplicationAlertDialog", "AXApplicationDialog"] }

    private static func isDialog(_ element: ScreenElement) -> Bool {
        ["AXSheet", "AXPopover"].contains(element.rawRole) || element.subrole.map(dialogs.contains) == true
    }

    private static func isPage(_ element: ScreenElement) -> Bool { element.rawRole == "AXWebArea" || [.window, .scrollArea].contains(element.role) }
}
