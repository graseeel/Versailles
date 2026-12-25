/// Pure containment check over the accessibility tree.
enum AccessibilityAncestry {
    /// Parents followed before giving up, so a malformed tree with a cycle still ends.
    static let maximumDepth = 64

    /// Whether `descendant` is strictly inside `element`, walking up from it.
    static func contains<Node>(
        _ element: Node,
        descendant: Node,
        parent: (Node) -> Node?,
        isSame: (Node, Node) -> Bool
    ) -> Bool {
        var current = descendant
        for _ in 0..<maximumDepth {
            guard let next = parent(current) else { return false }
            if isSame(next, element) { return true }
            current = next
        }
        return false
    }

    /// Whether `hit` is, or is part of, a control that `element` holds. True when `hit` is not inside `element`.
    static func isOfAnotherControl<Node>(
        _ hit: Node, inside element: Node, parent: (Node) -> Node?, isSame: (Node, Node) -> Bool, isControl: (Node) -> Bool
    ) -> Bool {
        var current = hit
        for _ in 0..<maximumDepth {
            if isSame(current, element) { return false }
            guard !isControl(current), let next = parent(current) else { return true }
            current = next
        }
        return true
    }
}
