import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A profile with one button, which says that it was pressed, and what else it has beside it.
private actor ProfilePage: Observer {
    private let label: String
    private let beside: String?
    private var isPressed = false
    private var generation = 0

    init(_ label: String, beside: String? = nil) { (self.label, self.beside) = (label, beside) }

    func press() { isPressed = true }

    private func next() -> ObservationUpdate {
        generation += 1
        let head = PostScreens.group("head", Rect(x: 0, y: 100, width: 1_200, height: 60), [
            PostScreens.text("name", "Oficina da Lia", at: 20, 100),
            PostScreens.button("follow", isPressed ? "Inscrito" : label, at: 800, 100),
        ] + [beside.map { PostScreens.button("beside", $0, at: 900, 100) }].compactMap { $0 })
        return ObservationUpdate(snapshot: PostScreens.screen("Perfil", [head], generation: generation), generation: UInt64(generation))
    }

    func beginActiveObservation() async {}
    func endActiveObservation() async {}
    func listenBeforeAction() async {}
    func readiness(of app: AppRef, forTyping: Bool) async -> StepReadiness? { nil }
    func currentObservation() async throws -> ObservationUpdate { next() }
    func reobserve(after action: Action) async throws -> ObservationUpdate { next() }
    func readNow() async throws -> ObservationUpdate { next() }
}

private struct Silence: MediaPlaybackProbing {
    func isAudioPlaying() async -> Bool? { false }
    func isAnySoundPlaying() async -> Bool? { false }
}

/// Passes the loop's short waits at once, so that no test waits on the real clock.
private final class PassingWaits: @unchecked Sendable {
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

/// Following somebody costs nothing. A button that opens with the same verb and charges is another act: it is left alone, or
/// asked about with what it charges, whoever spoke.
@Suite("A request to follow does not pay", .timeLimit(.minutes(1)))
struct PaidFollowTests {
    private func follow(
        _ label: String, beside: String? = nil, saying text: String = "Segue esse perfil", by origin: RequestOrigin
    ) async -> (presses: Int, questions: [String], shown: [String]) {
        let page = ProfilePage(label, beside: beside), overlay = LoopFakeOverlay(confirmationBehavior: .approve()), engine = TurnRouterEngine()
        let executor = FakeStepExecutor(customHandler: { step in
            await page.press()
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        })
        let coordinator = SessionCoordinator(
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
                executor: executor, observer: page, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                mediaPlayback: Silence()),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)),
            timeSource: PassingWaits().source)
        var request = LoopTestFixtures.transcript(text)
        request.origin = origin
        await coordinator.runTurn(transcript: request)
        let presses = await executor.executedSteps.count
        let questions = await overlay.confirmationRequests.map(\.summary)
        // What is already so is shown as an answer, and the rest as a state.
        return (presses, questions, await overlay.states.compactMap(\.1) + overlay.answers.map(\.text))
    }

    /// The person says yes to all that is asked, so a press with no such question is one nobody agreed to pay for.
    @Test(arguments: [
        ("Subscribe · $4.99/month", "4.99"), ("Subscribe for $1/week", "$1"), ("Inscrever-se por R$ 9,90/mês", "9,90"),
        ("Seguir e assinar por R$ 10/mês", "R$ 10"), ("Subscribe and pay", "pay"), ("Inscrever-se e pagar", "pagar"),
    ])
    func whatChargesIsLeftAloneOrAskedAboutWithTheCharge(label: String, charge: String) async {
        for origin in [RequestOrigin.shortcut, .wakePhrase] {
            let turn = await follow(label, by: origin)
            let isTold = turn.questions.contains { $0.contains(charge) }
            #expect(turn.presses == 0 || isTold, "\(label) \(origin) \(turn.questions)")
        }
    }

    @Test(arguments: ["Seguir", "Seguir @lia", "Follow @lia"])
    func whatIsFreeIsStillOneClick(label: String) async {
        let turn = await follow(label, by: .shortcut)
        #expect(turn.presses == 1 && turn.questions.isEmpty, "\(label) \(turn.questions)")
    }

    @Test(arguments: [
        "Inscrever-se", "Subscribe", "Follow", "Subscribe · 1.25M subscribers", "Inscrever-se em Ganhar Dinheiro com Cripto", "Subscribe to 5 Dollar Dinners",
        "Subscribe to Learning with Wise Owl",
    ])
    func whatOnlySoundsLikePayingIsOneClickToo(label: String) async {
        for origin in [RequestOrigin.shortcut, .typed] {
            let turn = await follow(label, by: origin)
            #expect(turn.presses == 1 && turn.questions.isEmpty, "\(label) \(origin) \(turn.questions)")
        }
    }

    @Test(arguments: [
        "Subscribe · $4.99/month", "Inscrever-se por R$ 9,90/mês", "Inscrever-se e pagar", "Subscribe with PayPal", "Subscribe with Visa •••• 4242",
        "Inscrever-se · 9,90", "Seguir · 10 por mês", "Follow with saved card", "Inscrever-se em 3 parcelas",
    ])
    func nothingIsPressedAndThePillSaysWhy(label: String) async {
        for origin in [RequestOrigin.shortcut, .typed, .wakePhrase] {
            let turn = await follow(label, by: origin)
            #expect(turn.presses == 0 && turn.questions.isEmpty, "\(label) \(origin) \(turn.questions)")
            #expect(turn.shown.contains { $0.contains("“\(label)”") }, "\(label) \(origin) \(turn.shown)")
        }
    }

    @Test func whoFollowsAlreadyHearsThat() async {
        let turn = await follow("Inscrever-se por R$ 9,90/mês", beside: "Seguindo", by: .shortcut)
        #expect(turn.presses == 0 && turn.questions.isEmpty)
        #expect(turn.shown.contains(SpokenMessages.itemAlreadySo(ItemRequest(action: .follow, thing: .account), "Oficina da Lia")), "\(turn.shown)")
    }

    // MARK: - The second lock

    /// Where the gate sees a payment, the question has the button's own words. "Seguir Oficina da Lia?" would hide it.
    @Test(arguments: ["Subscribe", "Inscrever-se"])
    func aQuestionAboutMoneyShowsTheButton(label: String) async {
        let turn = await follow(label, by: .wakePhrase)
        #expect(turn.presses == 1 && turn.questions.count == 1, "\(turn.questions)")
        #expect(turn.questions.allSatisfy { $0.contains("“\(label)”") && !$0.contains("Oficina") }, "\(turn.questions)")
    }

    @Test func anyOtherQuestionStillSaysWho() async {
        let turn = await follow("Seguir", by: .openMicrophone)
        #expect(turn.presses == 1)
        #expect(turn.questions == [ConfirmationQuestion.text(
            for: ItemRequest(action: .follow, thing: .account), named: "Oficina da Lia", isPerson: true, opens: false)])
    }

    /// A price on what likes or keeps an item is not looked for on the way: the gate asks, whoever spoke.
    @Test(arguments: [("Curte esse post", "Curtir · R$ 2"), ("Salva esse post", "Salvar · R$ 2")])
    func aPriceOnAnyOtherButtonIsAskedAbout(said: String, label: String) async {
        for origin in [RequestOrigin.shortcut, .typed, .wakePhrase] {
            let turn = await follow(label, saying: said, by: origin)
            #expect(turn.questions.count == 1 && turn.questions.allSatisfy { $0.contains("R$ 2") }, "\(label) \(origin) \(turn.questions)")
        }
    }
}
