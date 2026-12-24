import Foundation
import VersaillesCore

/// `drag @e40 @e32`: an item of a list into a folder, each end written as a click writes its target.
///
/// An action holds points only, so the drag goes from the one to the other (`grip`), and the step keeps the references
/// (`StepProvenance`): the loop finds both again before asking, and the executor before the button goes down.
enum DragByReference {
    /// The two ends of a line that names an element in one of them at least; nil for any other line, a drag by points too.
    static func ends(in line: String) -> [ActionTarget]? {
        let words = line.split(whereSeparator: \.isWhitespace)
        guard words.count == 3, words[0].lowercased() == "drag", words.dropFirst().contains(where: { $0.hasPrefix("@") }) else { return nil }
        let ends = words.dropFirst().compactMap { word -> ActionTarget? in
            guard case let .click(target, _, _)? = Action(line: "click \(word)") else { return nil }
            return target
        }
        return ends.count == 2 ? ends : nil
    }

    /// What holds items is no end of a drag: in the middle of a list there is one of its rows, and the drop would go into that one.
    private static let areas: Set<ElementRole> = [.window, .list, .scrollArea, .toolbar, .menu, .menuBar]

    /// Where a person takes an item, or leaves another on it: the first words in a row. The middle of a wide row is often empty, and
    /// a press there selects instead of taking.
    static func grip(of element: ScreenElement, in snapshot: AccessibilitySnapshot) -> Point? {
        let parts = [.row, .cell].contains(element.role) ? ScreenTree(snapshot).inside(element) : []
        let words = parts.first { part in
            [.staticText, .textField].contains(part.role) && isInView(part) && [part.title, part.label, part.value].contains(where: hasWords)
        }
        return (words ?? element).frame?.center
    }

    private static func hasWords(_ text: String?) -> Bool { text?.contains { !$0.isWhitespace } == true }
    private static func isInView(_ element: ScreenElement) -> Bool { element.frame.map { $0.size.width > 0 && $0.size.height > 0 } == true }

    /// Why nothing can be taken from `element` or dropped on it.
    static func problem(with element: ScreenElement) -> String? {
        if !element.isEnabled { return "disabled element reference" }
        if areas.contains(element.role) || ScreenTree.isPage(element) { return "a drag goes from one item to another, not to a whole area; name the item" }
        return isInView(element) ? nil : "element out of view; scroll to it first"
    }

    /// The elements that `step` names, each at its end; nil at an end written as a point, and in any other step.
    static func named(by step: ActionStep, on observation: ObservationUpdate?) throws -> [ScreenElement?] {
        guard case let .drag(from, to) = step.action, let provenance = step.provenance,
              let first = provenance.referencedElementIDs.first else { return [nil, nil] }
        let snapshot = observation?.snapshot
        let listed = provenance.referencedElementIDs.compactMap { id in snapshot?.elements.first { $0.id == id } }
        let ends = [from, to].map { end in listed.first { element in snapshot.flatMap { grip(of: element, in: $0) } == end } }
        guard provenance.snapshotGeneration > 0, provenance.snapshotGeneration == observation?.generation,
              ends.compactMap({ $0 }).count == provenance.referencedElementIDs.count else {
            throw ScreenObserverError.staleElementReference(
                element: first, referenceGeneration: provenance.snapshotGeneration, currentGeneration: observation?.generation ?? 0)
        }
        return ends
    }

    /// What has to be at the point still when the drag goes. What is drawn inside the element says more than the element does: a
    /// row stays where it is and shows another file.
    static func approved(_ named: ScreenElement?, under hit: ScreenElement?, in snapshot: AccessibilitySnapshot?) -> ScreenElement? {
        guard let named, let hit, let snapshot else { return named ?? hit }
        return ScreenTree(snapshot).holders(of: hit).contains { $0.id == named.id } ? hit : named
    }

    /// Whether `element` answers for a small part of it that the reading left out: another one in its place would be noticed
    /// (`ElementIdentity`), and it keeps no secret.
    static func answers(for element: ScreenElement, on observation: ObservationUpdate?) -> Bool {
        [element.title, element.label].contains(where: hasWords) && ![element.rawRole, element.subrole].contains("AXSecureTextField")
            && observation?.metadata?.secureElementIDs.contains(element.id) != true
    }
}
