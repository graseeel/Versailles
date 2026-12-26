import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
@testable import VersaillesTestSupport

private typealias Node = LiveTreeAccessibilityReader.Node

private func key(_ line: String) -> Action { Action(line: "press \(line)")! }

/// A window with a list (e1) of two rows (e2 "Contrato", e3 "Recibo", with a cell in each), an editor (e4), a message box (e5) and a
/// password field (e6).
private func nodes(selected: Set<String> = []) -> [Node] {
    func node(_ name: String, _ role: ElementRole, _ rawRole: String, y: Double, parent: String? = nil, subrole: String? = nil, title: String? = nil, value: String? = nil) -> Node {
        Node(key: name, element: ScreenElement(
            id: ElementID(rawValue: "template"), role: role, rawRole: rawRole, subrole: subrole, title: title ?? name, value: value,
            frame: Rect(x: 100, y: y, width: 300, height: 24), isSelected: selected.contains(name), parent: parent.map { ElementID(rawValue: $0) }))
    }
    return [
        node("Lista", .list, "AXTable", y: 100),
        node("Contrato", .row, "AXRow", y: 130, parent: "e1"),
        node("Recibo", .row, "AXRow", y: 160, parent: "e1"),
        node("Editor", .textArea, "AXTextArea", y: 300, value: "Um verso\nOutro verso"),
        node("Mensagem", .textArea, "AXTextArea", y: 500, value: "Vou hoje"),
        node("Senha", .textField, "AXTextField", y: 600, subrole: "AXSecureTextField"),
        node("célula", .cell, "AXCell", y: 131, parent: "e2", title: "PDF"),
    ]
}

/// The coordinator over a live tree, with the real executor and the real gate, and a model that plans `answers`, one after the other.
private final class OpenWindow: Sendable {
    let reader: LiveTreeAccessibilityReader
    let input = FakeInputDriver()
    let journal = ActionJournal()
    let overlay: LoopFakeOverlay
    let coordinator: SessionCoordinator
    private let observer: FakeObserver
    private let first: ObservationUpdate

    init(in app: AppRef = LoopTestFixtures.sampleApp, focus: String, selected: Set<String> = [], textSelected: Range<Int>? = nil, isCut: Bool = false, answers: [[Action]],
         after: (@Sendable (Action, inout LiveTreeAccessibilityReader.State) -> Void)? = nil) {
        let reader = LiveTreeAccessibilityReader(app: app, nodes: nodes(selected: selected), focusedKey: focus)
        reader.withState { $0.selectedText = textSelected }
        self.reader = reader
        /// What a real reading says too: the texts came from the screen, and which element has the focus.
        @Sendable func screen(_ generation: UInt64) -> ObservationUpdate {
            var snapshot = reader.capture()
            snapshot.truncated = isCut
            let focused = snapshot.elements.first(where: \.isFocused)
            return ObservationUpdate(snapshot: snapshot, elementsInvalidated: generation > 1, generation: generation, metadata: ObservationMetadata(
                focusedApp: snapshot.app,
                focusedElement: focused.map { ObservedFocusedElement(id: $0.id, owner: $0.app, rawRole: $0.rawRole, subrole: $0.subrole) },
                secureElementIDs: Set(snapshot.elements.filter { $0.subrole == "AXSecureTextField" }.map(\.id)),
                focusedElementIsSecure: focused?.subrole == "AXSecureTextField", containsScreenReadText: true, screenTextSource: .screen))
        }
        let observer = FakeObserver(snapshot: reader.capture()) { action, index in
            if let after { reader.withState { after(action, &$0) } }
            return screen(UInt64(index + 2))
        }
        self.observer = observer
        first = screen(1)
        let left = LockedState(answers)
        @Sendable func next() -> AsyncThrowingStream<PlannedStep, Error> {
            let steps = left.withValue { $0.isEmpty ? [] : $0.removeFirst() }
            return makePlannedStream(steps.map { .action(LoopTestFixtures.step($0)) } + [.control(.done)])
        }
        overlay = LoopFakeOverlay(confirmationBehavior: .deny())
        coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: FakeTurnRouter(routeHandler: { _, _ in .planner(stream: next()) }, continueHandler: { _, _ in next() }),
                gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: ActionExecutor(input: input, applications: FakeApplicationController(), accessibility: reader),
                observer: observer, voice: FakeVoiceIO(), overlay: overlay, journal: journal, eventBus: EventBus()),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(50)))
    }

    /// The keys that reached the screen, and how many times the person was asked.
    func say(_ text: String, from origin: RequestOrigin = .shortcut) async -> (keys: [Action], questions: Int) {
        var said = LoopTestFixtures.transcript(text)
        said.origin = origin
        if origin == .wakePhrase { said.soundWhileSaid = true }
        await observer.setObservation(first)
        await coordinator.runTurn(transcript: said)
        let keys = input.recordedPrimitives().compactMap { if case let .press(combo) = $0 { Action.press(combo) } else { nil } }
        return (keys, await overlay.confirmationRequests.count)
    }
}

@Suite("A deleting key for the text the request selected, or for the item already selected")
struct DeletingOwnSelectionTests {
    private let lines = [key("shift+up"), key("shift+up"), key("shift+home")]

    // MARK: The text the request selected

    @Test("the text its own keys selected is deleted, with no question", arguments: [
        "Apaga a última estrofe.", "Não, espera, apaga isso.", "Delete the last stanza.", "No, wait, delete that.",
    ])
    func ownText(_ said: String) async {
        for selecting in [lines, [key("cmd+a")], [key("alt+shift+left")], [key("cmd+shift+up")]] {
            for field in ["Editor", "Mensagem"] {
                for told in [nil, 0..<4] as [Range<Int>?] {
                    let done = await OpenWindow(focus: field, textSelected: told, answers: [selecting + [key("delete")]]).say(said)
                    #expect(done.keys == selecting + [key("delete")] && done.questions == 0, "\(field) \(selecting.count) \(String(describing: told))")
                }
            }
        }
    }

    @Test func oneDeletionForEachSelection() async {
        let again = await OpenWindow(focus: "Editor", answers: [[key("cmd+a"), key("delete"), key("delete")], [key("delete")]]).say("apaga isso")
        #expect(again.keys == [key("cmd+a"), key("delete")])
        let selectedAnew = await OpenWindow(focus: "Editor", answers: [[key("shift+up"), key("delete"), key("shift+up"), key("delete")]]).say("apaga as duas últimas linhas")
        #expect(selectedAnew.keys == [key("shift+up"), key("delete"), key("shift+up"), key("delete")])
    }

    @Test("an item is never deleted as text", arguments: [
        "apaga a nota Contrato", "apaga esse e-mail", "deleta a conversa", "remove o arquivo", "apaga o Contrato", "delete the note", "delete this email", "delete Recibo",
    ])
    func itemsAreNoText(_ said: String) async {
        let done = await OpenWindow(focus: "Editor", answers: [[key("cmd+a"), key("delete")]]).say(said)
        #expect(done.keys == [key("cmd+a")] && done.questions == 0)
    }

    /// Nobody asked to delete: the gate would ask, so the key is held and the new text goes over what is selected, as before.
    @Test("words that only change the text ask nothing", arguments: ["Não, melhor amanhã cedo.", "No, tomorrow morning is better."])
    func otherWords(_ said: String) async {
        let desk = OpenWindow(focus: "Mensagem", answers: [[key("cmd+a"), key("delete")], [.typeText(text: "Vou amanhã cedo", into: nil)]])
        let done = await desk.say(said)
        #expect(done.keys == [key("cmd+a")] && done.questions == 0)
        #expect(desk.input.recordedPrimitives().contains { if case .typeText = $0 { true } else { false } })
    }

    @Test func nothingSelectedAnyMore() async {
        let empty = await OpenWindow(focus: "Editor", textSelected: 4..<4, answers: [[key("cmd+a"), key("delete")]]).say("apaga isso")
        #expect(empty.keys == [key("cmd+a")], "the application says that nothing is selected")
        let moved = await OpenWindow(focus: "Editor", answers: [[key("cmd+a"), key("down"), key("delete")]]).say("apaga isso")
        #expect(moved.keys == [key("cmd+a"), key("down")])
        let paused = await OpenWindow(focus: "Editor", answers: [[key("cmd+a"), .wait(milliseconds: 1), key("delete")]]).say("apaga isso")
        #expect(paused.keys == [key("cmd+a"), key("delete")], "a pause takes nothing out of the selection")
    }

    @Test func anotherFieldWithTheFocus() async {
        let done = await OpenWindow(focus: "Editor", answers: [[key("cmd+a"), key("delete")]], after: { _, state in state.focusedKey = "Mensagem" }).say("apaga isso")
        #expect(done.keys == [key("cmd+a")])
    }

    @Test func onlyAnOrdinaryTextAndAnOrdinaryKey() async {
        let secret = await OpenWindow(focus: "Senha", answers: [[key("cmd+a"), key("delete")]]).say("apaga isso")
        #expect(!secret.keys.contains(key("delete")) && secret.questions == 0)
        let list = await OpenWindow(focus: "Lista", selected: ["Contrato", "Recibo"], answers: [[key("cmd+a"), key("delete")]]).say("apaga isso")
        #expect(list.keys == [key("cmd+a")])
        let line = await OpenWindow(focus: "Editor", answers: [[key("shift+up"), key("cmd+delete")]]).say("apaga isso")
        #expect(line.keys == [key("shift+up")] && line.questions == 0, "it may take more than what is selected")
    }

    /// By its own name, or by what the reader knows of it.
    @Test func neverASecretNorAPayment() {
        func takesText(_ title: String, isSecure: Bool = false) -> Bool {
            let app = LoopTestFixtures.sampleApp, id = ElementID(rawValue: "e1")
            let field = ScreenElement(id: id, role: .textField, rawRole: "AXTextField", title: title, frame: Rect(x: 0, y: 0, width: 300, height: 24), isFocused: true, app: app)
            return DeletingKeyGuard.textField(on: ObservationUpdate(
                snapshot: AccessibilitySnapshot(app: app, elements: [field], capturedAt: Date(timeIntervalSince1970: 1_000), focusedElement: id), generation: 1,
                metadata: ObservationMetadata(focusedApp: app, secureElementIDs: isSecure ? [id] : []))) != nil
        }
        #expect(takesText("Assunto") && !takesText("Assunto", isSecure: true))
        for title in ["Número do cartão", "Código de segurança", "Valor", "CPF", "Card number", "Amount"] { #expect(!takesText(title), "\(title)") }
    }

    /// The key goes where the focus is, and that is where what it deletes has to be.
    @Test func onlyWhereTheFocusIs() throws {
        let delete = try KeyCombo(key: "delete")
        func lands(focus: String, field: Int? = nil) -> Bool {
            let snapshot = LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: nodes(selected: ["Contrato"]), focusedKey: focus).capture()
            return DeletingKeyGuard.landing(of: delete, asked: "apaga isso", selectedIn: field.map { snapshot.elements[$0] }, isFirst: true,
                                            on: ObservationUpdate(snapshot: snapshot, generation: 1)) != nil
        }
        #expect(lands(focus: "Editor", field: 3) && !lands(focus: "Mensagem", field: 3) && !lands(focus: "Lista", field: 3))
        #expect(lands(focus: "Lista") && !lands(focus: "Editor"))
    }

    /// GNOME gives the focus to a line, not to its list, and the arrows with Ctrl leave it on another one than the selected.
    @Test("the line with the focus stands for its list", arguments: ["Contrato", "Recibo", "célula"])
    func aLineWithTheFocus(_ focus: String) throws {
        func lands(selected: Set<String>, isCut: Bool = false) throws -> DeletingKeyGuard.Landing? {
            var snapshot = LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: nodes(selected: selected), focusedKey: focus).capture()
            snapshot.truncated = isCut
            return DeletingKeyGuard.landing(of: try KeyCombo(key: "forward-delete"), asked: "apaga esse arquivo", selectedIn: nil, isFirst: true,
                                            on: ObservationUpdate(snapshot: snapshot, generation: 1), of: .linux)
        }
        let landing = try #require(try lands(selected: ["Contrato"]))
        #expect(landing.item.title == "Contrato" && landing.holder.title == (focus == "célula" ? "PDF" : focus))
        // The same for an item that the request chose itself.
        func chosen(_ index: Int, focus: String) -> DeletingKeyGuard.Landing? {
            let snapshot = LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: nodes(selected: ["Contrato"]), focusedKey: focus).capture()
            return DeletingKeyGuard.landing(for: snapshot.elements[index], in: snapshot, on: .linux)
        }
        #expect(chosen(1, focus: focus)?.item.title == "Contrato")
        #expect(chosen(1, focus: "Editor") == nil, "the focus is out of the list")
        #expect(focus == "Recibo" || chosen(2, focus: focus) == nil, "it is not the one selected")
        #expect(try lands(selected: []) == nil)
        #expect(try lands(selected: ["Contrato", "Recibo"]) == nil)
        #expect(try lands(selected: ["Contrato"], isCut: true) == nil)
    }

    @Test func theItemChosenStillDecides() async {
        let click = Action.performElementAction(ElementID(rawValue: "e2"), name: "AXPress")
        let done = await OpenWindow(focus: "Editor", answers: [[click, key("cmd+a"), key("delete")]]).say("apaga isso")
        #expect(done.keys == [key("cmd+a")])
    }

    /// The model clicked in the text first: that makes it no item to delete.
    @Test("an item is no text in the field it clicked either", arguments: [
        ("apaga a nota Contrato", false), ("apaga esse e-mail", false), ("apaga o Contrato", false), ("delete the note", false), ("delete Recibo", false),
        ("apaga isso", true), ("apaga a mensagem", true), ("limpa o campo", true), ("delete the message", true),
    ])
    func clickedText(_ said: String, _ goes: Bool) async {
        let click = Action.performElementAction(ElementID(rawValue: "e4"), name: "AXPress")
        let done = await OpenWindow(focus: "Editor", answers: [[click, key("cmd+a"), key("delete")]]).say(said)
        #expect(done.keys == (goes ? [key("cmd+a"), key("delete")] : [key("cmd+a")]) && done.questions == 0, "\(done)")
    }

    /// The rule of the gate for whoever speaks over sound stays: it asks.
    @Test func whoSpokeIsNotKnown() async {
        let done = await OpenWindow(focus: "Editor", answers: [[key("cmd+a"), key("delete")]]).say("apaga isso", from: .wakePhrase)
        #expect(done.keys == [key("cmd+a")] && done.questions == 1, "\(done)")
    }

    // MARK: The item that was selected when the request came

    @Test("the only item selected goes, with no question", arguments: ["Put it in the trash.", "joga isso no lixo", "apaga esse arquivo", "delete this one", "apaga o Contrato"])
    func selectedItem(_ said: String) async {
        let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: LoopTestFixtures.sampleApp.pid)
        for deleting in ["cmd+delete", "delete"] {
            let done = await OpenWindow(in: finder, focus: "Lista", selected: ["Contrato", "célula"], answers: [[key(deleting), key(deleting)]]).say(said)
            #expect(done.keys == [key(deleting)] && done.questions == 0, "\(deleting)")
            let asked = await OpenWindow(focus: "Lista", selected: ["Contrato", "célula"], answers: [[key(deleting)]]).say(said)
            #expect(asked.keys.isEmpty && asked.questions == 1, "nobody knows whether this one has a Trash: \(deleting)")
        }
    }

    @Test("other words, none or several selected", arguments: [
        ("apaga o arquivo", ["Contrato"]), ("apaga o Recibo", ["Contrato"]), ("apaga esses arquivos", ["Contrato"]), ("apaga a última linha", ["Contrato"]),
        ("abre o recibo", ["Contrato"]), ("apaga isso", []), ("apaga isso", ["Contrato", "Recibo"]), ("put it in the trash", ["Contrato", "Recibo"]),
    ] as [(String, Set<String>)])
    func otherItems(_ said: String, _ selected: Set<String>) async {
        let done = await OpenWindow(focus: "Lista", selected: selected, answers: [[key("cmd+delete")]]).say(said)
        #expect(done.keys.isEmpty && done.questions == 0)
    }

    @Test func onlyWhatWasSelectedBefore() async {
        let moved = await OpenWindow(focus: "Lista", selected: ["Contrato"], answers: [[key("down"), key("cmd+delete")]]).say("apaga isso")
        #expect(moved.keys == [key("down")], "the request itself may have changed what is selected")
        let elsewhere = await OpenWindow(focus: "Editor", selected: ["Contrato"], answers: [[key("cmd+delete")]]).say("apaga esse arquivo")
        #expect(elsewhere.keys.isEmpty)
        let cut = await OpenWindow(focus: "Lista", selected: ["Contrato"], isCut: true, answers: [[key("cmd+delete")]]).say("apaga isso")
        #expect(cut.keys.isEmpty, "another one may be selected in what was not read")
    }

    @Test func selectionThatChangedSinceTheScreenWasRead() async {
        let reader = LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: nodes(selected: ["Contrato"]), focusedKey: "Lista")
        let row = reader.capture().elements[1], text = reader.capture().elements[3]
        let executor = ActionExecutor(input: FakeInputDriver(), applications: FakeApplicationController(), accessibility: reader)
        #expect(await executor.isSelected(row) == true)
        #expect(await executor.isSelected(text) == nil, "the application does not say")
        reader.withState { state in
            for index in state.nodes.indices { state.nodes[index].element.isSelected = state.nodes[index].key == "Recibo" }
            state.selectedText = 0..<3
        }
        #expect(await executor.isSelected(row) == false)
        #expect(await executor.isSelected(text) == true)
        reader.withState { state in
            state.nodes.removeAll { $0.key == "Contrato" }
            state.selectedText = 3..<3
        }
        #expect(await executor.isSelected(row) == false, "gone")
        #expect(await executor.isSelected(text) == false)
    }

    @Test func whatTheModelIsToldIsNotLonger() {
        #expect(DeletingKeyGuard.reason.count <= 265)
        #expect(DeletingKeyGuard.reason.contains("text its own keys selected"))
    }
}
