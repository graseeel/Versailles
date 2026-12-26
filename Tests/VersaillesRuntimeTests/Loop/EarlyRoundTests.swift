import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

private let kit = DraftReviewTests()

private func button(_ id: String, _ label: String) -> ScreenElement {
    kit.element(id, .button, "AXButton", label: label, at: Rect(x: 10, y: 40, width: 80, height: 30), actions: ["AXPress"])
}

/// The screens of "abre os detalhes e confirma": the button, then what it brings, then something more.
private let details = ScreenElement(id: ElementID(rawValue: "a"), role: .link, rawRole: "AXLink", label: "Detalhes",
                                    frame: Rect(x: 100, y: 100, width: 120, height: 24), isEnabled: true, actions: ["AXPress"])
private let first = [details]
private let second = [details, button("b", "Confirmar")]
private let third = [button("c", "Aviso"), button("b", "Confirmar")]

@Suite("The next round asked for before the screen settles", .timeLimit(.minutes(5)))
struct EarlyRoundTests {
    @Test("the same screen in the end: one call for the round, and nothing of it runs before the wait is over")
    func used() async throws {
        let session = makeSession(["click @a\n", "click @b\ndone\n"])
        await session.observer.onWait { early in
            await show(second, early, until: session.writer)
            #expect(await waitUntil { session.writer.requests.count == 2 }, "asked during the wait")
            #expect(await waitUntil { session.writer.answered == 2 })
            #expect(await session.executor.executedSteps.count == 1, "its answer is only held")
            return reading(second, 3)
        }
        await session.run()
        #expect(session.writer.requests.count == 2)
        #expect(await waitUntil { await session.executor.executedSteps.count == 2 }, "both steps ran")
        let steps = await session.executor.executedSteps
        #expect(steps.map { LoopDiagnostics.verb(of: $0.action) } == ["click", "click"])
        #expect(steps.last?.provenance?.snapshotGeneration == 3, "planned on the screen that was confirmed")
        let line = try #require(session.early.first)
        #expect(line.hasPrefix("early round=1 used=yes reason=same savedMs=") && line.hasSuffix(" wastedCalls=0"), "\(line)")
        #expect(session.early.count == 1)
    }

    @Test("the last part of what was asked: it is looked at first, and nothing is asked ahead of it")
    func lastPart() async {
        let session = makeSession(["click @b\n", "done\n"])
        let page: @Sendable ([ScreenElement], UInt64) -> ScreenObservation = { elements, generation in
            var page = reading(elements, generation)
            page.update.snapshot.app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 88)
            page.update.snapshot.pageFingerprint = URL(string: "https://example.com/").map(PageAddress.fingerprint)
            return page
        }
        await session.observer.onWait { _ in
            // The address opened; now the press on what it brought.
            await session.observer.onWait { early in
                early(.screen(page(third, 3)))
                for _ in 0..<2_000 where session.writer.requests.count < 2 { await Task.yield() }
                return page(third, 3)
            }
            return page(second, 2)
        }
        await session.run("abre o example.com e clica em Confirmar")
        #expect(await session.executor.executedSteps.count == 2)
        #expect(session.writer.requests.count == 1)
    }

    @Test("an application came to the front: the next step is thought of while its window settles")
    func opened() async throws {
        let session = makeSession(["open \"Notas\"\n", "click @b\ndone\n"], opens: notes)
        await session.observer.onWait { early in
            await show(second, early, of: notes, until: session.writer)
            #expect(await waitUntil { session.writer.requests.count == 2 }, "asked during the wait")
            #expect(await session.executor.executedSteps.count == 1, "its answer is only held")
            return reading(second, 3, of: notes)
        }
        await session.run()
        #expect(session.writer.requests.count == 2)
        let steps = await session.executor.executedSteps
        #expect(steps.map { LoopDiagnostics.verb(of: $0.action) } == ["open", "click"])
        #expect(steps.last?.provenance?.snapshotGeneration == 3, "planned on the screen that was confirmed")
        #expect(session.early.count == 1 && session.early.first?.hasPrefix("early round=1 used=yes") == true, "\(session.early)")
    }

    @Test("the application is opened by the words alone, and the model is needed for the rest")
    func openedLocally() async {
        let session = makeSession(["click @b\ndone\n"], opens: notes, isWholeRouter: true)
        await session.observer.onWait { early in
            await show(second, early, of: notes, until: session.writer, has: 1)
            #expect(await waitUntil { session.writer.requests.count == 1 }, "asked during the wait")
            return reading(second, 3, of: notes)
        }
        await session.run("abre as Notas e clica em Confirmar")
        #expect(session.writer.requests.count == 1)
        #expect(await session.executor.executedSteps.map { LoopDiagnostics.verb(of: $0.action) } == ["open", "click"])
        #expect(session.early.first?.hasPrefix("early round=1 used=yes") == true, "\(session.early)")
    }

    @Test("the text is written with no round: nothing is asked ahead of it", arguments: ["abre as Notas e escreve um poema", "open Notes and write a poem"])
    func writtenDirectly(_ request: String) async {
        let session = makeSession(["Rosas são vermelhas"], opens: notes, isWholeRouter: true)
        await session.observer.onWait { early in
            for _ in 0..<200 {
                early(.screen(reading(second, 2, of: notes)))
                await Task.yield()
            }
            return reading(second, 3, of: notes)
        }
        await session.run(request)
        #expect(session.early.isEmpty, "\(session.early)")
        // It went on to the new note by itself.
        #expect(await session.executor.executedSteps.map { LoopDiagnostics.verb(of: $0.action) } == ["open", "press"])
    }

    @Test("an application still on its way: the one from before is in front, or its window has nothing of its own yet, or nobody knows which one opened",
          arguments: ["before", "empty", "loading", "unknown"])
    func stillOpening(_ what: String) async {
        let session = makeSession(["open \"Notas\"\n", "click @b\ndone\n"], opens: what == "unknown" ? nil : notes)
        await session.observer.onWait { early in
            // The whole answer is in before the screen is handed out.
            #expect(await waitUntil { session.log.lines.contains { $0.hasPrefix("call ") && $0.contains("round=0 ") } })
            early(.screen(what == "before" ? reading(first, 2) : reading(what == "empty" ? bareWindow : what == "loading" ? bareWindow + [spinner] + second : second,
                                                                        2, of: notes)))
            return reading(second, 3, of: notes)
        }
        await session.run()
        #expect(session.early.isEmpty, "\(session.early)")
        #expect(session.writer.requests.count == 2)
        #expect(await session.executor.executedSteps.count == 2)
    }

    @Test("another screen in the end: the early answer is dropped and the round asked again on it")
    func screenDiffers() async throws {
        let session = makeSession(["click @a\n", "click @a\ndone\n", "click @c\ndone\n"])
        await session.observer.onWait { early in
            await show(second, early, until: session.writer)
            #expect(await waitUntil { session.writer.requests.count == 2 })
            return reading(third, 3)
        }
        await session.run()
        #expect(session.writer.requests.count == 3)
        // The last step of the round asked again on the screen in front, however late it executes.
        #expect(await waitUntil {
            let steps = await session.executor.executedSteps
            return steps.count == 2 && steps.last?.action == .click(target: .element(ElementID(rawValue: "c")), button: .left, count: 1)
        }, "the step of the new screen ran")
        #expect(await session.executor.executedSteps.count == 2, "no step of the early answer ran")
        #expect(session.early == ["early round=1 used=no reason=request savedMs=0 wastedCalls=1"])
    }

    @Test("a change announced meanwhile ends the call at once, and there is no second early one")
    func changeAnnounced() async throws {
        let session = makeSession(["click @a\n", nil, "done\n"])
        await session.observer.onWait { early in
            await show(second, early, until: session.writer)
            #expect(await waitUntil { session.writer.requests.count == 2 })
            early(.changed)
            #expect(await waitUntil { session.writer.cancelled == 1 }, "the request itself is cancelled")
            #expect(session.writer.requests.count == 2)
            return reading(second, 3)
        }
        await session.run()
        #expect(session.writer.requests.count == 3)
        #expect(session.early == ["early round=1 used=no reason=changed savedMs=0 wastedCalls=1"])
    }

    @Test("a call refused before the wait is over is asked again, as if it had never been made")
    func refused() async throws {
        let session = makeSession(["click @a\n", "!", "done\n"])
        await session.observer.onWait { early in
            await show(second, early, until: session.writer)
            #expect(await waitUntil { session.writer.answered == 2 })
            return reading(second, 3)
        }
        await session.run()
        #expect(session.writer.requests.count == 3)
        #expect(await session.overlay.states.filter { $0.0 == .error }.isEmpty)
    }

    @Test("a call refused only after the round took it is asked again too")
    func refusedAfterwards() async throws {
        let session = makeSession(["click @a\n", nil, "done\n"])
        await session.observer.onWait { early in
            await show(second, early, until: session.writer)
            #expect(await waitUntil { session.writer.requests.count == 2 })
            return reading(second, 3)
        }
        let turn = Task { await session.run() }
        // The line is written when the round has the answer.
        #expect(await waitUntil { session.early.first?.contains("used=yes") == true })
        session.writer.refuseOpenCalls()
        await turn.value
        #expect(session.writer.requests.count == 3)
        #expect(await session.overlay.states.filter { $0.0 == .error }.isEmpty)
    }

    @Test("a call that had already failed is not taken")
    func failedBefore() async throws {
        let snapshot = kit.screen(second, generation: 1).snapshot
        let request = GenerationRequest(messages: [])
        let early = EarlyPlannerRound(request: request, snapshot: snapshot,
                                      answer: AsyncThrowingStream { $0.finish(throwing: VersaillesError.timeout) })
        #expect(await SignalWait.poll { early.isFailed })
        #expect(early.take(for: request, on: snapshot, orElse: { AsyncThrowingStream { $0.finish() } }) == nil)
        #expect(early.logLine(round: 1) == "early round=1 used=no reason=failed savedMs=0 wastedCalls=1")
    }

    @Test("stopping the turn during the wait cancels the early call too")
    func interrupted() async throws {
        let session = makeSession(["click @a\n", nil])
        await session.observer.onWait { early in
            await show(second, early, until: session.writer)
            #expect(await waitUntil { session.writer.requests.count == 2 })
            // This wait does not end with the turn: the call must not depend on it.
            Task { await session.coordinator.stop() }
            #expect(await Task { await waitUntil { session.writer.cancelled == 1 } }.value)
            throw CancellationError()
        }
        await session.run()
        #expect(session.writer.requests.count == 2)
        #expect(await waitUntil { await session.executor.executedSteps.count == 1 }, "the first step ran")
        #expect(await session.executor.executedSteps.count == 1)
    }

    @Test("no early call when the answer has more to run or says it is done, nor after opening a page",
          arguments: ["click @a\ndone\n", "click @a\npress down\n", "open-url https://example.com\n"])
    func notAsked(answer: String) async throws {
        let session = makeSession([answer, "done\n"])
        await session.observer.onWait { early in
            // The whole answer is in before the screen is handed out.
            #expect(await waitUntil { session.log.lines.contains { $0.hasPrefix("call ") && $0.contains("round=0 ") } })
            early(.screen(reading(second, 2)))
            return reading(second, 3)
        }
        await session.run()
        // A call that had been made would have its line, used or not.
        #expect(session.early.isEmpty, "\(session.early)")
    }

    @Test("no early call after the press that is all that was asked for", arguments: ["clica nesse negócio aqui", "click this thing here"])
    func notAskedAfterTheOnePress(request: String) async throws {
        let session = makeSession(["click @a\n", "done\n"])
        await session.observer.onWait { early in
            #expect(await waitUntil { session.log.lines.contains { $0.hasPrefix("call ") && $0.contains("round=0 ") } })
            early(.screen(reading(third, 2)))
            return reading(third, 3)
        }
        await session.run(request)
        #expect(session.early.isEmpty, "\(session.early)")
        #expect(session.writer.requests.count == 1, "the press did it")
    }

    // MARK: - A request to play: the sound has a moment to start after each click

    @Test("a click that plays nothing: the model was asked meanwhile, and its answer waits for the sound", arguments: [
        "abre os detalhes e toca o clipe que aparecer", "open the details and play the clip that shows up",
    ])
    func askedWhileTheSoundIsWaitedFor(request: String) async throws {
        let time = ManualTimeSource(), waitBegan = Box<Duration?>(nil)
        let session = makeSession(["click @a\n", "click @b\ndone\n", "done\n"], sound: SwitchedSound(), time: time)
        await session.observer.onWait { early in
            await show(second, early, until: session.writer)
            #expect(await waitUntil { session.writer.answered == 2 }, "asked, and answered, during the wait")
            waitBegan.value = time.elapsed
            return reading(second, 3)
        }
        let turn = Task { await session.run(request) }
        #expect(await waitUntil { waitBegan.value != nil })
        // The sound is listened for every 200 ms: only waits that short are let pass, never a limit of the turn.
        #expect(await time.advanceUntil(within: .seconds(1)) { session.early.first != nil })
        #expect(time.elapsed - (waitBegan.value ?? time.elapsed) >= PlaybackRequest.clickWait, "nothing of it is read before the wait is over")
        await session.coordinator.stop()
        await turn.value
        #expect(session.early.first?.contains("used=yes") == true, "\(session.early)")
    }

    @Test("a click that plays: the answer asked for meanwhile is thrown away", arguments: [
        "abre os detalhes e toca o clipe que aparecer", "open the details and play the clip that shows up",
    ])
    func thrownAwayWhenItPlays(request: String) async throws {
        let sound = SwitchedSound()
        let session = makeSession(["click @a\n", "click @b\ndone\n"], sound: sound)
        await session.observer.onWait { early in
            await show(second, early, until: session.writer)
            #expect(await waitUntil { session.writer.answered == 2 })
            // Only once the answer is there to act.
            Task { try? await Task.sleep(for: .milliseconds(300)); await sound.start() }
            return reading(second, 3)
        }
        await session.run(request)
        #expect(session.writer.requests.count == 2)
        #expect(await waitUntil { await session.executor.executedSteps.count == 1 }, "the first step ran")
        #expect(await session.executor.executedSteps.count == 1, "no step of the early answer ran")
        #expect(session.early == ["early round=1 used=no reason=turnEnded savedMs=0 wastedCalls=1"])
        #expect(await session.overlay.states.filter { $0.0 == .error }.isEmpty)
    }

    // MARK: - What makes the answer usable

    @Test("the picture: other bytes of the same screen will do; one more or less, or another page, will not")
    func pictures() async throws {
        func request(_ text: String, _ picture: UInt8?) -> GenerationRequest {
            var parts: [ContentPart] = [.text(text)]
            if let picture {
                parts.append(.image(ImagePayload(data: Data([picture]), mimeType: "image/jpeg", pixelWidth: 8, pixelHeight: 8)))
            }
            return GenerationRequest(messages: [ChatMessage(role: .user, content: parts)])
        }
        func taken(_ now: GenerationRequest, _ screen: [ScreenElement] = second, title: String = "Caixa de entrada") -> String {
            let (answer, _) = AsyncThrowingStream<GenerationEvent, Error>.makeStream()
            let early = EarlyPlannerRound(request: request("x", 1), snapshot: kit.screen(second, generation: 1).snapshot,
                                          answer: answer)
            func take(_ title: String) -> Bool {
                early.take(for: now, on: kit.screen(screen, title: title, generation: 2).snapshot,
                           orElse: { AsyncThrowingStream { $0.finish() } }) != nil
            }
            let events = take(title)
            #expect(!take("Caixa de entrada"), "once")
            return events ? "used" : early.logLine(round: 1).split(separator: " ")[3].description
        }
        #expect(taken(request("x", 1)) == "used")
        #expect(taken(request("x", 2)) == "used")
        #expect(taken(request("x", nil)) == "reason=picture")
        #expect(taken(request("x", 2), title: "Enviados") == "reason=picture")
        #expect(taken(request("y", 1)) == "reason=request")
    }

    @Test("reading ahead keeps the steps, their order and the error, and knows when nothing is left")
    func readAhead() async throws {
        let steps: [PlannedStep] = [.control(.cannot("a")), .control(.done)]
        let ahead = PlannerAnswerAhead(makePlannedStream(steps))
        #expect(await SignalWait.poll { ahead.endedAfter(2) })
        #expect(!ahead.endedAfter(1))
        var read: [PlannedStep] = []
        for try await step in ahead.steps { read.append(step) }
        #expect(read == steps)
        let failing = PlannerAnswerAhead(AsyncThrowingStream { $0.finish(throwing: VersaillesError.timeout) })
        await #expect(throws: VersaillesError.self) { for try await _ in failing.steps {} }
        #expect(!failing.endedAfter(0))
    }

    // MARK: - Harness

    private struct Session {
        let coordinator: SessionCoordinator
        let observer: ScriptedWait
        let writer: ScriptedWriter
        let executor: FakeStepExecutor
        let overlay: LoopFakeOverlay
        let log: RetestLogLines
        var early: [String] { log.lines.filter { $0.hasPrefix("early ") } }

        func run(_ request: String = "abre os detalhes e organiza o que aparecer") async {
            await coordinator.runTurn(transcript: kit.spoken(request, final: true))
            await coordinator.stop()
        }
    }

    /// `time`: what the limits of the loop run on; the real clock when there is none.
    private func makeSession(_ answers: [String?], sound: SwitchedSound? = nil, time: ManualTimeSource? = nil, opens app: AppRef? = nil,
                             isWholeRouter: Bool = false) -> Session {
        let writer = ScriptedWriter(answers), overlay = LoopFakeOverlay()
        let executor = FakeStepExecutor(customHandler: app.map { app in { @Sendable step in
            var result = ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            if case .openApplication = step.action { result.openedApplication = app }
            return result
        } })
        let observer = ScriptedWait(), log = RetestLogLines()
        let catalog = InstalledAppsCatalog(initialApps: app.map {
            [InstalledApp(displayName: $0.name, bundleID: $0.bundleID ?? "", path: "/System/Applications/Notes.app", alternateNames: ["Notes"])]
        } ?? [])
        var engine = isWholeRouter ? TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog, system: .mac), generator: writer)
            : TurnRouterEngine(generator: writer)
        engine.textModelWait = TextModelWaitLimits(firstText: .seconds(60), betweenText: .seconds(60),
                                                   firstTextBeforeNewTry: .seconds(60))
        engine.onPlannerCall = { log.append("call " + $0.logLine) }
        let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: isWholeRouter ? InvokedRouter(engine: engine, agent: AgentProcessIdentity(), isOfOnePress: false, log: { _ in }) : engine,
                gate: FakeStepGate(), executor: executor, observer: observer, voice: FakeVoiceIO(),
                overlay: overlay, journal: ActionJournal(), eventBus: EventBus(), userActivity: activity,
                diagnostics: log.append, mediaPlayback: sound),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(20),
                                                           reopenListeningOnAsk: false),
            timeSource: time?.source ?? .continuous)
        return Session(coordinator: coordinator, observer: observer, writer: writer, executor: executor, overlay: overlay,
                       log: log)
    }
}

private actor SwitchedSound: MediaPlaybackProbing {
    private var isPlaying = false
    func start() { isPlaying = true }
    func isAudioPlaying() async -> Bool? { isPlaying }
    func isAnySoundPlaying() async -> Bool? { isPlaying }
}

/// What a window has before the application puts anything in it.
private let bareWindow: [ScreenElement] = {
    let bar = Rect(x: 0, y: 0, width: 400, height: 28)
    let buttons = ["AXCloseButton", "AXMinimizeButton", "AXFullScreenButton"].map { subrole in
        var button = kit.element(subrole, .button, "AXButton", label: subrole, at: bar, actions: ["AXPress"])
        button.subrole = subrole
        return button
    }
    return [kit.element("w", .window, "AXWindow", label: "Notas", at: Rect(x: 0, y: 0, width: 400, height: 300), actions: [])] + buttons
        + [kit.element("t", .staticText, "AXStaticText", label: "Notas", at: bar, actions: []),
           kit.element("m", .menuItem, "AXMenuItem", label: "Sistema", at: bar, actions: ["AXPress"])]
}()
private let spinner = kit.element("s", .other, "AXProgressIndicator", label: "", at: Rect(x: 180, y: 140, width: 32, height: 32), actions: [])

private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 73)

private func reading(_ elements: [ScreenElement], _ generation: UInt64, of app: AppRef? = nil) -> ScreenObservation {
    let now = ContinuousClock.now
    var update = kit.screen(elements, generation: generation)
    if let app { (update.snapshot.app, update.snapshot.windowTitle) = (app, app.name) }
    let metadata = ObservationMetadata(focusedApp: update.snapshot.app)
    update.metadata = metadata
    return ScreenObservation(
        update: update, generation: generation, metadata: metadata,
        measurement: ObservationMeasurement(
            kind: .reobserve, generation: generation, operationStartedAt: now, operationFinishedAt: now, snapshotStartedAt: now,
            snapshotFinishedAt: now, snapshotDuration: .zero, emittedElementCount: elements.count, snapshotTruncated: false,
            imageIncluded: false))
}

/// Hands the screen of the wait over, and again while nothing was asked with it. The loop asks ahead only once it has read that the answer
/// being run is over: on a loaded machine that may come after the first screen does, and then it rightly asks for nothing.
private func show(_ elements: [ScreenElement], _ early: @Sendable (EarlyReading) -> Void, of app: AppRef? = nil, until writer: ScriptedWriter,
                  has count: Int = 2) async {
    let end = ContinuousClock.now.advanced(by: SignalWait.limit)
    repeat {
        early(.screen(reading(elements, 2, of: app)))
        // Long enough that the screen before this one has been seen: a second call for the same round would be the test's own.
        let again = ContinuousClock.now.advanced(by: .seconds(5))
        while writer.requests.count < count, ContinuousClock.now < again, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
    } while writer.requests.count < count && ContinuousClock.now < end && !Task.isCancelled
}

/// An observer whose first wait after an action is the test's own; the later ones end at once on the same screen.
private actor ScriptedWait: EarlyReadingObserver {
    typealias Wait = @Sendable (@escaping @Sendable (EarlyReading) -> Void) async throws -> ScreenObservation
    private var wait: Wait?
    private var last = reading(first, 1)

    func onWait(_ wait: @escaping Wait) { self.wait = wait }

    func reobserveDetailed(
        after action: Action, early: @escaping @Sendable (EarlyReading) -> Void
    ) async throws -> ScreenObservation {
        if let wait {
            self.wait = nil
            last = try await wait(early)
        }
        return last
    }
    func reobserveDetailed(after action: Action) async throws -> ScreenObservation {
        try await reobserveDetailed(after: action) { _ in }
    }
    func reobserve(after action: Action) async throws -> ObservationUpdate { try await reobserveDetailed(after: action).update }
    func currentObservation() async throws -> ObservationUpdate { last.update }
    func currentDetailedObservation() async throws -> ScreenObservation { last }
    func currentGeneration() async -> UInt64 { last.generation }
    func validateElementReferences(in action: Action, generation: UInt64) async throws {}
    func hitTest(_ point: Point) async -> ObservedHit? { nil }
    func measurementEvents() async -> AsyncStream<ObservationMeasurement> { AsyncStream { $0.finish() } }
}

/// One answer per call: a text, nil for a call that never answers, "!" for one that is refused.
private final class ScriptedWriter: GeneratorProvider, @unchecked Sendable {
    let id = ProviderID(rawValue: "writer")
    let kind = ProviderKind.generator
    let displayName = "Scripted"
    let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]
    let canTurnThinkingOff = true
    private let answers: [String?]
    private let lock = NSLock()
    private var stored: [GenerationRequest] = []
    private var ended = (answered: 0, cancelled: 0)
    private var open: [AsyncThrowingStream<GenerationEvent, Error>.Continuation] = []

    init(_ answers: [String?]) { self.answers = answers }

    var requests: [GenerationRequest] { lock.withLock { stored } }
    var answered: Int { lock.withLock { ended.answered } }
    var cancelled: Int { lock.withLock { ended.cancelled } }

    func refuseOpenCalls() {
        for call in lock.withLock({ open }) { call.finish(throwing: VersaillesError.unsupported("refused")) }
    }

    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let index = lock.withLock { stored.append(request); return stored.count - 1 }
        return AsyncThrowingStream { continuation in
            guard let answer = answers[min(index, answers.count - 1)] else {
                lock.withLock { open.append(continuation) }
                continuation.onTermination = { _ in self.lock.withLock { self.ended.cancelled += 1 } }
                return
            }
            if answer == "!" {
                continuation.finish(throwing: VersaillesError.unsupported("refused"))
            } else {
                continuation.yield(.textDelta(answer))
                continuation.yield(.finished(GenerationUsage(model: "scripted", total: .zero)))
                continuation.finish()
            }
            lock.withLock { ended.answered += 1 }
        }
    }
}
