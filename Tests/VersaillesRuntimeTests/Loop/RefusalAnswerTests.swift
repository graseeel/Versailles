import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// The person takes the request back when the app asks.
@Suite("A refusal in answer to a question")
struct RefusalAnswerTests {
    /// The app asks "Mando agora?"; the person answers; the model presses "Enviar" anyway.
    @Test("'no' to the app's own question releases no sending", arguments: ["não", "ainda não", "deixa pra lá", "sim"])
    func answerToTheAppsQuestion(_ answer: String) async throws {
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay()
        // The answer continues the same request, so the model's next words come from `continueHandler`.
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.control(.ask("Mando agora?"))])) },
            continueHandler: { _, _ in
                let send = LoopTestFixtures.step(.click(target: .element(LoopTestFixtures.buttonE1.id), button: .left, count: 1), origin: .planner)
                return makePlannedStream([.action(send), .control(.done)])
            })
        let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor,
                observer: FakeObserver(), voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                userActivity: activity),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(20), reopenListeningOnAsk: false))
        await coordinator.runTurn(transcript: LoopTestFixtures.asked("manda oi pra Ana"))
        _ = await waitUntil { await coordinator.state == .idle }
        let finished = Counter()
        let second = Task {
            await coordinator.runTurn(transcript: LoopTestFixtures.asked(answer))
            finished.bump()
        }
        await Self.questionOrEnd(overlay, finished)
        let sent = await executor.executedSteps.count
        let asked = await overlay.confirmationRequests.count
        #expect(answer == "sim" ? sent == 1 : sent == 0, "sent=\(sent) asked=\(asked)")
        await coordinator.stop()
        await second.value
    }

    /// Another recognizer's words may not stand for an answer: whoever listens asks whether one is waited for.
    @Test func theModelsQuestionWaitsForAnAnswer() async throws {
        let router = FakeTurnRouter(routeHandler: { _, _ in .planner(stream: makePlannedStream([.control(.ask("Qual das duas?"))])) })
        let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: FakeStepExecutor(),
                observer: FakeObserver(), voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus(),
                userActivity: activity),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(20), reopenListeningOnAsk: false))
        #expect(await !coordinator.isAsking)
        await coordinator.runTurn(transcript: LoopTestFixtures.asked("resume a proposta"))
        #expect(await coordinator.isAsking)
        #expect(await coordinator.pendingQuestion == nil, "no confirmation is pending")
        await coordinator.stop()
    }

    private func answer(_ answers: [String], reply: @escaping @Sendable () -> [PlannedStep]) async -> (sent: Int, planned: Int, said: [String], asked: Int) {
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(), planned = Counter()
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.control(.ask("Mando agora?"))])) },
            continueHandler: { _, _ in
                planned.bump()
                return makePlannedStream(reply())
            })
        let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor,
                observer: FakeObserver(), voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                userActivity: activity),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(20), reopenListeningOnAsk: false))
        await coordinator.runTurn(transcript: LoopTestFixtures.asked("manda oi pra Ana"))
        let finished = Counter()
        let rest = Task {
            for answer in answers { await coordinator.runTurn(transcript: LoopTestFixtures.asked(answer)) }
            finished.bump()
        }
        await Self.questionOrEnd(overlay, finished)
        let result = (await executor.executedSteps.count, planned.value, await overlay.states.compactMap { $0.1 }, await overlay.confirmationRequests.count)
        await coordinator.stop()
        await rest.value
        return result
    }

    /// Waits for the confirmation request to reach the overlay, or for the turn to end. The state alone is not
    /// enough: it says `awaitingConfirmation` a moment before the overlay is asked.
    private static func questionOrEnd(_ overlay: LoopFakeOverlay, _ finished: Counter) async {
        _ = await waitUntil {
            if finished.value > 0 { return true }
            return await !overlay.confirmationRequests.isEmpty
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func bump() { lock.withLock { count += 1 } }
    }

    private static let send = PlannedStep.action(
        LoopTestFixtures.step(.click(target: .element(LoopTestFixtures.buttonE1.id), button: .left, count: 1), origin: .planner))

    @Test("a refusal that leaves no doubt ends the request at once, says so, and does not ask the model", arguments: [
        "deixa pra lá", "cancela", "espera", "esquece", "deixa quieto", "mudei de ideia", "não faz isso", "never mind", "forget it",
        "I changed my mind", "don't",
    ])
    func pureRefusal(_ words: String) async {
        let result = await answer([words]) { [Self.send, .control(.done)] }
        #expect(result.planned == 0)
        #expect(result.sent == 0)
        #expect(result.said.contains(appText("Ok, não fiz isso.", "OK, I didn't do that.")), "\(result.said)")
    }

    @Test("a bare \"não\", or one with something else, goes to the model, without the old release", arguments: [
        "não, a Ana Paula", "não, amanhã", "não sei", "não", "Ainda não.", "não, obrigado", "depois eu vejo", "no", "no thanks",
        "não precisa", "nem pensar", "de jeito nenhum", "melhor não mandar", "nada disso", "hoje não", "no way", "let's not",
    ])
    func refusalWithContent(_ words: String) async {
        let result = await answer([words]) { [Self.send, .control(.done)] }
        #expect(result.planned == 1)
        #expect(result.sent == 0)
        // "Melhor não mandar" says it of the very step: there is nothing to ask again.
        #expect(result.asked == (words == "melhor não mandar" ? 0 : 1))
    }

    @Test("a 'no' of two answers ago still counts; a new request with the verb sends")
    func laterAnswers() async {
        let turns = Counter()
        let plan: @Sendable () -> [PlannedStep] = {
            turns.bump()
            return turns.value == 1 ? [.control(.ask("Qual Ana?"))] : [Self.send, .control(.done)]
        }
        let kept = await answer(["não, a Ana Paula", "sim"], reply: plan)
        #expect(kept.sent == 0)
        let renewed = await answer(["não, a outra, manda pra Ana Paula"]) { [Self.send, .control(.done)] }
        #expect(renewed.sent == 1)
    }
}
