import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

// Where the planner's rules (picture, thinking, the note line, the list) meet the draft started at a pause,
// the refusal and the item check.
@Suite("Draft, note line, refusal and item check together", .timeLimit(.minutes(5)))
struct DraftWithPlannerRulesTests {
    private let kit = DraftReviewTests()
    private static let picture = ImagePayload(data: Data([1]), mimeType: "image/jpeg", pixelWidth: 800, pixelHeight: 600)
    private static let patient = TextModelWaitLimits(firstText: .seconds(60), betweenText: .seconds(60),
                                                     firstTextBeforeNewTry: .seconds(60))

    private func button(_ id: String, _ label: String, x: Double = 10) -> ScreenElement {
        kit.element(id, .button, "AXButton", label: label, at: Rect(x: x, y: 40, width: 80, height: 30), actions: ["AXPress"])
    }

    private func engine(_ writer: Writer, drafting: Bool = true, decision: (any DecisionProvider)? = nil) -> TurnRouterEngine {
        var engine = TurnRouterEngine(decisionProvider: decision, generator: writer, plannerSpeculationEnabled: drafting)
        engine.textModelWait = Self.patient
        return engine
    }

    private func paused(_ text: String) -> Transcript {
        var transcript = RoutingFixtures.transcript(text, final: false)
        transcript.endsSegment = true
        return transcript
    }

    private func routing(_ elements: [ScreenElement], generation: UInt64) -> RoutingContext {
        var context = RoutingContext(snapshot: kit.screen(elements, generation: generation).snapshot,
                                     snapshotGeneration: generation)
        context.screenImage = Self.picture
        context.sessionOpen = true
        return context
    }

    /// The final, routed as the loop does; the plan is read to its end so that the call is really made.
    private func finish(_ engine: TurnRouterEngine, _ text: String, _ context: RoutingContext,
                        speculated: PreparedRoute?) async throws {
        let decision = try await engine.route(
            transcript: RoutingFixtures.transcript(text), snapshot: context.snapshot, screenImage: context.screenImage,
            screenImageFrameInPoints: Rect(x: 0, y: 0, width: 800, height: 600),
            context: RouterSessionContext(sessionOpen: true, snapshotGeneration: context.snapshotGeneration),
            speculated: speculated)
        guard case let .planned(stream, _) = decision else {
            Issue.record("a plan was expected, got \(decision.turnRoute.rawValue)")
            return
        }
        for try await _ in stream {}
    }

    // MARK: - The draft asks what the final would ask

    @Test("a draft asks the model exactly what the final would: picture, thinking and list", arguments: [
        // words, buttons on screen, carries a picture, goes without thinking
        ("acha o botão Arquivar", 1, false, true),
        ("acha o botão Arquivar", 2, true, true),
        ("manda o relatório", 1, true, false),
    ])
    func sameRequest(text: String, buttons: Int, carriesPicture: Bool, withoutThinking: Bool) async throws {
        let elements = (0..<buttons).map { button("b\($0)", "Arquivar", x: Double(10 + 100 * $0)) }
        let context = routing(elements, generation: 7)
        for decision in [nil, FakeDecisionProvider()] as [FakeDecisionProvider?] {
            let drafted = Writer(["done\n"]), direct = Writer(["done\n"])
            let drafting = engine(drafted, decision: decision)
            let prepared = await drafting.speculate(transcript: paused(text), context: context)
            if decision != nil, text.hasPrefix("acha") { #expect(prepared?.route == .decision) }
            #expect(await waitUntil { drafted.requests.count == 1 }, "the draft started")
            try await finish(engine(direct, drafting: false), text, context, speculated: nil)
            let asked = try #require(direct.requests.first)
            #expect(drafted.requests.first == asked)
            #expect(TurnRouterEngine.images(in: asked).isEmpty == !carriesPicture)
            #expect((asked.thinking == .off) == withoutThinking)
            await drafting.cancelSpeculation()
        }
    }

    @Test("a draft made without the picture is the plan, although the final has a capture")
    func pictureLeftOutByBoth() async throws {
        let writer = Writer(["done\n"])
        let drafting = engine(writer)
        let context = routing([button("a", "Arquivar")], generation: 7)
        let text = "acha o botão Arquivar"
        let prepared = await drafting.speculate(transcript: paused(text), context: context)
        #expect(await waitUntil { writer.requests.count == 1 })
        try await finish(drafting, text, context, speculated: prepared)
        #expect(writer.requests.count == 1, "the final took the draft")
    }

    @Test("a picture rule that answers otherwise for the final's screen drops the draft", arguments: [(1, 2), (2, 1)])
    func ruleChanges(atPause: Int, atFinal: Int) async throws {
        let writer = Writer(["done\n"])
        let drafting = engine(writer)
        let buttons = { (count: Int) in (0..<count).map { button("b\($0)", "Arquivar", x: Double(10 + 100 * $0)) } }
        let text = "acha o botão Arquivar"
        let prepared = await drafting.speculate(transcript: paused(text), context: routing(buttons(atPause), generation: 7))
        #expect(await waitUntil { writer.requests.count == 1 })
        try await finish(drafting, text, routing(buttons(atFinal), generation: 8), speculated: prepared)
        #expect(writer.requests.count == 2, "asked again")
        #expect(writer.requests.last.map { TurnRouterEngine.images(in: $0).isEmpty } == (atFinal == 1))
    }

    // MARK: - The note line is not a step

    @Test("the note line is no step: no first planner line, nothing runs, the pill keeps thinking",
          arguments: [false, true])
    func noteIsNoStep(drafted: Bool) async throws {
        let writer = Writer(["# the button is @a\n"], then: "click @a\ndone\n")
        let session = makeSession(writer)
        let timing = await TimingCollector(coordinator: session.coordinator)
        await session.observer.setObservation(kit.screen([button("a", "Arquivar")], generation: 1))
        let text = "organiza os próximos compromissos"
        if drafted {
            await session.coordinator.beginPanelSpeech(handsOverPartials: true)
            await session.coordinator.speculate(partial: kit.spoken(text))
            #expect(await waitUntil { writer.requests.count == 1 })
        }
        let turn = Task { await session.coordinator.runTurn(transcript: kit.spoken(text, final: true)) }
        #expect(await waitUntil { writer.requests.count == 1 })
        #expect(writer.requests.first?.thinking == .off)
        #expect(await waitUntil { await session.coordinator.state == .thinking })
        // A window, not a ceiling: nothing may come of the note line.
        try await Task.sleep(for: .milliseconds(300))
        #expect(await session.executor.executedSteps.isEmpty)
        #expect(await session.coordinator.state == .thinking)
        #expect(await timing.stages().contains(.firstPlannerLine) == false)
        writer.release()
        await turn.value
        #expect(await session.executor.executedSteps.count == 1)
        _ = await waitUntil { await timing.stages().contains(.firstPlannerLine) }
        #expect(await timing.stages().contains(.firstPlannerLine))
        #expect(writer.requests.count == 1)
        await timing.stop()
        await session.coordinator.stop()
    }

    // MARK: - Refusal

    private var composer: [ScreenElement] {
        [kit.element("t", .textField, "AXTextField", label: "Mensagem", value: "oi",
                     at: Rect(x: 10, y: 300, width: 500, height: 30)),
         kit.element("s", .button, "AXButton", label: "Enviar", at: Rect(x: 520, y: 300, width: 80, height: 30),
                     actions: ["AXPress"])]
    }

    /// The pause after "manda oi pra Ana" starts a draft that presses "Enviar"; then come the last words.
    private func say(_ final: String, pause: String = "manda oi pra Ana") async -> (sent: Int, asked: Int, calls: Int) {
        let writer = Writer(["click @s\ndone\n"])
        let session = makeSession(writer, realGate: true)
        await session.observer.setObservation(kit.screen(composer, focus: "t", generation: 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: kit.spoken(pause))
        #expect(await waitUntil { writer.requests.count == 1 }, "the draft started")
        let turn = Task { await session.coordinator.runTurn(transcript: kit.spoken(final, final: true)) }
        _ = await waitUntil {
            let sent = await session.executor.executedSteps.count
            let state = await session.coordinator.state
            let asked = await session.overlay.confirmationRequests.count
            return sent > 0 || state == .awaitingConfirmation && asked > 0
        }
        let result = (await session.executor.executedSteps.count, await session.overlay.confirmationRequests.count,
                      writer.requests.count)
        await session.coordinator.stop()
        await turn.value
        return result
    }

    @Test("without a 'não' the drafted send goes out with one call")
    func drafted() async {
        let result = await say("manda oi pra Ana")
        #expect(result.sent == 1)
        #expect(result.calls == 1)
    }

    @Test("a 'não' after the pause drops the draft, and nothing goes out without asking", arguments: [
        "manda oi pra Ana não", "Manda oi pra Ana não.", "manda oi pra Ana… não", "manda oi pra Ana, não", "manda oi pra Ana. Não.", "manda oi pra Ana, não, deixa pra lá",
    ])
    func refusedAfterThePause(_ final: String) async {
        let result = await say(final)
        #expect(result.sent == 0)
        #expect(result.asked == 1)
        #expect(result.calls == 2, "the draft of the first words was not used")
    }

    @Test("a 'não' already in the drafted words: the draft is taken and still releases nothing")
    func refusedBeforeThePause() async {
        let result = await say("Manda oi pra Ana não.", pause: "manda oi pra Ana não")
        #expect(result.sent == 0)
        #expect(result.asked == 1)
        #expect(result.calls == 1)
    }

    @Test("an answer to the app's question is never drafted; a refusal that leaves no doubt asks for no other call",
          arguments: [("cancela", 1), ("não", 2), ("a Ana Paula", 2)])
    func answerIsNotDrafted(_ answer: String, calls: Int) async throws {
        let writer = Writer(["ask \"Mando agora?\"\n", "done\n"])
        let session = makeSession(writer, realGate: true)
        await session.observer.setObservation(kit.screen(composer, focus: "t", generation: 1))
        await session.coordinator.runTurn(transcript: kit.spoken("manda oi pra Ana", final: true))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: kit.spoken(answer))
        try await Task.sleep(for: .milliseconds(300))
        #expect(writer.requests.count == 1, "no draft for an answer")
        await session.coordinator.runTurn(transcript: kit.spoken(answer, final: true))
        #expect(writer.requests.count == calls)
        #expect(await session.executor.executedSteps.isEmpty)
        if calls == 1 {
            #expect(await session.overlay.states.contains { $0.1 == appText("Ok, não fiz isso.", "OK, I didn't do that.") })
        }
        await session.coordinator.stop()
    }

    // MARK: - Nameless buttons and rows still go through the item check

    /// A list of rows with no name of their own, each with its text and a button with no name, under "Adicionar".
    private func list(_ names: [String], generation: UInt64) -> ObservationUpdate {
        var elements = [button("add", "Adicionar"),
                        kit.element("l", .list, "AXList", label: "Pessoas", at: Rect(x: 0, y: 90, width: 600, height: 500))]
        for (index, name) in names.enumerated() {
            let number = index + 1, y = Double(100 + 60 * index)
            elements += [
                kit.element("r\(number)", .row, "AXRow", at: Rect(x: 0, y: y, width: 600, height: 50), parent: "l", depth: 2),
                kit.element("t\(number)", .staticText, "AXStaticText", value: name,
                            at: Rect(x: 10, y: y + 10, width: 300, height: 30), parent: "r\(number)", depth: 3),
                kit.element("b\(number)", .button, "AXButton", at: Rect(x: 500, y: y + 10, width: 40, height: 30),
                            parent: "r\(number)", depth: 3, actions: ["AXPress"]),
            ]
        }
        return kit.screen(elements, generation: generation)
    }

    private func clicked(_ session: Session) async -> [String] {
        await session.executor.executedSteps.compactMap {
            if case let .click(.element(id), _, _) = $0.action { id.rawValue } else { nil }
        }
    }

    @Test("a nameless button of a row is pressed only while its place holds the same item", arguments: [
        // drafted at the pause, a row comes in above
        (false, true), (false, false), (true, true), (true, false),
    ])
    func keepsToItsItem(drafted: Bool, rowComesIn: Bool) async {
        let after = list(rowComesIn ? ["Dora", "Ana", "Bruno", "Carla"] : ["Ana", "Bruno", "Carla há 2 min"], generation: 2)
        let writer = Writer([drafted ? "click @b2\ndone\n" : "click @add\nclick @b2\ndone\n", "done\n"])
        let session = makeSession(writer, reobserve: { _, _ in after })
        await session.observer.setObservation(list(["Ana", "Bruno", "Carla"], generation: 1))
        let text = "organiza os próximos compromissos"
        if drafted {
            await session.coordinator.beginPanelSpeech(handsOverPartials: true)
            await session.coordinator.speculate(partial: kit.spoken(text))
            #expect(await waitUntil { writer.requests.count == 1 })
            await session.observer.setObservation(after)
        }
        await session.coordinator.runTurn(transcript: kit.spoken(text, final: true))
        let targets = await clicked(session).filter { $0 != "add" }
        #expect(targets == (rowComesIn ? [] : ["b2"]), "b2 is another person's button once a row comes in: \(targets)")
        #expect(writer.requests.count == (rowComesIn ? 2 : 1), "a cut plans again from the screen as it is")
        #expect(writer.prompts.first?.contains("@b2 button") == true, "the nameless button is listed")
        await session.coordinator.stop()
    }

    @Test("two rows that nothing tells apart: the click is cut, never guessed")
    func twinsAreCut() async {
        let moved = list(["Sem título", "Sem título", "Sem título"], generation: 2)
        let writer = Writer(["click @add\nclick @b2\ndone\n", "done\n"])
        let session = makeSession(writer, reobserve: { _, _ in moved })
        await session.observer.setObservation(list(["Sem título", "Sem título"], generation: 1))
        await session.coordinator.runTurn(transcript: kit.spoken("organiza os próximos compromissos", final: true))
        #expect(await clicked(session) == ["add"])
        #expect(writer.requests.count == 2, "planned again from the screen as it is")
        await session.coordinator.stop()
    }

    // MARK: - Harness

    private struct Session {
        let coordinator: SessionCoordinator
        let observer: FakeObserver
        let executor: FakeStepExecutor
        let overlay: LoopFakeOverlay
    }

    private func makeSession(
        _ writer: Writer, realGate: Bool = false, reobserve: (@Sendable (Action, Int) -> ObservationUpdate)? = nil
    ) -> Session {
        let executor = FakeStepExecutor(), observer = FakeObserver(reobserveHandler: reobserve), overlay = LoopFakeOverlay()
        let gate: any StepGate = realGate
            ? SafetyStepGate(taintTracker: TaintTracker(), preferencesStore: InMemoryConfirmationPreferencesStore())
            : FakeStepGate()
        let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: engine(writer), gate: gate, executor: executor, observer: observer, voice: FakeVoiceIO(),
                overlay: overlay, journal: ActionJournal(), eventBus: EventBus(), userActivity: activity),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(20),
                                                           reopenListeningOnAsk: false))
        return Session(coordinator: coordinator, observer: observer, executor: executor, overlay: overlay)
    }

    /// A model that may go without thinking. One answer per call, the last one again; with `then`, the first call
    /// writes its answer and waits for `release()` before the rest.
    private final class Writer: GeneratorProvider, @unchecked Sendable {
        let id = ProviderID(rawValue: "writer")
        let kind = ProviderKind.generator
        let displayName = "Scripted"
        let capabilities: Set<Capability> = [.textInput, .imageInput, .textGeneration, .streamingOutput]
        let canTurnThinkingOff = true
        private let answers: [String]
        private let rest: String?
        private let gate: AsyncStream<Void>
        private let opening: AsyncStream<Void>.Continuation
        private let lock = NSLock()
        private var stored: [GenerationRequest] = []

        init(_ answers: [String], then rest: String? = nil) {
            self.answers = answers
            self.rest = rest
            (gate, opening) = AsyncStream<Void>.makeStream()
        }

        var requests: [GenerationRequest] { lock.withLock { stored } }
        var prompts: [String] {
            requests.map { request in
                request.messages.flatMap(\.content).compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()
            }
        }

        func release() { opening.yield() }

        func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
            let index = lock.withLock { stored.append(request); return stored.count - 1 }
            let answer = answers[min(index, answers.count - 1)]
            let rest = index == 0 ? rest : nil
            return AsyncThrowingStream { continuation in
                let task = Task { [gate] in
                    continuation.yield(.textDelta(answer))
                    if let rest {
                        for await _ in gate { break }
                        continuation.yield(.textDelta(rest))
                    }
                    continuation.yield(.finished(GenerationUsage(model: "scripted", total: .zero)))
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }
}
