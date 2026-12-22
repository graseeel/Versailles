import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform

// M12 (21/12/2026): a nameless list row takes its name from the text a person reads first in it.

private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 7)

private func element(
    _ id: String,
    _ role: ElementRole,
    parent: String?,
    label: String? = nil,
    value: String? = nil,
    subrole: String? = nil,
    at origin: (Double, Double)? = nil,
    size: (Double, Double) = (120, 16)
) -> ScreenElement {
    ScreenElement(
        id: ElementID(rawValue: id),
        role: role,
        rawRole: role == .row ? "AXRow" : role == .cell ? "AXCell" : role == .image ? "AXImage" : "AXStaticText",
        subrole: subrole,
        label: label,
        value: value,
        frame: origin.map { Rect(x: $0.0, y: $0.1, width: size.0, height: size.1) },
        parent: parent.map(ElementID.init(rawValue:)),
        app: notes
    )
}

/// The row of note A as the retest read it (`ax/axrow`): the title is last in the tree and highest on screen.
private func notesRow(title: String = "Teste Versailles A", prefix: String = "") -> [ScreenElement] {
    let p = prefix
    return [
        element("\(p)row", .row, parent: nil, at: (495, 315), size: (250, 64)),
        element("\(p)inner", .row, parent: "\(p)row", at: (495, 315), size: (250, 64)),
        element("\(p)img1", .image, parent: "\(p)inner", at: (500, 330), size: (8, 8)),
        element("\(p)img2", .image, parent: "\(p)inner", at: (500, 345), size: (8, 8)),
        element("\(p)preview", .staticText, parent: "\(p)inner", value: "Nenhum texto adicional", at: (550, 343)),
        element("\(p)time", .staticText, parent: "\(p)inner", value: "05:31", at: (510, 343), size: (34, 16)),
        element("\(p)move", .image, parent: "\(p)inner", label: "mover", at: (700, 330), size: (12, 12)),
        element("\(p)folder", .staticText, parent: "\(p)inner", value: "Notas", at: (529, 361)),
        element("\(p)title", .staticText, parent: "\(p)inner", value: title, at: (510, 324)),
    ]
}

@Suite("List row names (M12)")
struct ListRowNameTests {
    @Test func theNotesRowIsNamedByItsTitleNotByThePreview() {
        let names = ListRowName.names(in: notesRow())
        #expect(names[ElementID(rawValue: "row")] == "Teste Versailles A")
        #expect(names[ElementID(rawValue: "inner")] == "Teste Versailles A")
        // Texts, images and named elements are not renamed.
        #expect(names.count == 2)
    }

    @Test func textsAreReadTopToBottomThenLeftToRight() {
        let texts = [
            ListRowName.Text(text: "preview", frame: Rect(x: 550, y: 343, width: 100, height: 16)),
            ListRowName.Text(text: "time", frame: Rect(x: 510, y: 343, width: 30, height: 16)),
            ListRowName.Text(text: "folder", frame: Rect(x: 529, y: 361, width: 40, height: 16)),
            ListRowName.Text(text: "title", frame: Rect(x: 510, y: 324, width: 100, height: 16)),
        ]
        #expect(ListRowName.ordered(texts).map(\.text) == ["title", "time", "preview", "folder"])
    }

    @Test func textsWhoseTopsDifferByAFewPointsShareALine() {
        let texts = [
            ListRowName.Text(text: "right", frame: Rect(x: 300, y: 100, width: 40, height: 16)),
            ListRowName.Text(text: "left", frame: Rect(x: 10, y: 102, width: 40, height: 16)),
        ]
        #expect(ListRowName.name(from: texts) == "left")
    }

    @Test func anEmphasizedTextWinsWhereverItIs() {
        let texts = [
            ListRowName.Text(text: "date", frame: Rect(x: 10, y: 0, width: 40, height: 12)),
            ListRowName.Text(text: "Bold title", frame: Rect(x: 10, y: 20, width: 80, height: 18), isEmphasized: true),
        ]
        #expect(ListRowName.name(from: texts) == "Bold title")
    }

    @Test func textsWithoutAFrameComeLastInTreeOrder() {
        let texts = [
            ListRowName.Text(text: "first unframed", frame: nil),
            ListRowName.Text(text: "second unframed", frame: nil),
            ListRowName.Text(text: "framed", frame: Rect(x: 0, y: 500, width: 10, height: 10)),
        ]
        #expect(ListRowName.ordered(texts).map(\.text) == ["framed", "first unframed", "second unframed"])
        #expect(ListRowName.name(from: [
            ListRowName.Text(text: "  ", frame: Rect(x: 0, y: 0, width: 10, height: 10)),
            ListRowName.Text(text: "after blank", frame: Rect(x: 0, y: 20, width: 10, height: 10)),
        ]) == "after blank")
    }

    @Test func aRowWithItsOwnNameKeepsIt() {
        var elements = notesRow()
        elements[0].label = "Nota própria"
        #expect(ListRowName.names(in: elements)[ElementID(rawValue: "row")] == nil)
        #expect(ListRowName.labeled(elements)[0].label == "Nota própria")
        #expect(ListRowName.labeled(elements)[1].label == "Teste Versailles A")
    }

    @Test func eachRowIsNamedByItsOwnTexts() {
        let elements = notesRow(prefix: "a-") + notesRow(title: "Teste Versailles B", prefix: "b-")
        let names = ListRowName.names(in: elements)
        #expect(names[ElementID(rawValue: "a-row")] == "Teste Versailles A")
        #expect(names[ElementID(rawValue: "b-row")] == "Teste Versailles B")
    }

    @Test func withoutTextsAnyNamedDescendantCountsButNeverASecureField() {
        let row = [
            element("row", .row, parent: nil, at: (0, 0), size: (200, 40)),
            element("secret", .cell, parent: "row", value: "hunter2", subrole: "AXSecureTextField", at: (0, 0)),
            element("icon", .image, parent: "row", label: "Pasta", at: (0, 10)),
        ]
        #expect(ListRowName.names(in: row)[ElementID(rawValue: "row")] == "Pasta")
        #expect(ListRowName.names(in: Array(row.prefix(2)))[ElementID(rawValue: "row")] == nil)
    }

    @Test func aCycleInTheTreeStillEnds() {
        let looped = [
            element("a", .row, parent: "b", at: (0, 0)),
            element("b", .row, parent: "a", at: (0, 0)),
        ]
        #expect(ListRowName.names(in: looped).isEmpty)
    }
}
