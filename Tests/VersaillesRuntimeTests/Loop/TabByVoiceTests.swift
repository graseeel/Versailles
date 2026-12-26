import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

private typealias Node = LiveTreeAccessibilityReader.Node

private let browser = AppRef(bundleID: "com.google.Chrome", name: "Browser", pid: 42)
private let files = AppRef(bundleID: "com.apple.finder", name: "Files", pid: 43)

private func element(
    _ id: String, _ role: ElementRole, _ rawRole: String, subrole: String? = nil, depth: Int, x: Double = 0,
    y: Double = 10, label: String? = nil, selected: Bool = false
) -> ScreenElement {
    ScreenElement(
        id: ElementID(rawValue: id), role: role, rawRole: rawRole, subrole: subrole, label: label,
        value: role == .tab || role == .radio ? (selected ? "1" : "0") : nil,
        frame: Rect(x: x, y: y, width: 100, height: 28), isSelected: selected,
        actions: ["AXPress"], depth: depth
    )
}

private func tab(_ id: String, _ title: String, x: Double, y: Double = 10, selected: Bool = false, depth: Int = 2) -> ScreenElement {
    element(id, .tab, "AXRadioButton", subrole: "AXTabButton", depth: depth, x: x, y: y, label: title, selected: selected)
}

/// A browser window: its strip of four tabs, then a page that has tabs of its own.
private func browserElements(selected: Int = 0) -> [ScreenElement] {
    let titles = ["Caixa de entrada", "YouTube", "Receita de pão caseiro - Cozinha", "He Did - letra"]
    return [element("w", .window, "AXWindow", depth: 0), element("g", .group, "AXTabGroup", depth: 1)]
        + titles.enumerated().map { index, title in
            tab("t\(index + 1)", title, x: Double(index) * 110, selected: index == selected)
        }
        + [
            element("web", .other, "AXWebArea", depth: 1, y: 80),
            element("pg", .group, "AXTabGroup", depth: 3, y: 100),
            tab("p1", "Geral", x: 0, y: 100, selected: true, depth: 4),
            tab("p2", "Planilha 2", x: 110, y: 100, depth: 4),
        ]
}

private func snapshot(_ elements: [ScreenElement], app: AppRef = browser, truncated: Bool = false) -> AccessibilitySnapshot {
    AccessibilitySnapshot(app: app, elements: elements, capturedAt: Date(), truncated: truncated)
}

private func pressed(_ id: String) -> ScreenIntentResolution {
    .actions([.performElementAction(ElementID(rawValue: id), name: "AXPress")])
}

private func key(_ line: String) -> ScreenIntentResolution { .actions([Action(line: "press \(line)")!]) }

private func named(_ name: String, site: String? = nil) -> ScreenIntent {
    .tab(.named(name, site: site.flatMap { URL(string: $0) }))
}

@Suite("Tabs by voice on the tab strip")
struct TabStripResolutionTests {
    private let resolver = ScreenIntentResolver()

    private func resolve(_ intent: ScreenIntent, _ screen: AccessibilitySnapshot?) -> ScreenIntentResolution {
        resolver.resolve(intent, on: screen)
    }

    private func resolve(_ intent: ScreenIntent, _ screen: AccessibilitySnapshot?, on system: HostSystem) -> ScreenIntentResolution {
        ScreenIntentResolver(on: system).resolve(intent, on: screen)
    }

    @Test func aNumberPressesTheTabOfTheWindowsOwnStripInScreenOrder() {
        // Listed out of order: the frames say where each one is.
        var elements = browserElements()
        elements.swapAt(2, 4)
        let screen = snapshot(elements)
        #expect(resolve(.tab(.position(1)), screen) == pressed("t1"))
        #expect(resolve(.tab(.position(4)), screen) == pressed("t4"))
        #expect(resolve(.tab(.last), screen) == pressed("t4"))
        #expect(resolve(.tab(.secondToLast), screen) == pressed("t3"))
        // There is no fifth tab: nothing is guessed.
        #expect(resolve(.tab(.position(5)), screen) == .needsPlanner)
    }

    /// Everything on screen was read, and tabs of the page out of sight were not: the last one read may not be the last.
    @Test func theLastTabOfAPageIsNotGuessedWhenSomethingOutOfSightWasLeftOut() {
        let editor = AppRef(bundleID: "com.example.editor", name: "Editor", pid: 44)
        var page = snapshot(browserElements().filter { !["g", "t1", "t2", "t3", "t4"].contains($0.id.rawValue) }, app: editor)
        #expect(resolve(.tab(.last), page) == pressed("p2"))
        page.offscreenLeftOut = true
        #expect(resolve(.tab(.last), page) == .needsPlanner)
        #expect(resolve(.tab(.secondToLast), page) == .needsPlanner)
        #expect(resolve(.tab(.position(2)), page) == pressed("p2"))
        #expect(resolve(named("planilha 2"), page) == pressed("p2"))
        // The window's own strip is outside the page: it is whole.
        var window = snapshot(browserElements())
        window.offscreenLeftOut = true
        #expect(resolve(.tab(.last), window) == pressed("t4"))
    }

    @Test func aNameIsFoundInTheTitleWhateverTheCaseAndTheAccents() {
        let screen = snapshot(browserElements())
        #expect(resolve(named("youtube"), screen) == pressed("t2"))
        #expect(resolve(named("you tube"), screen) == pressed("t2"))
        #expect(resolve(named("he did"), screen) == pressed("t4"))
        #expect(resolve(named("receita de pao"), screen) == pressed("t3"))
        #expect(resolve(named("receita caseiro"), screen) == pressed("t3"))
        // Only the page has it: a sheet or a section of the settings counts.
        #expect(resolve(named("planilha 2"), screen) == pressed("p2"))
    }

    @Test func oneThatIsNotInFrontWinsAndATieIsThePlanners() {
        var elements = browserElements()
        elements[3] = tab("t2", "Vídeo - YouTube", x: 110)
        elements[2] = tab("t1", "Música - YouTube", x: 0, selected: true)
        #expect(resolve(named("youtube"), snapshot(elements), on: .mac) == pressed("t2"))
        elements[2] = tab("t1", "Música - YouTube", x: 0)
        #expect(resolve(named("youtube"), snapshot(elements), on: .mac) == .needsPlanner)
        // Identical titles behind also go to the planner on the Mac.
        elements[2] = tab("t1", "YouTube", x: 0)
        elements[3] = tab("t2", "YouTube", x: 110)
        #expect(resolve(named("youtube"), snapshot(elements), on: .mac) == .needsPlanner)
        // A close is never guessed between two, even with one of them in front.
        elements[2] = tab("t1", "Música - YouTube", x: 0, selected: true)
        elements[3] = tab("t2", "Vídeo - YouTube", x: 110)
        #expect(resolve(.closeTab(name: "youtube"), snapshot(elements), on: .mac) == .needsPlanner)
    }

    @Test func aTieBehindTakesTheFirstOnWindows() {
        var elements = browserElements()
        elements[3] = tab("t2", "Vídeo - YouTube", x: 110)
        elements[2] = tab("t1", "Música - YouTube", x: 0, selected: true)
        #expect(resolve(named("youtube"), snapshot(elements), on: .windows) == pressed("t2"))
        elements[2] = tab("t1", "Música - YouTube", x: 0)
        #expect(resolve(named("youtube"), snapshot(elements), on: .windows) == pressed("t1"))
        elements[2] = tab("t1", "YouTube", x: 0)
        elements[3] = tab("t2", "YouTube", x: 110)
        #expect(resolve(named("youtube"), snapshot(elements), on: .windows) == pressed("t1"))
        elements[2] = tab("t1", "Música - YouTube", x: 0, selected: true)
        elements[3] = tab("t2", "Vídeo - YouTube", x: 110)
        #expect(resolve(.closeTab(name: "youtube"), snapshot(elements), on: .windows) == .needsPlanner)
    }

    @Test func aSiteThatNoTabHasOpensAndAnotherNameIsThePlanners() {
        let screen = snapshot(browserElements())
        let site = URL(string: "https://github.com")!
        #expect(resolve(.tab(.named("github", site: site)), screen) == .actions([.openURL(site)]))
        #expect(resolve(named("chapeu"), screen) == .needsPlanner)
        #expect(resolve(.closeTab(name: "chapeu"), screen) == .needsPlanner)
    }

    @Test func aCloseByNamePressesTheTabThenCommandW() {
        #expect(resolve(.closeTab(name: "youtube"), snapshot(browserElements())) == .actions([
            .performElementAction(ElementID(rawValue: "t2"), name: "AXPress"), Action(line: "press cmd+w")!,
        ]))
    }

    @Test func commandAndTheNumberOnlyInABrowserThatShowsNoStrip() {
        let bare = [element("w", .window, "AXWindow", depth: 0)]
        #expect(resolve(.tab(.position(3)), snapshot(bare)) == key("cmd+3"))
        #expect(resolve(.tab(.last), snapshot(bare)) == key("cmd+9"))
        #expect(resolve(.tab(.position(12)), snapshot(bare)) == .needsPlanner)
        // In the file manager Command-3 is something else.
        #expect(resolve(.tab(.position(3)), snapshot(bare, app: files)) == .needsPlanner)
        #expect(resolve(.tab(.position(3)), nil) == .needsPlanner)
        // A browser's page tabs never stand for its own strip.
        let pageOnly = browserElements().filter { !["g", "t1", "t2", "t3", "t4"].contains($0.id.rawValue) }
        #expect(resolve(.tab(.position(2)), snapshot(pageOnly)) == key("cmd+2"))
        // An app whose window is a page has no other tabs.
        let editor = AppRef(bundleID: "com.example.editor", name: "Editor", pid: 44)
        #expect(resolve(.tab(.position(2)), snapshot(pageOnly, app: editor)) == pressed("p2"))
    }

    @Test func aStripCutByTheReadingIsNotCounted() {
        let cut = Array(browserElements().prefix(4))
        #expect(resolve(.tab(.last), snapshot(cut, truncated: true)) == key("cmd+9"))
        #expect(resolve(.tab(.last), snapshot(browserElements(), truncated: true)) == pressed("t4"))
    }

    @Test func radioButtonsOutsideATabGroupAreNoTabs() {
        let screen = snapshot([
            element("w", .window, "AXWindow", depth: 0), element("g", .group, "AXRadioGroup", depth: 1),
            element("r1", .radio, "AXRadioButton", depth: 2, label: "Lista"),
            element("r2", .radio, "AXRadioButton", depth: 2, x: 110, label: "Ícones"),
        ], app: files)
        #expect(resolve(.tab(.position(1)), screen) == .needsPlanner)
    }

    @Test func theOptionsOfASettingsPanelAreNoTabs() {
        let settings = AppRef(bundleID: "com.example.settings", name: "Settings", pid: 45)
        let screen = snapshot([
            element("w", .window, "AXWindow", depth: 0), element("g", .group, "AXTabGroup", depth: 1),
            element("s1", .radio, "AXRadioButton", depth: 2, label: "Geral", selected: true),
            element("s2", .radio, "AXRadioButton", depth: 2, x: 110, label: "Avançado"),
            element("panel", .group, "AXGroup", depth: 2, y: 60),
            element("o1", .radio, "AXRadioButton", depth: 4, y: 90, label: "Claro"),
        ], app: settings)
        #expect(resolve(.tab(.last), screen) == pressed("s2"))
        #expect(resolve(named("claro"), screen) == .needsPlanner)
    }

    @Test func aTitleThatGrewInItsPlaceStillProvesTheTabIsInFront() {
        let asked = tab("t2", "YouTube", x: 110)
        #expect(TabStrip.isInFront(asked, in: snapshot([tab("a", "YouTube - 120 MB", x: 110, selected: true)])))
        // Another place, or not selected, or another title: no proof.
        #expect(!TabStrip.isInFront(asked, in: snapshot([tab("a", "YouTube - 120 MB", x: 0, selected: true)])))
        #expect(!TabStrip.isInFront(asked, in: snapshot([tab("a", "YouTube", x: 110)])))
        #expect(!TabStrip.isInFront(asked, in: snapshot([tab("a", "Caixa de entrada", x: 110, selected: true)])))
    }

    @Test func aReadingCutBeforeTheStripOpensNothing() {
        let cut = [element("w", .window, "AXWindow", depth: 0)]
        let site = URL(string: "https://github.com")!
        #expect(resolve(.tab(.named("github", site: site)), snapshot(cut, truncated: true)) == .needsPlanner)
    }

    /// "No such tab" is said only of a strip that was read. A site is not opened because the tabs were not seen.
    @Test func aStripThatWasNotReadOpensNothing() {
        let site = URL(string: "https://github.com")!
        let github = ScreenIntent.tab(.named("github", site: site))
        let opens = ScreenIntentResolution.actions([.openURL(site)])
        let editor = AppRef(bundleID: "com.example.editor", name: "Editor", pid: 44)
        let pageOnly = browserElements().filter { !["g", "t1", "t2", "t3", "t4"].contains($0.id.rawValue) }

        // An app whose tabs are inside its page: some of them may be among what was left out.
        var part = snapshot(pageOnly, app: editor)
        part.offscreenLeftOut = true
        #expect(resolve(github, part) == .needsPlanner)
        #expect(resolve(github, snapshot(pageOnly, app: editor, truncated: true)) == .needsPlanner)
        // The window's own strip says nothing of the tabs inside the page.
        var both = snapshot(browserElements(), app: editor)
        both.offscreenLeftOut = true
        #expect(resolve(github, both) == .needsPlanner)
        #expect(resolve(github, snapshot(browserElements(), app: editor, truncated: true)) == .needsPlanner)
        // Read whole: there is no such tab.
        #expect(resolve(github, snapshot(pageOnly, app: editor)) == opens)

        // A browser always has a strip: one that shows none was not read.
        #expect(resolve(github, snapshot(pageOnly)) == .needsPlanner)
        #expect(resolve(github, snapshot([element("w", .window, "AXWindow", depth: 0)])) == .needsPlanner)
        // With its strip read, what is missing from the page changes nothing.
        var strip = snapshot(browserElements(), truncated: true)
        #expect(resolve(github, strip) == opens)
        strip.truncated = false
        strip.offscreenLeftOut = true
        #expect(resolve(github, strip) == opens)
        // A tab that was seen is pressed, whatever was left out.
        #expect(resolve(named("planilha 2"), part) == pressed("p2"))
    }

    /// The reading of the strip costs nothing beyond the snapshot the turn already has.
    @Test func resolvingOnAFullSnapshotIsFarUnderItsBudget() {
        let filler = (0..<490).map { element("f\($0)", .button, "AXButton", depth: 3, y: 200, label: "Item \($0)") }
        let screen = snapshot(browserElements() + filler)
        let clock = ContinuousClock()
        let took = clock.measure { _ = resolve(named("receita de pao"), screen) }
        #expect(took < .milliseconds(150), "\(took)")
    }
}

/// The whole turn: the real router and gate, the real executor, and a tree that answers the press.
private struct Harness {
    let reader: LiveTreeAccessibilityReader
    let input = FakeInputDriver()
    let journal = ActionJournal()
    let asked = Asked()
    let coordinator: SessionCoordinator

    final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add() { lock.withLock { count += 1 } }
        var total: Int { lock.withLock { count } }
    }

    private struct CountingGate: StepGate {
        let gate: SafetyStepGate
        let asked: Asked

        func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision {
            let decision = await gate.evaluate(step: step, context: context)
            if case .allow = decision {} else { asked.add() }
            return decision
        }
    }

    /// `selects`: whether pressing a tab brings it to the front. `titles`: the window's, when the request is read and after.
    init(elements: [ScreenElement], app: AppRef = browser, selects: Bool = true, titles: (first: String, then: String)? = nil) {
        let reader = LiveTreeAccessibilityReader(
            app: app, nodes: elements.map { Node(key: $0.id.rawValue, element: $0) }, focusedKey: nil
        )
        if selects {
            reader.withState { state in
                state.onPerform = { state in
                    for index in state.nodes.indices where state.nodes[index].element.role == .tab {
                        let isIt = state.nodes[index].key == "t2"
                        state.nodes[index].element.isSelected = isIt
                        state.nodes[index].element.value = isIt ? "1" : "0"
                    }
                }
            }
        }
        self.reader = reader
        @Sendable func screen(_ title: String?) -> AccessibilitySnapshot {
            var screen = reader.capture()
            if let title { screen.windowTitle = title }
            return screen
        }
        let later = titles?.then
        let observer = FakeObserver(snapshot: screen(titles?.first)) { _, index in
            ObservationUpdate(snapshot: screen(later), elementsInvalidated: true, generation: UInt64(index + 2))
        }
        let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
        let gate = SafetyStepGate(
            ownProcessIdentity: AgentProcessIdentity(pids: [1], bundleIDPrefixes: ["dev.versailles"],
                                                     processNames: ["Versailles"]),
            preferencesStore: InMemoryConfirmationPreferencesStore()
        )
        coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: TurnRouterEngine(),
                gate: CountingGate(gate: gate, asked: asked),
                executor: ActionExecutor(input: input, applications: FakeApplicationController(), accessibility: reader),
                observer: observer,
                voice: FakeVoiceIO(),
                overlay: LoopFakeOverlay(),
                journal: journal,
                eventBus: EventBus(),
                userActivity: activity
            ),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(50)),
            // A follow-up such as "próxima" holds for a few seconds after the request: on a stopped clock a slow
            // machine cannot let them run out between two turns.
            timeSource: ManualTimeSource().source
        )
    }

    func say(_ text: String) async {
        await coordinator.runTurn(transcript: LoopTestFixtures.asked(text))
    }

    /// In the open window with a song on, already judged to be for the assistant.
    func sayOverASong(_ text: String, measured: MeasuredVoice?) async {
        var words = LoopTestFixtures.asked(text)
        words.origin = .openMicrophone
        words.soundWhileSaid = true
        words.isJudgedRequest = true
        words.measured = measured
        await coordinator.runTurn(transcript: words)
    }

    var keys: [String] {
        input.recordedPrimitives().compactMap {
            if case let .press(combo) = $0 { return try? Action.press(combo).line }
            return nil
        }
    }

    var performed: Int { reader.effects.count }
}

@Suite("Tabs by voice, the whole turn")
struct TabByVoiceTurnTests {
    @Test("a tab called by its name closes over a song as in silence, whoever asked", arguments: [MeasuredVoice.room, .silence, .partly, .mixed])
    func closingOverASong(measured: MeasuredVoice) async {
        let harness = Harness(elements: browserElements())
        await harness.sayOverASong("fecha o YouTube", measured: measured)
        #expect(harness.performed == 1 && harness.keys == ["press cmd+w"])
        #expect(harness.asked.total == 0)
    }

    @Test func closingByNamePressesTheTabAndClosesItWithoutAsking() async {
        let harness = Harness(elements: browserElements())

        await harness.say("fecha a aba do YouTube")

        #expect(harness.performed == 1)
        #expect(harness.keys == ["press cmd+w"])
        #expect(harness.asked.total == 0)
    }

    /// "Fecha o <name>", with or without the mark a recognizer adds: another tab of the window.
    @Test(arguments: ["Fecha o YouTube?", "Agora vai, fecha o YouTube.", "Você pode fechar o YouTube?", "close YouTube"])
    func closingByNameAloneDoesTheSame(_ text: String) async {
        let harness = Harness(elements: browserElements())

        await harness.say(text)

        #expect(harness.performed == 1)
        #expect(harness.keys == ["press cmd+w"])
        #expect(harness.asked.total == 0)
    }

    @Test func theTabInFrontClosesByItsNameWithoutBeingPressed() async {
        let harness = Harness(elements: browserElements(selected: 1))

        await harness.say("Fecha o YouTube?")

        #expect(harness.performed == 0)
        #expect(harness.keys == ["press cmd+w"])
        #expect(harness.asked.total == 0)
    }

    /// Nothing has the name, or only a title that mentions it: nothing is closed.
    @Test(arguments: ["Fecha o GitHub?", "Fecha o Pão.", "Fecha o Zebra."])
    func nothingElseIsEverClosedByName(_ text: String) async {
        let harness = Harness(elements: browserElements())

        await harness.say(text)

        #expect(harness.performed == 0)
        #expect(harness.keys.isEmpty)
        #expect(harness.asked.total == 0)
    }

    /// The person goes to another tab after the reading: Command-W would close that one.
    @Test(arguments: ["Fecha o YouTube", "close YouTube"])
    func nothingIsClosedWhenAnotherTabCameToTheFrontMeanwhile(_ text: String) async {
        let harness = Harness(elements: browserElements(selected: 1))
        harness.reader.withState { state in
            for index in state.nodes.indices where state.nodes[index].element.role == .tab {
                let isIt = state.nodes[index].key == "t1"
                state.nodes[index].element.isSelected = isIt
                state.nodes[index].element.value = isIt ? "1" : "0"
            }
        }

        await harness.say(text)

        #expect(harness.performed == 0)
        #expect(harness.keys.isEmpty)
    }

    /// With no strip to read, the window's title says whether it is still the same page; a count in it may change.
    @Test(arguments: [("(3) Gatos - YouTube", true), ("Gatos - YouTube", true), ("Caixa de entrada", false)])
    func aWindowWithNoStripIsKnownByItsTitle(_ then: String, _ closes: Bool) async {
        let harness = Harness(elements: [element("w", .window, "AXWindow", depth: 0)], titles: ("(2) Gatos - YouTube", then))

        await harness.say("Fecha o YouTube")

        #expect(harness.keys == (closes ? ["press cmd+w"] : []))
        #expect(harness.asked.total == 0)
    }

    @Test func nothingIsClosedByNameWhenTheTabDoesNotComeToTheFront() async {
        let harness = Harness(elements: browserElements(), selects: false)

        await harness.say("Fecha o YouTube?")

        #expect(harness.performed == 1)
        #expect(harness.keys.isEmpty)
    }

    @Test func nothingIsClosedWhenTheTabDoesNotComeToTheFront() async {
        let harness = Harness(elements: browserElements(), selects: false)

        await harness.say("fecha a aba do YouTube")

        #expect(harness.performed == 1)
        #expect(harness.keys.isEmpty)
        #expect(await harness.journal.entries().last?.outcome
            == .failed(reason: "Tab asked to close is not confirmed in front"))
    }

    /// A title with a word that would be asked about on a button: changing to a tab is not buying.
    @Test(arguments: ["Comprar passagens - Companhia", "Excluir conta - Ajuda", "Enviar - Caixa de saída", "Pagamento"])
    func changingToATabNeverAsks(_ title: String) async {
        var elements = browserElements()
        elements[3] = tab("t2", title, x: 110)
        let harness = Harness(elements: elements)

        await harness.say("aba 2")

        #expect(harness.performed == 1)
        #expect(harness.asked.total == 0)
    }

    @Test func nextAndThenNextAgainPressControlTab() async {
        let harness = Harness(elements: browserElements())

        await harness.say("próxima aba")
        await harness.say("próxima")
        await harness.say("anterior")

        #expect(harness.keys == ["press ctrl+tab", "press ctrl+tab", "press ctrl+shift+tab"])
        #expect(harness.asked.total == 0)
    }

    @Test func nextGoesOnFromATabPressedByNumber() async {
        let harness = Harness(elements: browserElements())

        await harness.say("vai para a aba 2")
        await harness.say("próxima")

        #expect(harness.performed == 1)
        #expect(harness.keys == ["press ctrl+tab"])
    }
}
