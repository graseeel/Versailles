import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

/// A value two sides of a test change, one at a time.
final class Guarded<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withValue<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        try lock.withLock { try body(&value) }
    }
}

/// A page that puts another field in the place of the one it drew, as soon as that one is used. It is the reader and the
/// keyboard at once: keys go to whatever has the focus, as in the system.
final class FieldSwappingPage: AccessibilityReader, InputDriver, @unchecked Sendable {
    enum Moment { case never, onFocus, onFirstKeys }

    static let app = AppRef(bundleID: "com.example.front", name: "Aplicativo", pid: 60)

    struct Typed: Equatable {
        var primitive: InputPrimitive
        var field: String?
    }

    private struct State {
        var fields: [ScreenElement]
        var next: ScreenElement?
        var focus: ElementID?
        var selected: ElementID?
        var asksBeforeFocus: Int
        var keys: [Typed] = []
        var pinned = 0
        var aliases: [ElementID: ElementID] = [:]
    }

    private let state: Guarded<State>
    private let moment: Moment
    private let leavesOld: Bool

    /// - Parameters:
    ///   - leavesOld: the first field stays on the page, without the focus.
    ///   - gap: how many times the focus is asked for before the new field has it.
    init(_ field: ScreenElement, becomes next: ScreenElement?, _ moment: Moment, leavesOld: Bool = false, gap: Int = 0) {
        state = Guarded(State(fields: [field], next: next, asksBeforeFocus: gap))
        (self.moment, self.leavesOld) = (moment, leavesOld)
    }

    var keys: [Typed] { state.withValue { $0.keys } }
    func value(of id: String) -> String? { state.withValue { $0.fields.first { $0.id.rawValue == id }?.value } }

    private func swap(_ value: inout State) {
        guard let next = value.next else { return }
        if !leavesOld { value.fields.removeAll() }
        value.fields.append(next)
        value.focus = value.asksBeforeFocus == 0 ? next.id : nil
        value.selected = nil
        value.next = nil
    }

    private func focused(_ value: inout State) -> ScreenElement? {
        if value.focus == nil, value.next == nil, let last = value.fields.last {
            value.asksBeforeFocus -= 1
            if value.asksBeforeFocus <= 0 { value.focus = last.id }
            return nil
        }
        return value.fields.first { $0.id == value.focus }
    }

    private static func isSecure(_ element: ScreenElement) -> Bool { element.subrole == "AXSecureTextField" }

    // MARK: Reader

    func frontmostApplication() async throws -> AppRef? { Self.app }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        state.withValue { AccessibilitySnapshot(app: Self.app, elements: $0.fields, capturedAt: Date(), focusedElement: $0.focus) }
    }
    func element(at point: Point) async throws -> ScreenElement? { nil }
    func perform(_ actionName: String, on element: ElementID) async throws {}
    func setValue(_ value: String, on element: ElementID) async throws {}
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { AsyncStream { $0.finish() } }

    func focus(_ element: ElementID) async throws {
        state.withValue { value in
            value.focus = value.aliases[element] ?? element
            if moment == .onFocus { swap(&value) }
        }
    }

    func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        try state.withValue { value in
            guard var live = value.fields.first(where: { $0.id == value.aliases[approved.id] ?? approved.id }) else {
                throw ApprovedElementError.vanished(approved.id)
            }
            if let attribute = ElementIdentity.mismatch(approved: approved, live: live) {
                throw ApprovedElementError.changed(approved.id, attribute: attribute)
            }
            live.isFocused = live.id == value.focus
            live.id = approved.id
            return live
        }
    }

    func focusedElementNow(in app: AppRef) async throws -> ScreenElement? {
        state.withValue { value in
            var found = focused(&value)
            found?.id = ElementID(rawValue: "focused")
            return found
        }
    }

    func pinFocused(inWindowOf approved: ScreenElement) async throws -> ScreenElement? {
        state.withValue { value in
            guard var found = focused(&value), !Self.isSecure(found) else { return nil }
            value.pinned += 1
            let alias = ElementID(rawValue: "pin-\(value.pinned)")
            value.aliases[alias] = found.id
            (found.id, found.isFocused) = (alias, true)
            return found
        }
    }

    var readsWrittenFields: Bool { true }
    func readWrittenField(_ element: ScreenElement) async throws -> WrittenFieldReading {
        state.withValue { value in
            guard let live = value.fields.first(where: { $0.id == value.aliases[element.id] ?? element.id }) else {
                return .read(value: nil, isFocused: false)
            }
            return .read(value: live.value, isFocused: live.id == value.focus)
        }
    }

    // MARK: Keyboard

    var userActivity: AsyncStream<UserInputEvent> { AsyncStream { _ in } }

    func execute(_ primitive: InputPrimitive) async throws {
        state.withValue { value in
            if moment == .onFirstKeys { swap(&value) }
            value.keys.append(Typed(primitive: primitive, field: value.focus?.rawValue))
            guard let index = value.fields.firstIndex(where: { $0.id == value.focus }) else { return }
            switch primitive {
            case let .typeText(text):
                let kept = value.selected == value.focus ? "" : value.fields[index].value ?? ""
                value.fields[index].value = kept + text
                value.selected = nil
            case let .press(combo) where combo.key == "a" && combo.modifiers == [.command]:
                value.selected = value.focus
            default:
                break
            }
        }
    }
}

// No wait in here is a real one, so the limit only catches a hang. Beside the rest of the suite on a slow machine
// these tests have taken over a minute just waiting for their turn to run, and there is no wait left to remove.
@Suite("A field the page replaces when it is used", .timeLimit(.minutes(5)))
struct ReplacedFieldTests {
    static func field(
        _ id: String, _ label: String = "Pesquisar", rawRole: String = "AXTextField", role: ElementRole = .textField,
        subrole: String? = "AXSearchField", placeholder: String? = nil, value: String? = "",
        frame: Rect = Rect(x: 100, y: 100, width: 300, height: 30)
    ) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, subrole: subrole, label: label, value: value,
                      placeholder: placeholder, frame: frame, depth: 2, app: FieldSwappingPage.app)
    }

    static let old = field("old")
    /// Not the same element by any measure `ElementIdentity` has: another role, and wider.
    static let new = field("new", rawRole: "AXComboBox", role: .comboBox, frame: Rect(x: 90, y: 98, width: 420, height: 36))
    static let elsewhere = Rect(x: 100, y: 500, width: 300, height: 30)

    static func run(
        _ page: FieldSwappingPage, _ target: ScreenElement = old, text: String = "cachorro", mode: TypingMode = .fastTyping
    ) async -> (outcome: ActionOutcome, slept: Duration) {
        let clock = RecordingClock()
        let executor = ActionExecutor(input: page, applications: FakeApplicationController(runningApplications: [FieldSwappingPage.app]),
                                      accessibility: page, clock: clock, style: { ActionStyle(typingMode: mode, visibility: .foreground) })
        var step = ActionStep(id: UUID(), action: .typeText(text: text, into: .element(target.id)), origin: .fastPath)
        step.replacesFieldText = true
        return (await executor.executeStep(step, approvedTarget: target).outcome, clock.totalSlept)
    }

    @Test("the text is in the field that took the place: done", arguments: [
        FieldSwappingPage.Moment.onFocus, .onFirstKeys,
    ], [false, true])
    func replacedInPlace(_ moment: FieldSwappingPage.Moment, leavesOld: Bool) async {
        let page = FieldSwappingPage(Self.old, becomes: Self.new, moment, leavesOld: leavesOld)
        let run = await Self.run(page)
        #expect(run.outcome == .success)
        #expect(page.value(of: "new") == "cachorro")
        #expect(run.slept <= .milliseconds(150))
    }

    @Test("between the two fields neither has the focus: the new one is waited for")
    func gap() async {
        let page = FieldSwappingPage(Self.old, becomes: Self.new, .onFocus, gap: 3)
        #expect(await Self.run(page).outcome == .success)
        #expect(page.value(of: "new") == "cachorro")
    }

    @Test("a field somewhere else counts by its name, once the approved one is gone")
    func sameNameElsewhere() async {
        let moved = Self.field("new", frame: Self.elsewhere)
        var page = FieldSwappingPage(Self.old, becomes: moved, .onFocus)
        #expect(await Self.run(page).outcome == .success)
        #expect(page.value(of: "new") == "cachorro")
        // Still there: two fields of one name, and this is not the approved one.
        page = FieldSwappingPage(Self.old, becomes: moved, .onFocus, leavesOld: true)
        #expect(await Self.run(page).outcome != .success)
        #expect(page.keys.isEmpty)
    }

    @Test("what the new field already holds is typed over, like the old one's")
    func whatItHoldsIsReplaced() async {
        var (old, new) = (Self.old, Self.new)
        (old.value, new.value) = ("gato", "gato")
        for mode in [TypingMode.fastTyping, .paste] {
            for moment in [FieldSwappingPage.Moment.onFocus, .never] {
                let page = FieldSwappingPage(old, becomes: new, moment)
                #expect(await Self.run(page, old, mode: mode).outcome == .success)
                #expect(page.value(of: moment == .never ? "old" : "new") == "cachorro")
            }
        }
        // The old one empty, the new one not.
        let page = FieldSwappingPage(Self.old, becomes: new, .onFocus)
        #expect(await Self.run(page).outcome == .success)
        #expect(page.value(of: "new") == "cachorro")
    }

    /// The approved field looked empty, and was judged so: nobody was asked about the text the new one holds. A search on one
    /// line is typed over all the time.
    @Test("text the approved field did not show is not typed over", arguments: [TypingMode.fastTyping, .paste])
    func whatWasNotSeenIsKept(_ mode: TypingMode) async {
        for (role, rawRole) in [(ElementRole.textField, "AXTextField"), (.textArea, "AXTextArea")] {
            let old = Self.field("old", "Assunto", rawRole: rawRole, role: role, subrole: nil)
            var new = old
            (new.id, new.value) = (ElementID(rawValue: "new"), "Contrato de aluguel")
            let page = FieldSwappingPage(old, becomes: new, .onFocus)
            #expect(await Self.run(page, old, mode: mode).outcome != .success)
            #expect(page.keys.isEmpty && page.value(of: "new") == "Contrato de aluguel")
        }
    }

    /// The approved field held something else, or could not be read: what the new one holds is still a text nobody saw.
    @Test("nor is a text other than the one the approved field showed", arguments: [String?.none, "Oi"], [TypingMode.fastTyping, .paste])
    func anotherTextIsKept(_ before: String?, mode: TypingMode) async {
        let old = Self.field("old", "Assunto", subrole: nil, value: before)
        var new = old
        (new.id, new.value) = (ElementID(rawValue: "new"), "Contrato de aluguel")
        let page = FieldSwappingPage(old, becomes: new, .onFocus)
        #expect(await Self.run(page, old, mode: mode).outcome != .success)
        #expect(page.keys.isEmpty && page.value(of: "new") == "Contrato de aluguel")
    }

    /// The same text is the one that was seen, also when the screen reading had hidden a part of it.
    @Test("the text the approved field showed is typed over", arguments: ["Oi", "Falar com ana@example.com"])
    func theSameTextIsReplaced(_ text: String) async {
        let old = Self.field("old", "Assunto", subrole: nil, value: PrivacyRedactor().redactText(text).text)
        var new = old
        (new.id, new.value) = (ElementID(rawValue: "new"), text)
        let page = FieldSwappingPage(old, becomes: new, .onFocus)
        #expect(await Self.run(page, old).outcome == .success)
        #expect(page.value(of: "new") == "cachorro")
    }

    /// How much is paid, and to whom: only the field that was asked for by that name.
    @Test("a payment's field takes the place of no other one", arguments: [
        "Valor", "Valor do Pix", "Quantia", "Agência", "Favorecido", "Amount",
    ])
    func paymentFieldIsNoSuccessor(_ label: String) async {
        for old in [Self.field("old", "Comentário", subrole: nil), Self.old, Self.field("old", "Número da conta", subrole: nil)] {
            let page = FieldSwappingPage(old, becomes: Self.field("new", label, subrole: nil), .onFocus)
            #expect(await Self.run(page, old).outcome != .success)
            #expect(page.keys.isEmpty && page.value(of: "new") == "")
        }
        let same = Self.field("old", label, subrole: nil)
        var next = same
        next.id = ElementID(rawValue: "new")
        let page = FieldSwappingPage(same, becomes: next, .onFocus)
        #expect(await Self.run(page, same, text: "500").outcome == .success)
        #expect(page.value(of: "new") == "500")
    }

    static let refused: [ScreenElement] = [
        field("new", "Assunto", frame: elsewhere),
        field("new", subrole: "AXSecureTextField"),
        field("new", "Senha"),
        field("new", "CPF"),
        field("new", placeholder: "Número do cartão"),
        field("new", rawRole: "AXTextArea", role: .textArea, subrole: nil),
        field("new", rawRole: "AXButton", role: .button, subrole: nil),
    ]

    @Test("any other field, a secret, a card, a document: not one key", arguments: refused.indices)
    func neverTypedInto(_ index: Int) async {
        for leavesOld in [false, true] {
            let page = FieldSwappingPage(Self.old, becomes: Self.refused[index], .onFocus, leavesOld: leavesOld)
            #expect(await Self.run(page).outcome != .success)
            #expect(page.keys.isEmpty)
        }
    }

    @Test("the same fields are no proof that the text stayed", arguments: refused.indices)
    func neverProof(_ index: Int) async {
        var other = Self.refused[index]
        other.value = "cachorro"
        let page = FieldSwappingPage(Self.old, becomes: other, .onFirstKeys)
        #expect(await Self.run(page).outcome != .success)
    }

    @Test("a new field without the text: the step failed, as before")
    func newFieldWithoutTheText() async {
        let stubborn = FieldSwappingPage(Self.old, becomes: Self.new, .onFirstKeys, gap: 1)
        #expect(await Self.run(stubborn).outcome != .success)
        #expect(stubborn.value(of: "new") == "")
    }

    @Test("half of the smaller one, and never a much larger field")
    func covering() {
        let approved = Rect(x: 100, y: 100, width: 300, height: 30)
        #expect(ReplacedField.covers(approved, Rect(x: 90, y: 98, width: 420, height: 36)))
        #expect(ReplacedField.covers(approved, Rect(x: 100, y: 110, width: 300, height: 30)))
        #expect(!ReplacedField.covers(approved, Rect(x: 100, y: 120, width: 300, height: 30)))
        #expect(!ReplacedField.covers(approved, Rect(x: 0, y: 0, width: 1000, height: 700)))
        #expect(!ReplacedField.covers(approved, nil) && !ReplacedField.covers(approved, Rect(x: 100, y: 100, width: 0, height: 0)))
    }
}

/// The whole request, with the real executor: what is read again after the typing, and what the Return waits for.
@Suite("A request to type ends at the text read back", .timeLimit(.minutes(5)))
struct TypingEndsAtTheProofTests {
    static func run(_ text: String, on page: FieldSwappingPage, gate: any StepGate = FakeStepGate { _, _ in .allow }) async
        -> (readings: [Action], shown: [AgentState]) {
        let engine = TurnRouterEngine(
            decisionProvider: FakeDecisionProvider(answers: ["route": .choice(key: "agent_task", scores: ["agent_task": 0.9])]),
            generator: FakeGeneratorProvider(events: [.finished(GenerationUsage(model: "fake", total: .zero))]), plannerSpeculationEnabled: false)
        let screen = FieldTypingLoopTests.screen([ReplacedFieldTests.old], app: FieldSwappingPage.app)
        let observer = FakeObserver(reobserveHandler: { _, _ in
            FieldTypingLoopTests.screen([ReplacedFieldTests.field("new", value: "cachorro").focusedCopy], app: FieldSwappingPage.app, generation: 5)
        })
        await observer.answerControls(screen)
        await observer.setObservation(screen)
        let overlay = LoopFakeOverlay()
        let executor = ActionExecutor(
            input: page, applications: FakeApplicationController(runningApplications: [FieldSwappingPage.app]), accessibility: page,
            clock: RecordingClock(), style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) })
        let router = FakeTurnRouter(routeHandler: { try await engine.route(transcript: $0, context: $1) },
                                    continueHandler: { _, _ in makePlannedStream([.control(.done)]) },
                                    need: { engine.screenNeed($0, context: $1) }, settled: { engine.settles($0, on: $1, context: $2) },
                                    decidesAlone: { engine.needsNoModel($0, on: $1, context: $2) })
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router, gate: gate, executor: executor, observer: observer, voice: FakeVoiceIO(), overlay: overlay,
                journal: ActionJournal(), eventBus: EventBus()),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(20)))
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript(text))
        _ = await waitUntil { await coordinator.state == .idle }
        // Time for a reading behind the request, if there is one.
        try? await Task.sleep(for: .milliseconds(30))
        let result = (await observer.reobserveActions, await overlay.states.map(\.0))
        await coordinator.stop()
        return result
    }

    static let enter = InputPrimitive.press(try! KeyCombo(key: "return"))

    @Test("the text is in the field: nothing is read again, and no failure is said", arguments: [
        FieldSwappingPage.Moment.never, .onFocus, .onFirstKeys,
    ])
    func endsAtOnce(_ moment: FieldSwappingPage.Moment) async {
        let page = FieldSwappingPage(ReplacedFieldTests.old, becomes: ReplacedFieldTests.new, moment)
        let run = await Self.run("digita cachorro no campo de busca", on: page)
        #expect(page.value(of: moment == .never ? "old" : "new") == "cachorro")
        #expect(run.readings.isEmpty)
        #expect(!run.shown.contains(.error))
    }

    @Test("\"e pesquisa\": Return goes to the same field, with no reading in between", arguments: [
        FieldSwappingPage.Moment.never, .onFocus, .onFirstKeys,
    ])
    func returnRightAfter(_ moment: FieldSwappingPage.Moment) async {
        let page = FieldSwappingPage(ReplacedFieldTests.old, becomes: ReplacedFieldTests.new, moment)
        let run = await Self.run("digita cachorro no campo de busca e pesquisa", on: page)
        #expect(page.keys.last == .init(primitive: Self.enter, field: moment == .never ? "old" : "new"))
        // The only one is behind the request, for the page Return opens.
        #expect(run.readings == [Action(line: "press return")!])
        #expect(!run.shown.contains(.error))
    }

    @Test("a Return the gate does not let go is judged again on the screen as it is")
    func heldReturn() async {
        let asked = Guarded(0)
        let gate = FakeStepGate { step, _ in
            guard case .press = step.action else { return .allow }
            return asked.withValue { $0 += 1; return $0 } == 1 ? .block(reason: "não agora") : .allow
        }
        let page = FieldSwappingPage(ReplacedFieldTests.old, becomes: nil, .never)
        let run = await Self.run("digita cachorro no campo de busca e pesquisa", on: page, gate: gate)
        #expect(asked.withValue { $0 } == 2)
        #expect(run.readings.first == FieldTypingLoopTests.type("cachorro", "old"))
    }
}

private extension ScreenElement {
    var focusedCopy: ScreenElement {
        var copy = self
        copy.isFocused = true
        return copy
    }
}
