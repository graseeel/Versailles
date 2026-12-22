import ApplicationServices
import VersaillesCore
import VersaillesPlatform

/// Finding the node that took the place of one whose handle died.
///
/// Web pages and some applications rebuild their accessibility nodes while the screen stays the same: the handle
/// recorded by the snapshot then answers with no role, and the control is still there under another handle. Only a
/// dead handle is ever replaced. A live element whose role or name changed is refused as before.
enum AccessibilityReplacement {
    /// Levels walked up from the node at the point before giving up.
    static let maximumDepth = 40

    /// Whether the answer to "what is your role?" is that of a node that no longer exists. Errors that say nothing
    /// about the node (a busy application, a missing permission) are not death.
    static func isDead(error: AXError, role: String?, recordedRole: String) -> Bool {
        switch error {
        case .invalidUIElement, .noValue, .attributeUnsupported:
            return true
        case .success:
            guard let role, !role.isEmpty else { return true }
            return role == "AXUnknown" && recordedRole != "AXUnknown"
        default:
            return false
        }
    }

    /// Whether a node answers but hangs from nothing: its parent no longer lists it. Unknown is attached.
    static func isOrphan<Node>(
        _ node: Node, parent: (Node) -> Node?, children: (Node) -> [Node]?, isSame: (Node, Node) -> Bool
    ) -> Bool {
        guard let holder = parent(node) else { return true }
        guard let listed = children(holder) else { return false }
        return !listed.contains { isSame($0, node) }
    }

    /// Whether what was recorded is enough to tell the control apart from any other that could now be in its place.
    ///
    /// A scroll area or a list is where it is. Anything else needs a name, and no other element of the recorded screen
    /// may pass as it from the same place: the "Archive" of the next row moves up into the place of the one that left.
    /// A field that takes text is never replaced: the box of another conversation has the same name, place and
    /// neighbors. What this cannot see, a twin that was not on the screen, `AccessibilitySurroundings` tells apart.
    static func mayReplace(_ recorded: ScreenElement, on screen: [ScreenElement]) -> Bool {
        guard let frame = recorded.frame, recorded.app != nil, !recorded.rawRole.isEmpty, recorded.rawRole != "AXUnknown",
              !textInputRoles.contains(recorded.role),
              !WrittenFieldReading.isSecure(rawRole: recorded.rawRole, subrole: recorded.subrole) else { return false }
        if containerRoles.contains(recorded.role) { return true }
        var names = [recorded.title, recorded.label, recorded.placeholder, recorded.help]
        if valueNamedRoles.contains(recorded.role) { names.append(recorded.value) }
        guard names.contains(where: { $0?.contains(where: { !$0.isWhitespace }) == true }) else { return false }
        return !screen.contains { other in
            guard other.id != recorded.id, let size = other.frame?.size else { return false }
            var moved = other
            moved.frame = Rect(origin: frame.origin, size: size)
            return ElementIdentity.mismatch(approved: recorded, live: moved) == nil
        }
    }

    static let containerRoles: Set<ElementRole> = [.scrollArea, .list]
    private static let textInputRoles: Set<ElementRole> = [.textField, .textArea, .comboBox]
    private static let valueNamedRoles: Set<ElementRole> = [.staticText, .link, .cell, .menuItem]

    /// The one node, from `hit` upwards, that is the recorded element, inside the recorded window.
    ///
    /// Nil when the walk does not reach that window (another window or application is at the point), when none or
    /// more than one node matches, when its neighbors are not shown to be the recorded ones, and when the time ran
    /// out before that could be told.
    static func find<Node>(
        from hit: Node,
        window: Node,
        recordedRole: String,
        parent: (Node) -> Node?,
        isSame: (Node, Node) -> Bool,
        role: (Node) -> String?,
        matches: (Node) -> Bool,
        isOutOfTime: () -> Bool,
        isBetweenTheSameNeighbors: (Node) -> Bool = { _ in false }
    ) -> Node? {
        var chain: [Node] = []
        var current = hit
        var reachedWindow = false
        for _ in 0..<maximumDepth {
            chain.append(current)
            if isSame(current, window) {
                reachedWindow = true
                break
            }
            guard !isOutOfTime(), let next = parent(current) else { return nil }
            current = next
        }
        guard reachedWindow else { return nil }
        var found: Node?
        for node in chain {
            // The role is one short question; the whole element is read only where it can match.
            guard !isOutOfTime() else { return nil }
            guard role(node) == recordedRole, matches(node) else { continue }
            guard found == nil else { return nil }
            found = node
        }
        guard let found, isBetweenTheSameNeighbors(found), !isOutOfTime() else { return nil }
        return found
    }
}
