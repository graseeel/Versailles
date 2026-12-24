import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// Opening an application or an address is decided and done before the screen is read.
@Suite("Decide before reading the screen", .timeLimit(.minutes(5)))
struct DecideBeforeReadingTests {
    private static let open = LoopTestFixtures.step(.openApplication(name: "Mapas"), origin: .fastPath)
    /// What the glance brings: the application, and no element of the screen.
    private static let glance = ObservationUpdate(
        snapshot: AccessibilitySnapshot(app: LoopTestFixtures.sampleApp, windowTitle: "Tudo", elements: [], capturedAt: Date()))

    private static func harness(observer: FakeObserver, gate: FakeStepGate = FakeStepGate(), screenless: Bool = true) -> LoopTestHarness {
        LoopTestHarness(
            observer: observer,
            router: FakeTurnRouter(routeHandler: { _, _ in .local(steps: [open], spokenReply: nil) }, screenless: screenless),
            gate: gate, executor: FakeStepExecutor())
    }

    @Test func theStepGoesOutWithNoReading() async {
        let observer = FakeObserver()
        await observer.answerGlance(Self.glance)
        let harness = Self.harness(observer: observer)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre o Mapas"))
        #expect(await harness.executor.executedSteps.map(\.action) == [Self.open.action])
        #expect(await observer.currentCount == 0)
        #expect(await SignalWait.poll { await observer.reobserveActions.count == 1 }, "read behind the step")
        await harness.coordinator.stop()
    }

    @Test(arguments: [(true, false), (false, true)])
    func withoutAGlanceOrWhenTheWordsDoNotSettleItTheScreenIsReadFirst(screenless: Bool, glances: Bool) async {
        let observer = FakeObserver()
        if glances { await observer.answerGlance(Self.glance) }
        let harness = Self.harness(observer: observer, screenless: screenless)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre o Mapas"))
        #expect(await observer.currentCount == 1)
        #expect(await harness.executor.executedSteps.count == 1)
        await harness.coordinator.stop()
    }

    @Test("What the gate does not allow on the glance is judged again on the whole screen", arguments: [true, false])
    func judgedAgain(wholeScreenAllows: Bool) async {
        let observer = FakeObserver()
        await observer.answerGlance(Self.glance)
        let gate = FakeStepGate { _, context in
            let whole = context.snapshot?.elements.isEmpty == false
            return whole && wholeScreenAllows ? .allow : .block(reason: "held")
        }
        let harness = Self.harness(observer: observer, gate: gate)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre o Mapas"))
        #expect(await observer.currentCount == 1)
        #expect(await gate.evaluatedSteps.count == 2)
        #expect(await harness.executor.executedSteps.count == (wholeScreenAllows ? 1 : 0))
        await harness.coordinator.stop()
    }

    private static let engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: InstalledAppsCatalog(initialApps: [
        InstalledApp(displayName: "Mapas", bundleID: "test.maps", path: "/Applications/Mapas.app"),
        InstalledApp(displayName: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
        InstalledApp(displayName: "Calculadora", bundleID: "com.apple.calculator", path: "/Applications/Calculator.app"),
    ])))

    private static func needsNoScreen(_ text: String) -> Bool {
        engine.needsNoScreen(LoopTestFixtures.transcript(text), context: RoutingContext(sessionOpen: true))
    }

    @Test(arguments: [
        "abre o Mapas", "abre o Safari", "open Safari", "abre o site exemplo.com", "aumenta o volume", "abaixa o volume",
        "tira o som", "abre o Mapas e cria uma nota", "abre o Mapas e aumenta o volume", "abre o Mapas e clica em Enviar",
        "abre a Calculadora e calcula 71 vezes 71", "abre o site exemplo.com e clica em Entrar",
    ])
    func settledByTheWords(_ text: String) { #expect(Self.needsNoScreen(text)) }

    @Test(arguments: [
        "clica em Enviar", "rola pra baixo", "mais", "pausa o vídeo", "pausa a música", "próxima música", "próxima aba",
        "abre o primeiro vídeo", "abre a mensagem da Ana", "fecha a janela", "para", "tela cheia", "volta 10 segundos",
        "clica em Enviar e abre o Mapas", "abre o site exemplo.com e toca o vídeo de abertura",
    ])
    func inDoubtTheScreenIsRead(_ text: String) { #expect(!Self.needsNoScreen(text)) }

    /// A site and then something on it: only the address is local. No new item with the browser's shortcuts, and a
    /// search of the site table stays one address.
    @Test func aSiteAndThenSomethingOnItOpensTheAddressFirst() throws {
        func decide(_ text: String) -> FastPathDecision {
            Self.engine.fastPath.evaluate(
                transcript: LoopTestFixtures.transcript(text), sessionOpen: true, snapshot: nil, lastActionLine: nil)
        }
        let address = try #require(URL(string: "https://exemplo.com"))
        for text in ["abre o site exemplo.com e clica em Entrar", "abre o site exemplo.com e cria um documento novo"] {
            #expect(decide(text).actions == [.openURL(address)], "\(text)")
            #expect(decide(text).route == .planner, "\(text)")
        }
        #expect(decide("abre o youtube e pesquisa gatos").actions
            == decide("entra no youtube e pesquisa gatos").actions)
    }

    /// Live speech may have opened the application already: the rest is read on the screen, as always.
    @Test func wordsAlreadyActedOnReadTheScreen() {
        var said = LoopTestFixtures.transcript("abre o Mapas e cria uma nota")
        said.continuesLastAction = true
        #expect(!Self.engine.needsNoScreen(said, context: RoutingContext(sessionOpen: true)))
    }

    /// Two parts, the real router: nothing of the screen in front is read, the opening is judged on the glance and
    /// each step after it on the screen of what was opened.
    @Test func aSumForTheCalculatorReadsOnlyTheCalculator() async {
        let calculator = AppRef(bundleID: "com.apple.calculator", name: "Calculadora", pid: 60)
        var after = Self.glance
        after.snapshot = AccessibilitySnapshot(
            app: calculator, windowTitle: "Calculadora",
            elements: [ScreenElement(id: ElementID(rawValue: "f"), role: .textField, rawRole: "AXTextField",
                                     isFocused: true, app: calculator)],
            capturedAt: Date(), focusedElement: ElementID(rawValue: "f"))
        let opened = after
        let observer = FakeObserver()
        await observer.answerGlance(Self.glance)
        await observer.setObservation(opened)
        let judged = JudgedScreens()
        let gate = FakeStepGate { step, context in
            judged.add(context.snapshot?.app.bundleID, for: step.action)
            return .allow
        }
        let router = FakeTurnRouter(
            routeHandler: { try await Self.engine.route(transcript: $0, context: $1) }, screenless: true)
        let harness = LoopTestHarness(observer: observer, router: router, gate: gate, executor: FakeStepExecutor())
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre a Calculadora e calcula 71 vezes 71"))
        #expect(await harness.executor.executedSteps.count == 3)
        #expect(judged.apps == [LoopTestFixtures.sampleApp.bundleID, "com.apple.calculator", "com.apple.calculator"])
        await harness.coordinator.stop()
    }

    /// The part left to the model is planned on the screen of what was opened, never on the glance.
    @Test func theRestIsPlannedOnTheNewScreen() async {
        let observer = FakeObserver()
        await observer.answerGlance(Self.glance)
        let new = ObservationUpdate(snapshot: AccessibilitySnapshot(
            app: LoopTestFixtures.sampleApp, windowTitle: "Nova",
            elements: [ScreenElement(id: ElementID(rawValue: "b"), role: .button, rawRole: "AXButton", label: "Enviar")],
            capturedAt: Date()))
        await observer.setObservation(new)
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(Self.open)])) },
            continueHandler: { _, _ in makePlannedStream([.control(.done)]) },
            screenless: true)
        let harness = LoopTestHarness(observer: observer, router: router, executor: FakeStepExecutor())
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre o Mapas e clica em Enviar"))
        #expect(await observer.currentCount == 0, "nothing read before the opening")
        #expect(await router.continuationContexts.map { $0.snapshot?.windowTitle } == ["Nova"])
        await harness.coordinator.stop()
    }

    @Test(arguments: [("pausa a música", true, true), ("próxima música", true, true), ("pausa a música", false, false),
                      ("pausa o vídeo", true, false), ("toca a música", true, false)])
    func aMediaKeyOnlyForTheSoundThatIsHeard(text: String, playing: Bool, settled: Bool) {
        var context = RoutingContext(sessionOpen: true)
        context.audioPlaying = playing
        #expect(Self.engine.needsNoScreen(LoopTestFixtures.transcript(text), context: context) == settled)
    }

    /// The same keys on a screen full of players as on the glance.
    @Test func theTreeChangesNothingInThoseAnswers() {
        let buttons = ["Pausar", "Reproduzir", "Próxima", "Próxima faixa", "Anterior", "Ativar som"].enumerated().map { index, name in
            ScreenElement(id: ElementID(rawValue: "b\(index)"), role: .button, rawRole: "AXButton", label: name)
        }
        let full = AccessibilitySnapshot(app: LoopTestFixtures.sampleApp, windowTitle: "Vídeo", elements: buttons, capturedAt: Date())
        for intent: ScreenIntent in [.volume(steps: 3), .volume(steps: -2), .mute, .media(.pause), .media(.next), .media(.previous)] {
            #expect(ScreenlessRequest.allows(intent, namesWhatIsHeard: true, audioPlaying: true))
            let onGlance = ScreenIntentResolver().resolve(
                intent, on: Self.glance.snapshot, audioPlaying: true, namesWhatIsHeard: true, namesTheMedia: true)
            #expect(onGlance == ScreenIntentResolver().resolve(
                intent, on: full, audioPlaying: true, namesWhatIsHeard: true, namesTheMedia: true))
            guard case let .actions(actions) = onGlance else { Issue.record("no key"); continue }
            #expect(!actions.isEmpty && actions.allSatisfy(ScreenlessRequest.allows))
        }
    }

    @Test(arguments: ["test.player", "com.apple.Safari"])
    func theVolumeKeysGoOneAfterTheOther(front: String) async throws {
        let observer = FakeObserver()
        var seen = Self.glance
        seen.snapshot.app = AppRef(bundleID: front, name: "Front", pid: 50)
        await observer.answerGlance(seen)
        let key = try KeyCombo(key: "volume-up")
        let steps = (0 ..< 4).map { _ in LoopTestFixtures.step(.press(key), origin: .fastPath) }
        let harness = LoopTestHarness(
            observer: observer, router: FakeTurnRouter(routeHandler: { _, _ in .local(steps: steps, spokenReply: nil) }, screenless: true),
            executor: FakeStepExecutor())
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("aumenta o volume"))
        #expect(await harness.executor.executedSteps.count == 4)
        #expect(await observer.currentCount == 0)
        #expect(await SignalWait.poll { await observer.reobserveActions.count == 1 }, "one reading, behind the last")
        await harness.coordinator.stop()
    }

    /// The system's keys go to the system, not to the dialog. Every key the dialog could get stays refused.
    @Test func onlyTheSystemKeysPassAnOpenSecurityDialog() async throws {
        let app = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 50)
        let sheet = ScreenElement(id: ElementID(rawValue: "s"), role: .window, rawRole: "AXSheet", subrole: "AXDialog", app: app)
        let allow = ScreenElement(id: ElementID(rawValue: "a"), role: .button, rawRole: "AXButton", label: "Permitir",
                                  isFocused: true, parent: sheet.id, app: app)
        let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Finder", elements: [sheet, allow], capturedAt: Date())
        func verdict(_ key: String, _ modifiers: Set<Modifier> = []) async throws -> StepGateDecision {
            await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(
                step: LoopTestFixtures.step(.press(try KeyCombo(key: key, modifiers: modifiers)), origin: .fastPath),
                context: StepGateContext(snapshot: snapshot, focusedApp: app))
        }
        for key in ["volume-up", "volume-down", "volume-mute", "media-play-pause", "media-next", "media-previous"] {
            #expect(try await verdict(key) == .allow, "\(key)")
        }
        for key in ["space", "return", "escape", "tab", "left", "right", "up", "down", "a"] {
            let decision = try await verdict(key)
            guard case .block = decision else { Issue.record("\(key) was not refused: \(decision)"); continue }
        }
        guard case .block = try await verdict("return", [.command]) else { Issue.record("cmd+return"); return }
    }

    /// The real gate, over every kind of surface the tree can reveal: what it holds on the whole screen, it never lets go
    /// on the glance. This is why only these actions may start from one.
    @Test func theGlanceNeverLetsGoWhatTheWholeScreenHolds() async throws {
        let flows: [SensitiveFlow] = [
            .checkout, .banking, .messaging, .deletion, .installation, .sharing, .upload, .browserPermission, .accountAccess,
            .authentication, .sensitiveForm, .securitySettings, .dataLoss, .documentEditing, .notice, .plainReturn,
        ]
        let apps = ["com.apple.Safari", "com.apple.systempreferences", "com.apple.finder", "com.apple.Terminal",
                    "com.apple.SecurityAgent", "com.1password.1password", "test.unknown"]
        let actions: [Action] = [.openApplication(name: "Mapas"), .openApplication(name: "Terminal"),
                                 .openURL(URL(string: "https://exemplo.com")!),
                                 .press(try KeyCombo(key: "volume-up")), .press(try KeyCombo(key: "media-play-pause"))]
        let space = Action.press(try KeyCombo(key: "space"))
        let elements = [
            ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow"),
            ScreenElement(id: ElementID(rawValue: "s"), role: .textField, rawRole: "AXTextField", subrole: "AXSecureTextField"),
            ScreenElement(id: ElementID(rawValue: "b"), role: .button, rawRole: "AXButton", label: "Comprar agora"),
            ScreenElement(id: ElementID(rawValue: "d"), role: .window, rawRole: "AXWindow", subrole: "AXSystemDialog"),
        ]
        var held = 0
        for bundle in apps {
            let app = AppRef(bundleID: bundle, name: bundle, pid: 50)
            for action in actions + [space] {
                #expect((ScreenlessRequest.allows(action) && !SuspiciousPagePolicy.actsOnPage(action)) == (action != space))
                let step = LoopTestFixtures.step(action, origin: .fastPath)
                func verdict(_ elements: [ScreenElement], _ flows: Set<SensitiveFlow>, web: Bool) async -> Bool {
                    let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Pagamento", elements: elements, capturedAt: Date())
                    var context = StepGateContext(snapshot: snapshot, focusedApp: app)
                    context.sensitiveFlows = flows
                    if action == .openApplication(name: "Terminal") { context.resolvedApplicationBundleID = "com.apple.Terminal" }
                    context.isWebPage = web
                    let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
                    return await gate.evaluate(step: step, context: context) == .allow
                }
                let onGlance = await verdict([elements[0]], [], web: false)
                for flow in flows.map({ Set([$0]) }) + [Set(flows)] {
                    for web in [false, true] {
                        let onWhole = await verdict(elements, flow, web: web)
                        guard action != space else {
                            if !onWhole { held += 1 }
                            continue
                        }
                        #expect(onWhole || !onGlance, "\(bundle) \(action) \(flow.map(\.rawValue)) web=\(web)")
                    }
                }
            }
        }
        #expect(held > 0, "the same trees do hold a key that reaches the application")
    }
}

private final class JudgedScreens: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String?] = []

    var apps: [String?] { lock.withLock { seen } }
    func add(_ app: String?, for action: Action) { lock.withLock { seen.append(app) } }
}
