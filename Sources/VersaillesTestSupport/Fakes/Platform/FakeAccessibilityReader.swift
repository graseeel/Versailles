import Foundation
import VersaillesCore
import VersaillesPlatform

/// One accessibility action recorded by `FakeAccessibilityReader`.
public struct RecordedAccessibilityAction: Hashable, Sendable {
    /// The kind of action received.
    public enum Kind: String, Hashable, Sendable {
        case perform
        case setValue
        case focus
        case select
    }

    public var kind: Kind
    public var element: ElementID
    public var value: String?

    public init(kind: Kind, element: ElementID, value: String? = nil) {
        self.kind = kind
        self.element = element
        self.value = value
    }
}

/// A fixture-backed accessibility reader that records actions performed on elements.
public final class FakeAccessibilityReader: AccessibilityReader, @unchecked Sendable {
    private struct State {
        var snapshots: [AccessibilitySnapshot]
        var frontmost: AppRef?
        var actions: [RecordedAccessibilityAction] = []
        var selectable: Set<ElementID> = []
        var queries: [AccessibilityQuery] = []
        var announcesChanges: Bool?
        var refusesNextSubscription = false
        var refusedBy: Set<Int32> = []
        var selections: [ElementID: ElementSelection] = [:]
        var textFields: [ScreenElement]?
        var askedAgain: [ElementID] = []
    }

    private let state: LockedState<State>
    private let changeBroadcast = Broadcast<AccessibilityChange>()

    public init(snapshots: [AccessibilitySnapshot] = [], frontmost: AppRef? = nil) {
        self.state = LockedState(State(snapshots: snapshots, frontmost: frontmost))
    }

    /// Loads an accessibility snapshot fixture encoded as JSON.
    public func loadSnapshot(from data: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let string = try? container.decode(String.self) {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let date = formatter.date(from: string) { return date }
                formatter.formatOptions = [.withInternetDateTime]
                if let date = formatter.date(from: string) { return date }
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Date is not ISO-8601: \(string)"
                )
            }
            if let seconds = try? container.decode(Double.self) {
                return Date(timeIntervalSinceReferenceDate: seconds)
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Date is neither an ISO-8601 string nor a deferred numeric date"
            )
        }
        let snapshot = try decoder.decode(AccessibilitySnapshot.self, from: data)
        state.withValue { value in
            value.snapshots.append(snapshot)
            if value.frontmost == nil { value.frontmost = snapshot.app }
        }
    }

    /// Replaces the scripted snapshots.
    public func setSnapshots(_ snapshots: [AccessibilitySnapshot], frontmost: AppRef? = nil) {
        state.withValue { value in
            value.snapshots = snapshots
            value.frontmost = frontmost ?? snapshots.first?.app
        }
    }

    /// Returns actions received by this fake.
    public func recordedActions() -> [RecordedAccessibilityAction] {
        state.withValue { $0.actions }
    }

    /// The focused element of the scripted snapshot of `app`.
    public func focusedElementNow(in app: AppRef) async throws -> ScreenElement? {
        state.withValue { value in
            guard let snapshot = value.snapshots.first(where: { $0.app.pid == app.pid }) else { return nil }
            return snapshot.elements.first { $0.id == snapshot.focusedElement } ?? snapshot.elements.first(where: \.isFocused)
        }
    }

    /// Every snapshot query received, in order.
    public func recordedQueries() -> [AccessibilityQuery] {
        state.withValue { $0.queries }
    }

    /// What `observesChanges` answers; nil by default, as a reader that cannot tell.
    public func setAnnouncesChanges(_ value: Bool?) {
        state.withValue { $0.announcesChanges = value }
    }

    /// The next subscription is refused, as by an application still starting: it hears nothing.
    public func refuseNextSubscription() {
        state.withValue { $0.refusesNextSubscription = true }
    }

    public func observesChanges(of app: AppRef) -> Bool? {
        state.withValue { $0.refusedBy.contains(app.pid) ? false : $0.announcesChanges }
    }

    /// What `selection(in:)` answers for `element`; nil by default, as a reader that cannot ask.
    public func setSelection(_ selection: ElementSelection?, in element: ElementID) {
        state.withValue { $0.selections[element] = selection }
    }

    /// What `textFields(around:)` answers; nil by default, as a reader that could not read them all.
    public func setTextFields(_ fields: [ScreenElement]?) {
        state.withValue { $0.textFields = fields }
    }

    /// The elements asked for their selection or for the fields around them, in order.
    public func elementsAskedAgain() -> [ElementID] {
        state.withValue { $0.askedAgain }
    }

    public func selection(in approved: ScreenElement) async -> ElementSelection? {
        state.withValue { value in
            value.askedAgain.append(approved.id)
            return value.selections[approved.id]
        }
    }

    public func textFields(around approved: ScreenElement) async -> [ScreenElement]? {
        state.withValue { value in
            value.askedAgain.append(approved.id)
            return value.textFields
        }
    }

    /// Emits a scripted accessibility change to subscribers.
    public func emitChange(_ change: AccessibilityChange) {
        changeBroadcast.yield(change)
    }

    public func frontmostApplication() async throws -> AppRef? {
        state.withValue { value in
            value.frontmost ?? value.snapshots.first?.app
        }
    }

    public func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        try state.withValue { value in
            value.queries.append(query)
            guard let base = selectSnapshot(from: value.snapshots, queryApp: query.app, frontmost: value.frontmost) else {
                throw VersaillesError.invalidInput("FakeAccessibilityReader has no matching snapshot")
            }

            var elements = base.elements
            // The focused element survives every filter, as in the real reader.
            let focused = elements.first { $0.id == base.focusedElement } ?? elements.first(where: \.isFocused)
            if !query.includeOffscreen {
                elements = elements.filter { $0.frame != nil || $0.id == focused?.id }
            }
            if query.interactiveOnly {
                elements = elements.filter { element in
                    element.id == focused?.id || !element.actions.isEmpty || Self.interactiveRoles.contains(element.role)
                }
            }
            if let roles = query.roles {
                elements = elements.filter { roles.contains($0.role) || $0.id == focused?.id }
            }
            elements = elements.filter { $0.depth <= query.maxDepth || $0.id == focused?.id }
            let truncatedByCount = elements.count > query.maxElements
            if truncatedByCount {
                elements = Array(elements.prefix(query.maxElements))
                if let focused, !elements.isEmpty, !elements.contains(where: { $0.id == focused.id }) {
                    elements[elements.count - 1] = focused
                }
            }

            return AccessibilitySnapshot(
                app: base.app,
                windowTitle: base.windowTitle,
                elements: elements,
                capturedAt: base.capturedAt,
                truncated: base.truncated || truncatedByCount,
                focusedElement: base.focusedElement.flatMap { focused in
                    elements.contains { $0.id == focused } ? focused : nil
                }
            )
        }
    }

    public func element(at point: Point) async throws -> ScreenElement? {
        state.withValue { value in
            guard let snapshot = selectSnapshot(from: value.snapshots, queryApp: nil, frontmost: value.frontmost) else {
                return nil
            }
            return snapshot.elements
                .filter { $0.frame?.contains(point) == true }
                .sorted { lhs, rhs in
                    if lhs.depth != rhs.depth { return lhs.depth > rhs.depth }
                    return lhs.id.rawValue < rhs.id.rawValue
                }
                .first
        }
    }

    /// Verifies the approved element against the scripted tree. The id is kept, because scripted ids are stable.
    public func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        try state.withValue { value in
            guard let snapshot = selectSnapshot(from: value.snapshots, queryApp: approved.app, frontmost: value.frontmost),
                  var live = snapshot.elements.first(where: { $0.id == approved.id }) else {
                throw ApprovedElementError.vanished(approved.id)
            }
            if let attribute = ElementIdentity.mismatch(approved: approved, live: live, approvedValueIsRedacted: true) {
                throw ApprovedElementError.changed(approved.id, attribute: attribute)
            }
            live.isFocused = snapshot.focusedElement.map { $0 == live.id } ?? live.isFocused
            return live
        }
    }

    public func perform(_ actionName: String, on element: ElementID) async throws {
        try record(.init(kind: .perform, element: element, value: actionName), element: element)
    }

    public func setValue(_ value: String, on element: ElementID) async throws {
        try record(.init(kind: .setValue, element: element, value: value), element: element)
    }

    /// Lets `select` set these elements, as an app whose rows take `AXSelected` would. Any other element
    /// refuses, as by default.
    public func allowSelection(of elements: Set<ElementID>) {
        state.withValue { $0.selectable.formUnion(elements) }
    }

    /// Marks the element selected in every scripted snapshot, and its siblings not, as a single-selection list.
    public func select(_ element: ElementID) async throws {
        guard state.withValue({ $0.selectable.contains(element) }) else {
            throw VersaillesError.unsupported("Element \(element.rawValue) cannot be selected")
        }
        try record(.init(kind: .select, element: element), element: element)
        state.withValue { value in
            for index in value.snapshots.indices {
                guard let selected = value.snapshots[index].elements.first(where: { $0.id == element }) else { continue }
                for other in value.snapshots[index].elements.indices
                    where value.snapshots[index].elements[other].parent == selected.parent {
                    value.snapshots[index].elements[other].isSelected =
                        value.snapshots[index].elements[other].id == element
                }
            }
        }
    }

    public func focus(_ element: ElementID) async throws {
        try record(.init(kind: .focus, element: element), element: element)
        state.withValue { value in
            for index in value.snapshots.indices where value.snapshots[index].elements.contains(where: { $0.id == element }) {
                value.snapshots[index].focusedElement = element
            }
        }
    }

    public func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> {
        let refused = state.withValue { value in
            guard let pid = app?.pid else { return false }
            let refuses = value.refusesNextSubscription
            value.refusesNextSubscription = false
            if refuses { value.refusedBy.insert(pid) } else { value.refusedBy.remove(pid) }
            return refuses
        }
        if refused { return AsyncStream.makeStream().stream }
        let base = changeBroadcast.makeStream()
        return AsyncStream(bufferingPolicy: .bufferingNewest(64)) { continuation in
            let task = Task {
                for await change in base {
                    if app == nil || change.app == app {
                        continuation.yield(change)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func record(_ action: RecordedAccessibilityAction, element: ElementID) throws {
        try state.withValue { value in
            var matchedElement: ScreenElement?
            for snapshot in value.snapshots {
                if let match = snapshot.elements.first(where: { $0.id == element }) {
                    matchedElement = match
                    break
                }
            }
            guard let matchedElement else { throw VersaillesError.elementNotFound(element) }
            if action.kind == .perform {
                let actionName = action.value ?? ""
                guard matchedElement.actions.contains(actionName) else {
                    throw VersaillesError.unsupported("Element \(element.rawValue) does not offer action \(actionName)")
                }
            }
            value.actions.append(action)
        }
    }

    private func selectSnapshot(
        from snapshots: [AccessibilitySnapshot],
        queryApp: AppRef?,
        frontmost: AppRef?
    ) -> AccessibilitySnapshot? {
        if let queryApp {
            return snapshots.first { snapshot in
                snapshot.app == queryApp ||
                (queryApp.bundleID != nil && snapshot.app.bundleID == queryApp.bundleID) ||
                snapshot.app.name == queryApp.name
            }
        }
        if let frontmost {
            return snapshots.first { $0.app == frontmost } ?? snapshots.first
        }
        return snapshots.first
    }

    private static let interactiveRoles: Set<ElementRole> = [
        .button, .link, .textField, .textArea, .checkbox, .radio, .menuItem,
        .tab, .popUpButton, .comboBox, .slider,
    ]
}
