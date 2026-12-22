import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

// Round 7b (21/12/2026, field test M5): in text mode the model's question reached the pill as an error, held about
// 6 s, and the session's stop hid it. A typed request that ends asking now opens the typing field again under the
// question, with no idle timeout, until the person answers (the same session goes on with the request) or closes it.

private let question = "Qual nota você quer apagar?"

/// The first request asks back; every later one is done. The answer to a question is not routed as a request of
/// its own: the session goes on with the request that was asked (M17), through `continuePlanner`.
private actor AskingRouter: TurnRouter {
    private(set) var routed: [String] = []
    private(set) var continuedRequests: [String] = []
    private(set) var continuedNotes: [String?] = []
    private let first: PlannerControl

    init(first: PlannerControl = .ask(question)) { self.first = first }

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        routed.append(transcript.text)
        let control = routed.count == 1 ? first : .done
        return .planner(stream: AsyncThrowingStream { continuation in
            continuation.yield(.control(control))
            continuation.finish()
        })
    }

    func continuePlanner(transcript: Transcript, context: RoutingContext) async throws
        -> AsyncThrowingStream<PlannedStep, Error>? {
        continuedRequests.append(transcript.text)
        continuedNotes.append(context.plannerNote)
        return AsyncThrowingStream { continuation in
            continuation.yield(.control(.done))
            continuation.finish()
        }
    }
}

private struct FinderObserver: Observer {
    func currentObservation() async throws -> ObservationUpdate {
        ObservationUpdate(snapshot: AccessibilitySnapshot(
            app: AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1),
            elements: [], capturedAt: Date()))
    }

    func reobserve(after action: Action) async throws -> ObservationUpdate {
        try await currentObservation()
    }
}

@MainActor private final class PanelCalls {
    var controller: InvocationPanelController?
    var presented = 0
    var dismissed = 0
    var pillYields = 0
}

@Suite(.serialized, .timeLimit(.minutes(5))) @MainActor
struct InvocationQuestionTests {
    private struct Fixture {
        let controller: InvocationPanelController
        let model: InvocationPanelModel
        let router: AskingRouter
        let calls: PanelCalls
        let session: SessionCoordinator
    }

    private func fixture(first: PlannerControl = .ask(question), idleTimeout: Duration = .seconds(10)) async -> Fixture {
        let calls = PanelCalls()
        let router = AskingRouter(first: first)
        let pipeline = VoicePipeline(dependencies: .init(audioInput: FakeAudioInput(), speechToText: FakeSpeechToText()))
        // As in the app: the session's pill reaches the panel first (`HeldSpeechOverlay`).
        let overlay = HeldSpeechOverlay(base: FakeOverlay(), absorb: { state, detail in
            calls.controller?.absorbSessionState(state, detail: detail) ?? false
        })
        let session = SessionCoordinator(
            dependencies: .init(
                router: router,
                gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: ActionExecutor(input: FakeInputDriver(), applications: FakeApplicationController(),
                                         accessibility: FakeAccessibilityReader()),
                observer: FinderObserver(), voice: pipeline, overlay: overlay,
                journal: ActionJournal(), eventBus: EventBus()),
            // The panel's sessions never reopen the microphone to ask (`SessionAssembly.makeSession`).
            configuration: .init(silentMode: true, reopenListeningOnAsk: false))
        let model = InvocationPanelModel()
        let controller = InvocationPanelController(
            model: model, voice: await InvocationVoiceAdapter(pipeline: pipeline),
            coordinator: InvocationCoordinatorAdapter(session: session), idleTimeout: idleTimeout,
            present: { calls.presented += 1 }, dismiss: { calls.dismissed += 1 }, announce: { _ in },
            sessionPillYields: { calls.pillYields += 1 })
        calls.controller = controller
        return Fixture(controller: controller, model: model, router: router, calls: calls, session: session)
    }

    @Test func aTypedRequestThatAsksKeepsTheQuestionInTheTypingField() async {
        let f = await fixture()
        f.controller.open(voiceSkippedInOnboarding: true)
        f.model.draft = "apaga a nota"
        f.model.submit()
        await waitUntil { f.controller.pendingQuestionForTesting != nil }

        #expect(f.controller.pendingQuestionForTesting == question)
        #expect(f.model.question == question)
        #expect(f.model.phase == .typing)
        #expect(f.model.draft.isEmpty)
        #expect(!f.controller.hasIdleTimer)
        #expect(f.calls.presented == 2)
        #expect(f.calls.pillYields == 1)
        #expect(f.calls.dismissed == 0)
        await f.session.stop()
    }

    @Test func theAnswerGoesOnWithTheRequestInTheSameSessionAndThenThePanelCloses() async {
        let f = await fixture()
        f.controller.open(voiceSkippedInOnboarding: true)
        f.model.draft = "apaga a nota"
        f.model.submit()
        await waitUntil { f.controller.pendingQuestionForTesting != nil }

        f.model.draft = "a Teste Versailles"
        f.model.submit()
        await waitUntil { f.model.phase == .hidden }

        // Routed once; the answer goes on with "apaga a nota", the question and the answer in the planner's note.
        #expect(await f.router.routed == ["apaga a nota"])
        #expect(await f.router.continuedRequests == ["apaga a nota"])
        let note = await f.router.continuedNotes.first ?? nil
        #expect(note?.contains(question) == true)
        #expect(note?.contains("a Teste Versailles") == true)
        #expect(f.model.question == nil)
        #expect(f.controller.pendingQuestionForTesting == nil)
        #expect(f.calls.dismissed == 1)
        await f.session.stop()
    }

    @Test func escapeOnTheQuestionClosesThePanel() async {
        let f = await fixture()
        f.controller.open(voiceSkippedInOnboarding: true)
        f.model.draft = "apaga a nota"
        f.model.submit()
        await waitUntil { f.controller.pendingQuestionForTesting != nil }
        #expect(f.model.question == question)

        f.controller.escapePressed()
        #expect(f.model.phase == .hidden)
        #expect(f.model.question == nil)
        #expect(f.controller.pendingQuestionForTesting == nil)
        #expect(f.calls.dismissed == 1)
        #expect(await f.router.routed == ["apaga a nota"])
        await f.session.stop()
    }

    @Test func theQuestionWaitsLongerThanTheIdleTimeout() async throws {
        let f = await fixture(idleTimeout: .milliseconds(50))
        f.controller.open(voiceSkippedInOnboarding: true)
        f.model.draft = "apaga a nota"
        f.model.submit()
        await waitUntil { f.controller.pendingQuestionForTesting != nil }

        try await Task.sleep(for: .milliseconds(400))
        #expect(f.model.phase == .typing)
        #expect(f.model.question == question)
        #expect(f.calls.dismissed == 0)
        await f.session.stop()
    }

    /// A sentence on the pill too (`.error`), but not a question: the panel closes as before.
    @Test func aRequestTheModelCannotDoStillClosesThePanel() async {
        let f = await fixture(first: .cannot("Não consigo fazer isso aqui."))
        f.controller.open(voiceSkippedInOnboarding: true)
        f.model.draft = "faz isso"
        f.model.submit()
        await waitUntil { f.model.phase == .hidden }

        #expect(f.controller.pendingQuestionForTesting == nil)
        #expect(f.model.question == nil)
        #expect(f.calls.dismissed == 1)
        #expect(f.calls.pillYields == 0)
        await f.session.stop()
    }

    /// Ends when the condition holds; only the suite's time limit ends a wait for what never comes.
    private func waitUntil(_ condition: () -> Bool) async {
        await waitWhile(every: .milliseconds(2)) { !condition() }
    }
}
