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
    }

    static let lixo = "Name:lixo\nTarget:0x0\nSelector:(null)"
    static let pin = "Name:Fixar\nTarget:0x0\nSelector:(null)"

    static let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 501)
    static let reminders = AppRef(bundleID: "com.apple.reminders", name: "Lembretes", pid: 502)
    static let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 503)
    static let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 504)

    let reader: LiveTreeAccessibilityReader
    let input = FakeInputDriver()
    private let lock = NSRecursiveLock()

    var lines: [Line]
    var chosen: Set<String>
    var places = ["Todas no iCloud", "Notas", "Apagadas Recentemente"]
    var place = "Notas"
    /// Whether the cursor is in the text on the right; otherwise the list has the focus.
    var isInTheText = true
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
            add("place.\(name).count", .staticText, "AXStaticText", in: "place.\(name)", Rect(x: 170, y: y, width: 20, height: 20), value: "\(index + 3)\(placesSayMore ? " notas" : "")")
            add("place.\(name).name", .staticText, "AXStaticText", in: "place.\(name)", Rect(x: 20, y: y, width: 140, height: 20), value: name)
        }
        if isAPage { add("page", .group, "AXWebArea", in: "window", Rect(x: 200, y: 40, width: 300, height: 760)) }
        add("list", .list, "AXTable", in: isAPage ? "page" : "window", Rect(x: 200, y: 40, width: 300, height: 760))
        for (index, line) in (hasLostTheLines ? [] : lines).enumerated() {
            let y = Double(60 + index * 60)
            add("line.\(line.title)", .row, "AXRow", in: "list", Rect(x: 200, y: y, width: 300, height: 56), isSelected: chosen.contains(line.title), actions: isOfferedByTheCell ? [] : line.actions)
            add("line.\(line.title).cell", .cell, "AXCell", in: "line.\(line.title)", Rect(x: 200, y: y, width: 300, height: 56), actions: isOfferedByTheCell ? line.actions : [])
            // The title comes last in the tree and first on the screen, as in the notes.
            for (place, text) in line.more.enumerated() {
                add("line.\(line.title).\(place)", .staticText, "AXStaticText", in: "line.\(line.title).cell", Rect(x: Double(210 + place * 60), y: y + 30, width: 50, height: 16), value: text)
            }
            add("line.\(line.title).title", .staticText, "AXStaticText", in: "line.\(line.title).cell", Rect(x: 210, y: y + 6, width: 200, height: 18), value: line.title)
        }
        add("text", .textArea, "AXTextArea", in: "window", Rect(x: 500, y: 40, width: 700, height: 760), value: "\(chosen.first ?? "")\npão, leite")
        if isAsking {
            add("sheet", .group, "AXSheet", in: "window", Rect(x: 400, y: 200, width: 400, height: 200), label: "aviso")
            add("sheet.yes", .button, "AXButton", in: "sheet", Rect(x: 700, y: 360, width: 80, height: 24), label: "Apagar", actions: ["AXPress"])
        }
        reader.withState { state in
            state.nodes = nodes
            state.focusedKey = isInTheText ? "text" : "list"
        }
    }

    private var hasLostTheLines: Bool { losesTheLines && !ways.isEmpty }

    // MARK: - What happens in it

    private func delete(_ titles: Set<String>) {
        guard !isStuck else { return }
        guard !asks else { return isAsking = true }
        for title in titles { leaving.append((title, delay)) }
    }

    /// What was pressed since the last reading, and the lines whose time has come.
    private func settle() {
        let effects = reader.effects, keys = input.recordedPrimitives()
        for effect in effects[seenEffects...] where effect.kind == "perform" {
            let title = effect.key.dropFirst("line.".count).replacingOccurrences(of: ".cell", with: "")
            guard effect.value != "AXPress" else {
                ways.append("escolhe \(title)")
                (chosen, isInTheText) = ([title], isInTheText && keepsTheCursor)
                continue
            }
            ways.append("\(title): \(effect.value.map { ConfirmationWords.plain($0) } ?? "")")
            if effect.value.map(AskedDeletion.isCommand) == true { delete([title]) }
        }
        for key in keys[seenKeys...] {
            switch key {
            case let .press(combo) where combo.key == "delete":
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
            guard let place = lines.firstIndex(where: { $0.title == title }) else { continue }
            lines.remove(at: place)
            deleted.append(title)
            chosen = lines.isEmpty ? [] : [lines[min(place, lines.count - 1)].title]
        }
        draw()
    }

    func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async -> MenuCommandOutcome {
        lock.withLock {
            guard app == reader.app, let command = menu.first(where: { shown in titles.contains { ScreenIntentResolver.normalizedName($0) == ScreenIntentResolver.normalizedName(shown) } }) else {
                return .notPressed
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
            for index in screen.elements.indices where screen.elements[index].role == .cell && screen.elements[index].parent.map(chosenRows.contains) == true {
                screen.elements[index].isFocused = true
            }
            return screen
        }
    }

    private func next() -> ObservationUpdate {
        lock.withLock {
            generation += 1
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
    private let engine = TurnRouterEngine()
    private let steps: [ActionStep]?
    private(set) var askedModel = 0
    init(_ steps: [ActionStep]? = nil) { self.steps = steps }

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
        let coordinator: SessionCoordinator

        init(_ window: ListWindow, answers: LoopFakeOverlay.ConfirmationBehavior = .approve(), sound: Bool = false, steps: [ActionStep]? = nil) {
            self.window = window
            router = Router(steps)
            overlay = LoopFakeOverlay(confirmationBehavior: answers)
            coordinator = SessionCoordinator(
                dependencies: SessionCoordinator.Dependencies(
                    router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
                    executor: ActionExecutor(input: window.input, applications: FakeApplicationController(runningApplications: [window.reader.app]),
                                             accessibility: window.reader, menuCommand: window),
                    observer: window, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                    mediaPlayback: Sound(isPlaying: sound), recentRequest: RecentRequest()),
                configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)),
                timeSource: ShortWaits().source)
        }

        /// With the shortcut held or, without it, over the sound that comes out of the Mac.
        func say(_ text: String, byShortcut: Bool = true) async {
            var words = LoopTestFixtures.asked(text)
            if !byShortcut { (words.origin, words.soundWhileSaid, words.isJudgedRequest) = (.openMicrophone, true, true) }
            await coordinator.runTurn(transcript: words)
        }

        var shown: [String] { get async { await overlay.states.compactMap(\.1) } }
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
            #expect(said.contains("⌘Z") == canUndo)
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
        #expect(SpokenMessages.itemDeleted(kind, name: "Mercado", place: "Apagadas", preferredLanguages: ["pt-BR"]) == "Apaguei a nota “Mercado”. Ela fica em Apagadas.")
        #expect(SpokenMessages.itemDeleted(nil, name: nil, place: "Lixo", preferredLanguages: ["pt-BR"]) == "Apaguei o item. Ele fica em Lixo.")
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
        #expect(await session.shown.last { !$0.isEmpty } == SpokenMessages.itemAskedAboutByItsApplication("Notas"))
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

    @Test("a model that goes through all of them needs a yes")
    func allOfThem() async throws {
        for approves in [false, true] {
            let window = notes(), session = Session(window, answers: approves ? .approve() : .deny(), steps: try plan(window, line: 1))
            await session.say("apaga todas as notas")
            #expect(await session.questions == [localizedText("Apagar a nota “Dois”?", "Delete the note “Dois”?")])
            #expect(window.deleted == (approves ? ["Dois"] : []))
        }
    }
}
