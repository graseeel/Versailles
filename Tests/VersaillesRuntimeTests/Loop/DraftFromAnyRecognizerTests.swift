import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

/// From the microphone to the first step, with a recognizer that marks no pauses: the real pipeline, router and session. Only
/// the sound, the words, the model and the hands are scripted, each as long as it was measured, on a clock the test moves.
@Suite("The plan starts where the person pauses, with any recognizer", .timeLimit(.minutes(5)))
struct DraftFromAnyRecognizerTests {
    private typealias Voice = WordsAtThePauseTests
    private static let reading = Duration.milliseconds(110), final = Duration.milliseconds(65), thinking = Duration.milliseconds(900)
    private static let request = "organiza os próximos compromissos"

    /// Answers each call with a click on another button: "a", then "b".
    private final class Planner: GeneratorProvider, @unchecked Sendable {
        let id = ProviderID(rawValue: "planner"), kind = ProviderKind.generator, displayName = "Scripted"
        let capabilities: Set<Capability> = [.textInput, .imageInput, .textGeneration, .streamingOutput]
        private let time: ManualTimeSource, lock = NSLock()
        private var calls: [Duration] = [], cancelled = 0
        init(_ time: ManualTimeSource) { self.time = time }
        var asked: [Duration] { lock.withLock { calls } }
        var cancellations: Int { lock.withLock { cancelled } }

        func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
            let over = time.source.now().advanced(by: DraftFromAnyRecognizerTests.thinking)
            let button = lock.withLock { calls.append(time.elapsed); return calls.count == 1 ? "a" : "b" }
            return AsyncThrowingStream { continuation in
                continuation.onTermination = { [weak self] ended in
                    if case .cancelled = ended, let self { lock.withLock { self.cancelled += 1 } }
                }
                Task { [time] in
                    guard (try? await time.source.sleep(over)) != nil else { return }
                    continuation.yield(.textDelta("click @\(button)\ndone\n"))
                    continuation.yield(.finished(GenerationUsage(model: "scripted", total: .zero)))
                    continuation.finish()
                }
            }
        }
    }

    private struct Run {
        let time = ManualTimeSource(), planner: Planner, log = PauseLog(), executor = FakeStepExecutor(), journal = ActionJournal()
        let session: Voice.Session, listening: Voice.Listening
        var steps: [Action] { get async { await executor.executedSteps.map(\.action) } }

        /// `read`: what the other session writes at the pause.
        init(read: String, final: String, drafts: Bool = true) async throws {
            planner = Planner(time)
            var engine = TurnRouterEngine(generator: planner, plannerSpeculationEnabled: drafts)
            engine.onSpeculation = { [log] in log.append($0) }
            let observer = FakeObserver()
            let buttons = [("a", 300.0), ("b", 400.0)].map {
                ItemReviewScreens.element($0.0, .button, "AXButton", label: "Organizar \($0.0)", y: $0.1)
            }
            await observer.setObservation(PauseDraftReviewTests().screen(buttons, generation: 1))
            let coordinator = SessionCoordinator(dependencies: .init(
                router: engine, gate: FakeStepGate(), executor: executor, observer: observer,
                voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: journal, eventBus: EventBus()))
            await coordinator.beginPanelSpeech(handsOverPartials: true)
            session = Voice.Session(final: final, others: [read], time: time, takes: DraftFromAnyRecognizerTests.final,
                                    othersTake: DraftFromAnyRecognizerTests.reading)
            listening = try await Voice.Listening(session) { heard in
                var heard = heard
                heard.origin = .shortcut
                if heard.isFinal { await coordinator.runTurn(transcript: heard) } else { await coordinator.speculate(partial: heard) }
            }
        }

        func hear(_ level: Int16, _ chunks: Int) async {
            for _ in 0..<chunks {
                time.advance(by: .milliseconds(100))
                await listening.hear(level, 1)
            }
        }

        /// Up to the final's own words, which the recognizer hands over when the test lets it. Returns when the last word ended.
        func say() async -> Duration {
            await hear(Voice.room, 6)
            await hear(Voice.voice, 8)
            let end = time.elapsed
            await hear(Voice.room, 2)
            #expect(await waitUntil { session.others.first?.wasFinished == true })
            time.advance(by: DraftFromAnyRecognizerTests.reading)
            #expect(await waitUntil { listening.published.all.count == 1 })
            return end
        }

        func finish() async {
            await hear(Voice.room, 5)
            #expect(await waitUntil { session.wasFinished })
            #expect(await steps.isEmpty, "nothing runs before the end of the speech")
            time.advance(by: DraftFromAnyRecognizerTests.final)
        }
    }

    @Test("the first step comes sooner, with one call to the model", arguments: [true, false])
    func sooner(drafts: Bool) async throws {
        let run = try await Run(read: Self.request, final: "Organiza os próximos compromissos.", drafts: drafts)
        let end = await run.say()
        if drafts { #expect(await waitUntil { run.planner.asked.count == 1 }) }
        await run.finish()
        #expect(await waitUntil { run.planner.asked.count == 1 && (!drafts || run.log.events.count == 2) })
        run.time.advance(by: run.planner.asked[0] + Self.thinking - run.time.elapsed)
        #expect(await waitUntil { await run.steps.count == 1 })
        let wait = run.time.elapsed - end
        print("FIRST STEP drafts=\(drafts) \(wait) after the last word, calls=\(run.planner.asked.count)")
        #expect(drafts ? wait < .milliseconds(1_250) : wait > .milliseconds(1_600))
        #expect(run.planner.asked.count == 1)
        await run.listening.pipeline.stop()
    }

    @Test("a plan made for other words than the final's is cancelled at the model, and leaves nothing behind")
    func otherWords() async throws {
        let run = try await Run(read: Self.request, final: "Organiza os compromissos de amanhã.")
        _ = await run.say()
        #expect(await waitUntil { run.planner.asked.count == 1 })
        await run.finish()
        #expect(await waitUntil { run.planner.asked.count == 2 && run.planner.cancellations == 1 })
        #expect(await waitUntil { run.log.events.contains(.discarded(.final)) })
        run.time.advance(by: Self.thinking)
        #expect(await waitUntil { await run.steps.count == 1 })
        #expect(await run.steps == [.click(target: .element(ElementID(rawValue: "b")), button: .left, count: 1)])
        #expect(await waitUntil { await run.journal.entries().count == 1 })
        await run.listening.pipeline.stop()
    }

    @Test("a request the app understands by itself asks the model for nothing")
    func withoutTheModel() async throws {
        let run = try await Run(read: "aumenta o zoom", final: "Aumenta o zoom.")
        _ = await run.say()
        await run.finish()
        #expect(await waitUntil { await run.steps.count == 1 })
        #expect(run.planner.asked.isEmpty && run.log.events == [.skipped(.localRoute)])
        await run.listening.pipeline.stop()
    }
}
