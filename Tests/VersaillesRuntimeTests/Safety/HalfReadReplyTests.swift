import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A post, and a field with a draft that shows up only when the page is read whole. The first readings come cut.
private actor CutPage: Observer {
    /// It fills the page: only a reading that came cut is a reason for another one, and the counts below are of that.
    private static let post: PostScreens.Post = {
        var post = PostScreens.posts[0]
        post.height = 700
        return post
    }()
    private let cut: Int
    private let draft: String?
    /// What the readings that came cut show too.
    private let inSight: [PostScreens.Node]
    private(set) var readings = 0
    /// How many readings there were when "Responder" was pressed.
    private(set) var presses: [Int] = []

    init(cut: Int, draft: String?, inSight: [PostScreens.Node] = []) { (self.cut, self.draft, self.inSight) = (cut, draft, inSight) }

    static func composer(_ draft: String) -> PostScreens.Node {
        PostScreens.Node(id: "composer", role: .textArea, raw: "AXTextArea", label: "No que você está pensando?", value: draft,
                         frame: Rect(x: 400, y: 90, width: 600, height: 25))
    }

    func press() { presses.append(readings) }

    private func next() -> ObservationUpdate {
        readings += 1
        var nodes = inSight + [PostScreens.article(0, Self.post)]
        if let draft, readings > cut { nodes.append(Self.composer(draft)) }
        var screen = PostScreens.screen("Página inicial", nodes, generation: readings)
        screen.truncated = readings <= cut
        return ObservationUpdate(snapshot: screen, generation: UInt64(readings))
    }

    func beginActiveObservation() async {}
    func endActiveObservation() async {}
    func listenBeforeAction() async {}
    func readiness(of app: AppRef, forTyping: Bool) async -> StepReadiness? { nil }
    func currentObservation() async throws -> ObservationUpdate { next() }
    func reobserve(after action: Action) async throws -> ObservationUpdate { next() }
    func readNow() async throws -> ObservationUpdate { next() }
}

private struct Quiet: MediaPlaybackProbing {
    func isAudioPlaying() async -> Bool? { false }
    func isAnySoundPlaying() async -> Bool? { false }
}

/// Passes the loop's short waits at once, so that no test waits on the real clock.
private final class NoWaits: @unchecked Sendable {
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

/// That a press "only opens the reply" is told from what is written on the screen. A field that did not answer may hold a
/// draft, which the same press would send.
@Suite("A reply opened on a screen that was read in part", .timeLimit(.minutes(1)))
struct HalfReadReplyTests {
    private func asks(_ speaker: RequestSpeaker, truncated: Bool = false, leftOut: Bool = false) async -> Bool {
        var screen = PostScreens.screen("Página", [
            PostScreens.text("words", "Hoje choveu no parque", at: 420, 200), PostScreens.button("reply", "Responder", at: 420, 240),
        ])
        screen.truncated = truncated
        screen.offscreenLeftOut = leftOut
        var step = LoopTestFixtures.step(.performElementAction(ElementID(rawValue: "1/reply"), name: "AXPress"), origin: .fastPath)
        step.opensAReply = true
        let decision = await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(
            step: step,
            context: StepGateContext(
                snapshot: screen, focusedApp: PostScreens.app, injectionProbability: nil, url: URL(string: "https://site.example/"),
                userRequestText: "comenta nesse post: oi", turnID: UUID(), speaker: speaker, isWebPage: true))
        return decision != .allow
    }

    @Test(arguments: [RequestSpeaker.caller, .anyone, .loudspeaker])
    func aVisiblePartThatWasNotReadMayHoldADraft(_ speaker: RequestSpeaker) async {
        let asked = await asks(speaker, truncated: true)
        #expect(asked)
    }

    /// Almost every feed goes on below the view, and that hides no field beside the button.
    @Test(arguments: [RequestSpeaker.person, .caller, .anyone, .loudspeaker])
    func whatGoesOnBelowTheViewIsNoDoubt(_ speaker: RequestSpeaker) async {
        let whole = await asks(speaker), feed = await asks(speaker, leftOut: true)
        #expect(!whole && !feed)
    }

    // MARK: - Read once more

    /// "Comenta nesse post" on a page that comes cut `cut` times. The person says no to whatever is asked.
    private func reply(
        cut: Int, draft: String? = nil, inSight: [PostScreens.Node] = [], by origin: RequestOrigin = .wakePhrase
    ) async -> (questions: [String], page: CutPage) {
        let page = CutPage(cut: cut, draft: draft, inSight: inSight), overlay = LoopFakeOverlay(confirmationBehavior: .deny()), engine = TurnRouterEngine()
        let executor = FakeStepExecutor(customHandler: { step in
            await page.press()
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        })
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: FakeTurnRouter(routeHandler: { try await engine.route(transcript: $0, context: $1) }),
                gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: executor, observer: page, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                mediaPlayback: Quiet()),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)), timeSource: NoWaits().source)
        var request = LoopTestFixtures.transcript("Comenta nesse post: que dia bonito")
        request.origin = origin
        await coordinator.runTurn(transcript: request)
        return (await overlay.confirmationRequests.map(\.summary), page)
    }

    private static func question(opens: Bool) -> String {
        ConfirmationQuestion.text(for: ItemRequest(action: .comment, text: "Que dia bonito"), named: "Débora Lima", isPerson: true, opens: opens)
    }
    private let opening = Self.question(opens: true), all = Self.question(opens: false)

    @Test func aWholeReadingAnswersInPlaceOfThePerson() async {
        let turn = await reply(cut: 1)
        #expect(turn.questions.isEmpty)
        #expect(await turn.page.presses == [2])
    }

    @Test func theDraftItShowsIsAskedAbout() async {
        let turn = await reply(cut: 1, draft: "Rascunho antigo")
        #expect(turn.questions == [opening])
        #expect(await turn.page.presses.isEmpty)
    }

    /// Cut again, it asks, once and for all of it: the screen is not read over and over.
    @Test func itIsReadAgainOnlyOnce() async {
        let turn = await reply(cut: .max)
        #expect(turn.questions == [all])
        #expect(await turn.page.readings == 2)
    }

    /// The press may send what is written there: it asks about the press, and not about the text that comes after it.
    @Test func whatACutScreenShowsIsAskedAboutToo() async {
        let dialog = PostScreens.group("dialog", Rect(x: 400, y: 90, width: 600, height: 25), label: "Criar post", subrole: "AXApplicationDialog", [])
        for inSight in [CutPage.composer("Rascunho antigo"), dialog] {
            let turn = await reply(cut: .max, inSight: [inSight])
            #expect(turn.questions == [opening], "\(inSight.id)")
        }
        let empty = await reply(cut: .max, inSight: [CutPage.composer("")])
        #expect(empty.questions == [all])
    }

    @Test(arguments: [RequestOrigin.shortcut, .typed])
    func whoIsNotAskedDoesNotWaitForIt(_ origin: RequestOrigin) async {
        let turn = await reply(cut: .max, by: origin)
        #expect(turn.questions.isEmpty)
        #expect(await turn.page.presses == [1])
    }

    @Test func aWholeScreenIsNotReadAgain() async {
        #expect(await reply(cut: 0).page.presses == [1])
    }
}
