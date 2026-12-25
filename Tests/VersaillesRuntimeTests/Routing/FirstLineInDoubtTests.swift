import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

/// Nobody waits for an answer about words that may be for somebody else in the room: a late one cuts into their talk. The limit is of
/// the whole first line, for the beginning of one does not tell yet whether they are for the assistant.
@Suite("How long the model has to tell whom some words are for", .timeLimit(.minutes(5)))
struct FirstLineInDoubtTests {
    private static let limit = Duration.seconds(3)...Duration.seconds(3) + TextModelWait.recheck

    /// What came of a call, and when it ended, on a clock that only the test moves.
    private func ask(
        _ steps: [ScriptedTextModel.Step], _ call: @escaping @Sendable (TurnRouterEngine, ScriptedTextModel) async throws -> AsyncThrowingStream<GenerationEvent, Error>
    ) async -> (text: String, late: TextModelTimedOut?, ended: Duration) {
        let clock = ManualWaitClock(), received = WaitReceivedCounter()
        let model = ScriptedTextModel(rounds: [steps], sleep: { try await clock.sleep(for: $0) })
        var engine = TurnRouterEngine(fastPath: FastPathEngine(), generator: model)
        engine.textModelWaitClock = clock.waitClock
        let router = engine
        return await clock.run(isQuiet: { model.textsYielded == received.value }) {
            var text = ""
            do {
                for try await event in try await call(router, model) {
                    if case let .textDelta(delta) = event { text += delta; received.increment() }
                }
                return (text, nil, clock.elapsed)
            } catch {
                return (text, error as? TextModelTimedOut, clock.elapsed)
            }
        }
    }

    private func ask(_ steps: [ScriptedTextModel.Step], isInDoubt: Bool = true) async -> (text: String, late: TextModelTimedOut?, ended: Duration) {
        await ask(steps) { engine, model in
            engine.guardedGeneration(model, GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("x")])]), round: 0, isInDoubt: isInDoubt)
        }
    }

    @Test("three seconds, whatever was begun by then", arguments: [
        [ScriptedTextModel.Step.hang], [.text("not-for"), .hang], [.wait(.seconds(2)), .text("not-"), .wait(.seconds(2)), .text("for-me\n")],
    ])
    func theFirstLine(_ steps: [ScriptedTextModel.Step]) async {
        let told = await ask(steps)
        #expect(told.late != nil && Self.limit.contains(told.ended), "\(told.ended)")
    }

    @Test("a line that came in time is an answer as any other, however long the rest takes", arguments: [
        [ScriptedTextModel.Step.wait(.milliseconds(2_900)), .text("press cmd+w\n"), .wait(.seconds(9)), .text("done\n")],
        // Too long already for the word that turns them down.
        [.wait(.milliseconds(2_900)), .text("answer \"O trem sai"), .wait(.seconds(9)), .text(" às dez.\"\n")],
    ])
    func whatFollowsIt(_ steps: [ScriptedTextModel.Step]) async {
        let told = await ask(steps)
        #expect(told.late == nil && told.text.hasSuffix("\n") && told.ended > .seconds(11), "\(told.ended)")
    }

    @Test("a request nobody doubts waits as before")
    func aRequest() async {
        let silent = await ask([.hang], isInDoubt: false), slow = await ask([.wait(.seconds(7)), .text("press"), .wait(.seconds(9)), .text(" cmd+w\n")], isInDoubt: false)
        #expect(silent.late?.limit == TextModelWaitLimits.default.firstTextBeforeNewTry)
        #expect(slow.late == nil && slow.text == "press cmd+w\n")
    }

    @Test("the words say which of the two it is", arguments: [(GoingOn?.some(.perhaps), 3), (nil, 8)])
    func fromTheWords(_ goesOn: GoingOn?, _ seconds: Int) async {
        let clock = ManualWaitClock()
        let model = ScriptedTextModel(rounds: [[.hang]], sleep: { try await clock.sleep(for: $0) })
        var engine = TurnRouterEngine(fastPath: FastPathEngine(), generator: model)
        engine.textModelWaitClock = clock.waitClock
        let router = engine
        var said = LoopTestFixtures.transcript("alinha o parágrafo pela esquerda")
        (said.origin, said.goesOn) = (goesOn == nil ? .shortcut : .openMicrophone, goesOn)
        let words = said
        let late = await clock.run(isQuiet: { true }) { () -> TextModelTimedOut? in
            do {
                guard case let .planner(steps) = try await router.route(transcript: words, context: RoutingContext(snapshot: LoopTestFixtures.snapshot())) else { return nil }
                for try await _ in steps {}
                return nil
            } catch { return error as? TextModelTimedOut }
        }
        #expect(late?.limit == .seconds(seconds))
    }

    @Test("asked again while nobody knows it yet, the model has the same three seconds, and as any request once it took the words", arguments: [(true, 3), (false, 8)])
    func theSecondTime(_ isInDoubt: Bool, _ seconds: Int) async {
        let clock = ManualWaitClock()
        let model = ScriptedTextModel(rounds: [[.hang]], sleep: { try await clock.sleep(for: $0) })
        var engine = TurnRouterEngine(fastPath: FastPathEngine(), generator: model)
        engine.textModelWaitClock = clock.waitClock
        let router = engine
        var said = LoopTestFixtures.transcript("alinha o parágrafo pela esquerda"), context = RoutingContext(snapshot: LoopTestFixtures.snapshot(), iteration: 1)
        (said.origin, said.goesOn, context.isInDoubt) = (.openMicrophone, .perhaps, isInDoubt)
        let words = said, round = context
        let late = await clock.run(isQuiet: { true }) { () -> TextModelTimedOut? in
            do {
                guard let steps = try await router.continuePlanner(transcript: words, context: round) else { return nil }
                for try await _ in steps {}
                return nil
            } catch { return error as? TextModelTimedOut }
        }
        #expect(late?.limit == .seconds(seconds))
    }
}
