import ApplicationServices
import VersaillesCore
import VersaillesPlatform

/// The tree of an application, for `AccessibilityNeighborhoodWalk`.
struct AccessibilityNeighborhoodTree: NeighborhoodTree {
    /// The longest the walk may take.
    static let nanoseconds: UInt64 = 100_000_000

    let app: AppRef
    let attributes: AXAttributeReader

    func climb(_ node: AccessibilityHandle) -> (element: ScreenElement, parent: AccessibilityHandle?)? {
        guard case let .read(values) = attributes.pageElement(node.element) else { return nil }
        return (screenElement(values), values.parent.map(AccessibilityHandle.init))
    }

    func children(of node: AccessibilityHandle) -> [AccessibilityHandle]? { attributes.children(of: node.element).map(AccessibilityHandle.init) }

    func read(_ nodes: [AccessibilityHandle]) -> [NeighborhoodAnswer<AccessibilityHandle>] {
        attributes.sweepElements(nodes.map(\.element)).map { answer in
            switch answer {
            case let .read(values): .read(screenElement(values)) { (values.children ?? []).map(AccessibilityHandle.init) }
            case .gone: .gone
            case .unanswered: .unanswered
            }
        }
    }

    func isInSight(_ node: AccessibilityHandle, _ element: ScreenElement) -> Bool { AccessibilityTreePruner.hasVisibleFrame(element.frame) }

    private func screenElement(_ values: AXPageElementValues) -> ScreenElement {
        var element = ScreenElement(draft: values.draft(depth: 0, actions: []), app: app)
        if WrittenFieldReading.isSecure(rawRole: element.rawRole, subrole: element.subrole) { element.value = nil }
        return element
    }
}
