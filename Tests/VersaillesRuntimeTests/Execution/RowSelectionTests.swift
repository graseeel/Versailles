import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

// 21/12/2026: M14, a click on a Notes row that has no press selects it through accessibility before
// the real mouse is tried; M12, the confirmation names the row by its title, not by the first text in the tree.

private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 61)
private let rowID = ElementID(rawValue: "r1")
private let otherRowID = ElementID(rawValue: "r2")
private let listID = ElementID(rawValue: "l1")

private func text(_ id: String, _ value: String, parent: ElementID, x: Double, y: Double) -> ScreenElement {
    ScreenElement(
        id: ElementID(rawValue: id), role: .staticText, rawRole: "AXStaticText", value: value,
        frame: Rect(x: x, y: y, width: 120, height: 16), parent: parent, depth: 2, app: notes
    )
}

/// - Parameter texts: false leaves the rows bare. The fake reader's hit test answers the deepest element at a
///   point and takes only the approved one itself, where the Mac reader also takes anything inside it; without
///   the texts, the centre of a row hits the row.
private func notesList(texts: Bool = true) -> AccessibilitySnapshot {
    let snapshot = AccessibilitySnapshot(
        app: notes,
        windowTitle: "Notas",
        elements: [
            ScreenElement(
                id: listID, role: .list, rawRole: "AXTable", title: "Lista",
                frame: Rect(x: 495, y: 300, width: 250, height: 400), app: notes
            ),
            ScreenElement(
                id: rowID, role: .row, rawRole: "AXRow",
                frame: Rect(x: 495, y: 315, width: 250, height: 64), parent: listID, depth: 1, app: notes
            ),
            text("t1", "Nenhum texto adicional", parent: rowID, x: 550, y: 343),
            text("t2", "05:31", parent: rowID, x: 510, y: 343),
            text("t3", "Teste Versailles A", parent: rowID, x: 510, y: 324),
            ScreenElement(
                id: otherRowID, role: .row, rawRole: "AXRow",
                frame: Rect(x: 495, y: 379, width: 250, height: 64), isSelected: true, parent: listID, depth: 1, app: notes
            ),
            text("t4", "Teste Versailles B", parent: otherRowID, x: 510, y: 388),
        ],
        capturedAt: Date(timeIntervalSince1970: 1_000)
    )
    guard !texts else { return snapshot }
    var bare = snapshot
    bare.elements.removeAll { $0.role == .staticText }
    return bare
}

private func step(_ action: Action) -> ActionStep { ActionStep(id: UUID(), action: action, origin: .planner) }

@Suite("Notes rows: selection and name")
struct RowSelectionTests {
    private func executor(reader: any AccessibilityReader, input: FakeInputDriver, log: FakeLogSink) -> ActionExecutor {
        ActionExecutor(
            input: input,
            applications: FakeApplicationController(runningApplications: [notes]),
            accessibility: reader,
            pointerGuide: nil,
            clock: RecordingClock(),
            pointerClock: RecordingClock(),
            style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) },
            logSink: log
        )
    }

    private func clickLog(_ log: FakeLogSink) -> [String] {
        log.records().map(\.message).filter { $0.hasPrefix("click ") }
    }

    private var row: ScreenElement? { notesList().elements.first { $0.id == rowID } }

    @Test func aRowWithoutAPressIsSelectedThroughAccessibilityAndTheMouseStaysStill() async {
        let reader = FakeAccessibilityReader(snapshots: [notesList()], frontmost: notes)
        reader.allowSelection(of: [rowID])
        let input = FakeInputDriver()
        let log = FakeLogSink()

        let result = await executor(reader: reader, input: input, log: log).executeStep(
            step(.click(target: .element(rowID), button: .left, count: 1)), approvedTarget: row
        )

        #expect(result.outcome == .success)
        #expect(result.usedAccessibilityAction == "AXSelected")
        #expect(input.recordedPrimitives().isEmpty)
        #expect(reader.recordedActions() == [RecordedAccessibilityAction(kind: .select, element: rowID)])
        #expect(clickLog(log) == ["click path=ax reason=ax-select element=r1"])
        let live = try? await reader.pin(row!)
        #expect(live?.isSelected == true)
    }

    /// The app lets nothing be selected: the real click goes to the centre of the row's own frame.
    @Test func aRowThatCannotBeSelectedIsClickedAtTheCentreOfItsFrame() async {
        let reader = FakeAccessibilityReader(snapshots: [notesList(texts: false)], frontmost: notes)
        let input = FakeInputDriver()
        let log = FakeLogSink()

        let result = await executor(reader: reader, input: input, log: log).executeStep(
            step(.click(target: .element(rowID), button: .left, count: 1)), approvedTarget: row
        )

        #expect(result.outcome == .success)
        #expect(input.recordedPrimitives() == [.click(button: .left, at: Point(x: 620, y: 347), count: 1)])
        #expect(clickLog(log) == ["click path=mouse reason=no-ax-action element=r1"])
    }

    /// A double click on a row (open it) is not a selection: it stays a real double click.
    @Test func aDoubleClickOnARowIsNeverReplacedBySelection() async {
        let reader = FakeAccessibilityReader(snapshots: [notesList(texts: false)], frontmost: notes)
        reader.allowSelection(of: [rowID])
        let input = FakeInputDriver()
        let log = FakeLogSink()

        _ = await executor(reader: reader, input: input, log: log).executeStep(
            step(.click(target: .element(rowID), button: .left, count: 2)), approvedTarget: row
        )

        #expect(reader.recordedActions().isEmpty)
        #expect(input.recordedPrimitives() == [.click(button: .left, at: Point(x: 620, y: 347), count: 2)])
    }

    @Test func theConfirmationNamesTheRowByItsTitle() {
        let screen = notesList()
        #expect(ListItemName.named(row!, in: screen).label == "Teste Versailles A")
        let other = screen.elements.first { $0.id == otherRowID }!
        #expect(ListItemName.named(other, in: screen).label == "Teste Versailles B")
    }
}
