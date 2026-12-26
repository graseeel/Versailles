import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A window with places on its left, a list beside them and what is chosen open on the right, as notes and messages have it. It answers to
/// what is pressed, and after something is deleted the next line is the one chosen.
private final class ListWindow: Observer, MenuCommandPressing, @unchecked Sendable {
    struct Line {
        var title: String
        var more = ["14:50", "pão, leite"]
        var actions: [String] = []
        /// Tells it from another line that says the very same.
        var id: String?
        var key: String { id ?? title }
    }

    static let lixo = "Name:lixo\nTarget:0x0\nSelector:(null)"
    static let pin = "Name:Fixar\nTarget:0x0\nSelector:(null)"

    static let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 501)
    static let reminders = AppRef(bundleID: "com.apple.reminders", name: "Lembretes", pid: 502)
    static let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 503)
    static let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 504)
    static let explorer = AppRef(bundleID: #"c:\windows\explorer.exe"#, name: "explorer", pid: 507)
    static let chat = AppRef(bundleID: "net.whatsapp.WhatsApp", name: "WhatsApp", pid: 506)
    /// Nobody knows whether it keeps what is deleted in it.
    static let unknown = AppRef(bundleID: "com.example.mural", name: "Mural", pid: 505)

    let reader: LiveTreeAccessibilityReader
    let input = FakeInputDriver()
    private let lock = NSRecursiveLock()

    var lines: [Line]
    var chosen: Set<String>
    var places = ["Todas no iCloud", "Notas", "Apagadas Recentemente"]
    var place = "Notas"
    /// Whether the cursor is in the text on the right; otherwise the list has the focus.
    var isInTheText = true
    /// What has the focus when it is neither of them.
    var focusedOn: String?
    var title: String? = "Notas"
    /// The commands of the menu that delete what is chosen, and work now.
    var menu: [String] = []
    /// What the menu offers to undo now.
    var undo: String?
    /// The cursor stays in the text when a line is chosen, as in the notes.
    var keepsTheCursor = false
    /// Nothing that is pressed deletes anything.
    var isStuck = false
    /// The application asks something of its own first.
    var asks = false
    /// So many readings go by before the line leaves.
    var delay = 0
    var isCut = false
    /// Once something is pressed the reading comes cut, with no line in it.
    var losesTheLines = false
    /// Only in so many readings: the next one has them all, with these chosen by then.
    var readingsWithoutTheLines = Int.max
    var chosenByThen: Set<String>?
    /// The list is in a page of a browser.
    var isAPage = false
    /// The place of deleted things shows up once something is in it.
    var placeComesLater = false
    /// The lines on the left say more than a name and a number.
    var placesSayMore = false
    /// What a line offers is offered by its cell.
    var isOfferedByTheCell = false
    /// The answer to an action never comes.
    var isUnanswered = false
    /// The application gives the same element to whatever comes to that place of the list.
    var reusesItsLines = false
    /// So many more are chosen out of sight, which only the list itself says. Nil: it says nothing.
    var chosenOutOfSight: Int?
    /// What happens in it while its menu is read.
    var duringTheMenu: ((ListWindow) -> Void)?
    /// As the Finder in a list: the name is in a field, which the reading hides, and the line is called after the date beside it.
    var namesAreFields = false
    /// As the Finder: every cell claims the focus, those of the places on the left first.
    var everyCellClaimsTheFocus = false
    /// As the Finder in icons: a picture called after its file for each line, in a list for its group, and the list around them all has the focus.
    var isInIcons = false
    /// As the Finder in columns: each line is only the field with its name.
    var isInColumns = false
    /// As the Finder in a gallery: the name of the one chosen first is over it, in a popover.
    var showsItsName = false
    /// What the line of a conversation has besides its texts.
    var conversation: [(role: ElementRole, raw: String, label: String?, value: String?)] = []

    private(set) var deleted: [String] = []
    private(set) var ways: [String] = []
    var isAsking = false
    private var seenEffects = 0, seenKeys = 0, generation: UInt64 = 0
    private var leaving: [(title: String, readings: Int)] = []

    init(_ app: AppRef, _ lines: [Line], chosen: Set<String>) {
        (self.lines, self.chosen) = (lines, chosen)
        reader = LiveTreeAccessibilityReader(app: app, nodes: [])
        draw()
    }
    convenience init(_ lines: [Line], chosen: Set<String>) { self.init(Self.notes, lines, chosen: chosen) }

    static func ofNotes(chosen: Set<String> = ["Mercado"]) -> ListWindow {
        ListWindow([Line(title: "Teste Versailles", actions: [pin, lixo]), Line(title: "Mercado", actions: [pin, lixo]),
                    Line(title: "Ideias soltas", actions: [pin, lixo])], chosen: chosen)
    }

    // MARK: - The tree

    private func draw() {
        var nodes: [LiveTreeAccessibilityReader.Node] = [], ids: [String: ElementID] = [:]
        func add(_ key: String, _ role: ElementRole, _ raw: String, in parent: String?, _ frame: Rect, label: String? = nil, value: String? = nil,
                 isSelected: Bool = false, actions: [String] = [], subrole: String? = nil) {
            ids[key] = ElementID(rawValue: "e\(nodes.count + 1)")
            nodes.append(.init(key: key, element: ScreenElement(
                id: ElementID(rawValue: "template"), role: role, rawRole: raw, subrole: subrole, label: label, value: value, frame: frame, isSelected: isSelected,
                actions: actions, parent: parent.flatMap { ids[$0] }, depth: parent == nil ? 0 : 1)))
        }
        add("window", .window, "AXWindow", in: nil, Rect(x: 0, y: 0, width: 1_200, height: 800), label: title)
        add("places", .list, "AXOutline", in: "window", Rect(x: 0, y: 40, width: 200, height: 760))
        for (index, name) in places.enumerated() where !(placeComesLater && deleted.isEmpty && AskedDeletion.isWhereDeletedThingsStay(name)) {
            let y = Double(60 + index * 30)
            add("place.\(name)", .row, "AXRow", in: "places", Rect(x: 0, y: y, width: 200, height: 28), isSelected: name == place)
            if everyCellClaimsTheFocus { add("place.\(name).cell", .cell, "AXCell", in: "place.\(name)", Rect(x: 0, y: y, width: 200, height: 28)) }
            add("place.\(name).count", .staticText, "AXStaticText", in: "place.\(name)", Rect(x: 170, y: y, width: 20, height: 20), value: "\(index + 3)\(placesSayMore ? " notas" : "")")
            add("place.\(name).name", .staticText, "AXStaticText", in: "place.\(name)", Rect(x: 20, y: y, width: 140, height: 20), value: name)
        }
        if isAPage { add("page", .group, "AXWebArea", in: "window", Rect(x: 200, y: 40, width: 300, height: 760)) }
        add("list", .list, isInIcons || isInColumns ? "AXList" : "AXTable", in: isAPage ? "page" : "window", Rect(x: 200, y: 40, width: 300, height: 760))
        for group in 0..<(isInIcons ? 2 : 0) { add("group.\(group)", .list, "AXList", in: "list", Rect(x: 200, y: Double(40 + group * 380), width: 300, height: 380)) }
        for (index, line) in (hasLostTheLines ? [] : lines).enumerated() {
            let y = Double(60 + index * 60), key = "line.\(reusesItsLines ? "#\(index)" : line.key)"
            if isInColumns {
                add(key, .textField, "AXTextField", in: "list", Rect(x: 200, y: y, width: 300, height: 56), value: line.title, isSelected: chosen.contains(line.key), actions: line.actions)
                continue
            }
            if isInIcons {
                let place = Rect(x: 220, y: Double(60 + index % 2 * 380 + index / 2 * 120), width: 100, height: 100)
                add("\(key).holder", .group, "AXGroup", in: "group.\(index % 2)", place)
                add(key, .image, "AXImage", in: "\(key).holder", place, label: line.title, isSelected: chosen.contains(line.key), actions: line.actions)
                continue
            }
            add(key, .row, "AXRow", in: "list", Rect(x: 200, y: y, width: 300, height: 56), label: namesAreFields ? line.more.first : nil,
                isSelected: chosen.contains(line.key), actions: isOfferedByTheCell ? [] : line.actions)
            add("\(key).cell", .cell, "AXCell", in: key, Rect(x: 200, y: y, width: 300, height: 56), actions: isOfferedByTheCell ? line.actions : [])
            // The title comes last in the tree and first on the screen, as in the notes.
            for (place, text) in line.more.enumerated() {
                add("\(key).\(place)", .staticText, "AXStaticText", in: "\(key).cell", Rect(x: Double((namesAreFields ? 350 : 210) + place * 60), y: y + (namesAreFields ? 8 : 30), width: 50, height: 16), value: text)
            }
            add("\(key).title", namesAreFields ? .textField : .staticText, namesAreFields ? "AXTextField" : "AXStaticText", in: "\(key).cell",
                Rect(x: 210, y: y + 6, width: namesAreFields ? 130 : 200, height: 18), value: line.title)
            for (place, part) in conversation.enumerated() {
                add("\(key).more.\(place)", part.role, part.raw, in: "\(key).cell", Rect(x: Double(460 + place * 16), y: y + 30, width: 14, height: 14), label: part.label, value: part.value)
            }
        }
        if showsItsName, let first = lines.first(where: { chosen.contains($0.key) }) {
            add("name", .group, "AXPopover", in: "group.0", Rect(x: 220, y: 40, width: 100, height: 18))
            add("name.text", .staticText, "AXStaticText", in: "name", Rect(x: 220, y: 40, width: 100, height: 18), value: first.title)
        }
        add("text", .textArea, "AXTextArea", in: "window", Rect(x: 500, y: 40, width: 700, height: 760), value: "\(chosen.first ?? "")\npão, leite")
        if isAsking {
            add("sheet", .group, "AXSheet", in: "window", Rect(x: 400, y: 200, width: 400, height: 200), label: "aviso")
            add("sheet.yes", .button, "AXButton", in: "sheet", Rect(x: 700, y: 360, width: 80, height: 24), label: "Apagar", actions: ["AXPress"])
        }
        reader.withState { state in
            state.nodes = nodes
            state.focusedKey = focusedOn ?? (isInTheText ? "text" : "list")
            state.choices = chosenOutOfSight.map { ["list": .items(chosen.count + $0, first: isInIcons ? nil : lines.first { chosen.contains($0.key) }?.title)] } ?? [:]
        }
    }

    private var hasLostTheLines: Bool { losesTheLines && !ways.isEmpty && readingsWithoutTheLines > 0 }

    // MARK: - What happens in it

    /// Something the person or another device does in it.
    func change(_ what: (ListWindow) -> Void) {
        lock.withLock {
            settle()
            what(self)
            draw()
        }
    }

    private func delete(_ titles: Set<String>) {
        guard !isStuck else { return }
        guard !asks else { return isAsking = true }
        for title in titles { leaving.append((title, delay)) }
    }

    /// What was pressed since the last reading, and the lines whose time has come.
    private func settle() {
        let effects = reader.effects, keys = input.recordedPrimitives()
        for effect in effects[seenEffects...] where effect.kind == "perform" {
            let line = effect.key.dropFirst("line.".count).replacingOccurrences(of: ".cell", with: "")
            let title = line.hasPrefix("#") ? Int(line.dropFirst()).flatMap { lines.indices.contains($0) ? lines[$0].key : nil } ?? "" : line
            guard effect.value != "AXPress" else {
                ways.append("escolhe \(title)")
                (chosen, isInTheText, focusedOn) = ([title], isInTheText && keepsTheCursor, nil)
                continue
            }
            ways.append("\(title): \(effect.value.map { ConfirmationWords.plain($0) } ?? "")")
            if effect.value.map(AskedDeletion.isCommand) == true { delete([title]) }
        }
        for key in keys[seenKeys...] {
            switch key {
            case let .press(combo) where combo.mayDelete(on: reader.app == Self.explorer ? .windows : .mac):
                ways.append(isInTheText ? "letra" : "tecla")
                if !isInTheText { delete(chosen) }
            default: ways.append("\(key)")
            }
        }
        (seenEffects, seenKeys) = (effects.count, keys.count)
        for index in leaving.indices.reversed() {
            leaving[index].readings -= 1
            guard leaving[index].readings < 0 else { continue }
            let title = leaving.remove(at: index).title
            guard let place = lines.firstIndex(where: { $0.key == title }) else { continue }
            lines.remove(at: place)
            deleted.append(title)
            chosen = lines.isEmpty ? [] : [lines[min(place, lines.count - 1)].key]
        }
        draw()
    }

    func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async -> MenuCommandOutcome {
        lock.withLock {
            duringTheMenu?(self)
            guard app == reader.app, let command = menu.first(where: { shown in titles.contains { ScreenIntentResolver.normalizedName($0) == ScreenIntentResolver.normalizedName(shown) } }) else {
                return .notPressed
            }
            // It is about what has the focus.
            guard focusedOn == nil else {
                ways.append("menu \(command) em \(focusedOn ?? "")")
                return .pressed
            }
            ways.append("menu \(command)")
            delete(chosen)
            return isUnanswered ? .unconfirmed : .pressed
        }
    }

    func offersMenuItem(beginningWithAnyOf beginnings: [String], in app: AppRef, timeout: Duration) async -> Bool {
        lock.withLock { undo.map { title in beginnings.contains { ScreenIntentResolver.normalizedName(title).hasPrefix($0) } } ?? false }
    }

    func snapshot() -> AccessibilitySnapshot {
        lock.withLock {
            settle()
            var screen = reader.capture()
            (screen.windowTitle, screen.truncated) = (title, isCut || hasLostTheLines)
            // As in the notes: the cell of the chosen line claims the focus, wherever the application says that it is.
            let chosenRows = Set(screen.elements.filter { $0.role == .row && $0.isSelected }.map(\.id))
            for index in screen.elements.indices where screen.elements[index].role == .cell && (everyCellClaimsTheFocus || screen.elements[index].parent.map(chosenRows.contains) == true) {
                screen.elements[index].isFocused = true
            }
            // A field that nothing names keeps only its length.
            for index in screen.elements.indices where namesAreFields && screen.elements[index].role == .textField {
                screen.elements[index].value = screen.elements[index].value.map { "<hidden len=\($0.count)>" }
            }
            return screen
        }
    }

    private func next() -> ObservationUpdate {
        lock.withLock {
            generation += 1
            defer {
                if hasLostTheLines { (readingsWithoutTheLines, chosen) = (readingsWithoutTheLines - 1, chosenByThen ?? chosen) }
            }
            return ObservationUpdate(snapshot: snapshot(), elementsInvalidated: true, generation: generation)
        }
    }

    func beginActiveObservation() async {}
    func endActiveObservation() async {}
    func listenBeforeAction() async {}
    func readiness(of app: AppRef, forTyping: Bool) async -> StepReadiness? { nil }
    func currentObservation() async throws -> ObservationUpdate { next() }
    func reobserve(after action: Action) async throws -> ObservationUpdate { next() }
    func readNow() async throws -> ObservationUpdate { next() }
}

private enum ConfirmationWords {
    /// "lixo", of an action with a name of its own.
    static func plain(_ name: String) -> String {
        name.hasPrefix("Name:") ? String(name.dropFirst(5).prefix { !$0.isWhitespace }) : name
    }
}

/// The application's own router with no model, which counts how often one was needed. With `steps`, a model's plan in its place.
private actor Router: TurnRouter, ScreenlessRouting {
    private let engine: TurnRouterEngine
    private let steps: [ActionStep]?
    private(set) var askedModel = 0
    init(_ steps: [ActionStep]? = nil, on system: HostSystem) {
        self.steps = steps
        engine = TurnRouterEngine(plannerPromptBuilder: PlannerPromptBuilder(configuration: PlannerPromptConfiguration(isWindows: system == .windows, isLinux: system == .linux)))
    }

    nonisolated func screenNeed(_ transcript: Transcript, context: RoutingContext) -> ScreenNeed { engine.screenNeed(transcript, context: context) }
    nonisolated func hasLocalPath(_ transcript: Transcript) -> Bool { engine.hasLocalPath(transcript) }
    nonisolated func needsNoModel(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool {
        engine.needsNoModel(transcript, on: snapshot, context: context)
    }
    func warmUp() async {}
    func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute? { nil }
    func cancelSpeculation() async {}
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        if let steps { return .local(steps: steps, spokenReply: nil) }
        switch try await engine.route(transcript: transcript, snapshot: context.snapshot, context: RouterSessionContext(context)) {
        case let .steps(steps, _, _): return .local(steps: steps)
        case .unableToDecide, .planned, .ignored, .continuous:
            askedModel += 1
            return .local(steps: [], spokenReply: "modelo")
        }
    }
    func continuePlanner(transcript: Transcript, context: RoutingContext) async throws -> AsyncThrowingStream<PlannedStep, Error>? {
        askedModel += 1
        return makePlannedStream([.control(.cannot("nada"))])
    }
}

private final class ShortWaits: @unchecked Sendable {
    private let lock = NSLock()
    private var now = ContinuousClock.now

    var source: TextModelWaitClock {
        TextModelWaitClock(
            now: { [self] in lock.withLock { now } },
            sleep: { [self] deadline in
                let short = lock.withLock { () -> Bool in
                    guard now.duration(to: deadline) <= .seconds(1) else { return false }
                    now = max(now, deadline)
                    return true
                }
                guard short else { return try await Task.sleep(for: .seconds(3_600)) }
                await Task.yield()
                try Task.checkCancellation()
            })
    }
}

/// The gate, and what happens in the window right after it judged a step: while its question waits or, with none, before it goes out.
private final class GateAndMeanwhile: StepGate, @unchecked Sendable {
    private let gate: SafetyStepGate
    private let lock = NSLock()
    private var judged = 0
    private let changes: [Int: @Sendable () -> Void]
    init(_ changes: [Int: @Sendable () -> Void], on system: HostSystem) {
        (self.changes, gate) = (changes, SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore(), system: system))
    }

    func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision {
        let decision = await gate.evaluate(step: step, context: context)
        let place = lock.withLock { () -> Int in
            defer { judged += 1 }
            return judged
        }
        changes[place]?()
        return decision
    }

    func lineBreaks(typedBy step: ActionStep, context: StepGateContext) async -> LineBreakRule { await gate.lineBreaks(typedBy: step, context: context) }
}

/// What the lists of the window say is chosen in them, as the application gives it to the gate.
private struct WhatTheListsSay: StepGateContextEnrichmentProvider {
    let reader: LiveTreeAccessibilityReader
    let system: HostSystem
    func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment {
        var known = StepGateContextEnrichment()
        if let snapshot { known.again = await StepReread.of(step.action, on: snapshot, with: reader, of: system) }
        return known
    }
}

private struct Sound: MediaPlaybackProbing {
    let isPlaying: Bool
    func isAudioPlaying() async -> Bool? { false }
    func isAnySoundPlaying() async -> Bool? { isPlaying }
}

@Suite("Deleting one item, end to end", .timeLimit(.minutes(5)))
struct ItemDeletionTests {
    private struct Session {
        let window: ListWindow
        let router: Router
        let overlay: LoopFakeOverlay
        let voice = FakeVoiceIO()
        let coordinator: SessionCoordinator

        /// `meanwhile`: what happens in the window right after the step of that place was judged. The system is the one
        /// of the application, unless it is told.
        init(_ window: ListWindow, answers: LoopFakeOverlay.ConfirmationBehavior = .approve(), sound: Bool = false, steps: [ActionStep]? = nil,
             meanwhile: [Int: @Sendable (ListWindow) -> Void] = [:], on given: HostSystem? = nil) {
            let system: HostSystem = given ?? (window.reader.app.bundleID.map { KnownApplications.isOfWindows($0) } == true ? .windows : .mac)
            self.window = window
            router = Router(steps, on: system)
            overlay = LoopFakeOverlay(confirmationBehavior: answers)
            coordinator = SessionCoordinator(
                dependencies: SessionCoordinator.Dependencies(
                    router: router, gate: GateAndMeanwhile(meanwhile.mapValues { change in { window.change(change) } }, on: system),
                    executor: ActionExecutor(input: window.input, applications: FakeApplicationController(runningApplications: [window.reader.app]),
                                             accessibility: window.reader, menuCommand: window),
                    observer: window, voice: voice, overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                    gateContextEnrichmentProvider: WhatTheListsSay(reader: window.reader, system: system), mediaPlayback: Sound(isPlaying: sound), recentRequest: RecentRequest()),
                configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)), system: system,
                timeSource: ShortWaits().source)
        }

        /// With the shortcut held or, without it, over the sound that comes out of the Mac.
        func say(_ text: String, byShortcut: Bool = true) async {
            var words = LoopTestFixtures.asked(text)
            if !byShortcut { (words.origin, words.soundWhileSaid, words.isJudgedRequest) = (.openMicrophone, true, true) }
            await coordinator.runTurn(transcript: words)
        }

        var shown: [String] { get async { await overlay.states.compactMap(\.1) } }
        /// The last words that the person sees.
        var said: String? { get async { await shown.last { !$0.isEmpty } } }
        var questions: [String] { get async { await overlay.confirmationRequests.map(\.onScreen) } }
    }

    // MARK: - The one that is chosen

    /// What happened to the person: the cursor in the text of the note, and the row beside it with a "lixo" of its own.
    @Test("the note that is open goes by its own action, with no model and no question", arguments: [
        "Apaga essa nota", "exclui esta nota por favor", "joga essa nota fora", "Joga essa nota no lixo.", "pode apagar essa nota pra mim?", "deleta aí essa nota", "remove essa nota",
        "apaga a nota", "apague a nota que está aberta", "essa nota aqui, apaga ela", "delete this note", "please trash this note", "throw this note away", "can you delete the note",
    ])
    func theOpenNote(_ said: String) async {
        let session = Session(.ofNotes())
        await session.say(said)
        #expect(session.window.deleted == ["Mercado"], "\(said)")
        #expect(session.window.ways == ["Mercado: lixo"], "\(said)")
        #expect(await session.router.askedModel == 0)
        #expect(await session.questions == [])
        #expect(await session.shown.last { !$0.isEmpty } == SpokenMessages.itemDeleted(.listed(by: ListWindow.notes), name: "Mercado", place: "Apagadas Recentemente"))
    }

    @Test("the one the words name, chosen or not", arguments: [
        ("apaga a nota do mercado", "Mercado"), ("Apaga a nota Teste Versailles", "Teste Versailles"), ("exclui a nota das ideias", "Ideias soltas"), ("delete the mercado note", "Mercado"),
        ("joga fora a nota chamada ideias soltas", "Ideias soltas"), ("remove aquela nota teste versailles", "Teste Versailles"),
    ])
    func theNamedOne(_ said: String, _ title: String) async {
        let session = Session(.ofNotes())
        await session.say(said)
        #expect(session.window.deleted == [title], "\(said)")
        #expect(await session.router.askedModel == 0)
        #expect(await session.questions == [])
    }

    @Test("what the screen does not settle is left to the model, and nothing goes", arguments: [
        "apaga tudo", "apaga todas as notas", "apaga as notas", "apaga isso", "apaga a última linha", "apaga essa palavra", "apaga a nota do dentista", "apaga essa nota e cria outra",
        "apaga a última nota", "apaga a outra nota", "apaga essa foto", "apaga essa pasta", "não apaga essa nota", "delete all the notes", "delete it", "delete the other note", "apaga essa mensagem", "abre a nota do mercado",
    ])
    func notHere(_ said: String) async {
        let session = Session(.ofNotes())
        await session.say(said)
        #expect(session.window.deleted == [], "\(said)")
        #expect(session.window.ways == [], "\(said)")
        #expect(await session.router.askedModel == 1, "\(said)")
    }

    @Test("several chosen, none, two by the same name, or a place alone: not here")
    func inDoubt() {
        let several = ListWindow.ofNotes(chosen: ["Mercado", "Ideias soltas"]), none = ListWindow.ofNotes(chosen: [])
        #expect(ItemDeletion("apaga essa nota", on: several.snapshot()) == nil)
        // The folder on the left is chosen, and it is no note.
        #expect(ItemDeletion("apaga essa nota", on: none.snapshot()) == nil)
        #expect(ItemDeletion("apaga a nota apagadas recentemente", on: none.snapshot()) == nil)
        let twins = ListWindow([.init(title: "Lista do mercado"), .init(title: "Mercado antigo")], chosen: ["Mercado antigo"])
        #expect(ItemDeletion("apaga a nota do mercado", on: twins.snapshot()) == nil)
        #expect(ItemDeletion("apaga essa nota", on: twins.snapshot())?.name == "Mercado antigo")
        // Of two lists, the one on the left holds what is listed on the right.
        let nested = ListWindow.ofNotes()
        nested.placesSayMore = true
        #expect(ItemDeletion("apaga essa nota", on: nested.snapshot())?.name == "Mercado")
        // What a page lists, and a window that asks something, are for the model.
        for change in [{ $0.isAPage = true }, { $0.isAsking = true }] as [(ListWindow) -> Void] {
            let window = ListWindow.ofNotes()
            change(window)
            #expect(ItemDeletion("apaga essa nota", on: window.snapshot()) == nil)
        }
        // "Mãe" may be who is spoken to, or the other note.
        let family = ListWindow([.init(title: "Mãe"), .init(title: "Mercado")], chosen: ["Mercado"])
        #expect(ItemDeletion("apaga a nota mãe", on: family.snapshot()) == nil)
        #expect(ItemDeletion("apaga essa nota agora", on: family.snapshot())?.name == "Mercado")
        // "Às 3" is no part of a name.
        let times = ListWindow(ListWindow.reminders, [.init(title: "Festa dia 3"), .init(title: "Mercado")], chosen: ["Mercado"])
        #expect(ItemDeletion("apaga o lembrete das 3", on: times.snapshot()) == nil)
        #expect(ItemDeletion("apaga o lembrete da festa", on: times.snapshot())?.name == "Festa dia 3")
    }

    @Test("a name that is only a part of what was read halfway is asked about")
    func readHalfway() async {
        for (said, asks) in [("apaga a nota das ideias", true), ("apaga a nota ideias soltas", false), ("apaga essa nota", false)] {
            let window = ListWindow.ofNotes()
            window.isCut = true
            let session = Session(window, answers: .deny())
            await session.say(said)
            #expect(await session.questions == (asks ? [localizedText("Apagar a nota “Ideias soltas”?", "Delete the note “Ideias soltas”?")] : []), "\(said)")
            #expect(window.deleted.isEmpty == asks, "\(said)")
        }
    }

    @Test("the list is all it needs of the screen, and no draft of a model is paid for meanwhile")
    func noModelMeanwhile() async throws {
        let events = SpeculationEvents(), model = FakeGeneratorProvider(events: [.textDelta("done\n")]), screen = ListWindow.ofNotes().snapshot()
        var router = TurnRouterEngine(generator: model, plannerSpeculationEnabled: true)
        router.onSpeculation = { events.append($0) }
        let context = RoutingContext(snapshot: screen, sessionOpen: true, snapshotGeneration: 7), words = LoopTestFixtures.asked("Apaga essa nota")
        var unfinished = words.paused
        unfinished.isFinal = false
        #expect(router.screenNeed(words, context: context) == .tree)
        #expect(router.needsNoModel(words, on: screen, context: context))
        let prepared = await router.speculate(transcript: unfinished, context: context)
        _ = try await router.route(transcript: words, context: context, preparedRoute: prepared)
        #expect(events.all == [.skipped(.localRoute)])
        #expect(model.recordedRequests().isEmpty)
    }

    // MARK: - How

    @Test("what the cell of the line offers is the line's own")
    func byTheCell() async {
        let window = ListWindow.ofNotes()
        window.isOfferedByTheCell = true
        await Session(window).say("apaga essa nota")
        #expect(window.ways == ["Mercado: lixo"])
        #expect(window.deleted == ["Mercado"])
    }

    @Test("the menu is pressed only while the very item is the one chosen")
    func theChoiceMoved() async {
        let window = ListWindow([.init(title: "Um"), .init(title: "Dois")], chosen: ["Dois"])
        window.menu = ["Apagar Nota"]
        let executor = ActionExecutor(input: window.input, applications: FakeApplicationController(runningApplications: [window.reader.app]),
                                      accessibility: window.reader, menuCommand: window)
        for (index, presses) in [(0, false), (1, true)] {
            let line = window.snapshot().elements.filter { $0.role == .row && $0.frame?.minX == 200 }[index]
            let done = await executor.executeStep(LoopTestFixtures.step(.performElementAction(line.id, name: "Menu:Delete note")), approvedTarget: line)
            #expect((done.outcome == .success) == presses)
            #expect(done.effectApplied == presses)
            #expect(window.ways.isEmpty != presses)
        }
    }

    @Test("the command of the menu, when the line has no way of its own")
    func byTheMenu() async {
        for (app, menu, said) in [(ListWindow.reminders, "Apagar", "joga fora esse lembrete"), (ListWindow.finder, "Mover para o Lixo", "remove esse arquivo"), (ListWindow.mail, "Delete", "exclui essa mensagem"),
                                  (ListWindow.reminders, "Delete Reminder", "delete this reminder")] {
            let window = ListWindow(app, [.init(title: "Um"), .init(title: "Dois"), .init(title: "Três")], chosen: ["Dois"])
            (window.menu, window.isInTheText) = ([menu], false)
            let session = Session(window)
            await session.say(said)
            #expect(window.deleted == ["Dois"], "\(said)")
            #expect(window.ways == ["menu \(menu)"], "\(said)")
            #expect(await session.questions == [])
        }
    }

    @Test("with the cursor in the text, a bare \"Apagar\" of the menu is about the text")
    func theMenuBesideAText() async {
        for (menu, goes) in [("Apagar", false), ("Delete", false), ("Apagar Nota", true), ("Mover para o Lixo", true)] {
            let window = ListWindow([.init(title: "Um"), .init(title: "Dois")], chosen: ["Dois"])
            window.menu = [menu]
            let session = Session(window)
            await session.say("apaga essa nota")
            #expect(window.deleted == (goes ? ["Dois"] : []), "\(menu)")
            #expect(window.ways == (goes ? ["menu \(menu)"] : []), "\(menu)")
            if !goes { #expect(await session.shown.last { !$0.isEmpty } == SpokenMessages.itemNotDeleted(.listed(by: ListWindow.notes), name: "Dois")) }
        }
    }

    @Test("the key comes last, and only with the focus in the list")
    func byTheKey() async {
        for isInTheText in [false, true] {
            let window = ListWindow([.init(title: "Um"), .init(title: "Dois")], chosen: ["Dois"])
            window.isInTheText = isInTheText
            let session = Session(window)
            await session.say("apaga essa nota")
            #expect(window.deleted == (isInTheText ? [] : ["Dois"]))
            #expect(window.ways == (isInTheText ? [] : ["tecla"]))
        }
    }

    @Test("one that is not chosen is chosen first, for what only takes the chosen one")
    func choosingFirst() async {
        for (menu, way) in [(["Apagar"], "menu Apagar"), ([], "tecla")] {
            let window = ListWindow(["Um", "Dois", "Três"].map { .init(title: $0, actions: ["AXPress"]) }, chosen: ["Um"])
            window.menu = menu
            let session = Session(window)
            await session.say("apaga a nota três")
            #expect(window.ways == ["escolhe Três", way])
            #expect(window.deleted == ["Três"])
            #expect(await session.questions == [])
        }
    }

    @Test("one press and no more, whatever comes of it")
    func onlyOnce() async {
        let slow = ListWindow.ofNotes()
        (slow.delay, slow.menu) = (6, ["Apagar Nota"])
        let session = Session(slow)
        await session.say("apaga essa nota")
        #expect(slow.deleted == ["Mercado"])
        #expect(slow.ways == ["Mercado: lixo"])

        // Nothing came of it: another way could take the next one of the list.
        let stuck = ListWindow.ofNotes()
        (stuck.isStuck, stuck.menu) = (true, ["Apagar Nota"])
        let failed = Session(stuck)
        await failed.say("apaga essa nota")
        #expect(stuck.ways == ["Mercado: lixo"])
        #expect(await failed.shown.last { !$0.isEmpty } == SpokenMessages.itemNotDeleted(.listed(by: ListWindow.notes), name: "Mercado"))

        // A list that is not there any more, on a reading that came cut, proves nothing.
        let cut = ListWindow.ofNotes()
        (cut.isStuck, cut.losesTheLines) = (true, true)
        let unproven = Session(cut)
        await unproven.say("apaga essa nota")
        #expect(await unproven.shown.last { !$0.isEmpty } == SpokenMessages.itemNotDeleted(.listed(by: ListWindow.notes), name: "Mercado"))

        // The menu took it and never answered.
        let quiet = ListWindow([.init(title: "Um"), .init(title: "Dois")], chosen: ["Dois"])
        (quiet.menu, quiet.isUnanswered, quiet.isInTheText) = (["Apagar"], true, false)
        await Session(quiet).say("apaga essa nota")
        #expect(quiet.ways == ["menu Apagar"])
        #expect(quiet.deleted == ["Dois"])
    }

    @Test("where the window has no place for deleted things, the application's own undo is told when it offers one")
    func undo() async {
        for (undo, canUndo) in [("Desfazer Apagar Lembrete", true), ("Undo Delete Reminder", true), ("Desfazer Digitação", false), (nil, false)] as [(String?, Bool)] {
            let window = ListWindow(ListWindow.reminders, [.init(title: "Um"), .init(title: "Dois")], chosen: ["Dois"])
            (window.places, window.place, window.menu, window.undo, window.isInTheText) = (["Hoje", "Casa"], "Casa", ["Apagar"], undo, false)
            let session = Session(window)
            await session.say("apaga esse lembrete")
            #expect(window.deleted == ["Dois"])
            let said = SpokenMessages.itemDeleted(.listed(by: ListWindow.reminders), name: "Dois", place: nil, canUndo: canUndo)
            #expect(said.contains(HostSystem.current == .mac ? "⌘Z" : "Ctrl+Z") == canUndo)
            #expect(await session.shown.last { !$0.isEmpty } == said, "\(undo ?? "nada")")
        }
    }

    @Test("a name that holds something private is not said")
    func privateName() {
        let kind = AskedDeletion.Kind.listed(by: ListWindow.notes)
        for (language, plain, hidden) in [("pt-BR", "Apaguei a nota “Mercado”.", "Apaguei a nota."), ("en-US", "Deleted the note “Mercado”.", "Deleted the note.")] {
            #expect(SpokenMessages.itemDeleted(kind, name: "Mercado", place: nil, preferredLanguages: [language]) == plain)
            #expect(SpokenMessages.itemDeleted(kind, name: "Cartão 4111 1111 1111 1111", place: nil, preferredLanguages: [language]) == hidden)
        }
        #expect(SpokenMessages.itemDeleted(kind, name: "Mercado", place: "Apagadas", preferredLanguages: ["pt-BR"]) == "Apaguei a nota “Mercado”. Ela está em “Apagadas”.")
        #expect(SpokenMessages.itemDeleted(nil, name: nil, place: "Lixo", preferredLanguages: ["pt-BR"]) == "Apaguei o item. Ele está em “Lixo”.")
        for (messages, language, said) in [(3, "pt-BR", "Apaguei a conversa “Fatura”, com 3 mensagens. Ela está em “Lixo”."), (3, "en-US", "Deleted the conversation “Fatura”, with 3 messages. It is in “Lixo”."),
                                           (0, "pt-BR", "Apaguei a conversa “Fatura”, com todas as mensagens dela. Ela está em “Lixo”.")] {
            #expect(SpokenMessages.itemDeleted(.listed(by: ListWindow.mail), name: "Fatura", messages: messages, place: "Lixo", preferredLanguages: [language]) == said)
        }
        #expect(SpokenMessages.itemDeleted(kind, name: "Mercado", place: "Trash", preferredLanguages: ["en-US"]) == "Deleted the note “Mercado”. It is in “Trash”.")
        // What went for good stays nowhere, and nothing brings it back.
        for (language, one, several, aloud) in [
            ("pt-BR", "Apaguei para sempre a nota “Mercado”.", "Apaguei para sempre a conversa “Fatura”, com 3 mensagens.", "Apaguei para sempre a conversa."),
            ("en-US", "Deleted the note “Mercado” forever.", "Deleted the conversation “Fatura”, with 3 messages, forever.", "Deleted the conversation forever."),
        ] {
            #expect(SpokenMessages.itemDeleted(kind, name: "Mercado", place: "Lixo", canUndo: true, isForGood: true, preferredLanguages: [language]) == one)
            for (isSpoken, said) in [(false, several), (true, aloud)] {
                #expect(SpokenMessages.itemDeleted(.listed(by: ListWindow.mail), name: "Fatura", messages: 3, place: "Lixo", isForGood: true, isSpoken: isSpoken, preferredLanguages: [language]) == said)
            }
        }
    }

    @Test("the place where it stays is told although it only shows up then")
    func thePlaceComesLater() async {
        let window = ListWindow.ofNotes()
        window.placeComesLater = true
        let session = Session(window)
        await session.say("apaga essa nota")
        #expect(await session.shown.last { !$0.isEmpty } == SpokenMessages.itemDeleted(.listed(by: ListWindow.notes), name: "Mercado", place: "Apagadas Recentemente"))
    }

    @Test("what the application asks is the person's to answer")
    func itsOwnQuestion() async {
        let window = ListWindow.ofNotes()
        window.asks = true
        let session = Session(window)
        await session.say("apaga essa nota")
        #expect(window.ways == ["Mercado: lixo"])
        #expect(window.deleted == [])
        #expect(await session.shown.last { !$0.isEmpty } == SpokenMessages.itemAskedAboutByItsApplication(ListWindow.notes))
    }

    // MARK: - When it asks

    @Test("from where deleted things stay it asks, whoever asks for it")
    func forGood() async {
        for approves in [false, true] {
            for isInTheTitle in [false, true] {
                let window = ListWindow.ofNotes()
                if isInTheTitle { (window.title, window.places) = ("Apagadas Recentemente — 3 notas", ["Notas"]) } else { window.place = "Apagadas Recentemente" }
                let session = Session(window, answers: approves ? .approve() : .deny())
                await session.say("apaga essa nota")
                #expect(await session.questions == [localizedText("Apagar para sempre a nota “Mercado”?", "Delete the note “Mercado” forever?")])
                #expect(window.deleted == (approves ? ["Mercado"] : []))
            }
        }
    }

    @Test("with sound coming out of the Mac and no shortcut held, it asks as for any deletion")
    func overSound() async {
        for (byShortcut, sound, asks) in [(true, false, false), (true, true, false), (false, true, true)] {
            let session = Session(.ofNotes(), answers: .deny(), sound: sound)
            await session.say("apaga essa nota", byShortcut: byShortcut)
            #expect(await session.questions == (asks ? [localizedText("Apagar a nota “Mercado”?", "Delete the note “Mercado”?")] : []), "\(byShortcut) \(sound)")
            #expect(session.window.deleted == (asks ? [] : ["Mercado"]), "\(byShortcut) \(sound)")
        }
    }

    @Test("one yes is for the item, by whatever way it goes")
    func oneYes() async {
        // The menu has no such command, and the key is what is left.
        let window = ListWindow([.init(title: "Um"), .init(title: "Dois")], chosen: ["Dois"])
        window.isInTheText = false
        let session = Session(window, sound: true)
        await session.say("apaga essa nota", byShortcut: false)
        #expect(await session.questions == [localizedText("Apagar a nota “Dois”?", "Delete the note “Dois”?")])
        #expect(window.deleted == ["Dois"])
    }

    // MARK: - The yes is for that item

    /// A mailbox with three messages, the first one chosen, and the focus in the list.
    private func mailbox(_ place: String = "Entrada", menu: [String] = []) -> ListWindow {
        let window = ListWindow(ListWindow.mail, ["Fatura", "Convite", "Recibo"].map { .init(title: $0) }, chosen: ["Fatura"])
        (window.places, window.place, window.menu, window.isInTheText) = (["Entrada", "Lixo"], place, menu, false)
        return window
    }

    @Test("another one chosen while the question waits stays, by the menu and by the key", arguments: [["Apagar"], []], [true, false])
    func anotherIsChosenMeanwhile(_ menu: [String], _ isInTheTrash: Bool) async {
        let window = mailbox(isInTheTrash ? "Lixo" : "Entrada", menu: menu)
        let session = Session(window, sound: !isInTheTrash, meanwhile: [0: { $0.chosen = ["Convite"] }])
        await session.say("apaga essa mensagem", byShortcut: isInTheTrash)
        #expect(await session.questions == [isInTheTrash ? localizedText("Apagar para sempre a mensagem “Fatura”?", "Delete the message “Fatura” forever?")
            : localizedText("Apagar a mensagem “Fatura”?", "Delete the message “Fatura”?")])
        #expect(window.snapshot().elements.isEmpty == false && window.deleted == [])
        #expect(window.ways == [])
        #expect(await session.said == SpokenMessages.targetChanged())
    }

    @Test("so does the next one, when the item leaves by itself", arguments: [["Apagar"], []])
    func theItemLeavesMeanwhile(_ menu: [String]) async {
        let window = mailbox("Lixo", menu: menu)
        let session = Session(window, meanwhile: [0: { ($0.lines, $0.chosen) = (Array($0.lines.dropFirst()), ["Convite"]) }])
        await session.say("apaga essa mensagem")
        _ = window.snapshot()
        #expect(window.deleted == [] && window.ways == [])
        #expect(await session.said == SpokenMessages.targetChanged())
    }

    @Test("one more chosen beside it: nothing goes", arguments: [["Apagar"], []])
    func oneMoreIsChosen(_ menu: [String]) async {
        let window = mailbox("Lixo", menu: menu)
        let session = Session(window, meanwhile: [0: { $0.chosen = ["Fatura", "Convite"] }])
        await session.say("apaga essa mensagem")
        _ = window.snapshot()
        #expect(window.deleted == [] && window.ways == [])
        #expect(await session.said == SpokenMessages.targetChanged())
    }

    @Test("one more chosen out of sight, which only the list itself knows: nothing goes", arguments: [["Apagar"], []])
    func oneMoreOutOfSight(_ menu: [String]) async {
        for more in [0, 1] {
            let window = mailbox(menu: menu), session = Session(window)
            window.change { $0.chosenOutOfSight = more }
            await session.say("apaga essa mensagem")
            _ = window.snapshot()
            #expect(window.deleted == (more == 0 ? ["Fatura"] : []) && window.ways.isEmpty == (more == 1), "\(more) \(window.ways)")
            #expect(await (session.said == SpokenMessages.targetChanged()) == (more == 1))
        }
    }

    @Test("two messages of the same person are told by the rest of the line", arguments: [true, false])
    func twoOfTheSamePerson(_ isAsked: Bool) async {
        @Sendable func message(_ subject: String, _ time: String) -> ListWindow.Line { .init(title: "Ana", more: [time, subject], actions: [ListWindow.lixo]) }
        // The very same line and name, and another message: this one is not what was asked about.
        let window = ListWindow(ListWindow.mail, [message("Fatura", "10:32"), .init(title: "Beto", more: ["9:10", "Convite"])], chosen: ["Ana"])
        (window.reusesItsLines, window.isInTheText, window.places) = (true, false, ["Entrada", "Lixo"])
        let session = Session(window, sound: isAsked, meanwhile: [0: { $0.lines[0] = message("Oferta", "11:47") }])
        await session.say("apaga essa mensagem", byShortcut: !isAsked)
        _ = window.snapshot()
        #expect(window.deleted == [] && window.ways == [])
        #expect(await session.said == SpokenMessages.targetChanged())
        // Only the time went on: it is the same one.
        let same = ListWindow(ListWindow.mail, [message("Fatura", "agora"), .init(title: "Beto", more: ["9:10", "Convite"])], chosen: ["Ana"])
        (same.isInTheText, same.places) = (false, ["Entrada", "Lixo"])
        await Session(same, sound: isAsked, meanwhile: [0: { $0.lines[0] = message("Fatura", "há 1 min") }]).say("apaga essa mensagem", byShortcut: !isAsked)
        #expect(same.deleted == ["Ana"])
    }

    @Test("the line of a conversation takes all of its messages, and the notice says how many", arguments: [
        ([(.button, "AXButton", "3 mensagens", nil)], 3), ([(.button, "AXButton", "12", nil)], 12), ([(.other, "AXDisclosureTriangle", nil, nil), (.staticText, "AXStaticText", nil, "4")], 4),
        ([(.other, "AXDisclosureTriangle", nil, nil)], 0), ([(.staticText, "AXStaticText", nil, "4")], nil), ([(.button, "AXButton", "1", nil)], nil), ([], nil),
    ] as [([(ElementRole, String, String?, String?)], Int?)])
    func aConversation(_ parts: [(ElementRole, String, String?, String?)], _ messages: Int?) async {
        let window = mailbox(menu: ["Apagar"])
        window.conversation = parts.map { (role: $0.0, raw: $0.1, label: $0.2, value: $0.3) }
        let session = Session(window)
        await session.say("apaga essa mensagem")
        #expect(window.deleted == ["Fatura"])
        #expect(await session.said == SpokenMessages.itemDeleted(.listed(by: ListWindow.mail), name: "Fatura", messages: messages, place: "Lixo"))
    }

    @Test("a refusal of the menu does not become the key for another one")
    func theMenuRefusesAndAnotherIsChosen() async {
        // No question at all: the shortcut was held. The choice moves right before the menu, which has no such command.
        let window = mailbox(), session = Session(window, meanwhile: [0: { $0.chosen = ["Convite"] }])
        await session.say("apaga essa mensagem")
        _ = window.snapshot()
        #expect(window.deleted == [] && window.ways == [])
        #expect(await session.said == SpokenMessages.targetChanged())
    }

    @Test("nor when the choice moves while the menu is read, or one more is chosen out of sight", arguments: [false, true])
    func theChoiceMovesDuringTheMenu(_ isOutOfSight: Bool) async {
        let window = mailbox(), session = Session(window)
        window.change { $0.chosenOutOfSight = 0 }
        window.duringTheMenu = { if isOutOfSight { $0.chosenOutOfSight = 1 } else { $0.chosen = ["Convite"] } }
        await session.say("apaga essa mensagem")
        _ = window.snapshot()
        #expect(window.deleted == [] && window.ways == [])
        #expect(await session.said == SpokenMessages.targetChanged())
    }

    @Test("a line that holds another item by then: the item goes from where it is", arguments: [true, false])
    func theLineIsAnothers(_ isAsked: Bool) async {
        let window = ListWindow.ofNotes()
        window.reusesItsLines = true
        // One more arrives from the phone, and every line goes one place down.
        let session = Session(window, sound: isAsked, meanwhile: [0: { $0.lines.insert(.init(title: "Chegou agora", actions: [ListWindow.lixo]), at: 0) }])
        await session.say("apaga essa nota", byShortcut: !isAsked)
        #expect(await session.questions.count == (isAsked ? 1 : 0))
        #expect(window.deleted == ["Mercado"])
        #expect(window.ways == ["Mercado: lixo"])
    }

    @Test("a line that holds another item, and the item is nowhere: nothing goes", arguments: [true, false])
    func theItemIsNowhere(_ isAsked: Bool) async {
        let window = ListWindow.ofNotes()
        window.reusesItsLines = true
        window.menu = ["Apagar Nota"]
        let session = Session(window, sound: isAsked, meanwhile: [0: { ($0.lines[1].title, $0.chosen) = ("Outra coisa", ["Outra coisa"]) }])
        await session.say("apaga essa nota", byShortcut: !isAsked)
        _ = window.snapshot()
        #expect(window.deleted == [] && window.ways == [])
        #expect(await session.said == SpokenMessages.targetChanged())
    }

    @Test("the key a model asked for is for the one of the question too", arguments: [true, false])
    func theModelsKeyAndAnotherChosen(_ clicksFirst: Bool) async throws {
        let window = mailbox("Lixo")
        for index in window.lines.indices { window.lines[index].actions = ["AXPress"] }
        window.change { _ in }
        let row = try #require(window.snapshot().elements.first { $0.role == .row && $0.frame?.minX == 200 })
        let key = LoopTestFixtures.step(.press(try KeyCombo(key: "delete")))
        let steps = (clicksFirst ? [LoopTestFixtures.step(.performElementAction(row.id, name: "AXPress"))] : []) + [key]
        let session = Session(window, steps: steps, meanwhile: [clicksFirst ? 1 : 0: { $0.chosen = ["Convite"] }])
        await session.say("apaga essa mensagem")
        _ = window.snapshot()
        #expect(await session.questions.count == 1)
        #expect(window.deleted == [] && !window.ways.contains("tecla"))
        #expect(await session.said == SpokenMessages.targetChanged())
    }

    @Test("the yes to a model's key is for as many as the question told, out of sight too", arguments: [(0, 0), (0, 1), (1, 1), (1, 0), (1, 2)])
    func theYesIsForSoMany(_ before: Int, _ after: Int) async throws {
        let window = mailbox("Lixo"), key = LoopTestFixtures.step(.press(try KeyCombo(key: "delete")))
        window.change { $0.chosenOutOfSight = before }
        let session = Session(window, steps: [key], meanwhile: [0: { $0.chosenOutOfSight = after }])
        await session.say("apaga essa mensagem")
        _ = window.snapshot()
        #expect(await session.questions == [before == 0 ? localizedText("Apagar para sempre a mensagem “Fatura”?", "Delete the message “Fatura” forever?")
            : localizedText("Apagar para sempre a mensagem “Fatura” e mais 1 item?", "Delete the message “Fatura” and 1 more item forever?")])
        #expect(window.ways == (before == after ? ["tecla"] : []), "\(before) \(after)")
        #expect(await (session.said == SpokenMessages.targetChanged()) == (before != after), "\(before) \(after)")
    }

    @Test("with no question, only the line is looked at again before it goes, however long the list is")
    func whatItCosts() async {
        let window = ListWindow((0..<200).map { .init(title: "Nota \($0)", actions: [ListWindow.lixo]) }, chosen: ["Nota 7"])
        await Session(window).say("apaga essa nota")
        #expect(window.deleted == ["Nota 7"])
        // The screen once, to know which one it is; then the line that is acted on and the three texts in it.
        let cost = window.reader.withState(\.beforeTheFirstEffect)
        #expect(cost?.snapshots == 1 && cost?.looks == 4, "\(String(describing: cost))")
    }

    // MARK: - Which one, among icons

    /// Files as icons: pictures that are neither lines nor cells, with the name in the picture or in a text under it.
    private func icons(_ names: [String], chosen: String, namesAreApart: Bool = false, isCut: Bool = false) -> AccessibilitySnapshot {
        var elements = [ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", frame: Rect(x: 0, y: 0, width: 900, height: 600)),
                        ScreenElement(id: ElementID(rawValue: "l"), role: .list, rawRole: "AXList", frame: Rect(x: 200, y: 40, width: 700, height: 560), isFocused: true,
                                      parent: ElementID(rawValue: "w"), depth: 1)]
        for (index, name) in names.enumerated() {
            let frame = Rect(x: Double(220 + index * 120), y: 60, width: 100, height: 100), id = ElementID(rawValue: "i\(index)")
            elements.append(ScreenElement(id: id, role: namesAreApart ? .group : .image, rawRole: namesAreApart ? "AXGroup" : "AXImage", label: namesAreApart ? nil : name,
                                          frame: frame, isSelected: name == chosen, actions: ["AXOpen"], parent: ElementID(rawValue: "l"), depth: 2))
            guard namesAreApart else { continue }
            elements.append(ScreenElement(id: ElementID(rawValue: "t\(index)"), role: .staticText, rawRole: "AXStaticText", value: name,
                                          frame: Rect(x: frame.minX, y: 162, width: 100, height: 16), parent: id, depth: 3))
        }
        return AccessibilitySnapshot(app: ListWindow.finder, windowTitle: "Documentos", elements: elements, capturedAt: Date(timeIntervalSince1970: 0), truncated: isCut)
    }

    @Test("a file is told from the others beside it, whatever they are made of", arguments: [false, true])
    func amongIcons(_ namesAreApart: Bool) {
        let screen = icons(["Relatório.pdf", "Relatório final.pdf", "Notas.txt"], chosen: "Relatório final.pdf", namesAreApart: namesAreApart)
        #expect(ItemDeletion("apaga o arquivo relatório", on: screen)?.name == "Relatório.pdf")
        #expect(ItemDeletion("apaga o arquivo relatório final", on: screen)?.name == "Relatório final.pdf")
        #expect(ItemDeletion("apaga esse arquivo", on: screen)?.name == "Relatório final.pdf")
        // A list that hides the endings: the whole name still finds it, and another word is no ending.
        let hidden = icons(["Relatório", "Notas"], chosen: "Notas", namesAreApart: namesAreApart)
        #expect(ItemDeletion("apaga o arquivo relatório.pdf", on: hidden)?.name == "Relatório")
        #expect(ItemDeletion("apaga o arquivo relatório final", on: hidden) == nil)
        // Two that fit as much: the model reads it.
        let two = icons(["Relatório novo.pdf", "Relatório final.pdf"], chosen: "Relatório final.pdf", namesAreApart: namesAreApart)
        #expect(ItemDeletion("apaga o arquivo relatório", on: two) == nil)
    }

    @Test("a file that is only not chosen any more did not go")
    func anIconLetGo() throws {
        let before = icons(["Um.pdf", "Dois.pdf"], chosen: "Dois.pdf"), deletion = try #require(ItemDeletion("apaga esse arquivo", on: before))
        for chosen in ["Um.pdf", ""] { #expect(!deletion.isGone(from: icons(["Um.pdf", "Dois.pdf"], chosen: chosen)), "\(chosen)") }
        for chosen in ["Um.pdf", ""] { #expect(deletion.isGone(from: icons(["Um.pdf"], chosen: chosen)), "\(chosen)") }
    }

    // MARK: - What they call it

    /// The focus is in the list, which is what "isso" and "esse item" need. Beside a text they are about the text.
    private func listing(_ app: AppRef, _ titles: [String] = ["Contrato", "Mercado"], chosen: String = "Mercado", isInTheText: Bool = false) -> ListWindow {
        let window = ListWindow(app, titles.map { .init(title: $0, actions: [ListWindow.lixo]) }, chosen: [chosen])
        window.isInTheText = isInTheText
        if app == ListWindow.unknown { (window.title, window.places, window.place) = ("Mural", ["Tudo", "Casa"], "Tudo") }
        return window
    }

    @Test("a thing that the application does not list is not the line it is in", arguments: [
        ("apaga esse PDF", ListWindow.notes), ("apaga essa planilha", ListWindow.notes), ("apaga esse documento", ListWindow.mail), ("apaga esse arquivo", ListWindow.mail),
        ("delete this file", ListWindow.notes), ("apaga essa nota", ListWindow.finder), ("apaga esse lembrete", ListWindow.finder), ("apaga essa conversa", ListWindow.finder),
        ("apaga esse contato", ListWindow.finder), ("apaga a nota do mercado", ListWindow.finder), ("apaga essa foto", ListWindow.chat), ("apaga esse áudio", ListWindow.chat),
        ("apaga esse vídeo", ListWindow.chat), ("apaga essa mensagem", ListWindow.chat), ("apaga esse item", ListWindow.chat), ("apaga isso", ListWindow.chat),
        // Nobody knows what this one lists, and nothing in it says so.
        ("apaga essa nota", ListWindow.unknown), ("apaga essa mensagem", ListWindow.unknown), ("apaga essa foto", ListWindow.unknown),
    ])
    func notWhatIsListed(_ said: String, _ app: AppRef) async {
        let session = Session(listing(app))
        await session.say(said)
        _ = session.window.snapshot()
        #expect(session.window.deleted == [] && session.window.ways == [], "\(said) \(app.name)")
        #expect(await session.router.askedModel == 1, "\(said) \(app.name)")
        #expect(await session.questions == [], "\(said) \(app.name)")
    }

    @Test("what the application lists is, by any of its names", arguments: [
        ("apaga esse documento", ListWindow.finder, "o arquivo"), ("apaga esse PDF", ListWindow.finder, "o arquivo"), ("apaga essa pasta", ListWindow.finder, "a pasta"),
        ("apaga essa foto", ListWindow.finder, "a foto"), ("apaga essa planilha", ListWindow.finder, "o arquivo"), ("apaga esse item", ListWindow.finder, "o item"), ("apaga isso", ListWindow.finder, "o item"),
        ("apaga essa tarefa", ListWindow.reminders, "o lembrete"), ("apaga esse e-mail", ListWindow.mail, "a mensagem"), ("apaga esse item", ListWindow.notes, "a nota"), ("apaga isso", ListWindow.notes, "a nota"),
        ("apaga essa conversa", ListWindow.chat, "a conversa"),
    ])
    func whatIsListed(_ said: String, _ app: AppRef, _ called: String) async throws {
        let deletion = try #require(ItemDeletion(said, on: listing(app).snapshot()), "\(said) \(app.name)")
        #expect(deletion.name == "Mercado")
        #expect(deletion.failedMessage(preferredLanguages: ["pt-BR"]) == "Não consegui apagar \(called) “Mercado”.")
    }

    @Test("a file that is something else by its ending is not the one they mean")
    func anotherKindOfFile() async throws {
        let screen = listing(ListWindow.finder, ["Praia.png", "Gastos.xlsx"], chosen: "Gastos.xlsx").snapshot()
        for said in ["apaga essa foto", "apaga o áudio", "apaga esse PDF", "apaga essa pasta", "erase this photo"] { #expect(ItemDeletion(said, on: screen) == nil, "\(said)") }
        for said in ["apaga essa planilha", "apaga esse arquivo", "apaga esse item", "delete this document"] { #expect(ItemDeletion(said, on: screen)?.name == "Gastos.xlsx", "\(said)") }
        #expect(ItemDeletion("apaga a foto praia", on: screen)?.name == "Praia.png")
        // Nor for the key of a model, which chose the wrong one.
        let row = try #require(screen.elements.first { $0.role == .row && $0.isSelected && $0.frame?.minX == 200 })
        #expect(!ItemDeletion.mayBeOf("apaga essa foto", theLineWith: row, on: screen) && ItemDeletion.mayBeOf("apaga essa planilha", theLineWith: row, on: screen))
    }

    @Test("\"esse item\", with the cursor in the text of the note, is a line of it", arguments: ["apaga esse item", "apaga isso", "apaga o item mercado", "delete this item"])
    func anItemOfTheText(_ said: String) async {
        let session = Session(listing(ListWindow.notes, isInTheText: true))
        await session.say(said)
        #expect(session.window.ways == [], "\(said)")
        #expect(await session.router.askedModel == 1, "\(said)")
    }

    @Test("with the focus on neither the list nor a text, only what is called by its kind is settled here")
    func theFocusIsElsewhere() {
        let window = listing(ListWindow.notes)
        window.focusedOn = "places"
        for said in ["apaga esse item", "apaga isso", "apaga o item mercado"] { #expect(ItemDeletion(said, on: window.snapshot()) == nil, "\(said)") }
        #expect(ItemDeletion("apaga essa nota", on: window.snapshot())?.name == "Mercado")
        window.focusedOn = nil
        #expect(ItemDeletion("apaga esse item", on: window.snapshot())?.name == "Mercado")
    }

    @Test("an item is told by the whole of its name")
    func anItemByName() {
        let screen = listing(ListWindow.notes, ["Pão de queijo", "Mercado"]).snapshot()
        #expect(ItemDeletion("apaga o item pão", on: screen) == nil)
        #expect(ItemDeletion("apaga o item pão de queijo", on: screen)?.name == "Pão de queijo")
        #expect(ItemDeletion("apaga a nota do pão", on: screen)?.name == "Pão de queijo")
    }

    @Test("where nobody knows what is listed, the place or the command has to say it", arguments: ["title", "place", "command"])
    func thePlaceSaysIt(_ what: String) {
        for (said, isIt) in [("apaga essa tarefa", true), ("apaga essa nota", false), ("apaga esse PDF", false)] {
            let window = listing(ListWindow.unknown)
            (window.places, window.place) = (["Tudo", "Minhas tarefas"], what == "place" ? "Minhas tarefas" : "Tudo")
            if what == "title" { window.title = "Tarefas de hoje" }
            window.lines[1].actions = [what == "command" ? "Name:Apagar tarefa\nTarget:0x0\nSelector:(null)" : ListWindow.lixo]
            #expect((ItemDeletion(said, on: window.snapshot()) != nil) == isIt, "\(what) \(said)")
        }
    }

    @Test("a chat nobody knows, by what its window says, loses no conversation for an item of it")
    func anUnknownChat() {
        let window = listing(ListWindow.unknown)
        (window.places, window.place) = (["Tudo", "Conversas"], "Conversas")
        #expect(ItemDeletion("apaga essa conversa", on: window.snapshot())?.name == "Mercado")
        for said in ["apaga esse item", "apaga isso", "apaga essa mensagem", "apaga essa foto"] { #expect(ItemDeletion(said, on: window.snapshot()) == nil, "\(said)") }
    }

    // MARK: - The one they point at

    @Test("\"essa nota do mercado\" is the one that is open, not the one of that very name", arguments: [
        ("apaga essa nota do mercado", "Lista do mercado", "Lista do mercado"), ("delete this mercado note", "Lista do mercado", "Lista do mercado"), ("apaga essa nota aí do mercado", "Lista do mercado", "Lista do mercado"),
        ("apaga essa nota mercado", "Mercado", "Mercado"), ("apaga a nota do mercado", "Lista do mercado", "Mercado"),
        // The one that is open is another: the model reads it.
        ("apaga essa nota do mercado", "Compras de sábado", nil), ("apaga esta nota mercado", "Compras de sábado", nil),
        // Two notes.
        ("apaga essa nota e a do mercado", "Compras de sábado", nil), ("apaga essa nota e a do mercado", "Lista do mercado", nil), ("apaga a do mercado e essa nota", "Lista do mercado", nil),
        ("apaga a nota do mercado e a de sábado", "Compras de sábado", nil), ("delete this note and the mercado one", "Mercado", nil),
    ] as [(String, String, String?)])
    func thePointedOne(_ said: String, _ chosen: String, _ goes: String?) async {
        let session = Session(listing(ListWindow.notes, ["Mercado", "Lista do mercado", "Compras de sábado"], chosen: chosen, isInTheText: true))
        await session.say(said)
        #expect(session.window.deleted == (goes.map { [$0] } ?? []), "\(said)")
        #expect(await session.router.askedModel == (goes == nil ? 1 : 0), "\(said)")
        #expect(await session.questions == [])
    }

    // MARK: - Where nobody knows of a way back

    @Test("an application that may keep nothing asks once, by the name of the item", arguments: ["own", "menu", "key"])
    func mayKeepNothing(_ way: String) async {
        for isInSight in [false, true] {
            let window = ListWindow(ListWindow.unknown, ["Um", "Dois"].map { .init(title: $0, actions: way == "own" ? ["Apagar"] : []) }, chosen: ["Dois"])
            (window.places, window.place, window.isInTheText) = (isInSight ? ["Tudo", "Lixeira"] : ["Tudo", "Casa"], "Tudo", false)
            if way == "menu" { window.menu = ["Apagar"] }
            let session = Session(window)
            await session.say("apaga esse item")
            let questions = await session.questions
            #expect(questions.count == (isInSight ? 0 : 1), "\(way) \(questions)")
            #expect(questions.allSatisfy { $0.contains("“Dois”") && !$0.contains("para sempre") && !$0.contains("forever") }, "\(questions)")
            #expect(window.deleted == ["Dois"], "\(way)")
        }
    }

    @Test("a line called \"Lixo\" is no place where things stay")
    func aLineByThatName() async {
        let session = Session(listing(ListWindow.unknown, ["Lixo", "Dois"], chosen: "Dois"), answers: .deny())
        await session.say("apaga esse item")
        #expect(await session.questions.count == 1)
        #expect(session.window.deleted == [])
    }

    @Test("the doubt about which one is asked before it goes, not before it is chosen")
    func inDoubtOnceChosen() async {
        for approves in [false, true] {
            let window = ListWindow(["Ideias", "Lista do mercado"].map { .init(title: $0, actions: ["AXPress"]) }, chosen: ["Ideias"])
            (window.isInTheText, window.isCut, window.menu) = (false, true, ["Apagar Nota"])
            let session = Session(window, answers: approves ? .approve() : .deny())
            await session.say("apaga a nota do mercado")
            #expect(await session.questions == [localizedText("Apagar a nota “Lista do mercado”?", "Delete the note “Lista do mercado”?")])
            #expect(window.ways == ["escolhe Lista do mercado"] + (approves ? ["menu Apagar Nota"] : []))
            #expect(window.deleted == (approves ? ["Lista do mercado"] : []))
        }
    }

    // MARK: - A model's plan

    /// What a model answered for the person: a click on the line of the note, and the key. The cursor stays in the text, where the key takes a letter.
    private func plan(_ window: ListWindow, line: Int) throws -> [ActionStep] {
        let row = window.snapshot().elements.filter { $0.role == .row && $0.frame?.minX == 200 }[line]
        return [LoopTestFixtures.step(.performElementAction(row.id, name: "AXPress")), LoopTestFixtures.step(.press(try KeyCombo(key: "delete")))]
    }

    private func notes() -> ListWindow {
        let window = ListWindow(["Um", "Dois"].map { .init(title: $0, actions: ["AXPress", ListWindow.lixo]) }, chosen: ["Um"])
        window.keepsTheCursor = true
        return window
    }

    @Test("the key a model meant for a note goes as the note's own action", arguments: [
        ("apaga a nota que eu acabei de criar", true), ("exclui a nota de ontem", true), ("delete the note I just made", true), ("apaga essa palavra", false), ("apaga essa frase", false),
    ])
    func theModelsKey(_ said: String, _ goes: Bool) async throws {
        let window = notes(), session = Session(window, steps: try plan(window, line: 1))
        await session.say(said)
        _ = window.snapshot()
        #expect(window.ways == ["escolhe Dois"] + (goes ? ["Dois: lixo"] : []), "\(said)")
        #expect(window.deleted == (goes ? ["Dois"] : []), "\(said)")
        #expect(await session.questions == [])
    }

    @Test("the key a model meant for something in the note does not take the note")
    func theModelsKeyForAnotherThing() async throws {
        for said in ["apaga esse PDF", "exclui essa planilha", "apaga esse item"] {
            let window = notes(), session = Session(window, steps: try plan(window, line: 1))
            await session.say(said)
            _ = window.snapshot()
            #expect(window.ways == ["escolhe Dois"] && window.deleted == [], "\(said)")
        }
    }

    @Test("a line that claims the focus takes no key while the cursor is in the text")
    func claimsTheFocus() throws {
        for isInTheText in [true, false] {
            let window = notes()
            window.isInTheText = isInTheText
            let screen = window.snapshot(), row = try #require(screen.elements.first { $0.role == .row && $0.isSelected && $0.frame?.minX == 200 })
            let cell = try #require(screen.elements.first { $0.parent == row.id })
            #expect(cell.isFocused)
            #expect((DeletingKeyGuard.landing(for: cell, in: screen) == nil) == isInTheText)
            #expect((DeletingKeyGuard.landing(for: row, in: screen) == nil) == isInTheText)
            #expect((ItemDeletion("apaga isso", on: screen) == nil) == isInTheText)
        }
    }

    @Test("so does the key alone, for the one that is chosen")
    func theModelsKeyAlone() async throws {
        let window = notes(), session = Session(window, steps: [LoopTestFixtures.step(.press(try KeyCombo(key: "delete")))])
        await session.say("apaga essa nota")
        #expect(window.ways == ["Um: lixo"])
        #expect(await session.questions == [])
    }

    @Test("the doubt of a list read halfway goes with the key, whatever takes its place", arguments: [true, false])
    func theModelsKeyInDoubt(_ clicksFirst: Bool) async throws {
        for (said, asks) in [("apaga a nota do mercado", true), ("apaga a nota lista do mercado", false), ("apaga essa nota", false)] {
            let window = ListWindow(["Ideias", "Lista do mercado"].map { .init(title: $0, actions: ["AXPress", ListWindow.lixo]) }, chosen: ["Lista do mercado"])
            (window.keepsTheCursor, window.isCut) = (true, true)
            let session = Session(window, answers: .deny(), steps: clicksFirst ? try plan(window, line: 1) : [LoopTestFixtures.step(.press(try KeyCombo(key: "delete")))])
            await session.say(said)
            #expect(await session.questions == (asks ? [localizedText("Apagar a nota “Lista do mercado”?", "Delete the note “Lista do mercado”?")] : []), "\(said)")
            #expect(window.deleted.isEmpty == asks, "\(said)")
        }
    }

    @Test("a model that goes through all of them needs a yes")
    func allOfThem() async throws {
        for approves in [false, true] {
            let window = notes(), session = Session(window, answers: approves ? .approve() : .deny(), steps: try plan(window, line: 1))
            await session.say("apaga todas as notas")
            #expect(await session.questions == [localizedText("Apagar a nota “Dois”?", "Delete the note “Dois”?")])
            #expect(window.deleted == (approves ? ["Dois"] : []))
        }
    }

    // MARK: - Lines that say almost the same

    /// Two messages of one bank, on one day and about the same thing. Only how each one begins tells them.
    private func pix(_ place: String = "Lixo", menu: [String] = [], beginnings: [String?] = ["Maria enviou", "João enviou"], date: String = "Ontem") -> ListWindow {
        let lines = zip(["maria", "joao"], beginnings).map { id, beginning in
            ListWindow.Line(title: "Banco", more: [date] + (beginning.map { ["Você recebeu um Pix", $0] } ?? []), id: id)
        }
        let window = ListWindow(ListWindow.mail, lines, chosen: ["maria"])
        (window.places, window.place, window.menu, window.isInTheText) = (["Entrada", "Lixo"], place, menu, false)
        return window
    }

    @Test("another message of the same person, day and subject is another one, by the menu and by the key", arguments: [["Apagar"], []], [true, false])
    func onlyTheBeginningTells(_ menu: [String], _ leaves: Bool) async throws {
        for beginnings in [["Maria enviou", "João enviou"], [nil, nil]] {
            for isByAModel in [false, true] {
                let window = pix(menu: menu, beginnings: beginnings), key = LoopTestFixtures.step(.press(try KeyCombo(key: "delete")))
                let session = Session(window, steps: isByAModel ? [key] : nil, meanwhile: [0: { window in
                    if leaves { window.lines.removeFirst() }
                    window.chosen = ["joao"]
                }])
                await session.say("apaga essa mensagem")
                _ = window.snapshot()
                #expect(await session.questions.count == 1)
                #expect(window.deleted == [] && window.ways == [], "\(beginnings) \(isByAModel)")
                #expect(await session.said == SpokenMessages.targetChanged(), "\(beginnings) \(isByAModel)")
            }
        }
    }

    @Test("so are two reminders of one name and one day", arguments: [["Apagar"], []])
    func oneNameAndOneDay(_ menu: [String]) async {
        for (another, goes) in [("b", []), ("a", ["a"])] {
            let window = ListWindow(ListWindow.reminders, ["a", "b"].map { .init(title: "Pagar luz", more: ["Hoje"], id: $0) }, chosen: ["a"])
            (window.menu, window.isInTheText) = (menu, false)
            let session = Session(window, sound: true, meanwhile: [0: { $0.chosen = [another] }])
            await session.say("apaga esse lembrete", byShortcut: false)
            _ = window.snapshot()
            #expect(window.deleted == goes, "\(another)")
            #expect(await session.questions.count == 1)
        }
    }

    @Test("a date that goes on, a message that was read and a note that was changed are the same item")
    func theSameItemGoesOn() async {
        // The time alone, the mark of what was not read alone, and both.
        for (before, after) in [(["há 1 min", "Fatura", "Vence dia 5"], ["há 2 min", "Fatura", "Vence dia 5"]), (["Não lida", "10:32", "Fatura", "Vence dia 5"], ["10:32", "Fatura", "Vence dia 5"]),
                                (["Não lida", "agora", "Fatura", "Vence dia 5"], ["há 1 min", "Fatura", "Vence dia 5"]), (["23:59", "Fatura"], ["Ontem", "Fatura"])] {
            let window = mailbox("Lixo", menu: ["Apagar"])
            window.lines[0].more = before
            await Session(window, meanwhile: [0: { $0.lines[0].more = after }]).say("apaga essa mensagem")
            #expect(window.deleted == ["Fatura"], "\(before)")
        }
        let note = ListWindow([.init(title: "Mercado", more: ["Ontem", "pão"], id: "outra"), .init(title: "Mercado", more: ["14:50", "pão, leite"], id: "essa")], chosen: ["essa"])
        (note.menu, note.isInTheText) = (["Apagar Nota"], false)
        // It goes to the top once it is changed.
        await Session(note, sound: true, meanwhile: [0: { $0.lines = [.init(title: "Mercado", more: ["14:52", "pão, leite e ovos"], id: "essa"), $0.lines[0]] }]).say("apaga essa nota", byShortcut: false)
        #expect(note.deleted == ["essa"])
    }

    @Test("where only the date tells a message, another date is another message")
    func onlyTheDateTells() async {
        let window = mailbox("Lixo", menu: ["Apagar"])
        window.lines[0].more = ["Ontem"]
        let session = Session(window, meanwhile: [0: { $0.lines[0].more = ["10:32"] }])
        await session.say("apaga essa mensagem")
        #expect(window.deleted == [])
        #expect(await session.said == SpokenMessages.targetChanged())
    }

    @Test("of two lines that say the very same, the one that was chosen goes", arguments: ["a", "b"], ["own", "menu", "key"])
    func twins(_ chosen: String, _ way: String) async {
        for isAsked in [true, false] {
            let window = ListWindow(["a", "b"].map { .init(title: "Nova nota", more: ["Ontem", "Nenhum texto adicional"], actions: way == "own" ? [ListWindow.lixo] : [], id: $0) }, chosen: [chosen])
            (window.menu, window.isInTheText) = (way == "menu" ? ["Apagar Nota"] : [], false)
            // One more arrives above them, while the question waits.
            let session = Session(window, sound: isAsked, meanwhile: isAsked ? [0: { $0.lines.insert(.init(title: "Chegou agora"), at: 0) }] : [:])
            await session.say("apaga essa nota", byShortcut: !isAsked)
            _ = window.snapshot()
            #expect(window.deleted == [chosen], "\(way) \(isAsked)")
            #expect(await session.questions.count == (isAsked ? 1 : 0))
        }
    }

    // MARK: - Files in a list

    private func files(
        _ names: [String] = ["IMG_0412.jpg", "IMG_0413.jpg"], chosen: String = "IMG_0412.jpg", isSaid: Bool = true, on system: HostSystem = .mac
    ) -> ListWindow {
        let window = ListWindow(system == .mac ? ListWindow.finder : ListWindow.explorer,
                                names.map { .init(title: $0, more: ["Hoje, 10:32", "2 MB", "Documento"]) }, chosen: [chosen])
        (window.title, window.places, window.place) = ("Documentos", ["Recentes", "Documentos"], "Documentos")
        (window.isInTheText, window.menu, window.namesAreFields) = (false, ["Mover para o Lixo"], true)
        window.chosenOutOfSight = isSaid ? 0 : nil
        window.change { _ in }
        return window
    }

    /// What is asked about the first of them, with the name that the system gives to where it goes.
    private func question(on system: HostSystem) -> String {
        let names = SystemNames.on(system)
        return localizedText("Mover “IMG_0412.jpg” \(names.toTheBin)?", "Move “IMG_0412.jpg” to \(names.englishTheBin)?")
    }

    /// The keys that throw a file away on each system. A turn takes Ctrl+D for one of them only where it runs.
    private static let keysForAFile = HostSystem.allCases.map { ($0, "cmd+delete") } + (HostSystem.current == .windows ? [(.windows, "cmd+d")] : [])

    /// It has no menu to press and gives the focus to the file itself. Whether it has a Trash nobody knows, so it asks.
    @Test("a file manager of Linux", .enabled(if: HostSystem.current == .linux), arguments: ["org.gnome.Nautilus", "org.kde.dolphin"])
    func aFileManagerOfLinux(_ bundle: String) async {
        let window = ListWindow(AppRef(bundleID: bundle, name: "Arquivos", pid: 507), [.init(title: "ata.txt"), .init(title: "lista.txt")], chosen: ["lista.txt"])
        (window.title, window.places, window.place) = ("pasta-teste", ["Recentes"], "Recentes")
        (window.isInTheText, window.focusedOn) = (false, "line.lista.txt")
        window.change { _ in }
        let session = Session(window)
        await session.say("apaga esse arquivo")
        #expect(window.deleted == ["lista.txt"] && window.ways == ["tecla"])
        #expect(await session.router.askedModel == 0)
        #expect(await session.questions == [localizedText("Apagar o item “lista.txt” em Arquivos?", "Delete the item “lista.txt” in Arquivos?")])
    }

    @Test("a file in a list is called by its name, and never by its date or by what hides it", arguments: [false, true])
    func aFileInAList(_ isAsked: Bool) async {
        let window = files(), session = Session(window, sound: isAsked)
        await session.say("apaga esse arquivo", byShortcut: !isAsked)
        #expect(window.deleted == ["IMG_0412.jpg"])
        #expect(await session.router.askedModel == 0)
        #expect(await session.questions == (isAsked ? [localizedText("Apagar o item “IMG_0412.jpg” em Finder?", "Delete the item “IMG_0412.jpg” in Finder?")] : []))
        let shown = await session.shown
        #expect(shown.contains { $0.contains("“IMG_0412.jpg”") } && !shown.contains { $0.contains("10:32") || $0.contains("hidden") }, "\(shown)")
        // Only drawn on this Mac: a voice may be a service.
        let kept = await session.overlay.confirmationRequests.map(\.summary) + session.voice.spokenTexts
        #expect(!kept.contains { $0.contains("IMG_0412") || $0.contains("10:32") || $0.contains("hidden") }, "\(kept)")
    }

    @Test("a file goes by a model's key, whatever else claims the focus", arguments: [true, false], HostSystem.allCases)
    func everyCellClaimsTheFocus(_ clicksFirst: Bool, _ system: HostSystem) async throws {
        let window = files(chosen: clicksFirst ? "IMG_0413.jpg" : "IMG_0412.jpg", on: system)
        window.change { window in
            window.everyCellClaimsTheFocus = true
            for index in window.lines.indices { window.lines[index].actions = ["AXPress"] }
        }
        let row = try #require(window.snapshot().elements.first { $0.role == .row && $0.frame?.minX == 200 })
        let key = LoopTestFixtures.step(.press(try KeyCombo(key: "delete", modifiers: [.command])))
        let session = Session(window, sound: true, steps: (clicksFirst ? [LoopTestFixtures.step(.performElementAction(row.id, name: "AXPress"))] : []) + [key], on: system)
        await session.say("apaga esse arquivo", byShortcut: false)
        _ = window.snapshot()
        #expect(await session.questions == [question(on: system)])
        #expect(window.deleted == ["IMG_0412.jpg"])
    }

    @Test("of icons in groups, the yes is for the one of the question", arguments: [0, 1], [
        ["IMG_0412.jpg"], ["IMG_0413.jpg"], ["IMG_0412.jpg", "IMG_0413.jpg"], ["IMG_0412.jpg", "IMG_0414.jpg"],
    ] as [Set<String>])
    func theYesForAnIcon(_ moment: Int, _ chosen: Set<String>) async throws {
        let window = files(["IMG_0412.jpg", "IMG_0413.jpg", "IMG_0414.jpg"]), key = LoopTestFixtures.step(.press(try KeyCombo(key: "delete", modifiers: [.command])))
        window.change { ($0.isInIcons, $0.namesAreFields) = (true, false) }
        let session = Session(window, sound: true, steps: [key], meanwhile: [moment: { $0.chosen = chosen }]), isTheSame = chosen == ["IMG_0412.jpg"]
        await session.say("apaga esse arquivo", byShortcut: false)
        _ = window.snapshot()
        #expect(await session.questions.count == 1)
        #expect(window.deleted == (isTheSame ? ["IMG_0412.jpg"] : []) && window.ways.count == (isTheSame ? 1 : 0), "\(window.ways)")
        #expect(await (session.said == SpokenMessages.targetChanged()) == !isTheSame)
    }

    @Test("a file in a column is asked about by its name, and the yes is for that one", arguments: [0, 1], [["IMG_0412.jpg"], ["IMG_0413.jpg"], ["IMG_0412.jpg", "IMG_0413.jpg"]] as [Set<String>])
    func theYesInAColumn(_ moment: Int, _ chosen: Set<String>) async throws {
        for (system, keys) in Self.keysForAFile {
            let window = files(on: system), key = LoopTestFixtures.step(.pressing(keys))
            window.change { window in
                window.isInColumns = true
                for index in window.lines.indices { window.lines[index].actions = ["AXPress"] }
            }
            let line = try #require(window.snapshot().elements.first { $0.role == .textField && $0.frame?.minX == 200 })
            let session = Session(window, sound: true, steps: [LoopTestFixtures.step(.performElementAction(line.id, name: "AXPress")), key],
                                  meanwhile: [moment + 1: { $0.chosen = chosen }], on: system)
            let isTheSame = chosen == ["IMG_0412.jpg"]
            await session.say("apaga esse arquivo", byShortcut: false)
            _ = window.snapshot()
            #expect(await session.questions == [question(on: system)])
            #expect(window.deleted == (isTheSame ? ["IMG_0412.jpg"] : []) && window.ways.contains("tecla") == isTheSame, "\(system) \(keys) \(window.ways)")
            #expect(await (session.said == SpokenMessages.targetChanged()) == !isTheSame, "\(system) \(keys)")
        }
    }

    @Test("a reading that came with no time for the file is made once more before the key is refused", arguments: [(1, nil), (1, "IMG_0413.jpg"), (2, nil)] as [(Int, String?)])
    func theFileIsLeftOutOfAReading(_ readings: Int, _ chosenByThen: String?) async throws {
        for (system, keys) in Self.keysForAFile {
            let window = files(chosen: "IMG_0413.jpg", on: system), goes = readings == 1 && chosenByThen == nil
            window.change { window in
                (window.losesTheLines, window.readingsWithoutTheLines, window.chosenByThen) = (true, readings, chosenByThen.map { [$0] })
                for index in window.lines.indices { window.lines[index].actions = ["AXPress"] }
            }
            let row = try #require(window.snapshot().elements.first { $0.role == .row && $0.frame?.minX == 200 })
            let session = Session(window, sound: true, steps: [LoopTestFixtures.step(.performElementAction(row.id, name: "AXPress")), LoopTestFixtures.step(.pressing(keys))], on: system)
            await session.say("apaga esse arquivo", byShortcut: false)
            _ = window.snapshot()
            #expect(await session.questions == (goes ? [question(on: system)] : []))
            #expect(window.deleted == (goes ? ["IMG_0412.jpg"] : []) && window.ways.contains("tecla") == goes, "\(system) \(keys) \(window.ways)")
        }
    }

    /// The whole way there: the key the model writes, the question in the words of Windows, and the last look before the key goes out.
    @Test("on Windows, Del and Ctrl+D go as the key of a file does on a Mac", .enabled(if: HostSystem.current == .windows),
          arguments: ["forward-delete", "cmd+d", "ctrl+d", "cmd+delete"], [["IMG_0412.jpg"], ["IMG_0413.jpg"]] as [Set<String>])
    func theKeysOfWindows(_ line: String, _ chosen: Set<String>) async throws {
        let window = files(on: .windows), key = LoopTestFixtures.step(.pressing(line))
        let session = Session(window, sound: true, steps: [key], meanwhile: [0: { $0.chosen = chosen }]), isTheSame = chosen == ["IMG_0412.jpg"]
        await session.say("apaga esse arquivo", byShortcut: false)
        _ = window.snapshot()
        #expect(await session.questions == [question(on: .windows)])
        #expect(window.deleted == (isTheSame ? ["IMG_0412.jpg"] : []) && window.ways == (isTheSame ? ["tecla"] : []), "\(window.ways)")
        #expect(await (session.said == SpokenMessages.targetChanged()) == !isTheSame)
    }

    /// The Explorer as it is read there: a line has its name, no action of its own deletes it, and nobody presses its menu.
    private func explorer(_ names: [String] = ["Contas.xlsx", "Convite.png"], chosen: String = "Contas.xlsx") -> ListWindow {
        let window = ListWindow(ListWindow.explorer, names.map { .init(title: $0, actions: ["AXPress"]) }, chosen: [chosen])
        (window.title, window.places, window.place, window.isInTheText) = ("Documentos – Explorador de Arquivos", ["Início", "Documentos"], "Documentos", false)
        window.menu = ["Excluir"]
        window.change { _ in }
        return window
    }

    @Test("in the Explorer a file goes by Del with no model, the one chosen and the one that is named", arguments: [
        ("apaga esse arquivo", "Contas.xlsx"), ("joga esse arquivo na lixeira", "Contas.xlsx"), ("delete this file", "Contas.xlsx"), ("apaga o arquivo contas", "Contas.xlsx"),
        ("apaga o arquivo convite", "Convite.png"),
    ])
    func inTheExplorer(_ said: String, _ file: String) async {
        let window = explorer(), session = Session(window)
        await session.say(said)
        _ = window.snapshot()
        #expect(window.deleted == [file] && window.ways.last == "tecla", "\(said) \(window.ways)")
        // Backspace would go back a folder.
        #expect(window.input.recordedPrimitives() == [.press(KeyCombo(.forwardDelete))])
        #expect(await session.router.askedModel == 0)
        #expect(await session.questions == [])
        #expect(await session.said == SpokenMessages.itemDeleted(.called("arquivo"), name: file, place: nil))
    }

    @Test("in the Explorer what is not settled is the model's, as in the Finder", arguments: ["apaga tudo", "apaga essa nota", "apaga o arquivo recibo", "apaga essa planilha e abre a outra"])
    func notInTheExplorer(_ said: String) async {
        let window = explorer(), session = Session(window)
        await session.say(said)
        _ = window.snapshot()
        #expect(window.deleted == [] && window.input.recordedPrimitives().isEmpty, "\(said)")
        #expect(await session.router.askedModel == 1, "\(said)")
    }

    @Test("from a USB stick it goes only after a question that says it is for good", arguments: [true, false])
    func withNoBin(_ isApproved: Bool) async {
        let window = explorer(), session = Session(window, answers: isApproved ? .approve() : .deny())
        window.reader.withState { $0.hasNoBin = true }
        await session.say("apaga esse arquivo")
        _ = window.snapshot()
        #expect(await session.questions == [localizedText("Apagar para sempre o item “Contas.xlsx” no Explorador de Arquivos?", "Delete the item “Contas.xlsx” in File Explorer forever?")])
        #expect(window.deleted == (isApproved ? ["Contas.xlsx"] : []))
    }

    @Test("when the Explorer asks something of its own, the answer is the person's")
    func theExplorerAsks() async {
        let window = explorer(), session = Session(window)
        window.change { $0.asks = true }
        await session.say("apaga esse arquivo")
        #expect(window.deleted == [] && window.input.recordedPrimitives() == [.press(KeyCombo(.forwardDelete))])
        #expect(await session.said == localizedText("O app Explorador de Arquivos pediu uma confirmação: responda na janela dele.", "File Explorer is asking you to confirm: answer in its window."))
    }

    @Test("on Windows the command of the menu deletes too, and goes through the gate first", arguments: [nil, true, false] as [Bool?])
    func byTheMenuOnWindows(_ isApproved: Bool?) async {
        let editor = AppRef(bundleID: #"c:\program files\mural\mural.exe"#, name: "Mural", pid: 508)
        let window = ListWindow(editor, [.init(title: "Um"), .init(title: "Dois")], chosen: ["Dois"])
        (window.menu, window.isInTheText) = (["Excluir"], false)
        let session = Session(window, answers: isApproved == false ? .deny() : .approve(), sound: isApproved != nil)
        await session.say("apaga essa nota", byShortcut: isApproved == nil)
        let questions = await session.questions
        #expect(questions.count == (isApproved == nil ? 0 : 1) && questions.allSatisfy { $0.contains("“Dois”") }, "\(questions)")
        #expect(window.ways == (isApproved == false ? [] : ["menu Excluir"]))
        #expect(window.deleted == (isApproved == false ? [] : ["Dois"]))
    }

    /// On Windows Ctrl+D deletes a file, and any other shortcut goes to whatever the application has chosen by then.
    @Test("whatever the key, it goes out only for the file that was judged", arguments: ["cmd+delete", "cmd+d", "ctrl+d", "forward-delete"], ["", "another file", "the places"])
    func theKeyOfAnotherSystem(_ line: String, _ meanwhile: String) async throws {
        let window = files(on: .windows), screen = window.snapshot()
        let row = try #require(screen.elements.first { $0.role == .row && $0.isSelected && $0.frame?.minX == 200 })
        let holder = try #require(DeletingKeyGuard.landing(for: row, in: screen)).holder
        var step = LoopTestFixtures.step(.pressing(line))
        step.deletedItem = try #require(ItemsToDelete(step, focus: holder, told: nil, on: screen, of: .windows)).proof
        let isTheSame = meanwhile.isEmpty
        window.reader.withState { $0.tellsTheFocusBeside = true }
        window.change {
            if meanwhile == "another file" { $0.chosen = ["IMG_0413.jpg"] }
            // The file is still the one chosen in its list, and the key would go to a folder on the left.
            if meanwhile == "the places" { $0.focusedOn = "places" }
        }
        let executor = ActionExecutor(input: window.input, applications: FakeApplicationController(runningApplications: [window.reader.app]),
                                      accessibility: window.reader, menuCommand: window)
        let result = await executor.executeStep(step, approvedTarget: holder, approvedDropTarget: nil, approvedApplication: window.reader.app)
        #expect((result.outcome == .success) == isTheSame, "\(result.outcome)")
        #expect(window.input.recordedPrimitives() == (isTheSame ? [step.action].compactMap { if case let .press(combo) = $0 { .press(combo) } else { nil } } : []))
    }

    @Test("the name shown over the one chosen does not answer for one more", arguments: [["IMG_0412.jpg"], ["IMG_0413.jpg"], ["IMG_0412.jpg", "IMG_0413.jpg"]] as [Set<String>])
    func theYesInAGallery(_ chosen: Set<String>) async throws {
        let window = files(["IMG_0412.jpg", "IMG_0413.jpg", "IMG_0414.jpg"]), key = LoopTestFixtures.step(.press(try KeyCombo(key: "delete", modifiers: [.command])))
        window.change { ($0.isInIcons, $0.showsItsName, $0.namesAreFields) = (true, true, false) }
        let session = Session(window, sound: true, steps: [key], meanwhile: [0: { $0.chosen = chosen }]), isTheSame = chosen == ["IMG_0412.jpg"]
        await session.say("apaga esse arquivo", byShortcut: false)
        _ = window.snapshot()
        #expect(await session.questions.count == 1)
        #expect(window.deleted == (isTheSame ? ["IMG_0412.jpg"] : []) && window.ways.count == (isTheSame ? 1 : 0), "\(window.ways)")
        #expect(await (session.said == SpokenMessages.targetChanged()) == !isTheSame)
    }

    @Test("another file of the same date, whose name is as long, is not the one of the question")
    func anotherFileOfTheSameDate() async throws {
        for isByAModel in [false, true] {
            let window = files(), key = LoopTestFixtures.step(.press(try KeyCombo(key: "delete", modifiers: isByAModel ? [.command] : [])))
            let session = Session(window, sound: true, steps: isByAModel ? [key] : nil, meanwhile: [0: { $0.chosen = ["IMG_0413.jpg"] }])
            await session.say("apaga esse arquivo", byShortcut: false)
            _ = window.snapshot()
            #expect(await session.questions.count == 1)
            #expect(window.deleted == [] && window.ways == [], "\(isByAModel) \(window.ways)")
            #expect(await session.said == SpokenMessages.targetChanged(), "\(isByAModel)")
        }
        // Nor of what they said, with no question: it is in the very same place, and only the list tells it.
        let window = files()
        window.change { $0.reusesItsLines = true }
        let session = Session(window, meanwhile: [0: { ($0.lines[0].title, $0.chosen) = ("IMG_0499.jpg", ["IMG_0499.jpg"]) }])
        await session.say("apaga esse arquivo")
        _ = window.snapshot()
        #expect(await session.questions.isEmpty)
        #expect(window.deleted == [] && window.ways == [], "\(window.ways)")
    }

    @Test("a file of another kind, or one that nobody can name, is not taken for what they said")
    func notThatFile() async throws {
        for (said, names, isSaid, goes) in [("apaga essa foto", ["Gastos.xlsx", "Praia.png"], true, false), ("apaga essa planilha", ["Gastos.xlsx", "Praia.png"], true, true),
                                            ("apaga esse arquivo", ["Gastos.xlsx", "Praia.png"], false, false), ("apaga esse arquivo gastos", ["Gastos.xlsx", "Praia.png"], true, true),
                                            ("apaga esse arquivo praia", ["Gastos.xlsx", "Praia.png"], true, false)] {
            let window = files(names, chosen: names[0], isSaid: isSaid), session = Session(window)
            await session.say(said)
            _ = window.snapshot()
            #expect(window.deleted == (goes ? [names[0]] : []) && window.ways.isEmpty == !goes, "\(said) \(window.ways)")
            #expect(await session.router.askedModel == (goes ? 0 : 1), "\(said)")
        }
        // Nor by the key of a model, which read no name either.
        let window = files(["Gastos.xlsx", "Praia.png"], chosen: "Gastos.xlsx")
        await Session(window, steps: [LoopTestFixtures.step(.press(try KeyCombo(key: "delete", modifiers: [.command])))]).say("apaga essa foto")
        _ = window.snapshot()
        #expect(window.deleted == [] && window.ways == [])
    }

    // MARK: - Where the menu acts

    @Test("with the focus in another list, the line takes it before the menu does")
    func theFocusIsInAnotherList() async {
        let window = mailbox(menu: ["Apagar"])
        for index in window.lines.indices { window.lines[index].actions = ["AXPress"] }
        window.change { $0.focusedOn = "places" }
        await Session(window).say("apaga essa mensagem")
        #expect(window.ways == ["escolhe Fatura", "menu Apagar"])
        #expect(window.deleted == ["Fatura"])
        // The line's own action needs no focus.
        let own = ListWindow.ofNotes()
        own.change { $0.focusedOn = "places" }
        await Session(own).say("apaga essa nota")
        #expect(own.ways == ["Mercado: lixo"])
    }

    // MARK: - What the question and the notice say

    @Test("the question is about the whole conversation, with how many messages it has", arguments: [
        ([(.button, "AXButton", "3 mensagens", nil)], ", com 3 mensagens", ", with 3 messages,"), ([(.other, "AXDisclosureTriangle", nil, nil)], ", com todas as mensagens dela", ", with all of its messages,"),
    ] as [([(ElementRole, String, String?, String?)], String, String)], [["Apagar"], []])
    func theQuestionOfAConversation(_ line: ([(ElementRole, String, String?, String?)], String, String), _ menu: [String]) async throws {
        for isByAModel in [false, true] {
            let window = mailbox("Lixo", menu: menu), key = LoopTestFixtures.step(.press(try KeyCombo(key: "delete")))
            window.conversation = line.0.map { (role: $0.0, raw: $0.1, label: $0.2, value: $0.3) }
            let session = Session(window, steps: isByAModel ? [key] : nil)
            await session.say("apaga essa mensagem")
            #expect(await session.questions == [localizedText("Apagar para sempre a conversa “Fatura”\(line.1)?", "Delete the conversation “Fatura”\(line.2) forever?")])
            #expect(window.deleted == ["Fatura"])
        }
    }

    @Test("one more message in the conversation is not what the yes was for", arguments: [["Apagar"], []])
    func theConversationGrew(_ menu: [String]) async {
        let window = mailbox("Lixo", menu: menu)
        window.conversation = [(role: .button, raw: "AXButton", label: "3 mensagens", value: nil)]
        let session = Session(window, meanwhile: [0: { $0.conversation[0].label = "4 mensagens" }])
        await session.say("apaga essa mensagem")
        _ = window.snapshot()
        #expect(window.deleted == [] && window.ways == [])
        #expect(await session.said == SpokenMessages.targetChanged())
    }

    @Test("what went for good is in no place, and a voice says neither a name, a place nor a number")
    func theNotice() async {
        for (isForGood, shown, spoken) in [
            (true, localizedText("Apaguei para sempre a nota “Mercado”.", "Deleted the note “Mercado” forever."), localizedText("Apaguei para sempre a nota.", "Deleted the note forever.")),
            (false, localizedText("Apaguei a nota “Mercado”. Ela está em “Apagadas Recentemente”.", "Deleted the note “Mercado”. It is in “Apagadas Recentemente”."), localizedText("Apaguei a nota.", "Deleted the note.")),
        ] {
            let window = ListWindow.ofNotes()
            if isForGood { window.place = "Apagadas Recentemente" }
            let session = Session(window)
            await session.say("apaga essa nota")
            #expect(await session.said == shown)
            // After the question, which is read aloud as it was.
            #expect(await session.voice.spokenTexts.last == spoken)
        }
        let many = mailbox(menu: ["Apagar"])
        many.conversation = [(role: .button, raw: "AXButton", label: "3 mensagens", value: nil)]
        let session = Session(many)
        await session.say("apaga essa mensagem")
        #expect(await session.voice.spokenTexts == [localizedText("Apaguei a conversa.", "Deleted the conversation.")])
        // Nor what did not go.
        let stuck = ListWindow.ofNotes()
        stuck.isStuck = true
        let failed = Session(stuck)
        await failed.say("apaga essa nota")
        #expect(await failed.voice.spokenTexts == [localizedText("Não consegui apagar a nota.", "I couldn't delete the note.")])
    }

    @Test("a message that says it is in the Trash is gone for good, wherever it was found", arguments: ["Lixo", "Trash", "Apagadas", "Lixo — iCloud"])
    func foundInTheTrash(_ place: String) async {
        for (texts, isThere) in [(["Ontem", "Boleto", "Segue em anexo", place], true), (["Ontem", "Boleto", "Joguei no lixo", "Entrada"], false)] {
            let window = mailbox(menu: ["Apagar"])
            window.lines[0].more = texts
            let session = Session(window, answers: .deny())
            await session.say("apaga essa mensagem")
            #expect(await session.questions == (isThere ? [localizedText("Apagar para sempre a mensagem “Fatura”?", "Delete the message “Fatura” forever?")] : []), "\(texts)")
            #expect(window.deleted.isEmpty == isThere, "\(texts)")
        }
    }

    // MARK: - In groups, in a page and in a spreadsheet

    @Test("icons in groups are told from the ones of every group", arguments: ["Relatório.pdf", "Relatório velho.pdf"])
    func iconsInGroups(_ other: String) {
        var elements = [ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", frame: Rect(x: 0, y: 0, width: 900, height: 600))]
        for (group, name) in [("hoje", "Relatório final.pdf"), ("ontem", other)] {
            let y = group == "hoje" ? 40.0 : 300.0, list = ElementID(rawValue: group)
            elements.append(ScreenElement(id: list, role: .list, rawRole: "AXList", frame: Rect(x: 200, y: y, width: 700, height: 250), isFocused: group == "hoje", parent: ElementID(rawValue: "w"), depth: 1))
            elements.append(ScreenElement(id: ElementID(rawValue: "\(group).1"), role: .image, rawRole: "AXImage", label: name, frame: Rect(x: 220, y: y + 20, width: 100, height: 100),
                                          isSelected: group == "hoje", actions: ["AXOpen"], parent: list, depth: 2))
        }
        let screen = AccessibilitySnapshot(app: ListWindow.finder, windowTitle: "Documentos", elements: elements, capturedAt: Date(timeIntervalSince1970: 0))
        // Two that fit as much are for the model.
        #expect(ItemDeletion("apaga o arquivo relatório", on: screen)?.name == (other == "Relatório.pdf" ? "Relatório.pdf" : nil))
        #expect(ItemDeletion("apaga esse arquivo", on: screen)?.name == "Relatório final.pdf")
    }

    @Test("in a page too, the line of the question has to be the one chosen still", arguments: [true, false])
    func inAPage(_ moves: Bool) async throws {
        let browser = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 507)
        let window = ListWindow(browser, ["Contrato", "Orçamento"].map { .init(title: $0, more: ["10 de dez.", "eu"]) }, chosen: ["Contrato"])
        (window.isAPage, window.isInTheText, window.title, window.places, window.place) = (true, false, "Meu Drive", ["Início", "Meu Drive"], "Meu Drive")
        window.change { _ in }
        let session = Session(window, steps: [LoopTestFixtures.step(.press(try KeyCombo(key: "delete")))], meanwhile: [0: { if moves { $0.chosen = ["Orçamento"] } }])
        await session.say("apaga esse arquivo")
        _ = window.snapshot()
        #expect(await session.questions.count == 1)
        #expect(window.deleted == (moves ? [] : ["Contrato"]) && window.ways == (moves ? [] : ["tecla"]))
        #expect(await (session.said == SpokenMessages.targetChanged()) == moves)
    }

    /// Sheets on the left, each one a line of a single cell, and a table whose lines have three.
    private func spreadsheet(chosen: Set<String>) -> AccessibilitySnapshot {
        var elements = [ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", frame: Rect(x: 0, y: 0, width: 900, height: 600))]
        func add(_ id: String, _ role: ElementRole, _ raw: String, in parent: String, _ depth: Int, _ frame: Rect, value: String? = nil) {
            elements.append(ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, value: value, frame: frame, isFocused: chosen.contains(id), isSelected: chosen.contains(id),
                                          parent: ElementID(rawValue: parent), depth: depth))
        }
        add("sheets", .list, "AXOutline", in: "w", 1, Rect(x: 0, y: 40, width: 150, height: 500))
        for (row, name) in ["Janeiro", "Fevereiro"].enumerated() {
            add("s\(row)", .row, "AXRow", in: "sheets", 2, Rect(x: 0, y: Double(40 + row * 30), width: 150, height: 28))
            add("s\(row).cell", .cell, "AXCell", in: "s\(row)", 3, Rect(x: 0, y: Double(40 + row * 30), width: 150, height: 28), value: name)
        }
        add("table", .list, "AXTable", in: "w", 1, Rect(x: 200, y: 40, width: 600, height: 500))
        for row in 1...3 {
            add("r\(row)", .row, "AXRow", in: "table", 2, Rect(x: 200, y: Double(40 + row * 30), width: 600, height: 28))
            for (place, column) in ["A", "B", "C"].enumerated() {
                add("\(column)\(row)", .cell, "AXCell", in: "r\(row)", 3, Rect(x: Double(200 + place * 200), y: Double(40 + row * 30), width: 200, height: 28), value: "\(row * 10)")
            }
        }
        return AccessibilitySnapshot(app: AppRef(bundleID: "com.apple.iWork.Numbers", name: "Numbers", pid: 508), windowTitle: "Gastos", elements: elements, capturedAt: Date(timeIntervalSince1970: 0))
    }

    @Test("what is in a cell of a spreadsheet goes with no question, and a whole line or a sheet does not", arguments: [
        ("B2", ["B2"], true), ("B2", ["B2", "B3", "C2"], true), ("r2", ["r2"], false), ("B2", ["r2"], false), ("A2", ["A2", "B2", "C2"], false), ("s1", ["s1"], false), ("s1.cell", ["s1.cell"], false),
    ] as [(String, Set<String>, Bool)])
    func inASpreadsheet(_ target: String, _ chosen: Set<String>, _ goes: Bool) async throws {
        for key in ["delete", "forward-delete"] {
            var screen = spreadsheet(chosen: chosen)
            let cell = try #require(screen.elements.first { $0.id.rawValue == target })
            let context = StepGateContext(snapshot: screen, focusedApp: screen.app, resolvedElement: cell, userRequestText: "apaga o valor das células B2, B3 e B4")
            let step = LoopTestFixtures.step(.press(try KeyCombo(key: key))), gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
            if case .allow = await gate.evaluate(step: step, context: context) { #expect(goes, "\(target) \(key)") } else { #expect(!goes, "\(target) \(key)") }
            // In an application that is not known for its spreadsheets nobody knows what goes.
            screen.app = ListWindow.unknown
            for index in screen.elements.indices { screen.elements[index].app = ListWindow.unknown }
            var unknown = context
            (unknown.snapshot, unknown.focusedApp) = (screen, screen.app)
            if case .allow = await gate.evaluate(step: step, context: unknown) { Issue.record("\(target) \(key)") }
        }
    }
}
