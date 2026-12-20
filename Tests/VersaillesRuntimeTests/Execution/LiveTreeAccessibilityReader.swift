import Foundation
import VersaillesCore
import VersaillesPlatform

/// Accessibility reader over a tree that can change between two calls, with the id rules of the real
/// `AXAccessibilityReader`: ids are only the reading order (`e1`, `e2`, ...), and every snapshot replaces
/// the id-to-handle table. Each effect is recorded by the stable `key` of the node that received it, so a
/// test sees which control was really touched, whatever its id was at that moment.
final class LiveTreeAccessibilityReader: AccessibilityReader, @unchecked Sendable {
    struct Node {
        var key: String
        /// The id in this template is ignored; `capture()` assigns ids by order.
        var element: ScreenElement
    }

    struct Effect: Hashable {
        var kind: String
        var key: String
        var value: String?
    }

    struct State {
        var nodes: [Node]
        var focusedKey: String?
        var handles: [ElementID: String] = [:]
        var recorded: [ElementID: ScreenElement] = [:]
        var pins: [ElementID: String] = [:]
        var pinCount = 0
        var snapshotCount = 0
        var effects: [Effect] = []
    }

    let app: AppRef
    let snapshotDelay: Duration
    private let lock = NSLock()
    private var state: State

    init(app: AppRef, nodes: [Node], focusedKey: String? = nil, snapshotDelay: Duration = .zero) {
        self.app = app
        self.snapshotDelay = snapshotDelay
        self.state = State(nodes: nodes, focusedKey: focusedKey)
    }

    func withState<T>(_ body: (inout State) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }

    var effects: [Effect] { withState { $0.effects } }
    var focusedKey: String? { withState { $0.focusedKey } }
    var snapshotCount: Int { withState { $0.snapshotCount } }

    /// Reads the tree now, renumbering ids and replacing the handle table.
    func capture() -> AccessibilitySnapshot {
        withState { state in
            state.snapshotCount += 1
            state.handles.removeAll()
            state.recorded.removeAll()
            var elements: [ScreenElement] = []
            var focused: ElementID?
            for (index, node) in state.nodes.enumerated() {
                var element = node.element
                element.id = ElementID(rawValue: "e\(index + 1)")
                element.isFocused = node.key == state.focusedKey
                element.app = app
                if element.isFocused { focused = element.id }
                state.handles[element.id] = node.key
                state.recorded[element.id] = element
                elements.append(element)
            }
            return AccessibilitySnapshot(
                app: app,
                windowTitle: "Window",
                elements: elements,
                capturedAt: Date(),
                truncated: false,
                focusedElement: focused
            )
        }
    }

    func frontmostApplication() async throws -> AppRef? { app }

    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        if snapshotDelay > .zero { try await Task.sleep(for: snapshotDelay) }
        return capture()
    }

    func element(at point: Point) async throws -> ScreenElement? { nil }

    /// Same two checks as the real reader: the id must still record the approved element, and the live node
    /// must still match it.
    func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        try withState { state in
            guard let recorded = state.recorded[approved.id], let key = state.handles[approved.id] else {
                throw ApprovedElementError.vanished(approved.id)
            }
            if let attribute = ElementIdentity.mismatch(approved: approved, live: recorded) {
                throw ApprovedElementError.changed(approved.id, attribute: attribute)
            }
            guard var live = state.nodes.first(where: { $0.key == key })?.element else {
                throw ApprovedElementError.vanished(approved.id)
            }
            live.app = app
            live.isFocused = key == state.focusedKey
            if let attribute = ElementIdentity.mismatch(approved: approved, live: live) {
                throw ApprovedElementError.changed(approved.id, attribute: attribute)
            }
            state.pinCount += 1
            live.id = ElementID(rawValue: "pin-\(state.pinCount)")
            state.pins[live.id] = key
            return live
        }
    }

    func perform(_ actionName: String, on element: ElementID) async throws {
        try record("perform", element, actionName)
    }

    func setValue(_ value: String, on element: ElementID) async throws {
        try record("setValue", element, value)
    }

    func focus(_ element: ElementID) async throws {
        try record("focus", element, nil)
        withState { state in
            state.focusedKey = state.effects.last?.key
        }
    }

    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> {
        AsyncStream { $0.finish() }
    }

    private func record(_ kind: String, _ id: ElementID, _ value: String?) throws {
        try withState { state in
            guard let key = state.pins[id] ?? state.handles[id],
                  state.nodes.contains(where: { $0.key == key }) else {
                throw VersaillesError.elementNotFound(id)
            }
            state.effects.append(Effect(kind: kind, key: key, value: value))
        }
    }
}
