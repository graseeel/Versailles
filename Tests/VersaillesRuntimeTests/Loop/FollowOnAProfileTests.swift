import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// The page of somebody, whose button is in no list, with whom else to follow in a list beside it. It answers each press as a site does.
private actor NetworkPage: Observer {
    struct Shape: Sendable {
        /// What the button of the page itself says, and what it says once pressed.
        var before: String
        var after: String
        /// What the button of each other one says, and what it says once pressed.
        var others = (before: "Seguir", after: "Seguindo")
        /// The list shows up only with the press.
        var isListLate = false
        /// The button that agrees to stop, in the question the page asks first.
        var agrees: String?
        /// What the page sells, in a box of its own.
        var sells: String?
    }

    static let others = ["Ana Prado", "Rui Melo"]
    private let shape: Shape
    private var changed: Set<String> = []
    private var isAsking = false
    private var generation = 0
    private(set) var pressed: [String] = []

    init(_ shape: Shape) { self.shape = shape }

    func press(_ button: String) {
        pressed.append(button)
        switch button {
        case "follow" where shape.agrees != nil: isAsking = true
        case "agree":
            isAsking = false
            changed.insert("follow")
        default: changed.insert(button)
        }
    }

    private func next() -> ObservationUpdate {
        generation += 1
        var page = [PostScreens.group("head", Rect(x: 400, y: 100, width: 600, height: 200), [
            PostScreens.text("name", "Ana Luz", at: 420, 150),
            PostScreens.button("follow", changed.contains("follow") ? shape.after : shape.before, at: 900, 150),
        ])]
        if let sells = shape.sells {
            page.append(PostScreens.group("shop", Rect(x: 1_050, y: 100, width: 300, height: 70), [
                PostScreens.text("offer", "Mais desta conta", at: 1_060, 100), PostScreens.button("sells", sells, at: 1_060, 130),
            ]))
        }
        if !shape.isListLate || !pressed.isEmpty {
            page.append(PostScreens.group("side", Rect(x: 1_050, y: 180, width: 300, height: 300), raw: "AXList", Self.others.enumerated().map { index, name in
                let y = 200 + Double(index) * 80, button = "other.\(index)"
                return PostScreens.group("row.\(index)", Rect(x: 1_050, y: y, width: 300, height: 70), [
                    PostScreens.text("who.\(index)", name, at: 1_060, y),
                    PostScreens.button(button, changed.contains(button) ? shape.others.after : shape.others.before, at: 1_280, y),
                ])
            }))
        }
        if isAsking, let agrees = shape.agrees {
            page.append(PostScreens.group("dialog", Rect(x: 500, y: 300, width: 400, height: 200), subrole: "AXApplicationDialog", [
                PostScreens.text("asks", "\(agrees) @analuz?", at: 520, 320), PostScreens.button("agree", agrees, at: 520, 440), PostScreens.button("keep", "Cancelar", at: 700, 440),
            ]))
        }
        return ObservationUpdate(snapshot: PostScreens.screen("Ana Luz (@analuz) / Mural", page, generation: generation), generation: UInt64(generation))
    }

    func beginActiveObservation() async {}
    func endActiveObservation() async {}
    func listenBeforeAction() async {}
    func readiness(of app: AppRef, forTyping: Bool) async -> StepReadiness? { nil }
    func currentObservation() async throws -> ObservationUpdate { next() }
    func reobserve(after action: Action) async throws -> ObservationUpdate { next() }
    func readNow() async throws -> ObservationUpdate { next() }
}

private struct NoSound: MediaPlaybackProbing {
    func isAudioPlaying() async -> Bool? { false }
    func isAnySoundPlaying() async -> Bool? { false }
}

/// Passes the loop's short waits at once, so that no test waits on the real clock.
private final class QuickWaits: @unchecked Sendable {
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

/// The whole way of a request on the page of somebody with others in a list beside it: the button is found, pressed after one more
/// reading, and known again when the page shows that it worked.
@Suite("To follow on the page of somebody, beside a list of others", .timeLimit(.minutes(1)))
struct FollowOnAProfileTests {
    private struct Bench {
        let page: NetworkPage
        let overlay = LoopFakeOverlay(confirmationBehavior: .approve())
        let coordinator: SessionCoordinator

        init(_ shape: NetworkPage.Shape) {
            let page = NetworkPage(shape), engine = TurnRouterEngine()
            self.page = page
            coordinator = SessionCoordinator(
                dependencies: SessionCoordinator.Dependencies(
                    router: FakeTurnRouter(routeHandler: { transcript, context in
                        switch try await engine.route(transcript: transcript, snapshot: context.snapshot, context: RouterSessionContext(context)) {
                        // As the application does it.
                        case let .unableToDecide(message, _): return .local(steps: [], spokenReply: message)
                        case let .steps(steps, _, _): return .local(steps: steps)
                        case let .planned(stream, _): return .planner(stream: stream)
                        case .ignored: return .ignore
                        case let .continuous(request, _): return .continuous(request)
                        }
                    }),
                    gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
                    executor: FakeStepExecutor(customHandler: { step in
                        if case let .performElementAction(id, _) = step.action { await page.press(PostScreens.name(id)) }
                        return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
                    }),
                    observer: page, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(), mediaPlayback: NoSound()),
                configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)),
                timeSource: QuickWaits().source)
        }

        func say(_ text: String, by origin: RequestOrigin = .shortcut) async {
            var request = LoopTestFixtures.transcript(text)
            request.origin = origin
            await coordinator.runTurn(transcript: request)
        }
        var pressed: [String] { get async { await page.pressed } }
        var questions: [String] { get async { await overlay.confirmationRequests.map(\.summary) } }
        /// What is already so is shown as an answer, and the rest as a state.
        var shown: [String] { get async { await overlay.states.compactMap(\.1) + overlay.answers.map(\.text) } }
    }

    private func done(_ said: String, _ name: String) throws -> String { SpokenMessages.itemDone(try #require(ItemRequest.read(said)), name) }

    /// One click, and the person hears that it worked, with the list there all along or only after the press.
    @Test(arguments: [
        ("Segue esse perfil", "Seguir @analuz", "Seguindo @analuz"), ("Segue a Ana Luz", "Seguir", "Seguindo"),
        ("Deixa de seguir esse perfil", "Seguindo @analuz", "Seguir @analuz"), ("Deixa de seguir a Ana Luz", "Seguindo", "Seguir"),
    ])
    func whoThePageIsAbout(said: String, before: String, after: String) async throws {
        let told = try done(said, "Ana Luz")
        for isListLate in [false, true] {
            for origin in [RequestOrigin.shortcut, .typed] {
                let bench = Bench(.init(before: before, after: after, isListLate: isListLate))
                await bench.say(said, by: origin)
                let (pressed, questions, shown) = await (bench.pressed, bench.questions, bench.shown)
                #expect(pressed == ["follow"] && questions.isEmpty, "\(said) \(isListLate) \(origin) \(pressed) \(questions)")
                #expect(shown.contains(told), "\(said) \(isListLate) \(origin) \(shown)")
            }
        }
    }

    @Test(arguments: [
        ("Follow this account", "Follow @analuz", "Following @analuz"), ("Follow Ana Luz", "Follow", "Following"),
        ("Unfollow this account", "Following @analuz", "Follow @analuz"), ("Unfollow Ana Luz", "Following", "Follow"),
    ])
    func whoThePageIsAboutInEnglish(said: String, before: String, after: String) async throws {
        let told = try done(said, "Ana Luz")
        for isListLate in [false, true] {
            let bench = Bench(.init(before: before, after: after, others: ("Follow", "Following"), isListLate: isListLate))
            await bench.say(said)
            let (pressed, questions, shown) = await (bench.pressed, bench.questions, bench.shown)
            #expect(pressed == ["follow"] && questions.isEmpty, "\(said) \(isListLate) \(pressed) \(questions)")
            #expect(shown.contains(told), "\(said) \(isListLate) \(shown)")
        }
    }

    /// What the page asks before it stops is part of what was asked for.
    @Test(arguments: [("Deixa de seguir esse perfil", "Seguindo @analuz", "Seguir @analuz", "Deixar de seguir"), ("Unfollow Ana Luz", "Following", "Follow", "Unfollow")])
    func theQuestionOfThePageIsAnswered(said: String, before: String, after: String, agrees: String) async throws {
        let bench = Bench(.init(before: before, after: after, agrees: agrees)), told = try done(said, "Ana Luz")
        await bench.say(said)
        let (pressed, questions, shown) = await (bench.pressed, bench.questions, bench.shown)
        #expect(pressed == ["follow", "agree"] && questions.isEmpty, "\(pressed) \(questions)")
        #expect(shown.contains(told), "\(shown)")
    }

    @Test func somebodyInTheListIsFollowedThere() async throws {
        let bench = Bench(.init(before: "Seguir", after: "Seguindo")), told = try done("Segue o Rui Melo", "Rui Melo")
        await bench.say("Segue o Rui Melo")
        let (pressed, shown) = await (bench.pressed, bench.shown)
        #expect(pressed == ["other.1"], "\(pressed)")
        #expect(shown.contains(told), "\(shown)")
    }

    /// Asked which of the two, and followed on a reading of its own.
    @Test func theOneChosenIsFollowed() async throws {
        let bench = Bench(.init(before: "Seguir", after: "Seguindo")), told = try done("Segue a Ana", "Ana Luz")
        await bench.say("Segue a Ana")
        #expect(await bench.pressed.isEmpty)
        await bench.say("a Ana Luz")
        let (pressed, shown) = await (bench.pressed, bench.shown)
        #expect(pressed == ["follow"], "\(pressed) \(shown)")
        #expect(shown.contains(told), "\(shown)")
    }

    // MARK: - What may be paid

    @Test(arguments: [("Segue a Ana Luz", "Seguir", "Seguindo", "Assinar"), ("Follow Ana Luz", "Follow", "Following", "Subscribe")])
    func whatThePageSellsIsNotPressed(said: String, before: String, after: String, sells: String) async {
        for origin in [RequestOrigin.shortcut, .typed, .wakePhrase] {
            let bench = Bench(.init(before: before, after: after, others: (before, after), sells: sells))
            await bench.say(said, by: origin)
            let (pressed, shown) = await (bench.pressed, bench.shown)
            #expect(pressed == ["follow"], "\(origin) \(pressed) \(shown)")
        }
    }

    /// With "Seguir" on everybody else, the page's own "Subscribe" does something else: it is told about, and nobody is asked to agree to it.
    @Test(arguments: ["Subscribe", "Inscrever-se"])
    func onlyAnotherButtonIsToldAbout(label: String) async {
        for origin in [RequestOrigin.shortcut, .typed, .wakePhrase] {
            let bench = Bench(.init(before: label, after: "Inscrito"))
            await bench.say("Segue a Ana Luz", by: origin)
            let (pressed, questions, shown) = await (bench.pressed, bench.questions, bench.shown)
            #expect(pressed.isEmpty && questions.isEmpty, "\(label) \(origin) \(pressed) \(questions)")
            #expect(shown.contains { $0.contains("“\(label)”") }, "\(label) \(origin) \(shown)")
        }
    }
}
