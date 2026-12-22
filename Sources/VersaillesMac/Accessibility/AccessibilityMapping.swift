import ApplicationServices
import Foundation
import VersaillesCore
import VersaillesPlatform

/// Pure mapping between raw platform accessibility roles and the normalized Versailles roles.
enum AccessibilityRoleMapper {
    /// `subrole` tells a tab from any other radio button: browsers and file windows give their tabs as
    /// `AXRadioButton` of subrole `AXTabButton`.
    static func role(rawRole: String?, subrole: String? = nil) -> ElementRole {
        if subrole == "AXTabButton" { return .tab }
        switch rawRole {
        case "AXButton": return .button
        case "AXLink": return .link
        case "AXTextField": return .textField
        case "AXTextArea": return .textArea
        case "AXCheckBox": return .checkbox
        case "AXRadioButton": return .radio
        case "AXMenuItem": return .menuItem
        case "AXMenu": return .menu
        case "AXMenuBar": return .menuBar
        case "AXTab": return .tab
        case "AXList", "AXOutline", "AXTable": return .list
        case "AXRow": return .row
        case "AXCell": return .cell
        case "AXImage": return .image
        case "AXStaticText": return .staticText
        case "AXWindow": return .window
        case "AXGroup": return .group
        case "AXToolbar": return .toolbar
        case "AXScrollArea": return .scrollArea
        case "AXPopUpButton": return .popUpButton
        case "AXComboBox": return .comboBox
        case "AXSlider", "AXIncrementor": return .slider
        default: return .other
        }
    }

    static let interactiveRoles: Set<ElementRole> = [
        .button, .link, .textField, .textArea, .checkbox, .radio, .menuItem,
        .menu, .menuBar, .tab, .popUpButton, .comboBox, .slider,
    ]

    static let meaningfulActions: Set<String> = [
        "AXPress",
        "AXIncrement",
        "AXDecrement",
        "AXConfirm",
        "AXPick",
        "AXRaise",
        "AXShowMenu",
        "AXScrollToVisible",
    ]

    static func isInteractive(rawRole: String?, actions: [String]) -> Bool {
        interactiveRoles.contains(role(rawRole: rawRole)) ||
        !Set(actions).isDisjoint(with: meaningfulActions)
    }
}

/// Pure choice of how to select a row without the mouse (M14).
enum AccessibilitySelection {
    enum Plan: Equatable {
        /// Set `AXSelected` on the element at this index of the chain.
        case selected(Int)
        /// Set `AXSelectedRows` of the list at `list` to the row at `row`.
        case selectedRows(list: Int, row: Int)
    }

    static let listRoles: Set<String> = ["AXTable", "AXOutline", "AXList"]
    static let rowRoles: Set<String> = ["AXRow", "AXCell"]

    /// - Parameters:
    ///   - roles: the raw roles from the element (index 0) up through its ancestors, ending at the list when
    ///     one was met.
    ///   - isSettable: whether the element at an index lets the attribute be set.
    /// - Returns: the first row or cell, from the element up, whose `AXSelected` can be set; else the list's
    ///   `AXSelectedRows`, set to the outermost row below it; nil when the element is in no row, or nothing can
    ///   be set.
    static func plan(roles: [String?], isSettable: (Int, String) -> Bool) -> Plan? {
        let listIndex = roles.firstIndex { listRoles.contains($0 ?? "") }
        let rows = roles.indices.filter { index in
            (listIndex.map { index < $0 } ?? true) && rowRoles.contains(roles[index] ?? "")
        }
        guard !rows.isEmpty else { return nil }
        if let settable = rows.first(where: { isSettable($0, "AXSelected") }) { return .selected(settable) }
        if let listIndex, let row = rows.last(where: { roles[$0] == "AXRow" }),
           isSettable(listIndex, "AXSelectedRows") {
            return .selectedRows(list: listIndex, row: row)
        }
        return nil
    }
}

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

/// A platform-neutral draft produced during traversal before filtering and snapshot materialization.
struct AccessibilityDraftElement: Equatable, Sendable {
    var id: ElementID
    var parent: ElementID?
    var depth: Int
    var rawRole: String
    var subrole: String?
    var title: String?
    var label: String?
    var value: String?
    var placeholder: String?
    var help: String?
    var frame: Rect?
    var isEnabled: Bool
    var isFocused: Bool
    var isSelected: Bool
    var actions: [String]
    var minValue: Double? = nil
    var maxValue: Double? = nil
    var valueDescription: String? = nil

    init(
        id: ElementID,
        parent: ElementID?,
        depth: Int,
        rawRole: String,
        subrole: String? = nil,
        title: String? = nil,
        label: String? = nil,
        value: String? = nil,
        placeholder: String? = nil,
        help: String? = nil,
        frame: Rect? = nil,
        isEnabled: Bool = true,
        isFocused: Bool = false,
        isSelected: Bool = false,
        actions: [String] = []
    ) {
        self.id = id
        self.parent = parent
        self.depth = depth
        self.rawRole = rawRole
        self.subrole = subrole
        self.title = title
        self.label = label
        self.value = value
        self.placeholder = placeholder
        self.help = help
        self.frame = frame
        self.isEnabled = isEnabled
        self.isFocused = isFocused
        self.isSelected = isSelected
        self.actions = actions
    }
}

/// The output of pure accessibility filtering before platform handles are attached.
struct AccessibilityPruneResult: Equatable, Sendable {
    var elements: [ScreenElement]
    var truncated: Bool
    var focusedElement: ElementID?
}

/// Pure filtering and pruning rules for accessibility snapshots.
enum AccessibilityTreePruner {
    /// - Parameter focusedID: the draft the application itself names as focused. Without it, the first draft
    ///   that says it is focused counts. The focused draft is kept whatever the query filters or limits.
    static func prune(
        drafts: [AccessibilityDraftElement],
        query: AccessibilityQuery,
        app: AppRef,
        focusedID: ElementID? = nil
    ) -> AccessibilityPruneResult {
        let elementCap = max(0, query.maxElements, query.maxShownInPage ?? 0)
        var selected: [AccessibilityDraftElement] = []
        var truncated = false

        let focused = drafts.first { $0.id == focusedID } ?? drafts.first(where: \.isFocused)
        for draft in drafts {
            guard draft.id == focused?.id || includes(draft, in: query) else { continue }

            if selected.count < elementCap {
                selected.append(draft)
            } else {
                truncated = true
                break
            }
        }

        if let focused, elementCap > 0, !selected.contains(where: { $0.id == focused.id }) {
            selected[selected.count - 1] = focused
        }

        let includedIDs = Set(selected.map(\.id))
        let namesOfRows = Self.rowNames(in: drafts, app: app)
        let elements = selected.map { draft -> ScreenElement in
            var element = ScreenElement(
                id: draft.id,
                role: AccessibilityRoleMapper.role(rawRole: draft.rawRole, subrole: draft.subrole),
                rawRole: draft.rawRole,
                subrole: draft.subrole,
                title: draft.title,
                label: namesOfRows[draft.id] ?? draft.label,
                value: draft.value,
                placeholder: draft.placeholder,
                help: draft.help,
                frame: draft.frame,
                isEnabled: draft.isEnabled,
                isFocused: draft.isFocused || draft.id == focused?.id,
                isSelected: draft.isSelected,
                actions: draft.actions,
                parent: draft.parent.flatMap { includedIDs.contains($0) ? $0 : nil },
                depth: draft.depth,
                app: app
            )
            element.minValue = draft.minValue
            element.maxValue = draft.maxValue
            element.valueDescription = draft.valueDescription
            return element
        }

        return AccessibilityPruneResult(
            elements: elements,
            truncated: truncated,
            focusedElement: focused.flatMap { includedIDs.contains($0.id) ? $0.id : nil }
        )
    }

    /// Names for the rows and cells that have none of their own (`ListRowName`), read from every draft of the
    /// traversal: the texts inside a row count even when the query leaves them out (an interactive-only query
    /// keeps the row and drops its texts), which is how the row still reaches the planner by its name (M12).
    static func rowNames(in drafts: [AccessibilityDraftElement], app: AppRef?) -> [ElementID: String] {
        let rowRoles: Set<String> = ["AXRow", "AXCell"]
        guard drafts.contains(where: { rowRoles.contains($0.rawRole) }) else { return [:] }
        return ListRowName.names(in: drafts.map { draft in
            var element = ScreenElement(draft: draft, app: app)
            element.parent = draft.parent
            return element
        })
    }

    static func includes(_ draft: AccessibilityDraftElement, in query: AccessibilityQuery) -> Bool {
        guard draft.depth <= max(0, query.maxDepth) else { return false }
        guard query.includeOffscreen || hasVisibleFrame(draft.frame) else { return false }
        if query.interactiveOnly,
           !AccessibilityRoleMapper.isInteractive(rawRole: draft.rawRole, actions: draft.actions) {
            return false
        }
        let normalizedRole = AccessibilityRoleMapper.role(rawRole: draft.rawRole, subrole: draft.subrole)
        if let roles = query.roles, !roles.contains(normalizedRole) {
            return false
        }
        return true
    }

    static func hasVisibleFrame(_ frame: Rect?) -> Bool {
        guard let frame,
              frame.origin.x.isFinite,
              frame.origin.y.isFinite,
              frame.size.width.isFinite,
              frame.size.height.isFinite,
              frame.size.width > 0,
              frame.size.height > 0 else {
            return false
        }
        return true
    }
}

/// How `AXAccessibilityReader.perform` reads an error answer of `AXUIElementPerformAction`, once the action
/// was sent.
///
/// Only "action unsupported" proves the app refused, so only it lets the caller try another way (a real
/// click). No answer in time is `VersaillesError.timeout`. Anything else, including "invalid element" (the
/// control left while acting, maybe because the press worked) and the generic failure (-25200), may have
/// acted: `AccessibilityActionError.unconfirmed`.
enum AccessibilityActionAnswer {
    /// What an error answer means when it comes from the question asked *before* the action (which actions
    /// the element offers), when nothing has been sent yet.
    ///
    /// "Cannot complete" there only says the app did not answer the question: the action was never sent, so
    /// it is a plain failure and must not read as "may have worked", as the same error after the action does.
    /// Any other error keeps its usual reading (nil here).
    static func notSent(after error: AXError, action: String, element: ElementID) -> AccessibilityActionError? {
        error == .cannotComplete ? .notSent(element, action: action) : nil
    }

    static func error(after error: AXError, action: String, element: ElementID) -> any Error {
        switch error {
        case .actionUnsupported:
            // The one answer that proves the app refused: the executor may click for real in its place.
            VersaillesError.unsupported("AX perform action \(action) is unsupported")
        case .cannotComplete:
            VersaillesError.timeout
        case .apiDisabled:
            // Accessibility is off, so the request never reached the app.
            VersaillesError.permissionDenied(.accessibility)
        default:
            AccessibilityActionError.unconfirmed(element, action: action)
        }
    }
}
