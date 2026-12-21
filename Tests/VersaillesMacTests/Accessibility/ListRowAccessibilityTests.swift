import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesPlatform

// 21/12/2026: M12 (a Notes row reaches the planner by its title) and M14 (a row is selected through
// accessibility before the mouse is tried). Fake trees only, no TCC.

private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 7)

private func draft(
    _ id: String,
    _ rawRole: String,
    parent: String?,
    depth: Int,
    label: String? = nil,
    value: String? = nil,
    at origin: (Double, Double),
    size: (Double, Double) = (120, 16),
    actions: [String] = []
) -> AccessibilityDraftElement {
    AccessibilityDraftElement(
        id: ElementID(rawValue: id),
        parent: parent.map(ElementID.init(rawValue:)),
        depth: depth,
        rawRole: rawRole,
        label: label,
        value: value,
        frame: Rect(x: origin.0, y: origin.1, width: size.0, height: size.1),
        actions: actions
    )
}

/// The Notes list as the retest read it: the note's title is the last text of the row and the highest.
private let notesDrafts = [
    draft("e1", "AXWindow", parent: nil, depth: 0, at: (0, 0), size: (1200, 800)),
    draft("e2", "AXTable", parent: "e1", depth: 1, at: (495, 300), size: (250, 500)),
    draft("e3", "AXRow", parent: "e2", depth: 2, at: (495, 315), size: (250, 64), actions: ["AXShowMenu"]),
    draft("e4", "AXRow", parent: "e3", depth: 3, at: (495, 315), size: (250, 64)),
    draft("e5", "AXStaticText", parent: "e4", depth: 4, value: "Nenhum texto adicional", at: (550, 343)),
    draft("e6", "AXStaticText", parent: "e4", depth: 4, value: "05:31", at: (510, 343), size: (34, 16)),
    draft("e7", "AXImage", parent: "e4", depth: 4, label: "mover", at: (700, 330), size: (12, 12)),
    draft("e8", "AXStaticText", parent: "e4", depth: 4, value: "Notas", at: (529, 361)),
    draft("e9", "AXStaticText", parent: "e4", depth: 4, value: "Teste Versailles A", at: (510, 324)),
]

@Suite("Notes list rows on the Mac")
struct ListRowAccessibilityTests {
    @Test func aNamelessRowIsLabeledByItsTitleInTheSnapshot() {
        let result = AccessibilityTreePruner.prune(
            drafts: notesDrafts,
            query: AccessibilityQuery(maxElements: 100, maxDepth: 10, interactiveOnly: false, includeOffscreen: true),
            app: notes
        )
        let row = result.elements.first { $0.id == ElementID(rawValue: "e3") }
        #expect(row?.label == "Teste Versailles A")
        #expect(result.elements.first { $0.id == ElementID(rawValue: "e4") }?.label == "Teste Versailles A")
        // The texts themselves are not touched.
        #expect(result.elements.first { $0.id == ElementID(rawValue: "e5") }?.label == nil)
    }

    /// An interactive-only reading keeps the row and drops its texts: the name must still come through.
    @Test func theRowKeepsItsNameWhenTheQueryDropsItsTexts() {
        let result = AccessibilityTreePruner.prune(
            drafts: notesDrafts,
            query: AccessibilityQuery(maxElements: 100, maxDepth: 10, interactiveOnly: true, includeOffscreen: true),
            app: notes
        )
        #expect(!result.elements.contains { $0.role == .staticText })
        #expect(result.elements.first { $0.id == ElementID(rawValue: "e3") }?.label == "Teste Versailles A")
    }

    @Test func aRowWithADescriptionKeepsIt() {
        var drafts = notesDrafts
        drafts[2].label = "Nota fixada"
        let result = AccessibilityTreePruner.prune(
            drafts: drafts,
            query: AccessibilityQuery(maxElements: 100, maxDepth: 10, interactiveOnly: false, includeOffscreen: true),
            app: notes
        )
        #expect(result.elements.first { $0.id == ElementID(rawValue: "e3") }?.label == "Nota fixada")
    }

    // MARK: M14: selecting without the mouse

    private let chain: [String?] = ["AXRow", "AXRow", "AXTable"]

    @Test func theRowItselfIsSelectedWhenItsSelectionCanBeSet() {
        let plan = AccessibilitySelection.plan(roles: chain) { index, attribute in
            index == 0 && attribute == "AXSelected"
        }
        #expect(plan == .selected(0))
    }

    @Test func anOuterRowIsSelectedWhenOnlyItTakesTheSelection() {
        let plan = AccessibilitySelection.plan(roles: chain) { index, attribute in
            index == 1 && attribute == "AXSelected"
        }
        #expect(plan == .selected(1))
    }

    @Test func theListSelectsItsOutermostRowWhenNoRowTakesTheSelection() {
        let plan = AccessibilitySelection.plan(roles: chain) { index, attribute in
            index == 2 && attribute == "AXSelectedRows"
        }
        #expect(plan == .selectedRows(list: 2, row: 1))
        // A cell inside a row: the list selects the row, not the cell.
        let cell = AccessibilitySelection.plan(roles: ["AXCell", "AXRow", "AXOutline"]) { index, attribute in
            index == 2 && attribute == "AXSelectedRows"
        }
        #expect(cell == .selectedRows(list: 2, row: 1))
    }

    @Test func nothingSettableMeansNoPlanAndTheMouseIsUsed() {
        #expect(AccessibilitySelection.plan(roles: chain) { _, _ in false } == nil)
        // An element in no row is never selected this way.
        #expect(AccessibilitySelection.plan(roles: ["AXButton", "AXGroup", "AXTable"]) { _, _ in true } == nil)
        // A row above the list belongs to another list.
        #expect(AccessibilitySelection.plan(roles: ["AXStaticText", "AXTable", "AXRow"]) { _, _ in true } == nil)
    }
}
