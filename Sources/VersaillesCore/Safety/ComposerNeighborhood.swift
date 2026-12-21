import Foundation

/// Whether a control may be the Send button of a text box, judged by where it is and not by the page it is on.
///
/// A button that shows no words, in the same group as an editable text box, may send what the box holds, on any
/// site or application. The same button far from the box (a video, a player) is only a click, even when the
/// page also has a comment box (reviews of 21/12/2026, findings 2 and 10).
///
/// "The same group" is read from the tree, together with the distance on the screen: the group that holds a whole
/// page holds everything. Where the snapshot lost the ancestors, the distance decides alone.
public enum ComposerNeighborhood {
    /// Largest gap, in points, between a text box and a button beside or under it when the tree says nothing.
    static let nearbyGap = 64.0
    /// The same for two controls the tree puts in one small group: a toolbar may sit between them.
    static let groupGap = 200.0
    /// The same for two controls the tree puts in different groups: they touch, or almost.
    static let touchingGap = 24.0
    /// Levels climbed to look for the group both belong to.
    static let groupLevels = 4
    /// Largest side of a clickable image or group that is an icon, and not a video or a card.
    static let iconSide = 64.0

    /// Whether clicking `element` may send what a text box of `snapshot` holds.
    ///
    /// - Parameter isConversation: whether a text box writes to other people ("Escreva uma mensagem"). Next to
    ///   such a box, a button that only says "OK" or "Ir" may send too.
    public static func maySend(
        _ element: ScreenElement,
        in snapshot: AccessibilitySnapshot,
        isConversation: (ScreenElement) -> Bool
    ) -> Bool {
        guard couldBeSend(element) else { return false }
        let label = SafetyTextAnalysis.visibleLabel(element)
        let hasWords = label.contains { $0.isLetter || $0.isNumber }
        if hasWords, !agreeingLabels.contains(label.trimmingCharacters(in: .punctuationCharacters)) { return false }
        if RiskClassifier.dismissLabels.contains(label) { return false }
        let ancestors = Ancestors(snapshot)
        return snapshot.elements.contains { box in
            box.id != element.id && isTextBox(box, ancestors: ancestors) && (!hasWords || isConversation(box))
                && areNeighbors(element, box, ancestors: ancestors)
        }
    }

    /// Whether a click at `point` may send: on a control that may, or on nothing known right beside a text box.
    public static func maySend(
        at point: Point,
        in snapshot: AccessibilitySnapshot,
        isConversation: (ScreenElement) -> Bool
    ) -> Bool {
        let hit = snapshot.elements
            .filter { $0.frame?.contains(point) == true && !containerRoles.contains($0.role) }
            .min { area($0) < area($1) }
        if let hit { return maySend(hit, in: snapshot, isConversation: isConversation) }
        let ancestors = Ancestors(snapshot)
        let spot = Rect(x: point.x, y: point.y, width: 0, height: 0)
        return snapshot.elements.contains { box in
            isTextBox(box, ancestors: ancestors) && box.frame.map { gap(spot, $0) <= nearbyGap } == true
        }
    }

    /// Whether the field searches instead of writing to someone.
    public static func isSearchField(_ element: ScreenElement) -> Bool { SafetyTextAnalysis.isSearchField(element) }

    // MARK: Parts

    /// A button of any size, or an image or a group small enough to be an icon.
    private static func couldBeSend(_ element: ScreenElement) -> Bool {
        switch element.role {
        case .button, .other:
            return true
        case .image, .group:
            guard let size = element.frame?.size else { return false }
            return max(size.width, size.height) <= iconSide
        default:
            return false
        }
    }

    /// An editable text box that is no search field and no address bar.
    private static func isTextBox(_ element: ScreenElement, ancestors: Ancestors) -> Bool {
        guard textRoles.contains(element.role), element.isEnabled, !SafetyTextAnalysis.isSearchField(element) else {
            return false
        }
        // An address field on a page is a form; the browser's own bar is outside the page.
        guard element.role != .textArea, !ancestors.isInsidePage(element) else { return true }
        let hints = SafetyTextAnalysis.normalized([element.label, element.title, element.placeholder, element.help]
            .compactMap { $0 }.joined(separator: " "))
        return !SafetyTextAnalysis.containsAnyTerm(hints, addressBarTerms)
    }

    private static func areNeighbors(_ first: ScreenElement, _ second: ScreenElement, ancestors: Ancestors) -> Bool {
        let distance = first.frame.flatMap { frame in second.frame.map { gap(frame, $0) } }
        switch ancestors.shareAGroup(first, second) {
        case true?: return distance.map { $0 <= groupGap } ?? true
        case false?: return distance.map { $0 <= touchingGap } ?? false
        case nil: return distance.map { $0 <= nearbyGap } ?? true
        }
    }

    /// The larger of the horizontal and the vertical distance between two rectangles; 0 when they touch.
    private static func gap(_ first: Rect, _ second: Rect) -> Double {
        let horizontal = max(first.minX - second.maxX, second.minX - first.maxX, 0)
        let vertical = max(first.minY - second.maxY, second.minY - first.maxY, 0)
        return max(horizontal, vertical)
    }

    private static func area(_ element: ScreenElement) -> Double {
        element.frame.map { $0.size.width * $0.size.height } ?? .infinity
    }

    private struct Ancestors {
        private let byID: [ElementID: ScreenElement]

        init(_ snapshot: AccessibilitySnapshot) {
            byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }

        /// Whether the two are in one small group; nil when the snapshot does not say.
        func shareAGroup(_ first: ScreenElement, _ second: ScreenElement) -> Bool? {
            let mine = groups(of: first), other = groups(of: second)
            guard let mine, let other else { return nil }
            return !Set(mine).isDisjoint(with: other)
        }

        /// The groups around `element`, up to the page, the window or the level limit; nil when the snapshot
        /// lost its parent.
        private func groups(of element: ScreenElement) -> [ElementID]? {
            guard var current = element.parent.flatMap({ byID[$0] }) else { return nil }
            var result: [ElementID] = []
            for _ in 0..<ComposerNeighborhood.groupLevels {
                if ComposerNeighborhood.isPageOrWindow(current) { return result.isEmpty ? nil : result }
                result.append(current.id)
                guard let next = current.parent.flatMap({ byID[$0] }) else { return result }
                current = next
            }
            return result
        }

        func isInsidePage(_ element: ScreenElement) -> Bool {
            var current = element
            for _ in 0..<byID.count {
                guard let next = current.parent.flatMap({ byID[$0] }) else { return false }
                if next.rawRole == "AXWebArea" { return true }
                current = next
            }
            return false
        }
    }

    private static func isPageOrWindow(_ element: ScreenElement) -> Bool {
        element.rawRole == "AXWebArea" || containerRoles.contains(element.role)
    }

    private static let textRoles: Set<ElementRole> = [.textField, .textArea, .comboBox]
    private static let containerRoles: Set<ElementRole> = [.window, .scrollArea]
    private static let agreeingLabels: Set<String> = ["ok", "ir", "go", "pronto", "concluir", "continuar", "done", "continue"]
    private static let addressBarTerms: [String] = ["address", "url", "endereco", "location", "omnibox"]
}
