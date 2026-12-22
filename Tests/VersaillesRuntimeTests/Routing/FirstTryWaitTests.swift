import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders

/// The first try of a text-model call gives up on its first text sooner than the new try that follows it (voice
/// test, 21/12/2026: two planner calls waited the whole 15 s with nothing written before the new try started, while
/// the same model's answers that came wrote their first text in 1.3–5.7 s).
///
/// The model hangs, so each call ends exactly at its limit: the limit each one reports is what is checked, never
/// how long the machine took.
@Suite("A first try gives up sooner than the new try")
struct FirstTryWaitTests {
    private static let request = GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("x")])])

    private func engine() -> TurnRouterEngine {
        var engine = TurnRouterEngine(fastPath: FastPathEngine(), generator: nil)
        engine.textModelWait = TextModelWaitLimits(
            firstText: .milliseconds(400), betweenText: .milliseconds(400), firstTextBeforeNewTry: .milliseconds(60)
        )
        return engine
    }

    private func lateLimit(_ stream: AsyncThrowingStream<GenerationEvent, Error>) async -> Duration? {
        do {
            for try await _ in stream {}
            return nil
        } catch let late as TextModelTimedOut {
            #expect(late.phase == .firstText)
            return late.limit
        } catch {
            return nil
        }
    }

    @Test func theDefaultsWaitEightSecondsOnAFirstTryAndFifteenOnTheNewOne() {
        let limits = TextModelWaitLimits.default
        #expect(limits.forAttempt(newTry: false).firstText == .seconds(8))
        #expect(limits.forAttempt(newTry: true).firstText == .seconds(15))
        #expect(limits.forAttempt(newTry: false).betweenText == limits.betweenText)
    }

    /// A limit set lower than the first-try one (the loop tests use 200 ms for both) stays as it is.
    @Test func neverLongerThanFirstText() {
        let limits = TextModelWaitLimits(firstText: .milliseconds(200), betweenText: .milliseconds(200))
        #expect(limits.forAttempt(newTry: false).firstText == .milliseconds(200))
    }

    @Test func thePlannerCallUsesTheShortLimitOnlyOnTheFirstTry() async {
        let engine = engine()
        let first = await lateLimit(engine.guardedGeneration(ScriptedTextModel(rounds: [[.hang]]), Self.request, round: 0))
        #expect(first == .milliseconds(60))
        let again = TextModelRetry.$isSecondAttempt.withValue(true) {
            engine.guardedGeneration(ScriptedTextModel(rounds: [[.hang]]), Self.request, round: 0)
        }
        #expect(await lateLimit(again) == .milliseconds(400))
    }

    @Test func directWritingUsesTheShortLimitOnlyOnTheFirstTry() async throws {
        let writer = DirectTextWriter(
            fastPath: FastPathEngine(), generator: ScriptedTextModel(rounds: [[.hang]]),
            limits: TextModelWaitLimits(firstText: .milliseconds(400), betweenText: .milliseconds(400),
                                        firstTextBeforeNewTry: .milliseconds(60))
        )
        let first = try #require(writer.directTextStream(instruction: "uma lista", locale: "pt-BR"))
        #expect(await lateText(first) == .milliseconds(60))
        let again = try #require(TextModelRetry.$isSecondAttempt.withValue(true) {
            writer.directTextStream(instruction: "uma lista", locale: "pt-BR")
        })
        #expect(await lateText(again) == .milliseconds(400))
    }

    private func lateText(_ stream: AsyncThrowingStream<String, Error>) async -> Duration? {
        do {
            for try await _ in stream {}
            return nil
        } catch let late as TextModelTimedOut {
            return late.limit
        } catch {
            return nil
        }
    }
}
