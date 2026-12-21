import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

private typealias Node = LiveTreeAccessibilityReader.Node

/// A Notes-like window, in reading order: e1 the note list, e2 and e3 two note rows inside it, e4 the editor of
/// the note shown, e5 the search field, e6 and e7 the titles inside the rows. As in Notes, a row has no name of
/// its own: its note's title is a text inside it.
private func notesNodes(selectedRow: String? = nil) -> [Node] {
    func node(
        _ key: String, _ role: ElementRole, _ rawRole: String, parent: String?, y: Double,
        title: String? = nil, value: String? = nil
    ) -> Node {
        Node(key: key, element: ScreenElement(
            id: ElementID(rawValue: "template"),
            role: role,
            rawRole: rawRole,
            title: title,
            value: value,
            frame: Rect(x: 100, y: y, width: 200, height: 24),
            isSelected: key == selectedRow,
            actions: role == .row || role == .staticText ? [] : ["AXPress"],
            parent: parent.map { ElementID(rawValue: $0) }
        ))
    }
    return [
        node("Lista", .list, "AXTable", parent: nil, y: 100, title: "Lista"),
        node("Teste Versailles", .row, "AXRow", parent: "e1", y: 130),
        node("Tarefas para mim", .row, "AXRow", parent: "e1", y: 160),
        node("Editor", .textArea, "AXTextArea", parent: nil, y: 300, title: "Editor"),
        node("Busca", .textField, "AXTextField", parent: nil, y: 40, title: "Busca"),
        node("título 1", .staticText, "AXStaticText", parent: "e2", y: 131, value: "Teste Versailles"),
        node("título 2", .staticText, "AXStaticText", parent: "e3", y: 161, value: "Tarefas para mim"),
    ]
}

/// What the gate was shown, step by step.
private final class GateLog: @unchecked Sendable {
    private let lock = NSLock()
    private var contexts: [StepGateContext] = []
    func record(_ context: StepGateContext) {
        lock.lock()
        defer { lock.unlock() }
        contexts.append(context)
    }
    var all: [StepGateContext] {
        lock.lock()
        defer { lock.unlock() }
        return contexts
    }
}

private let testRow = ElementID(rawValue: "e2")
private let deleteKey = try! KeyCombo(key: "delete")
private let commandDelete = try! KeyCombo(key: "delete", modifiers: [.command])

/// Coordinator, the real `ActionExecutor` and a live tree; every step is allowed by the gate.
private struct Harness {
    let reader: LiveTreeAccessibilityReader
    let input = FakeInputDriver()
    let journal = ActionJournal()
    let coordinator: SessionCoordinator

    init(reader: LiveTreeAccessibilityReader, steps: [ActionStep], gateLog: GateLog = GateLog()) {
        self.reader = reader
        let observer = FakeObserver(snapshot: reader.capture()) { _, index in
            ObservationUpdate(snapshot: reader.capture(), elementsInvalidated: true, generation: UInt64(index + 2))
        }
        let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
        coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: FakeTurnRouter { _, _ in .local(steps: steps, spokenReply: nil) },
                gate: FakeStepGate { _, context in
                    gateLog.record(context)
                    return .allow
                },
                executor: ActionExecutor(input: input, applications: FakeApplicationController(), accessibility: reader),
                observer: observer,
                voice: FakeVoiceIO(),
                overlay: LoopFakeOverlay(),
                journal: journal,
                eventBus: EventBus(),
                userActivity: activity
            ),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(50))
        )
    }

    func run() async {
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript("apaga a nota Teste Versailles"))
    }

    func sentKeys() async -> [KeyCombo] {
        input.recordedPrimitives().compactMap {
            if case let .press(combo) = $0 { return combo }
            return nil
        }
    }
}

/// Pressing the row selects it; `focus` is where the application leaves the focus.
private func selectingRow(_ reader: LiveTreeAccessibilityReader, focus: String) {
    reader.withState { state in
        state.onPerform = { state in
            for index in state.nodes.indices {
                state.nodes[index].element.isSelected = state.nodes[index].key == "Teste Versailles"
            }
            state.focusedKey = focus
        }
    }
}

@Suite("Deleting keys land only on the request's own item (G4)")
struct DeletingKeyGuardTests {
    /// Field test 6.1e: the row of the note was pressed, but the focus stayed in the editor of another note. The
    /// Delete would have removed a letter there; nothing may reach the screen.
    @Test(arguments: [deleteKey, commandDelete])
    func keyIsHeldWhenTheFocusIsInAnotherEditor(_ combo: KeyCombo) async {
        let reader = LiveTreeAccessibilityReader(
            app: LoopTestFixtures.sampleApp,
            nodes: notesNodes(selectedRow: "Tarefas para mim"),
            focusedKey: "Editor"
        )
        selectingRow(reader, focus: "Editor")
        let harness = Harness(reader: reader, steps: [
            LoopTestFixtures.step(.performElementAction(testRow, name: "AXPress")),
            LoopTestFixtures.step(.press(combo)),
        ])

        await harness.run()

        #expect(await harness.sentKeys().isEmpty)
        let outcomes = await harness.journal.entries().map(\.outcome)
        #expect(outcomes == [.success, .failed(reason: DeletingKeyGuard.reason)])
    }

    /// The row is selected and its list holds the focus: the key goes, and only once.
    @Test(arguments: [deleteKey, commandDelete])
    func keyGoesWhenTheItemIsSelectedInTheFocusedList(_ combo: KeyCombo) async {
        let reader = LiveTreeAccessibilityReader(
            app: LoopTestFixtures.sampleApp,
            nodes: notesNodes(selectedRow: "Tarefas para mim"),
            focusedKey: "Editor"
        )
        selectingRow(reader, focus: "Lista")
        let harness = Harness(reader: reader, steps: [
            LoopTestFixtures.step(.performElementAction(testRow, name: "AXPress")),
            LoopTestFixtures.step(.press(combo)),
        ])

        await harness.run()

        #expect(await harness.sentKeys() == [combo])
        #expect(await harness.journal.entries().map(\.outcome) == [.success, .success])
    }

    /// The gate, and so the confirmation, sees the note the key deletes, named by its title, not the list that
    /// takes the key: "Apagar a nota “Teste Versailles”?".
    @Test func gateSeesTheNamedItemTheKeyDeletes() async {
        let reader = LiveTreeAccessibilityReader(
            app: LoopTestFixtures.sampleApp,
            nodes: notesNodes(selectedRow: "Tarefas para mim"),
            focusedKey: "Editor"
        )
        selectingRow(reader, focus: "Lista")
        let gateLog = GateLog()
        let harness = Harness(reader: reader, steps: [
            LoopTestFixtures.step(.performElementAction(testRow, name: "AXPress")),
            LoopTestFixtures.step(.press(deleteKey)),
        ], gateLog: gateLog)

        await harness.run()

        let seen = gateLog.all.map(\.resolvedElement)
        #expect(seen.count == 2)
        #expect(seen.allSatisfy { $0?.role == .row && $0?.label == "Teste Versailles" })
        #expect(await harness.sentKeys() == [deleteKey])
    }

    /// A model's Delete with nothing chosen before it in the request: the focus it would hit is anyone's.
    @Test func plannerKeyWithNothingChosenIsHeld() async {
        let reader = LiveTreeAccessibilityReader(
            app: LoopTestFixtures.sampleApp,
            nodes: notesNodes(selectedRow: "Tarefas para mim"),
            focusedKey: "Editor"
        )
        let harness = Harness(reader: reader, steps: [LoopTestFixtures.step(.press(deleteKey))])

        await harness.run()

        #expect(await harness.sentKeys().isEmpty)
        #expect(await harness.journal.entries().map(\.outcome) == [.failed(reason: DeletingKeyGuard.reason)])
    }

    /// "aperta delete" said by the person goes to the field they left focused, as before.
    @Test(arguments: [ActionOrigin.fastPath, .user])
    func keyThePersonNamedGoesToTheirFocus(_ origin: ActionOrigin) async {
        let reader = LiveTreeAccessibilityReader(
            app: LoopTestFixtures.sampleApp,
            nodes: notesNodes(selectedRow: "Tarefas para mim"),
            focusedKey: "Busca"
        )
        let harness = Harness(reader: reader, steps: [LoopTestFixtures.step(.press(deleteKey), origin: origin)])

        await harness.run()

        #expect(await harness.sentKeys() == [deleteKey])
    }

    /// The field the request typed into keeps the focus: the Delete corrects it.
    @Test func keyGoesToTheFieldTheRequestTypedInto() async {
        let reader = LiveTreeAccessibilityReader(
            app: LoopTestFixtures.sampleApp,
            nodes: notesNodes(),
            focusedKey: "Busca"
        )
        let harness = Harness(reader: reader, steps: [
            LoopTestFixtures.step(.setValue(ElementID(rawValue: "e5"), value: "Teste")),
            LoopTestFixtures.step(.press(deleteKey)),
        ])

        await harness.run()

        #expect(await harness.sentKeys() == [deleteKey])
    }
}

@Suite("Where a deleting key would land")
struct DeletingKeyHolderTests {
    private func snapshot(selectedRow: String?, focused: String?) -> AccessibilitySnapshot {
        let reader = LiveTreeAccessibilityReader(
            app: LoopTestFixtures.sampleApp,
            nodes: notesNodes(selectedRow: selectedRow),
            focusedKey: focused
        )
        return reader.capture()
    }

    private func row(in snapshot: AccessibilitySnapshot) -> ScreenElement {
        snapshot.elements[1]
    }

    @Test func selectedItemInTheFocusedListTakesTheKeyThroughTheList() {
        let screen = snapshot(selectedRow: "Teste Versailles", focused: "Lista")
        #expect(DeletingKeyGuard.landing(for: row(in: screen), in: screen)?.holder.title == "Lista")
    }

    @Test func selectedItemWithTheFocusElsewhereTakesNothing() {
        let screen = snapshot(selectedRow: "Teste Versailles", focused: "Editor")
        #expect(DeletingKeyGuard.landing(for: row(in: screen), in: screen) == nil)
    }

    @Test func unselectedItemInTheFocusedListTakesNothing() {
        let screen = snapshot(selectedRow: "Tarefas para mim", focused: "Lista")
        #expect(DeletingKeyGuard.landing(for: row(in: screen), in: screen) == nil)
    }

    @Test func nothingFocusedTakesNothing() {
        let screen = snapshot(selectedRow: "Teste Versailles", focused: nil)
        #expect(DeletingKeyGuard.landing(for: row(in: screen), in: screen) == nil)
    }

    @Test func anItemThatLeftTheScreenTakesNothing() {
        let before = snapshot(selectedRow: "Teste Versailles", focused: "Lista")
        let reader = LiveTreeAccessibilityReader(
            app: LoopTestFixtures.sampleApp,
            nodes: notesNodes().filter { $0.key != "Teste Versailles" },
            focusedKey: "Lista"
        )
        #expect(DeletingKeyGuard.landing(for: row(in: before), in: reader.capture()) == nil)
    }

    @Test func aNamelessRowIsNamedByItsFirstText() {
        let screen = snapshot(selectedRow: nil, focused: nil)
        #expect(ListItemName.named(row(in: screen), in: screen).label == "Teste Versailles")
        // Anything that is not a row or a cell keeps what it has.
        let list = screen.elements[0]
        #expect(ListItemName.named(list, in: screen) == list)
    }

    @Test func onlyDeletingKeysAreGuarded() {
        #expect(DeletingKeyGuard.deletes(try! KeyCombo(key: "delete")))
        #expect(DeletingKeyGuard.deletes(try! KeyCombo(key: "forward-delete")))
        #expect(DeletingKeyGuard.deletes(try! KeyCombo(key: "delete", modifiers: [.option])))
        #expect(!DeletingKeyGuard.deletes(try! KeyCombo(key: "return")))
        #expect(!(try! KeyCombo(key: "delete", modifiers: [.command])).targetsFrontApplication)
        #expect((try! KeyCombo(key: "w", modifiers: [.command])).targetsFrontApplication)
    }
}
