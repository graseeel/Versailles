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
    /// Longest label of a button that sends ("Enviar mensagem", "Publicar comentário agora").
    static let commandWords = 3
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
            guard box.id != element.id, textRoles.contains(box.role), areNeighbors(element, box, ancestors: ancestors),
                  isTextBox(box, ancestors: ancestors) else { return false }
            let writesToPeople = isConversation(box)
            if let button = element.frame, let field = box.frame, !isAfter(button, field) {
                // Before or above the text it is a toolbar, or a player: only right beside a message box may it send.
                return writesToPeople && gap(button, field) <= nearbyGap
            }
            return writesToPeople || !hasWords
        }
    }

    /// Whether a click at `point` may send: on a control that may, or on nothing known right beside a text box.
    public static func maySend(
        at point: Point,
        in snapshot: AccessibilitySnapshot,
        isConversation: (ScreenElement) -> Bool
    ) -> Bool {
        let hit = snapshot.elements
            .filter { $0.frame?.contains(point) == true && !isPageOrWindow($0) }
            .min { area($0) < area($1) }
        if let hit { return maySend(hit, in: snapshot, isConversation: isConversation) }
        let ancestors = Ancestors(snapshot)
        let spot = Rect(x: point.x, y: point.y, width: 0, height: 0)
        return snapshot.elements.contains { box in
            guard let frame = box.frame, gap(spot, frame) <= nearbyGap, isTextBox(box, ancestors: ancestors) else { return false }
            return isAfter(spot, frame) || isConversation(box)
        }
    }

    /// Whether a button to send, comment, publish, pay or submit belongs to `field`, so that Return there may do the same.
    /// It is one that says so in the field's group, or one without words at the end of the field.
    public static func hasSendButton(for field: ScreenElement, in snapshot: AccessibilitySnapshot) -> Bool {
        let ancestors = Ancestors(snapshot)
        return snapshot.elements.contains { element in
            guard element.id != field.id, element.isEnabled, couldBeSend(element),
                  areNeighbors(element, field, ancestors: ancestors) else { return false }
            let label = SafetyTextAnalysis.visibleLabel(element)
            if label.contains(where: { $0.isLetter || $0.isNumber }) {
                // "Pagar aluguel, dia inteiro" is an event, not a command.
                return RequestIntent.words(label).count <= commandWords
                    && ([.send, .pay, .confirm].contains { ActionVerbs.opens(element, with: $0) } || label == "submit")
            }
            guard !RiskClassifier.dismissLabels.contains(label) else { return false }
            guard let button = element.frame, let box = field.frame else { return true }
            return isAfter(button, box)
        }
    }

    /// Whether the screen has a button to buy, to pay or to finish an order: Return in a form is that button.
    public static func hasPayButton(in snapshot: AccessibilitySnapshot) -> Bool {
        snapshot.elements.contains { element in
            guard [.button, .link, .other].contains(element.role), element.isEnabled else { return false }
            // The first word decides for almost every button; only then the whole label is read.
            let opens = [element.title, element.label].contains { text in
                guard let word = text?.split(whereSeparator: { !$0.isLetter }).first?.lowercased() else { return false }
                return buying.contains(word) || finishing.contains(word)
            }
            guard opens else { return false }
            let words = RequestIntent.words(SafetyTextAnalysis.visibleLabel(element))
            guard let first = words.first, words.count <= payWords else { return false }
            return buying.contains(first) || (finishing.contains(first) && !purchases.isDisjoint(with: words))
        }
    }

    private static let payWords = 6
    private static let buying: Set<String> = ActionVerbs.forms(["comprar", "pagar"]).union(["buy", "pay", "checkout"]).subtracting(["compra"])
    private static let finishing: Set<String> = ActionVerbs.forms(["finalizar", "concluir", "confirmar", "fechar", "fazer"])
        .union(["place", "complete", "confirm", "finish"])
    private static let purchases: Set<String> = ["pedido", "compra", "pagamento", "order", "purchase", "payment", "checkout"]

    /// Whether the element is an item with a name (an e-mail in a list, a headline), and not a control.
    public static func isNamedItem(_ element: ScreenElement) -> Bool {
        if ItemName.isName(element) { return true }
        // "Entrada", a mailbox: one word that says no command. A row with no name may be anything.
        guard [.row, .cell, .staticText].contains(element.role) else { return false }
        let label = SafetyTextAnalysis.visibleLabel(element)
        guard label.contains(where: \.isLetter), !agreeingLabels.contains(label), !isAVerb(label) else { return false }
        let alone = RiskClassifier.classifyClickLike(context: SafetyContext(
            target: TargetContext(app: element.app, element: element), now: Date(timeIntervalSince1970: 0)))
        return alone.0 <= .low
    }

    /// "Ligar", "Atender", "Call": one word that is an order, on a row of a conversation too.
    private static func isAVerb(_ label: String) -> Bool {
        let words = RequestIntent.words(label)
        guard words.count == 1, let word = words.first else { return false }
        return word.count > 3 && ["ar", "er", "ir"].contains(String(word.suffix(2))) || ["call", "join", "answer", "accept", "dial"].contains(word)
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

    /// A button that sends comes at the end of the field: past its middle, and not above it. What is before or above a
    /// text is its toolbar. One drawn over the field belongs to it.
    private static func isAfter(_ button: Rect, _ field: Rect) -> Bool {
        gap(button, field) == 0 || button.minX >= (field.minX + field.maxX) / 2 && button.maxY > field.minY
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
