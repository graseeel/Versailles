import Foundation
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// A browser whose videos make no sound, as most of those of a feed: a page that lists them, the page of one, and posts with a
/// video each. A press does what it does there, and a video that plays moves with the test's time.
final class SilentPages: @unchecked Sendable {
    enum Page: Equatable {
        case list, player(String), posts, search, tab, anotherApplication
    }
    /// What the page of a video, or a post, shows of it.
    struct Player: Equatable {
        var playsAtOnce = true
        /// The buttons and the bar of the player; without them nothing says that it plays.
        var showsControls = true
        /// "Tocando em 3 de 120 s", under the video.
        var tellsTheTime = false
        /// The bar goes from 0 to the length, or the time is written beside it.
        var writesTheTime = false
        /// It opens over the page, whose address and title stay.
        var opensHere = false
        /// A press on it does nothing.
        var isDead = false
        /// Something else is shown first, with a button to skip it and none to pause.
        var hasAnAdvertisement = false
        /// Another video, beside it, plays by itself.
        var hasAnotherBeside = false
        /// The seconds the page takes to draw its player.
        var isDrawnAfter = 0
        /// The videos of the posts show no buttons, wherever the pointer is.
        var hidesControls = false
    }

    static let app = AppRef(bundleID: "com.example.browser", name: "Navegador", pid: 7)
    static let videos: [(id: String, title: String, channel: String, length: String)] = [
        ("e11", "Gato astronauta aprende a miar em órbita", "KamiKit", "4:12"),
        ("e12", "Pão de ervas sem sovar em vinte minutos", "Cozinha da Lia", "12:40"),
        ("e13", "Como montar um telescópio caseiro", "Astro Rafa", "9:05"),
        ("e14", "O jardim que cresce na janela", "Débora Lima", "6:31"),
    ]
    static let people = [("e21", "Débora Lima", "Meu gato descobriu a impressora."), ("e22", "Caio Prado", "A lua vista do quintal, sem filtro."),
                         ("e23", "Lia Moura", "Dobrei uma garça em trinta segundos.")]

    private let lock = NSLock()
    private let time: ManualTimeSource
    private let player: Player
    private var page: Page
    private var playing: (since: ContinuousClock.Instant, post: Int?)?
    private var opened: ContinuousClock.Instant?
    private var generation: UInt64 = 1

    init(_ page: Page, _ player: Player = Player(), time: ManualTimeSource, playing post: Int? = nil) {
        self.page = page
        self.player = player
        self.time = time
        if let post { playing = (time.source.now(), post) }
    }

    var front: Page { lock.withLock { page } }
    var isPlaying: Bool { lock.withLock { playing != nil } }

    // MARK: What a step does

    func take(_ action: Action) {
        lock.withLock {
            switch action {
            case let .click(.element(id), _, _), let .performElementAction(id, _): press(id.rawValue)
            case let .openURL(url): (page, playing) = (url.absoluteString.contains("search") ? .search : .tab, nil)
            // What played goes on behind it.
            case .openApplication: page = .anotherApplication
            case let .press(combo) where combo.modifiers == [.command] && ["t", "n", "2"].contains(combo.key): (page, playing) = (.tab, nil)
            default: break
            }
        }
    }

    private func press(_ id: String) {
        guard !player.isDead else { return }
        if let video = Self.videos.first(where: { $0.id == id }) {
            page = .player(video.title)
            opened = time.source.now()
            playing = player.playsAtOnce ? (time.source.now(), nil) : nil
        } else if let post = Self.people.firstIndex(where: { "p" + $0.0 == id }) {
            playing = playing?.post == post ? nil : (time.source.now(), post)
        } else if id == "e31" {
            playing = playing == nil ? (time.source.now(), nil) : nil
        } else if id == "e41" {
            page = .tab
        }
    }

    // MARK: What it shows

    func reading() -> ObservationUpdate {
        lock.withLock {
            generation += 1
            var update = ObservationUpdate(snapshot: snapshot(), elementsInvalidated: true)
            // Steps of the scripts name what is on the screen now.
            update.generation = 1
            return update
        }
    }

    private func snapshot() -> AccessibilitySnapshot {
        var elements = [Self.element("w", .group, nil, Rect(x: 0, y: 80, width: 1200, height: 800), raw: "AXWebArea"),
                        Self.element("e41", .tab, "Outra aba", Rect(x: 300, y: 20, width: 200, height: 30)),
                        Self.element("e42", .textField, "Pesquisar", Rect(x: 300, y: 90, width: 400, height: 36))]
        var title = "Teste vídeos", address: UInt64 = 1
        switch page {
        case .list: elements += Self.cards()
        case let .player(name):
            if player.opensHere { elements += Self.cards() } else { (title, address) = (name + " - Teste vídeos", 2) }
            elements.append(Self.element("e30", .staticText, name, Rect(x: 100, y: 660, width: 800, height: 40)))
            guard opened.map({ $0.duration(to: time.source.now()) >= .seconds(player.isDrawnAfter) }) ?? true else { break }
            if player.hasAnotherBeside {
                elements.append(Self.element("e38", .group, "Player de vídeo", Rect(x: 100, y: 140, width: 800, height: 450)))
                elements.append(Self.element("e39", .button, "Pausar", Rect(x: 1_000, y: 260, width: 30, height: 26)))
            }
            if player.hasAnAdvertisement {
                elements.append(Self.element("e36", .staticText, "Anúncio 0:0\(max(0, 9 - second))", Rect(x: 120, y: 540, width: 120, height: 20)))
                elements.append(Self.element("e37", .button, "Pular anúncio", Rect(x: 760, y: 530, width: 130, height: 36)))
            } else if player.showsControls { elements += controls("e31", playing: playing != nil, at: Rect(x: 100, y: 140, width: 800, height: 450)) }
            if player.tellsTheTime {
                elements.append(Self.element("e35", .staticText, "\(playing == nil ? "Pausado" : "Tocando") em \(second) de 120 s", Rect(x: 100, y: 720, width: 300, height: 20)))
            }
        case .posts:
            (title, address) = ("Teste três posts", 3)
            for (index, person) in Self.people.enumerated() {
                let top = 100 + Double(index) * 260
                elements.append(Self.element("a" + person.0, .group, person.1, Rect(x: 300, y: top, width: 500, height: 250), raw: "AXGroup", subrole: "AXDocumentArticle"))
                elements.append(Self.element("n" + person.0, .link, person.1, Rect(x: 310, y: top + 5, width: 120, height: 20), parent: "a" + person.0))
                elements.append(Self.element("t" + person.0, .staticText, person.2, Rect(x: 310, y: top + 30, width: 400, height: 20), parent: "a" + person.0))
                if player.hidesControls {
                    elements.append(Self.element("v" + person.0, .group, "Player de vídeo", Rect(x: 310, y: top + 55, width: 320, height: 180), parent: "a" + person.0))
                    continue
                }
                let isOn = playing?.post == index
                elements += controls("p" + person.0, playing: isOn, at: Rect(x: 310, y: top + 55, width: 480, height: 160), parent: "a" + person.0)
            }
        case .search:
            (title, address) = ("Pesquisa", 4)
            elements += Self.cards()
        case .tab: (title, address) = ("Outra aba", 5)
        case .anotherApplication: (title, address, elements) = ("Notas", 0, [])
        }
        var snapshot = AccessibilitySnapshot(app: Self.app, windowTitle: title, elements: elements, capturedAt: Date(timeIntervalSince1970: 1_750_000_000 + time.elapsed / .seconds(1)))
        snapshot.pageFingerprint = address
        return snapshot
    }

    /// Where the video that plays is.
    private var second: Int { playing.map { Int($0.since.duration(to: time.source.now()).components.seconds) } ?? 0 }

    private func controls(_ id: String, playing isOn: Bool, at frame: Rect, parent: String? = nil) -> [ScreenElement] {
        let bar = Rect(x: frame.minX + 10, y: frame.maxY - 14, width: frame.size.width - 20, height: 8)
        var slider = Self.element("s" + id, .slider, "Barra de tempo do vídeo", bar, parent: parent)
        let at = isOn ? playing.map { Double($0.since.duration(to: time.source.now()) / .milliseconds(1)) / 1_000 } ?? 0 : 0
        (slider.minValue, slider.maxValue, slider.value) = (0, 120, String(at))
        var shown = [Self.element(id, .button, isOn ? "Pausar" : "Reproduzir", Rect(x: frame.minX + 10, y: frame.maxY - 44, width: 30, height: 26), parent: parent),
                     slider]
        if player.writesTheTime {
            slider.value = nil
            (slider.minValue, slider.maxValue) = (nil, nil)
            shown[1] = slider
            shown.append(Self.element("c" + id, .staticText, "0:0\(min(9, Int(at))) / 2:00", Rect(x: frame.minX + 50, y: frame.maxY - 44, width: 90, height: 20), parent: parent))
        }
        return shown
    }

    private static func cards() -> [ScreenElement] {
        videos.enumerated().map { index, video in
            element(video.id, .link, "\(video.title) \(video.channel) \(video.length)",
                    Rect(x: 40 + Double(index % 2) * 420, y: 150 + Double(index / 2) * 260, width: 400, height: 250))
        }
    }

    private static func element(
        _ id: String, _ role: ElementRole, _ label: String?, _ frame: Rect, raw: String? = nil, subrole: String? = nil, parent: String? = nil
    ) -> ScreenElement {
        let names: [ElementRole: String] = [.link: "AXLink", .button: "AXButton", .staticText: "AXStaticText", .slider: "AXSlider", .tab: "AXRadioButton",
                                            .textField: "AXTextField"]
        return ScreenElement(
            id: ElementID(rawValue: id), role: role, rawRole: raw ?? names[role] ?? "AXGroup", subrole: subrole, label: label, frame: frame, isEnabled: true,
            actions: [.link, .button, .tab].contains(role) ? ["AXPress"] : [], parent: parent.map(ElementID.init(rawValue:)), app: app)
    }
}

/// One request on those pages, with a model that answers from a script, and what came of it.
struct SilentTurn {
    var executed: [String] = []
    /// How many times the model was asked again.
    var rounds = 0
    var errors: [String] = []
    var questions = 0
    /// How long the request kept the application busy, on the test's time.
    var busy: Duration = .zero
    /// From the first step until the end.
    var afterTheStep: Duration = .zero
    var notes: [String?] = []
    var log: [String] = []
}

extension SilentPages {
    private actor Sound: MediaPlaybackProbing {
        let answer: Bool?
        init(_ answer: Bool?) { self.answer = answer }
        func isAudioPlaying() async -> Bool? { answer }
        func isAnySoundPlaying() async -> Bool? { answer }
    }

    private final class Notes: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        private var at: ContinuousClock.Instant?
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        func stepped(_ now: ContinuousClock.Instant) { lock.withLock { at = at ?? now } }
        var all: [String] { lock.withLock { lines } }
        var firstStep: ContinuousClock.Instant? { lock.withLock { at } }
    }

    static func click(_ id: String) -> PlannedStep {
        .action(LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: id)), button: .left, count: 1), origin: .planner))
    }
    static func step(_ action: Action) -> PlannedStep { .action(LoopTestFixtures.step(action, origin: .planner)) }
    static let elsewhere = step(.openURL(URL(string: "https://www.example.com/search?q=Teste+v%C3%ADdeos")!))

    /// `answers`: what the model writes each time it is asked; the last one again and again. `asks`: the steps a person is asked about.
    /// `shown`: the video the application finds by its name and presses by itself, before any model. `after`: what was said and answered just before.
    static func run(
        _ request: String, on page: Page, _ player: Player = Player(), answers: [[PlannedStep]], sound: Bool? = false, playing post: Int? = nil, shown: String? = nil,
        after: RecentConversation.Exchange? = nil, asks: @escaping @Sendable (ActionStep) -> Bool = { _ in false }
    ) async -> SilentTurn {
        let time = ManualTimeSource(), pages = SilentPages(page, player, time: time, playing: post), notes = Notes()
        let router = FakeTurnRouter(
            routeHandler: { _, _ in
                guard let shown else { return .planner(stream: makePlannedStream(answers[0])) }
                var step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: shown)), button: .left, count: 1), origin: .fastPath)
                step.rationale = PlayByName.shownRationale
                return .local(steps: [step])
            },
            continueHandler: { _, context in makePlannedStream(answers[min(context.iteration, answers.count - 1)]) })
        let executor = FakeStepExecutor(customHandler: { step in
            notes.stepped(time.source.now())
            pages.take(step.action)
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        })
        let gate = FakeStepGate { step, _ in
            guard asks(step) else { return .allow }
            return .confirm(request: ConfirmationRequest(id: UUID(), summary: "Clicar?", risk: .medium, step: step, expiresAt: Date().addingTimeInterval(600)))
        }
        let recent = RecentRequest()
        if let after { recent.conversation.note(after, at: time.source.now()) }
        let harness = LoopTestHarness(
            time: time, observer: FakeObserver(snapshot: pages.reading().snapshot, reobserveHandler: { _, _ in pages.reading() }), router: router, gate: gate,
            executor: executor, overlay: LoopFakeOverlay(confirmationBehavior: .deny()), diagnostics: { notes.add($0) }, mediaPlayback: Sound(sound),
            recentRequest: recent)
        // Time goes on only to the next wait of the request, once nothing else is left to run: a slow machine changes nothing.
        let clock = Task {
            var wake: Duration?, turns = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1))
                let next = time.nextWake
                (wake, turns) = (next, next == wake ? turns + 1 : 0)
                if turns >= 8, time.advanceToNextWake(within: .seconds(5)) { (wake, turns) = (nil, 0) }
            }
        }
        let began = time.source.now()
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(request))
        let ended = time.source.now()
        clock.cancel()
        var turn = SilentTurn()
        turn.executed = await harness.executor.executedSteps.map { LoopDiagnostics.verb(of: $0.action) }
        turn.notes = await router.continuationContexts.map(\.plannerNote)
        turn.rounds = turn.notes.count
        turn.errors = await harness.overlay.states.filter { $0.0 == .error }.compactMap(\.1)
        turn.questions = await harness.overlay.confirmationRequests.count
        turn.busy = began.duration(to: ended)
        turn.afterTheStep = notes.firstStep.map { $0.duration(to: ended) } ?? .zero
        turn.log = notes.all
        await harness.coordinator.stop()
        return turn
    }
}
