import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

private let own = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 9_001)

/// A window with text fields that do with keys what fields do: what is typed takes the place of what is selected, Return and Delete
/// act on the text, and the system corrects what is typed as it comes. The real executor reads it and types in it.
final class EditorOnScreen: AccessibilityReader, InputDriver, TextInserter, @unchecked Sendable {
    /// What a system set up to do so changes in what is typed, and in nothing else.
    struct Corrections: Sendable {
        /// The first word of a line or of a sentence, once it ends. One letter alone stays as it is.
        var capitals = true
        /// Curly quotes, one dash for two, one sign for three dots, a full stop for two spaces.
        var signs = true
        /// Words that become others, once they end.
        var words: [String: String] = [:]
        static let mac = Corrections(), none = Corrections(capitals: false, signs: false)
    }

    struct Field: Sendable {
        var key: String
        var role = ElementRole.textArea, rawRole = "AXTextArea"
        var label: String?
        var frame = Rect(x: 200, y: 100, width: 700, height: 600)
        var text = ""
        /// In UTF-16 units.
        var selected = 0..<0
        /// A field of one line that Return, or a value set by the system, applies to the text.
        var applies = false
    }

    /// What is around the text: the window, the page in it, the name over it and the row that is open in a list beside it.
    struct Scene: Sendable {
        var title = "Sem título", window: UInt64?, page: UInt64?
        var header: String?, row: String?
        /// Over the text, below the header.
        var messages: [String] = []
    }

    private struct State {
        var fields: [Field], focused: String?
        var scene = Scene(), answersFocus = true
        var front: AppRef?
        var applied: [String: String] = [:]
        var undone: [(key: String, text: String, selected: Range<Int>)] = []
        var isTyping = false
        var ids: [ElementID: (key: String, was: ScreenElement)] = [:]
        var pins = 0, generation: UInt64 = 0, sent: [String] = [], messages: [String] = []
        var blocks = 0, meanwhile: (block: Int, act: @Sendable () async -> Void)?, stopping: Task<Void, Never>?
    }

    let app: AppRef, corrections: Corrections
    /// Says what is selected, and selects what it is asked to.
    let tellsSelection: Bool
    /// Takes a whole text at once. A page in a browser does not.
    let takesInsertion: Bool
    /// Return alone sends what is in the box, and with Shift it breaks the line, as in a chat.
    let returnSends: Bool
    private let lock = NSLock()
    private var state: State

    init(
        _ text: String = "", others: [Field] = [], label: String? = nil, height: Double = 600, corrections: Corrections = .mac, tellsSelection: Bool = true,
        takesInsertion: Bool = true, returnSends: Bool = false, app: AppRef = AppRef(bundleID: "com.example.editor", name: "Editor", pid: 720)
    ) {
        let end = text.utf16.count
        let body = Field(key: "body", label: label, frame: Rect(x: 200, y: 100, width: 700, height: height), text: text, selected: end..<end)
        (self.app, self.corrections, self.tellsSelection, self.takesInsertion, self.returnSends) = (app, corrections, tellsSelection, takesInsertion, returnSends)
        state = State(fields: others + [body], focused: "body")
    }

    private func with<Value>(_ body: (inout State) throws -> Value) rethrows -> Value { try lock.withLock { try body(&state) } }

    // MARK: - What the person sees and does

    var text: String { text(in: "body") }
    func text(in key: String) -> String { with { $0.fields.first { $0.key == key }?.text ?? "" } }
    var focused: String? { with { $0.focused } }
    /// What is before the cursor in the text.
    var beforeTheCursor: String { with { state in state.fields.first { $0.key == "body" }.map { String(decoding: Array($0.text.utf16)[..<$0.selected.upperBound], as: UTF16.self) } ?? "" } }
    /// What a bar was told to apply to the text, by the name of its field.
    var applied: [String: String] { with { $0.applied } }
    /// Keys and clicks that went out, in few words.
    var sent: [String] { with { $0.sent } }
    /// What the box sent to the other person.
    var messages: [String] { with { $0.messages } }
    var selectedText: String { with { state in state.fields.first { $0.key == state.focused }.map { String(decoding: Array($0.text.utf16)[$0.selected], as: UTF16.self) } ?? "" } }

    /// The person changes the text with their own hands, and leaves the cursor at the end.
    func change(_ change: (String) -> String) {
        with { state in
            guard let at = state.fields.firstIndex(where: { $0.key == "body" }) else { return }
            state.fields[at].text = change(state.fields[at].text)
            let end = state.fields[at].text.utf16.count
            state.fields[at].selected = end..<end
        }
    }
    func select(_ words: String) {
        with { state in
            guard let at = state.fields.firstIndex(where: { $0.key == "body" }), let found = state.fields[at].text.range(of: words) else { return }
            let text = state.fields[at].text
            state.fields[at].selected = found.lowerBound.utf16Offset(in: text)..<found.upperBound.utf16Offset(in: text)
        }
    }
    /// The person clicks right after `words`.
    func click(after words: String) {
        with { state in
            guard let at = state.fields.firstIndex(where: { $0.key == "body" }), let found = state.fields[at].text.range(of: words) else { return }
            let place = found.upperBound.utf16Offset(in: state.fields[at].text)
            state.fields[at].selected = place..<place
        }
    }
    /// The cursor goes to the start of the text, as in a document that was just opened.
    func goToTheTop() { with { state in if let at = state.fields.firstIndex(where: { $0.key == "body" }) { state.fields[at].selected = 0..<0 } } }
    func focus(on key: String?) { with { $0.focused = key } }
    /// The person opens another note, another conversation or another tab, with the cursor at the end of what is there.
    func open(_ text: String, _ scene: Scene? = nil) {
        change { _ in text }
        with { state in if let scene { state.scene = scene } }
    }
    /// The application is too busy to say where the focus is.
    func stopsAnsweringTheFocus() { with { $0.answersFocus = false } }
    /// Another application comes to the front by itself.
    func leave(to app: AppRef) { with { $0.front = app } }
    /// What happens as soon as this many blocks of text were typed, before the next key.
    func after(block: Int, _ act: @escaping @Sendable () async -> Void) { with { $0.meanwhile = ($0.blocks + block, act) } }
    /// The "stop" that was said while a text was typed.
    var stopping: Task<Void, Never>? {
        get { with { $0.stopping } }
        set { with { $0.stopping = newValue } }
    }
    /// The person clicks, moves the mouse or types.
    func act(_ event: UserInputEvent) { driver.simulateUserActivity(event) }
    /// Command-Z, as many times as it takes to be where it was before the last thing done.
    func undo() { with { Self.undo(&$0) } }

    // MARK: - Keys

    private let driver = FakeInputDriver()
    var userActivity: AsyncStream<UserInputEvent> { driver.userActivity }

    /// Text goes out in blocks, as the real driver posts it, and a cancelled task stops between two of them.
    func execute(_ primitive: InputPrimitive) async throws {
        if case let .typeText(text) = primitive {
            let characters = Array(text)
            for start in stride(from: 0, to: characters.count, by: 20) {
                try Task.checkCancellation()
                let act: (@Sendable () async -> Void)? = with { state in
                    for character in characters[start..<min(start + 20, characters.count)] { type(character, &state) }
                    state.blocks += 1
                    guard let meanwhile = state.meanwhile, meanwhile.block == state.blocks else { return nil }
                    return meanwhile.act
                }
                await act?()
            }
            return
        }
        with { state in
            switch primitive {
            case let .press(combo):
                state.sent.append(((try? Action.press(combo).line) ?? "press ?").replacingOccurrences(of: "press ", with: ""))
                press(combo, &state)
            case let .click(_, point, _):
                state.sent.append("click")
                if let field = state.fields.last(where: { $0.frame.contains(point) }) { state.focused = field.key }
            default: break
            }
        }
    }

    private static func undo(_ state: inout State) {
        guard let last = state.undone.popLast(), let at = state.fields.firstIndex(where: { $0.key == last.key }) else { return }
        (state.fields[at].text, state.fields[at].selected, state.isTyping) = (last.text, last.selected, false)
    }

    /// `asOne`: typing goes on with what was typed before it, and is undone with it.
    private func replace(_ range: Range<Int>, with new: String, asOne: Bool, _ at: Int, _ state: inout State) {
        let field = state.fields[at]
        if !asOne || !state.isTyping || state.undone.last?.key != field.key || !range.isEmpty && range == field.selected { state.undone.append((field.key, field.text, field.selected)) }
        state.isTyping = asOne
        var units = Array(field.text.utf16)
        units.replaceSubrange(range, with: Array(new.utf16))
        let end = range.lowerBound + new.utf16.count
        state.fields[at].text = String(decoding: units, as: UTF16.self)
        state.fields[at].selected = end..<end
    }

    private func type(_ character: Character, _ state: inout State) {
        guard let at = state.fields.firstIndex(where: { $0.key == state.focused }) else { return }
        if state.fields[at].applies { return replace(state.fields[at].selected, with: String(character), asOne: true, at, &state) }
        if !character.isLetter, !character.isNumber { correctLastWord(at, &state) }
        let field = state.fields[at], before = String(decoding: Array(field.text.utf16)[..<field.selected.lowerBound], as: UTF16.self)
        var new = String(character), taken = 0
        if corrections.signs {
            let opens = before.last.map { $0.isWhitespace || "([{—-".contains($0) } ?? true
            switch character {
            case "\"": new = opens ? "\u{201C}" : "\u{201D}"
            case "'": new = opens ? "\u{2018}" : "\u{2019}"
            case "-" where before.hasSuffix("-"): (new, taken) = ("\u{2014}", 1)
            case "." where before.hasSuffix(".."): (new, taken) = ("\u{2026}", 2)
            case " " where before.hasSuffix(" ") && before.dropLast().last.map { $0.isLetter || $0.isNumber } == true: (new, taken) = (". ", 1)
            default: break
            }
        }
        replace((field.selected.lowerBound - taken)..<field.selected.upperBound, with: new, asOne: true, at, &state)
    }

    private func correctLastWord(_ at: Int, _ state: inout State) {
        let field = state.fields[at]
        guard field.selected.isEmpty else { return }
        let before = String(decoding: Array(field.text.utf16)[..<field.selected.lowerBound], as: UTF16.self)
        let word = String(before.reversed().prefix { $0.isLetter }.reversed()), rest = before.dropLast(word.count)
        guard !word.isEmpty else { return }
        var new = corrections.words[word] ?? word
        let begins = rest.last.map(\.isNewline) ?? true || rest.last == " " && rest.dropLast().last.map { ".!?\u{2026}".contains($0) } == true
        if corrections.capitals, begins, word.count > 1 { new = new.prefix(1).uppercased() + new.dropFirst() }
        guard new != word else { return }
        replace((field.selected.lowerBound - word.utf16.count)..<field.selected.lowerBound, with: new, asOne: true, at, &state)
    }

    private func press(_ combo: KeyCombo, _ state: inout State) {
        guard let at = state.fields.firstIndex(where: { $0.key == state.focused }) else { return }
        let field = state.fields[at], end = field.text.utf16.count, isCommand = combo.modifiers.contains(.command)
        // What is typed once the cursor moved is undone by itself.
        if !["return", "enter"].contains(combo.key) { state.isTyping = false }
        switch combo.key {
        case "a" where isCommand: state.fields[at].selected = 0..<end
        // With Shift it does again what was undone, and nothing was.
        case "z" where isCommand: if !combo.modifiers.contains(.shift) { Self.undo(&state) }
        case "up" where isCommand: state.fields[at].selected = 0..<(combo.modifiers.contains(.shift) ? field.selected.upperBound : 0)
        case "down" where isCommand: state.fields[at].selected = (combo.modifiers.contains(.shift) ? field.selected.lowerBound : end)..<end
        // As in every text of a Mac, these only scroll: the cursor stays where it is.
        case "home", "end", "page-up", "page-down": break
        case "right": state.fields[at].selected = field.selected.isEmpty ? min(end, field.selected.upperBound + 1)..<min(end, field.selected.upperBound + 1) : field.selected.upperBound..<field.selected.upperBound
        case "left": state.fields[at].selected = field.selected.isEmpty ? max(0, field.selected.lowerBound - 1)..<max(0, field.selected.lowerBound - 1) : field.selected.lowerBound..<field.selected.lowerBound
        case "return" where returnSends && field.key == "body" && !combo.modifiers.contains(.shift):
            state.messages.append(field.text)
            (state.fields[at].text, state.fields[at].selected) = ("", 0..<0)
        case "return", "enter":
            guard field.applies else {
                correctLastWord(at, &state)
                return replace(state.fields[at].selected, with: "\n", asOne: true, at, &state)
            }
            state.applied[field.key] = field.text
            state.focused = "body"
        case "delete", "forward-delete":
            let one = combo.key == "delete" ? max(0, field.selected.lowerBound - 1)..<field.selected.lowerBound : field.selected.upperBound..<min(end, field.selected.upperBound + 1)
            replace(field.selected.isEmpty ? one : field.selected, with: "", asOne: false, at, &state)
        default: break
        }
    }

    /// The whole text at once, in the place of what is selected: nothing of it was typed, and nothing is corrected.
    func insert(_ text: String, in app: AppRef?, into field: ScreenElement) async throws {
        try with { state in
            guard let at = state.fields.firstIndex(where: { $0.key == state.focused }), state.ids[field.id]?.key == state.focused else { throw TextInsertionError.focusChanged }
            guard takesInsertion, !state.fields[at].applies else { throw TextInsertionError.notApplied("a bar, or a page") }
            replace(state.fields[at].selected, with: text, asOne: false, at, &state)
        }
    }

    // MARK: - Accessibility

    private func element(_ field: Field, id: ElementID, _ state: State) -> ScreenElement {
        ScreenElement(id: id, role: field.role, rawRole: field.rawRole, label: field.label, value: field.text, frame: field.frame, isEnabled: true,
                      isFocused: field.key == state.focused, actions: [], app: app)
    }

    /// The application in front and its window, read in short. Nothing gets another number: a step may still point at the last reading.
    var glance: ObservationUpdate {
        with { ObservationUpdate(snapshot: AccessibilitySnapshot(
            app: $0.front ?? app, windowTitle: $0.scene.title, elements: [], capturedAt: Date(timeIntervalSince1970: 1_700_000_000))) }
    }

    /// The window as the session gets it: a value the planner may not see says only how long it is.
    var screen: ObservationUpdate {
        with { state in
            state.generation += 1
            state.ids = state.ids.filter { $0.key.rawValue.hasPrefix("pin-") }
            var elements: [ScreenElement] = []
            for (index, field) in state.fields.enumerated() {
                let id = ElementID(rawValue: "e\(index + 1)"), element = element(field, id: id, state)
                state.ids[id] = (field.key, element)
                elements.append(element)
            }
            let scene = state.scene, body = state.fields.first { $0.key == "body" }?.frame ?? Rect(x: 0, y: 0, width: 0, height: 0)
            for (index, text) in ([scene.header].compactMap { $0 } + scene.messages).enumerated() {
                elements.append(ScreenElement(id: ElementID(rawValue: "t\(index)"), role: .staticText, rawRole: "AXStaticText", value: text,
                                              frame: Rect(x: body.origin.x + 10, y: Double(index) * 4, width: 120, height: 4), app: app))
            }
            if let row = scene.row {
                elements.append(ScreenElement(id: ElementID(rawValue: "r"), role: .row, rawRole: "AXRow", label: row, frame: Rect(x: 0, y: 200, width: 150, height: 40), isSelected: true, app: app))
            }
            var snapshot = AccessibilitySnapshot(
                app: app, windowTitle: scene.title, elements: elements, capturedAt: Date(timeIntervalSince1970: 1_700_000_000),
                focusedElement: elements.first(where: \.isFocused)?.id, pageFingerprint: scene.page)
            snapshot.windowIdentity = scene.window
            let hidden = ObservationValuePolicy.classify(snapshot)
            let metadata = ObservationMetadataExtractor.make(
                snapshot: snapshot, frontmost: .external(app), image: nil, ownProcessID: own.pid, ownBundleIdentifiers: ["dev.versailles.app"], valueClassification: hidden)
            for index in snapshot.elements.indices {
                guard let value = snapshot.elements[index].value else { continue }
                snapshot.elements[index].value = hidden.hiddenElementIDs.contains(snapshot.elements[index].id)
                    ? ObservationValuePolicy.hiddenValueMarker(for: value) : PrivacyRedactor().redactText(value).text
            }
            return ObservationUpdate(snapshot: snapshot, elementsInvalidated: true, generation: state.generation, metadata: metadata)
        }
    }

    func frontmostApplication() async throws -> AppRef? { with { $0.front } ?? app }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { screen.snapshot }
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { AsyncStream { $0.finish() } }
    func perform(_ actionName: String, on element: ElementID) async throws { throw VersaillesError.unsupported("no action") }

    func element(at point: Point) async throws -> ScreenElement? {
        with { state in state.fields.last { $0.frame.contains(point) }.map { element($0, id: ElementID(rawValue: "hit"), state) } }
    }

    func focusedElementNow(in app: AppRef) async throws -> ScreenElement? {
        try with { state in
            guard state.answersFocus else { throw VersaillesError.timeout }
            return state.fields.first { $0.key == state.focused }.map { element($0, id: ElementID(rawValue: "focus"), state) }
        }
    }

    func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        try with { state in
            guard let known = state.ids[approved.id], let field = state.fields.first(where: { $0.key == known.key }) else { throw ApprovedElementError.vanished(approved.id) }
            let isPinned = approved.id.rawValue.hasPrefix("pin-")
            if !isPinned { state.pins += 1 }
            let live = element(field, id: isPinned ? approved.id : ElementID(rawValue: "pin-\(state.pins)"), state)
            if let attribute = ElementIdentity.mismatch(approved: approved, live: live, approvedValueIsRedacted: true) { throw ApprovedElementError.changed(approved.id, attribute: attribute) }
            state.ids[live.id] = (field.key, live)
            return live
        }
    }

    private func at(_ id: ElementID, _ state: State) throws -> Int {
        guard let known = state.ids[id], let at = state.fields.firstIndex(where: { $0.key == known.key }) else { throw VersaillesError.elementNotFound(id) }
        return at
    }

    func focus(_ element: ElementID) async throws {
        try with { state in state.focused = state.fields[try at(element, state)].key }
    }

    /// All of it another at once, which no Command-Z brings back.
    func setValue(_ value: String, on element: ElementID) async throws {
        try with { state in
            let at = try at(element, state)
            (state.fields[at].text, state.fields[at].selected) = (value, value.utf16.count..<value.utf16.count)
            state.sent.append("set-value")
            state.undone.removeAll()
            if state.fields[at].applies { state.applied[state.fields[at].key] = value }
        }
    }

    func place(_ placement: TextPlacement, in element: ScreenElement) async throws -> TextSelection? {
        try with { state in
            guard tellsSelection else { return nil }
            let at = try at(element.id, state), place = placement.selection(in: state.fields[at].text, selected: state.fields[at].selected)
            (state.fields[at].selected, state.isTyping) = (place.range, false)
            return place
        }
    }

    func selectedRange(in element: ScreenElement, holding value: String) async -> Range<Int>? {
        with { state in tellsSelection ? (try? at(element.id, state)).map { state.fields[$0].selected } : nil }
    }

    var readsWrittenFields: Bool { true }
    func readWrittenField(_ element: ScreenElement) async throws -> WrittenFieldReading {
        try with { state in
            let field = state.fields[try at(element.id, state)]
            return .read(value: field.text, isFocused: field.key == state.focused)
        }
    }
}

/// One request after another over an `EditorOnScreen`, through the real grammar, router, session, gate and executor. Only the model
/// is made up.
final class Desk {
    let editor: EditorOnScreen, model: WritingByVoiceTests.Model, recent = RecentRequest(), time = ManualTimeSource()
    /// What the pill said besides the answers, and what it asked leave for, in the last request.
    private(set) var notices: [String] = [], asked: [String] = []
    /// How each step of the last request ended.
    private(set) var steps: [(line: String, outcome: ActionOutcome)] = []

    /// `generator`: answers in the place of `plans` and `texts`.
    private let generator: any GeneratorProvider

    init(_ editor: EditorOnScreen, plans: [String] = [], texts: [String] = [], generator: (any GeneratorProvider)? = nil) {
        (self.editor, model) = (editor, WritingByVoiceTests.Model(plans: plans, texts: texts))
        self.generator = generator ?? model
    }

    /// What the model was told in one of its requests, from 0; nil when it had not so many.
    func told(_ index: Int) -> String? { model.requests.dropFirst(index).first.map(WritingByVoiceTests.Model.says) }

    private struct Eyes: Observer {
        let editor: EditorOnScreen
        func currentObservation() async throws -> ObservationUpdate { editor.screen }
        func reobserve(after action: Action) async throws -> ObservationUpdate { editor.screen }
        func glance() async -> ObservationUpdate? { editor.glance }
    }

    /// What the editor says of itself: it edits documents, and Return only breaks their lines. A chat says that it is one.
    private struct Declared: StepGateContextEnrichmentProvider {
        let isChat: Bool
        func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment {
            StepGateContextEnrichment(sensitiveFlows: isChat ? [.messaging] : [.documentEditing, .plainReturn])
        }
    }

    /// The drawn cursor, which goes away once the text is typed and before anybody has the result of the step.
    private final class Cursor: PointerGuide, @unchecked Sendable {
        /// Set before the request begins.
        var goesAway: (@Sendable () async -> Void)?
        func travel(to point: Point) async {}
        func click() async {}
        func beginTyping(near point: Point?) async {}
        func finish() async { await goesAway?() }
    }

    /// What was answered on the pill. `answer`: said right after, to what the pill asked. `approves`: what they say when they are asked leave.
    /// `stopsAt`: they say "stop", click with the mouse or ask for `next`, once this many blocks of text were typed; `meanwhile` happens right
    /// before. `stopsBeforeTheResult`: they say "stop" when the last of them was typed, and the session does not know yet how it went.
    /// `inDoubt`: nobody knows whether the words were for the assistant. `expires`: nobody answers what it asks.
    @discardableResult
    func say(
        _ text: String, then answer: String? = nil, locale: String = "pt-BR", after wait: Duration = .seconds(20), origin: RequestOrigin = .shortcut,
        overSound: Bool = false, inDoubt: Bool = false, approves: Bool = false, expires: Bool = false, stopsAt block: Int? = nil, clicking: Bool = false,
        stopsBeforeTheResult: Bool = false, next: String? = nil, meanwhile: (@Sendable () -> Void)? = nil
    ) async -> [String] {
        time.advance(by: wait)
        let editor = editor, journal = ActionJournal(), overlay = LoopFakeOverlay(confirmationBehavior: expires ? .hang : approves ? .approve() : .deny())
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func heard(_ text: String) -> Transcript {
            var words = Transcript(id: UUID(), text: text, isFinal: true, locale: locale, startedAt: now, updatedAt: now, providerID: "apple-speech",
                                   origin: origin, soundWhileSaid: overSound, isJudgedRequest: true)
            if inDoubt { words.goesOn = .perhaps }
            return words
        }
        let cursor = Cursor(), allWasSeen = LoopLatch()
        let executor = ActionExecutor(
            input: editor, applications: FakeApplicationController(runningApplications: [editor.app]), accessibility: editor, textInserter: editor,
            pointerGuide: stopsBeforeTheResult ? cursor : nil, clock: RecordingClock(), style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) })
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: WritingRouter(engine: TurnRouterEngine(fastPath: FastPathEngine(), generator: generator)),
                gate: SafetyStepGate(
                    ownProcessIdentity: AgentProcessIdentity(pids: [own.pid], bundleIDPrefixes: ["dev.versailles"], processNames: ["Versailles"]),
                    preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: executor,
                observer: Eyes(editor: editor), voice: FakeVoiceIO(), overlay: overlay, journal: journal, eventBus: EventBus(),
                gateContextEnrichmentProvider: Declared(isChat: editor.returnSends), recentRequest: recent),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(1), speakReplies: false),
            timeSource: time.source)
        editor.stopping = nil
        let nextRequest = next.map(heard)
        if let block {
            editor.after(block: block) {
                meanwhile?()
                if clicking {
                    editor.act(.mouseClicked)
                    while await executor.interruptionSnapshot().handledInputEventCount == 0 { await Task.yield() }
                } else if let nextRequest {
                    editor.stopping = Task { await coordinator.runTurn(transcript: nextRequest) }
                    // Long enough for its first key to go out, if it does not wait.
                    for _ in 0..<5_000 where editor.sent.isEmpty { await Task.yield() }
                } else {
                    editor.stopping = Task { await coordinator.interrupt(source: .voice) }
                    // By the time the pill says so, the request was cancelled.
                    while await overlay.states.last?.0 != .interrupted { await Task.yield() }
                }
            }
        }
        if stopsBeforeTheResult {
            let before = editor.text
            cursor.goesAway = {
                guard editor.stopping == nil, editor.text != before else { return }
                editor.stopping = Task { await coordinator.interrupt(source: .voice) }
                while await !overlay.states.contains(where: { $0.0 == .interrupted }) { await Task.yield() }
                // A session that takes the change for over does not wait for the result: it gets none before all that it did was looked at.
                if !executor.isChangingText { await allWasSeen.enterAndWait() }
            }
        }
        let silence = expires ? Task { [time] in
            // Nobody answers the question, and its time runs out. Only its own: it may not be running yet when the question shows, and a
            // clock moved on without it would take the turn to its limit first.
            while await overlay.confirmationRequests.isEmpty, !Task.isCancelled { await Task.yield() }
            let limit = SessionCoordinatorConfiguration().confirmationTimeout
            while !Task.isCancelled {
                time.advanceToNextWake(within: limit)
                await Task.yield()
            }
        } : nil
        await coordinator.runTurn(transcript: heard(text))
        silence?.cancel()
        await editor.stopping?.value
        if let answer { await coordinator.runTurn(transcript: heard(answer)) }
        notices = await overlay.states.compactMap(\.1)
        asked = await overlay.confirmationRequests.map(\.summary)
        steps = await journal.entries().map { ($0.redactedLine ?? "", $0.outcome) }
        await allWasSeen.open()
        await coordinator.stop()
        cursor.goesAway = nil
        return await overlay.answers.map(\.text)
    }
}
