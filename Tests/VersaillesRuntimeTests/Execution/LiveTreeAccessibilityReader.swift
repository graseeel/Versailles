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
        /// Handles bound by `pin`, each with the live attributes it last had.
        var pins: [ElementID: (key: String, recorded: ScreenElement)] = [:]
        var pinCount = 0
        var snapshotCount = 0
        /// How many times one element was looked at again.
        var lookCount = 0
        /// How many readings of the whole tree, and of one element, came before the first effect.
        var beforeTheFirstEffect: (snapshots: Int, looks: Int)?
        var effects: [Effect] = []
        /// The application in front, when it is not the one this tree belongs to.
        var front: AppRef?
        /// The application accepts a focus request and leaves the focus where it was.
        var ignoresFocusRequests = false
        /// Thrown by `perform` after `onPerform` ran; nothing is recorded as an effect.
        var performError: VersaillesError?
        /// Like `performError`, for errors of other types; checked after it.
        var performFailure: (any Error)?
        /// Thrown by `focus`; nothing is recorded as an effect.
        var focusError: VersaillesError?
        /// What happens on screen while `perform` is running.
        var onPerform: (@Sendable (inout State) -> Void)?
        /// What the application says is selected in the text with the focus; nil when it does not say.
        var selectedText: Range<Int>?
        /// What a list says is chosen in it, by its key; one that is not here does not say.
        var choices: [String: ElementSelection] = [:]
        /// What is deleted there goes nowhere, as from a USB stick on Windows.
        var hasNoBin = false
        /// Whether it can tell what has the focus in the window of an element, which is the whole tree here.
        var tellsTheFocusBeside = false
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

    func frontmostApplication() async throws -> AppRef? { withState { $0.front ?? app } }

    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        if snapshotDelay > .zero { try await Task.sleep(for: snapshotDelay) }
        return capture()
    }

    /// Later nodes are in front of earlier ones.
    func element(at point: Point) async throws -> ScreenElement? {
        withState { state in
            guard let node = state.nodes.last(where: { $0.element.frame?.contains(point) == true }) else { return nil }
            var element = node.element
            element.id = ElementID(rawValue: "hit")
            element.app = app
            element.isFocused = node.key == state.focusedKey
            return element
        }
    }

    /// Same two checks as the real reader: the id must still record the approved element, and the live node
    /// must still match it. An id returned by an earlier pin keeps naming the same node.
    func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        try withState { state in
            state.lookCount += 1
            let pinned = state.pins[approved.id]
            guard let recorded = pinned?.recorded ?? state.recorded[approved.id],
                  let key = pinned?.key ?? state.handles[approved.id] else {
                throw ApprovedElementError.vanished(approved.id)
            }
            if let attribute = ElementIdentity.mismatch(approved: approved, live: recorded, approvedValueIsRedacted: true) {
                throw ApprovedElementError.changed(approved.id, attribute: attribute)
            }
            guard var live = state.nodes.first(where: { $0.key == key })?.element else {
                throw ApprovedElementError.vanished(approved.id)
            }
            live.app = app
            live.isFocused = key == state.focusedKey
            if let attribute = ElementIdentity.mismatch(approved: recorded, live: live) {
                throw ApprovedElementError.changed(approved.id, attribute: attribute)
            }
            if pinned != nil {
                live.id = approved.id
            } else {
                state.pinCount += 1
                live.id = ElementID(rawValue: "pin-\(state.pinCount)")
            }
            state.pins[live.id] = (key, live)
            return live
        }
    }

    func perform(_ actionName: String, on element: ElementID) async throws {
        let error = withState { state -> (any Error)? in
            state.onPerform?(&state)
            return state.performError ?? state.performFailure
        }
        if let error { throw error }
        try record("perform", element, actionName)
    }

    func setValue(_ value: String, on element: ElementID) async throws {
        try record("setValue", element, value)
    }

    func focus(_ element: ElementID) async throws {
        if let error = withState({ $0.focusError }) { throw error }
        try record("focus", element, nil)
        withState { state in
            guard !state.ignoresFocusRequests else { return }
            state.focusedKey = state.effects.last?.key
        }
    }

    func place(_ placement: TextPlacement, in element: ScreenElement) async throws -> TextSelection? {
        withState { state in state.selectedText.map { placement.selection(in: element.value ?? "", selected: $0) } }
    }

    func deletesForGood(in app: AppRef) async -> Bool { withState { $0.hasNoBin } }
    func selection(in approved: ScreenElement) async -> ElementSelection? {
        withState { state in (state.pins[approved.id]?.key ?? state.handles[approved.id]).flatMap { state.choices[$0] } }
    }

    func focusedElementBeside(_ approved: ScreenElement) async throws -> ScreenElement? {
        withState { state in
            guard state.tellsTheFocusBeside, var element = state.nodes.first(where: { $0.key == state.focusedKey })?.element else { return nil }
            (element.id, element.app, element.isFocused) = (ElementID(rawValue: "beside"), app, true)
            return element
        }
    }

    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> {
        AsyncStream { $0.finish() }
    }

    private func record(_ kind: String, _ id: ElementID, _ value: String?) throws {
        try withState { state in
            guard let key = state.pins[id]?.key ?? state.handles[id],
                  state.nodes.contains(where: { $0.key == key }) else {
                throw VersaillesError.elementNotFound(id)
            }
            if state.beforeTheFirstEffect == nil { state.beforeTheFirstEffect = (state.snapshotCount, state.lookCount) }
            state.effects.append(Effect(kind: kind, key: key, value: value))
        }
    }
}
