import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesMac
@testable import VersaillesRuntime

/// The shortcut held over a question answers it; a tap keeps closing the request.
@Suite("Answering a question with the shortcut held", .timeLimit(.minutes(5)))
@MainActor
struct HeldAnswerTests {
    private actor Voice: InvocationVoiceControlling {
        nonisolated let events: AsyncStream<VoiceEvent>
        private let continuation: AsyncStream<VoiceEvent>.Continuation
        nonisolated let errors = AsyncStream<VersaillesError> { _ in }
        nonisolated let level = AsyncStream<Float> { _ in }
        private(set) var starts = 0, stops = 0, finishes = 0
        var microphoneIsClosed: Bool { stops >= starts }
        var isListeningNow: Bool { starts > stops }
        private let said: String?
        private let fails: Bool, isSlow: Bool

        /// `said`: what the recognizer has ready when the speech is finished.
        /// `isSlow`: the text comes later, with `write`.
        init(_ said: String?, fails: Bool = false, isSlow: Bool = false) {
            self.isSlow = isSlow
            self.said = said
            self.fails = fails
            (events, continuation) = AsyncStream.makeStream(of: VoiceEvent.self)
        }
        func startListening(locale: String, format: AudioFormat) async throws {
            if fails { throw VersaillesError.providerUnavailable("no microphone") }
            starts += 1
        }
        func stopListening() async { stops += 1 }
        func finishUtterance() async {
            finishes += 1
            guard !isSlow else { return }
            write(said)
        }
        nonisolated func write(_ said: String?) {
            if let said { hear(said, final: true) }
            continuation.yield(.endpointReached)
        }
        nonisolated func hear(_ text: String, final: Bool = false, pause: Bool = false) {
            let now = Date()
            continuation.yield(.transcript(Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now,
                                                      updatedAt: now, providerID: "test", origin: .openMicrophone,
                                                      endsSegment: pause)))
        }
    }

    private actor Executor: StepExecutor {
        private(set) var at: ContinuousClock.Instant?
        private(set) var steps = 0
        /// The ones of a request that works by itself (`Router.work`).
        private(set) var ownSteps = 0
        func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
            if step.action == Router.ownStep { ownSteps += 1 } else { steps += 1 }
            at = at ?? .now
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        }
        func resetInterruptState() async {}
        nonisolated func stopMonitoring() {}
    }

    private struct Gate: StepGate {
        let reason: SafetyReason
        func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision {
            if step.action == Router.ownStep { return .allow }
            let summary = reason == .possibleDataLoss ? "Clicar no botão “Fechar”?" : "Clicar no botão “Enviar”?"
            let evaluation = SafetyEvaluation(
                verdict: .confirm, risk: reason == .possibleDataLoss ? .medium : .high, reasons: [reason], summary: summary,
                requiresPhysicalConfirmation: false, voiceConfirmationAllowed: true, sessionRememberAllowed: false,
                voiceApproval: reason == .possibleDataLoss ? .alone : nil)
            return .confirm(
                request: ConfirmationRequest(id: UUID(), summary: summary, risk: evaluation.risk, step: step,
                                             expiresAt: Date().addingTimeInterval(600)),
                evaluation: evaluation, expectedTerms: SafetyStepGate.derivedConfirmationTerms(for: evaluation))
        }
    }

    private actor Router: TurnRouter {
        private let steps: Int
        init(steps: Int = 1) { self.steps = steps }
        /// Requests that stay with the router until `letGo`, and the ones that another cut short there.
        private var held: Set<String> = []
        private(set) var cutShort: [String] = []
        func hold(_ request: String) { held.insert(request) }
        func letGo(_ request: String) { held.remove(request) }
        /// Requests that do a step at once, which asks for nothing, and another one when they are let go.
        static let ownStep = Action.openApplication(name: "Fotos")
        private var working: Set<String> = []
        func work(on request: String) { working.insert(request); held.insert(request) }
        private func isHeld(_ request: String) -> Bool { held.contains(request) }
        /// Requests that ask, though they are not the first.
        private var asking: Set<String> = []
        func ask(on request: String) { asking.insert(request) }
        /// Runs as a request gets here, before anything else is made of it.
        private var arrival: (request: String, run: @Sendable () -> Void)?
        func when(_ request: String, _ run: @escaping @Sendable () -> Void) { arrival = (request, run) }
        private(set) var requests: [String] = []
        /// The same, with the ones that the pause of a speech handed over before its final marked.
        private(set) var arrivals: [String] = []
        func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
            requests.append(transcript.text)
            arrivals.append(transcript.providerID == LiveSpeechCoordinator.clauseProviderID ? "pause: \(transcript.text)" : transcript.text)
            let first = requests.count == 1
            if arrival?.request == transcript.text { arrival?.run(); arrival = nil }
            if working.contains(transcript.text) {
                let text = transcript.text
                return .planner(stream: AsyncThrowingStream { steps in
                    let work = Task {
                        defer { if Task.isCancelled { self.cutShort.append(text) } }
                        steps.yield(.action(ActionStep(id: UUID(), action: Self.ownStep, risk: .low, origin: .planner)))
                        while self.isHeld(text) { try await Task.sleep(for: .milliseconds(5)) }
                        steps.yield(.action(ActionStep(id: UUID(), action: Self.ownStep, risk: .low, origin: .planner)))
                        steps.yield(.control(.done))
                        steps.finish()
                    }
                    steps.onTermination = { if case .cancelled = $0 { work.cancel() } }
                })
            }
            while held.contains(transcript.text) {
                do { try await Task.sleep(for: .milliseconds(5)) } catch {
                    cutShort.append(transcript.text)
                    throw error
                }
            }
            return .planner(stream: AsyncThrowingStream { [count = asking.contains(transcript.text) ? 1 : first ? steps : 0] steps in
                for _ in 0..<count {
                    steps.yield(.action(ActionStep(id: UUID(), action: .openApplication(name: "Notas"), risk: .low, origin: .planner)))
                }
                steps.yield(.control(.done))
                steps.finish()
            })
        }
    }

    private struct Screen: Observer {
        func currentObservation() async throws -> ObservationUpdate {
            ObservationUpdate(snapshot: AccessibilitySnapshot(app: AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 7),
                                                              elements: [], capturedAt: Date()))
        }
        func reobserve(after action: Action) async throws -> ObservationUpdate { try await currentObservation() }
    }

    private struct Playback: MediaPlaybackProbing {
        let playing: Bool
        func isAudioPlaying() async -> Bool? { playing }
        func isAnySoundPlaying() async -> Bool? { playing }
    }

    /// The session's time, which only the test moves: a loaded machine never lets a question run out by itself.
    private final class SessionTime: @unchecked Sendable {
        private let lock = NSLock()
        private var time = ContinuousClock.now
        var now: ContinuousClock.Instant { lock.withLock { time } }
        func pass(_ duration: Duration) { lock.withLock { time = time.advanced(by: duration) } }
        var source: TextModelWaitClock {
            TextModelWaitClock(now: { self.now }, sleep: { deadline in
                while self.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            })
        }
        private var asleep: [UUID: ContinuousClock.Instant] = [:]
        /// Whether somebody's time came and they did not wake up yet.
        var isWaking: Bool { lock.withLock { asleep.values.contains { $0 <= time } } }
        /// The same for how long the words being said stood still.
        var speech: SpeechTime {
            SpeechTime(now: { self.now }, sleep: { duration in
                let id = UUID(), deadline = self.now.advanced(by: duration)
                self.lock.withLock { self.asleep[id] = deadline }
                defer { self.lock.withLock { self.asleep[id] = nil } }
                while self.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            })
        }
    }

    /// A question's identity, given once.
    private final class SharedID: @unchecked Sendable {
        private let lock = NSLock()
        private var id: UUID?
        func set(_ id: UUID?) { lock.withLock { self.id = id } }
        func take() -> UUID? { lock.withLock { defer { id = nil }; return id } }
    }

    private final class Seen {
        var lines: [String?] = []
        var ending: HeldAnswer.Ending? { didSet { if let ending { endings.append(ending) } } }
        var endings: [HeldAnswer.Ending] = []
        var closed = 0
        /// Kept until it ends, as the app does.
        var answer: HeldAnswer?
    }

    /// A typed request that asks, as it is on the screen: the panel sent it, and the real pill has the question.
    @MainActor private struct Bench {
        let session: SessionCoordinator
        let controller: InvocationPanelController
        let model = InvocationPanelModel()
        let overlay = NotchOverlay(reduceMotion: { true })
        let executor = Executor(), router: Router, seen = Seen(), time = SessionTime(), journal = ActionJournal()

        init(_ reason: SafetyReason = .send, playing: Bool = false, asks: Bool = true, questions: Int = 1) async {
            router = Router(steps: questions)
            let pipeline = VoicePipeline(dependencies: .init(audioInput: FakeAudioInput(), speechToText: FakeSpeechToText()))
            session = SessionCoordinator(
                dependencies: .init(router: router, gate: Gate(reason: reason), executor: executor, observer: Screen(),
                                    voice: pipeline, overlay: overlay, journal: journal, eventBus: EventBus(),
                                    mediaPlayback: Playback(playing: playing)),
                configuration: .init(silentMode: true, reopenListeningOnAsk: false, answerShortcut: "Fn+Control"),
                applicationResolver: nil, timeSource: time.source)
            let seen = seen
            controller = InvocationPanelController(
                model: model, voice: Voice(nil), coordinator: InvocationCoordinatorAdapter(session: session),
                idleTimeout: UnexercisedClocks.idleTimeout, watchdogSleep: UnexercisedClocks.watchdogSleep,
                present: {}, dismiss: { seen.closed += 1 }, announce: { _ in })
            guard asks else { return }
            controller.open(voiceSkippedInOnboarding: true)
            model.draft = "manda a mensagem"
            model.submit()
            await until { overlay.isAsking }
        }

        /// What the app does when the shortcut goes down over a question.
        @discardableResult
        func press(_ voice: Voice, after previous: HeldAnswer? = nil) -> HeldAnswer {
            controller.answerBegan()
            let answer = HeldAnswer(session: session, voice: { voice }, show: { [overlay, seen] in
                seen.lines.append($0)
                overlay.showAnswerWords($0)
            }, ended: { [controller, seen] in
                controller.answerEnded()
                seen.ending = $0
            })
            seen.answer = answer
            answer.begin(after: previous)
            return answer
        }

        func end() async {
            controller.cancel()
            await session.stop()
        }
    }

    /// Ends when the condition holds; only the suite's time limit ends a wait for what never comes.
    private static func until(_ condition: () async -> Bool) async {
        await waitWhile(every: .milliseconds(10)) { await !condition() }
    }

    @Test("the invitation to answer by voice is for its own question, whichever of the two comes first")
    func theInvitationFindsItsQuestion() async {
        let overlay = NotchOverlay(reduceMotion: { true })
        func question() -> ConfirmationRequest {
            ConfirmationRequest(id: UUID(), summary: "Enviar?", risk: .medium,
                                step: ActionStep(id: UUID(), action: .wait(milliseconds: 1), origin: .planner), expiresAt: .distantFuture)
        }
        let first = question(), second = question()
        await overlay.inviteSpokenAnswer("diga", to: first.id)
        #expect(overlay.presentedHint == nil)
        var asking = Task { await overlay.requestConfirmation(first) }
        await Self.until { overlay.isAsking }
        #expect(overlay.presentedHint == "diga")
        await overlay.inviteSpokenAnswer(nil, to: first.id)
        #expect(overlay.presentedHint == nil)
        await overlay.inviteSpokenAnswer("diga", to: first.id)
        await overlay.showConfirmationHint("clique")
        #expect(overlay.presentedHint == "clique")
        asking.cancel()
        _ = await asking.value
        asking = Task { await overlay.requestConfirmation(second) }
        await Self.until { overlay.isAsking }
        #expect(overlay.presentedHint == nil, "the one of the question before is not for this one")
        await overlay.inviteSpokenAnswer("tarde", to: first.id)
        #expect(overlay.presentedHint == nil)
        await overlay.inviteSpokenAnswer("diga", to: second.id)
        #expect(overlay.presentedHint == "diga")
        asking.cancel()
        _ = await asking.value
    }

    @Test("pressing cancels nothing; the words appear under the question; releasing runs the step", arguments: [false, true])
    func holdingAnswers(soundPlaying: Bool) async throws {
        let bench = await Bench(playing: soundPlaying)
        let voice = Voice("pode mandar")
        let answer = bench.press(voice)
        await Self.until { bench.seen.lines == [HeldAnswer.speakNow] }
        #expect(await bench.session.state == .awaitingConfirmation)
        voice.hear("pode man")
        await Self.until { bench.overlay.presentedHint == "pode man" }
        #expect(bench.overlay.presentedHint == "pode man")
        #expect(bench.overlay.isAsking && bench.overlay.presentedState == .awaitingConfirmation)
        #expect(await bench.executor.steps == 0, "nothing runs before the release")

        let released = ContinuousClock.now
        answer.release()
        await Self.until { await bench.executor.steps == 1 }
        let ran = try #require(await bench.executor.at)
        print("answer: release to action \(released.duration(to: ran))")
        await Self.until { bench.seen.ending != nil && bench.seen.closed == 1 }
        #expect(bench.seen.ending == .taken)
        #expect(await voice.starts == 1)
        #expect(await voice.finishes == 1)
        #expect(await voice.stops >= 1)
        #expect(await bench.router.requests == ["manda a mensagem"], "the answer is no request")
        await bench.end()
    }

    @Test("no answers and refuses", arguments: ["não", "cancela", "para"])
    func refusing(words: String) async {
        let bench = await Bench()
        bench.press(Voice(words)).release()
        await Self.until { bench.seen.closed == 1 }
        #expect(await bench.executor.steps == 0)
        #expect(!bench.overlay.isAsking && bench.seen.closed == 1)
        await bench.end()
    }

    @Test("a yes that is not enough, or silence, says how to answer and keeps the question", arguments: ["sim", nil])
    func notEnough(words: String?) async {
        let bench = await Bench()
        for _ in 0..<2 {
            bench.seen.ending = nil
            bench.press(Voice(words)).release()
            await Self.until { bench.seen.ending != nil }
            #expect(bench.overlay.isAsking && bench.seen.closed == 0)
            #expect(bench.overlay.presentedHint == SpokenMessages.howToConfirm(
                shortcut: "Fn+Control", saying: SpokenMessages.isPortuguese() ? "pode mandar" : "yes, send"))
        }
        #expect(await bench.executor.steps == 0)
        await bench.end()
    }

    @Test("pressing again while the first microphone closes answers too, one microphone at a time")
    func pressingAgain() async {
        let bench = await Bench()
        let first = Voice("sim"), second = Voice("pode mandar")
        let answer = bench.press(first)
        await Self.until { await first.starts == 1 }
        answer.release()
        await Self.until { bench.overlay.presentedHint?.contains("Fn+Control") == true }
        bench.press(second, after: answer).release()
        await Self.until { await bench.executor.steps == 1 }
        #expect(await bench.executor.steps == 1)
        #expect(await first.microphoneIsClosed)
        await bench.end()
    }

    // MARK: Pressed again before the first answer is text

    /// An answer let go, still becoming text.
    private func letGo(_ bench: Bench, _ voice: Voice) async -> HeldAnswer {
        let answer = bench.press(voice)
        await Self.until { await voice.starts == 1 }
        answer.release()
        await Self.until { await voice.finishes == 1 }
        #expect(answer.isBecomingWords)
        return answer
    }

    @Test("the first answer is handed over, and the second has no question left")
    func theFirstAnswerIsNotLost() async {
        let bench = await Bench()
        let first = Voice(nil, isSlow: true), second = Voice("não")
        let answer = await letGo(bench, first)
        let next = bench.press(second, after: answer)
        #expect(next.isWaiting && next.isBecomingWords)
        first.write("pode mandar")
        await Self.until { bench.seen.endings.count == 2 }
        #expect(bench.seen.endings == [.taken, .dropped])
        #expect(await second.starts == 0)
        await Self.until { await bench.executor.steps == 1 && bench.seen.closed == 1 }
        #expect(await bench.executor.steps == 1)
        await bench.end()
    }

    @Test("a first answer that is not enough, or has no word, leaves the question to the second", arguments: ["sim", nil])
    func theSecondOpensAfterTheFirst(words: String?) async {
        let bench = await Bench()
        let first = Voice(nil, isSlow: true), second = Voice("pode mandar")
        let answer = await letGo(bench, first)
        let next = bench.press(second, after: answer)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await second.starts == 0, "one microphone at a time")
        first.write(words)
        await Self.until { await second.starts == 1 }
        #expect(await first.microphoneIsClosed)
        #expect(bench.seen.endings == [.taken] && !next.isWaiting)
        next.release()
        await Self.until { await bench.executor.steps == 1 }
        #expect(await bench.executor.steps == 1)
        await bench.end()
    }

    @Test("pressed three times, the first is handed over and only the one still held opens")
    func threePresses() async {
        let bench = await Bench()
        let first = Voice(nil, isSlow: true), second = Voice("não"), third = Voice("pode mandar")
        let answer = await letGo(bench, first)
        let next = bench.press(second, after: answer)
        next.release()
        #expect(next.isBecomingWords, "the first still is")
        let last = bench.press(third, after: next)
        #expect(last.isWaiting)
        first.write("sim")
        await Self.until { await third.starts == 1 }
        #expect(await second.starts == 0, "let go before it could open")
        #expect(bench.seen.endings == [.taken, .dropped])
        last.release()
        await Self.until { await bench.executor.steps == 1 }
        #expect(await bench.executor.steps == 1)
        await bench.end()
    }

    @Test("pressed over one question, it never answers the next")
    func neverForAnotherQuestion() async {
        let bench = await Bench(questions: 2)
        let first = Voice(nil, isSlow: true), second = Voice("pode mandar")
        let answer = await letGo(bench, first)
        bench.press(second, after: answer)
        first.write("pode mandar")
        await Self.until { bench.seen.endings.count == 2 }
        await Self.until { await bench.executor.steps == 1 && bench.overlay.isAsking }
        #expect(bench.seen.endings == [.taken, .dropped])
        #expect(await second.starts == 0)
        #expect(await bench.executor.steps == 1 && bench.overlay.isAsking, "the second question waits for its own answer")
        #expect(await bench.session.beginHeldAnswer(for: UUID()) == nil)
        await bench.end()
    }

    @Test("Escape while the second waits ends both, and leaves no microphone open")
    func escapeWhileTheSecondWaits() async {
        let bench = await Bench()
        let first = Voice(nil, isSlow: true), second = Voice("pode mandar")
        let next = bench.press(second, after: await letGo(bench, first))
        bench.controller.cancel()
        await bench.session.interrupt(source: .escapeKey)
        await next.settle()
        #expect(bench.seen.endings == [.dropped, .dropped])
        #expect(await first.microphoneIsClosed)
        #expect(await second.starts == 0)
        #expect(await bench.executor.steps == 0)
        await bench.end()
    }

    @Test("other words are a request, and the question closes")
    func anotherRequest() async {
        let bench = await Bench()
        bench.press(Voice("abre o Notas")).release()
        await Self.until { bench.seen.ending != nil }
        guard case let .request(transcript)? = bench.seen.ending else { Issue.record("\(String(describing: bench.seen.ending))"); return }
        #expect(transcript.text == "abre o Notas" && transcript.origin == .shortcut)
        #expect(bench.controller.takeOver(with: transcript))
        await Self.until { bench.seen.closed == 1 }
        #expect(await bench.router.requests == ["manda a mensagem", "abre o Notas"])
        #expect(await bench.executor.steps == 0)
        #expect(!bench.overlay.isAsking && bench.seen.closed == 1)
        await bench.end()
    }

    @Test("a question that ran out while the person spoke approves nothing", arguments: [
        ("pode mandar", HeldAnswer.Ending.expired), ("abre o Notas", nil),
    ])
    func expired(words: String, ending: HeldAnswer.Ending?) async {
        let bench = await Bench()
        let voice = Voice(words)
        let answer = bench.press(voice)
        await Self.until { await voice.starts == 1 }
        bench.time.pass(.seconds(20))
        await Self.until { bench.seen.closed == 1 }
        #expect(!bench.overlay.isAsking, "it ran out")
        // The app ends the session only after the answer.
        let settled = Task { await answer.settle() }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(bench.seen.ending == nil, "still listening")
        answer.release()
        await settled.value
        if let ending {
            #expect(bench.seen.ending == ending)
        } else if case .request? = bench.seen.ending {} else {
            Issue.record("\(String(describing: bench.seen.ending))")
        }
        #expect(await bench.executor.steps == 0)
        await bench.end()
    }

    @Test("a question answered or stopped meanwhile takes no words")
    func answeredMeanwhile() async {
        let bench = await Bench()
        let voice = Voice("pode mandar")
        let answer = bench.press(voice)
        await Self.until { await voice.starts == 1 }
        await bench.session.interrupt(source: .escapeKey)
        await answer.settle()
        #expect(bench.seen.ending == .dropped)
        #expect(await voice.stops >= 1)
        #expect(await bench.executor.steps == 0)
        await bench.end()
    }

    @Test("a tap closes the request, as before, and leaves no microphone open")
    func tapping() async {
        let bench = await Bench()
        let voice = Voice("pode mandar")
        let answer = bench.press(voice)
        answer.drop()
        bench.controller.shortcutPressed()
        await Self.until { bench.seen.closed == 1 }
        await answer.settle()
        #expect(bench.seen.closed == 1 && bench.seen.ending == .dropped)
        #expect(await bench.executor.steps == 0)
        #expect(await voice.microphoneIsClosed)
        await bench.end()
    }

    @Test("a microphone that does not open says so, and the button still answers")
    func noMicrophone() async {
        let bench = await Bench()
        _ = bench.press(Voice(nil, fails: true))
        await Self.until { bench.seen.ending != nil }
        #expect(bench.overlay.isAsking)
        #expect(bench.overlay.presentedHint == SpokenMessages.answerUnheard())
        await bench.end()
    }

    @Test("a second yes in one speech does not erase the no before it")
    func twoFinals() async {
        let bench = await Bench()
        let voice = Voice("pode mandar")
        let answer = bench.press(voice)
        await Self.until { await voice.starts == 1 }
        voice.hear("não", final: true)
        await Self.until { bench.overlay.presentedHint == "não" }
        answer.release()
        await Self.until { bench.seen.ending != nil }
        #expect(await bench.executor.steps == 0)
        await bench.end()
    }

    // MARK: An open conversation

    /// The person opened the microphone, asked, and the question is on the screen. `first`: what they asked for, nil for nothing yet.
    private func conversation(
        _ bench: Bench, asks: Bool = true, first: String? = "fecha o documento por favor e avisa", speechTime: SpeechTime = SpeechTime(),
        playing: @escaping () -> Bool = { false }, measured: @escaping () -> MeasuredVoice? = { nil }, isRequest: @escaping (String) -> Bool = { _ in true }
    ) async -> (InvocationPanelController, Voice) {
        let voice = Voice(nil)
        let controller = InvocationPanelController(
            model: InvocationPanelModel(), voice: voice, coordinator: InvocationCoordinatorAdapter(session: bench.session),
            // On the real clock a stalled machine took longer than the microphone's limit: the pill failed, and no words were taken.
            idleTimeout: UnexercisedClocks.idleTimeout, voiceLimit: UnexercisedClocks.voiceLimit,
            watchdogSleep: UnexercisedClocks.watchdogSleep, speechTime: speechTime,
            // The app in front is the test's, not the one somebody is using on this Mac.
            present: {}, dismiss: {}, announce: { _ in }, frontmostApplication: { "com.apple.finder" },
            frontmostLimit: UnexercisedClocks.frontmostLimit)
        let fastPath = RoutingServices(registry: ProviderRegistry(), applications: InstalledAppsCatalog(initialApps: [])).fastPath
        controller.configureLiveSpeech(fastPath: fastPath)
        controller.configureConversation(window: .seconds(600), soundPlaying: playing, isRequest: { words, _ in isRequest(words) }, measure: { _ in measured() })
        controller.open(mode: .voiceOnly)
        await Self.until { await voice.starts == 1 }
        guard let first else { return (controller, voice) }
        voice.hear(first, final: true)
        await Self.until { asks ? bench.overlay.isAsking : await bench.router.requests.count == 1 }
        return (controller, voice)
    }

    @Test("in a conversation, the button's word or the act said in silence answers, a yes alone does not, and none is a command", arguments: [
        ("pode fechar", false, nil as MeasuredVoice?, 1), ("confirmar", false, nil, 1), ("sim", false, nil, 0),
        ("pode fechar", true, nil, 0), ("confirmar", true, nil, 0), ("confirmar", true, .room, 1), ("confirm", true, .silence, 1),
        ("sim", true, .room, 0),
    ])
    func answeringInAConversation(words: String, playing: Bool, measured: MeasuredVoice?, steps: Int) async {
        let bench = await Bench(.possibleDataLoss, playing: playing, asks: false)
        let (controller, voice) = await conversation(bench, playing: { playing }, measured: { measured })
        #expect(bench.overlay.isAsking)
        voice.hear(words)
        // Longer than a pause: a command said here would be waiting for the question's end by now.
        try? await Task.sleep(for: .milliseconds(900))
        voice.hear(words, final: true)
        await Self.until { await bench.executor.steps == steps && bench.overlay.isAsking == (steps == 0) }
        try? await Task.sleep(for: .milliseconds(300))
        #expect(await bench.executor.steps == steps)
        #expect(await bench.router.requests.count == 1, "the answer is no request")
        #expect(bench.overlay.isAsking == (steps == 0))
        controller.cancel()
        await bench.session.stop()
    }

    // MARK: One speech, one request

    /// What reached the router after the first request, once `last` got there, or the listening pill gave up.
    private func arrivals(_ bench: Bench, _ controller: InvocationPanelController, until last: String) async -> [String] {
        await Self.until {
            if controller.isShowingFailure || !controller.isActive { return true }
            return await bench.router.arrivals.last == last
        }
        return await Array(bench.router.arrivals.dropFirst())
    }

    /// The pause of a speech hands its command to the queue, behind the question. The final goes to the session, past the queue. The
    /// speech after it comes last: whatever was left in the queue would have run before it, however slow the machine is.
    @Test("a request said over the question runs once, not again after it", arguments: [
        ("tela cheia", "tela cheia", "tela cheia"), ("tela cheia", "Tela cheia, por favor.", "Tela cheia, por favor."),
        ("manda oi pra Ana", "manda oi pra Ana", "manda oi pra Ana"),
        // The final has the last word: the recognizer heard better, or the person took it back.
        ("tela cheia", "vai para o topo", "vai para o topo"), ("tela cheia", "tela cheia, não, minimiza", "tela cheia, não, minimiza"),
    ])
    func aRequestInAConversation(pause: String, final: String, request: String) async {
        let bench = await Bench(.possibleDataLoss, asks: false)
        let (controller, voice) = await conversation(bench)
        voice.hear(pause, pause: true)
        voice.hear(final, final: true)
        await Self.until { await bench.router.requests.count >= 2 }
        voice.hear("rola para baixo", pause: true)
        voice.hear("rola para baixo", final: true)
        let arrived = await arrivals(bench, controller, until: "pause: rola para baixo")
        #expect(arrived == [request, "pause: rola para baixo"], "what reached the router: \(arrived)")
        #expect(!controller.isShowingFailure, "the next speech is not compared with that one")
        #expect(await bench.executor.steps == 0)
        controller.cancel()
        await bench.session.stop()
    }

    @Test("a command that nobody marked as a pause does not run when its time comes, after the final took the question's place")
    func thePauseThatComesTooLate() async {
        let clock = SessionTime()
        let bench = await Bench(.possibleDataLoss, asks: false)
        let (controller, voice) = await conversation(bench, speechTime: clock.speech)
        voice.hear("tela cheia")
        voice.hear("tela cheia", final: true)
        await Self.until { await bench.router.requests.count >= 2 }
        // The words stood still, and then were a pause.
        for _ in 0..<2 {
            clock.pass(LiveSpeechSegmenter.pauseDelay)
            await Self.until { !clock.isWaking }
        }
        voice.hear("rola para baixo", pause: true)
        voice.hear("rola para baixo", final: true)
        let arrived = await arrivals(bench, controller, until: "pause: rola para baixo")
        #expect(arrived == ["tela cheia", "pause: rola para baixo"], "what reached the router: \(arrived)")
        controller.cancel()
        await bench.session.stop()
    }

    @Test("the question is gone while the final is on its way: the request still runs once")
    func theQuestionEndsMeanwhile() async {
        let bench = await Bench(.possibleDataLoss, asks: false)
        let session = bench.session, seen = bench.seen
        let question = SharedID()
        let (controller, voice) = await conversation(bench, playing: {
            // Read as the final is marked, on its way to the session: the button is pressed right then.
            guard let id = question.take() else { return false }
            let pressed = DispatchSemaphore(value: 0)
            Task.detached { await session.resolveConfirmation(id: id, approved: false); pressed.signal() }
            pressed.wait()
            seen.closed += 1
            return false
        })
        voice.hear("tela cheia", pause: true)
        await Self.until { controller.waitingClausesForTesting == 1 }
        question.set(await session.pendingQuestion)
        voice.hear("tela cheia", final: true)
        await Self.until { await bench.router.requests.count >= 2 && seen.closed == 1 }
        voice.hear("rola para baixo", pause: true)
        voice.hear("rola para baixo", final: true)
        let arrived = await arrivals(bench, controller, until: "pause: rola para baixo")
        #expect(arrived == ["tela cheia", "pause: rola para baixo"], "what reached the router: \(arrived)")
        controller.cancel()
        await bench.session.stop()
    }

    /// The command of the pause ran, and it is what asks. Its own final is not a second request over the question.
    @Test("the final of the speech that asked does not take the place of its own question")
    func theQuestionOfThisSpeech() async {
        let bench = await Bench(.possibleDataLoss, asks: false)
        let (controller, voice) = await conversation(bench, first: nil)
        voice.hear("tela cheia", pause: true)
        await Self.until { bench.overlay.isAsking }
        voice.hear("Tela cheia.", final: true)
        voice.hear("confirmar", final: true)
        await Self.until {
            if await bench.router.requests.count > 1 { return true }
            return await bench.executor.steps == 1
        }
        #expect(await bench.executor.steps == 1, "the question was still there for its answer")
        #expect(await bench.router.arrivals == ["pause: tela cheia"])
        controller.cancel()
        await bench.session.stop()
    }

    @Test("a yes in the same breath as the request approves nothing")
    func aYesInTheSameBreath() async {
        let bench = await Bench(.possibleDataLoss, asks: false)
        let (controller, voice) = await conversation(bench, first: nil)
        voice.hear("tela cheia", pause: true)
        await Self.until { bench.overlay.isAsking }
        voice.hear("tela cheia, confirmar", final: true)
        await Self.until { await bench.router.requests.count == 2 }
        #expect(await bench.executor.steps == 0)
        controller.cancel()
        await bench.session.stop()
    }

    @Test("a final that may be a video's takes no question's place, and what was asked in silence still waits its turn")
    func theSoundThatStartsMeanwhile() async {
        let bench = await Bench(.possibleDataLoss, playing: true, asks: false)
        var hasSound = false, answersRead = 0
        let (controller, voice) = await conversation(bench, playing: { hasSound }, measured: { answersRead += 1; return nil })
        voice.hear("tela cheia", pause: true)
        await Self.until { controller.waitingClausesForTesting == 1 }
        hasSound = true
        voice.hear("tela cheia", final: true)
        // Read only after that one: over sound, it is measured first.
        voice.hear("confirmar", final: true)
        await Self.until { answersRead == 1 }
        #expect(controller.waitingClausesForTesting == 1)
        #expect(bench.overlay.isAsking, "the question is still there")
        if let id = await bench.session.pendingQuestion { await bench.session.resolveConfirmation(id: id, approved: true) }
        await Self.until { await bench.router.requests.count == 2 }
        #expect(await bench.router.arrivals.dropFirst() == ["pause: tela cheia"])
        #expect(await bench.executor.steps == 1)
        controller.cancel()
        await bench.session.stop()
    }

    @Test("with no question, a final that changes a command still in the queue is the request", arguments: [
        ("vai para o topo", ["vai para o topo"]), ("tela cheia", ["pause: tela cheia"]),
    ])
    func theFinalChangesWhatStillWaits(final: String, requests: [String]) async {
        let bench = await Bench(.possibleDataLoss, asks: false, questions: 0)
        await bench.router.hold("fecha o documento")
        let (controller, voice) = await conversation(bench, asks: false, first: "fecha o documento")
        voice.hear("tela cheia", pause: true)
        await Self.until { controller.waitingClausesForTesting == 1 }
        voice.hear(final, final: true)
        voice.hear("rola para baixo", final: true)
        await Self.until { controller.waitingRequestsForTesting >= 2 }
        await bench.router.letGo("fecha o documento")
        let arrived = await arrivals(bench, controller, until: "rola para baixo")
        #expect(arrived == requests + ["rola para baixo"], "what reached the router: \(arrived)")
        #expect(!controller.isShowingFailure, "nothing of it was done")
        controller.cancel()
        await bench.session.stop()
    }

    @Test("a request that waited since before the question does not cut short the one said over it, nor does the next one")
    func anotherWaitsInTheQueue() async {
        let bench = await Bench(.possibleDataLoss, asks: false)
        await bench.router.hold("fecha o documento")
        await bench.router.hold("vai para o topo")
        let (controller, voice) = await conversation(bench, asks: false, first: "fecha o documento")
        // Said while the first one still thinks.
        voice.hear("tela cheia", final: true)
        await Self.until { controller.waitingRequestsForTesting == 1 }
        await bench.router.letGo("fecha o documento")
        await Self.until { bench.overlay.isAsking }
        voice.hear("vai para o topo", pause: true)
        voice.hear("vai para o topo", final: true)
        await Self.until { await bench.router.requests.count >= 2 }
        voice.hear("rola para baixo", final: true)
        await Self.until { controller.waitingRequestsForTesting == 2 || controller.waitingRequestsForTesting == 0 }
        await bench.router.letGo("vai para o topo")
        let arrived = await arrivals(bench, controller, until: "rola para baixo")
        #expect(arrived == ["vai para o topo", "tela cheia", "rola para baixo"], "what reached the router: \(arrived)")
        #expect(await bench.router.cutShort.isEmpty)
        controller.cancel()
        await bench.session.stop()
    }

    @Test("the same thing said twice, in two speeches, is two requests", arguments: [true, false])
    func saidTwiceOnPurpose(overAQuestion: Bool) async {
        let bench = await Bench(.possibleDataLoss, asks: false, questions: overAQuestion ? 1 : 0)
        let (controller, voice) = await conversation(bench, asks: overAQuestion)
        voice.hear("rola para baixo", pause: true)
        voice.hear("rola para baixo", final: true)
        await Self.until { await bench.router.requests.count >= 2 }
        voice.hear("rola para baixo", pause: true)
        voice.hear("rola para baixo", final: true)
        await Self.until {
            if controller.isShowingFailure { return true }
            return await bench.router.requests.count >= 3
        }
        voice.hear("vai para o topo", final: true)
        let arrived = await arrivals(bench, controller, until: "vai para o topo")
        #expect(arrived.count == 3, "what reached the router: \(arrived)")
        controller.cancel()
        await bench.session.stop()
    }

    // MARK: A stop, and the request that took the question's place

    @Test("a stop reaches the request that took the question's place, and nothing more of it is done", arguments: [
        "pare", "Para.", "stop", "pode cancelar", "Chega, já entendi.", "can you cancel it",
    ], [false, true])
    func theStopReachesIt(words: String, afterAPause: Bool) async {
        let bench = await Bench(.possibleDataLoss, asks: false)
        await bench.router.work(on: "vai para o topo")
        let (controller, voice) = await conversation(bench)
        voice.hear("vai para o topo", final: true)
        await Self.until { await bench.executor.ownSteps == 1 }
        if afterAPause { voice.hear(words, pause: true) }
        voice.hear(words, final: true)
        // Before anything else is said, or that would be what cut it short.
        await Self.until { await bench.router.cutShort == ["vai para o topo"] }
        voice.hear("rola para baixo", final: true)
        let arrived = await arrivals(bench, controller, until: "rola para baixo")
        #expect(arrived == ["vai para o topo", "rola para baixo"], "what reached the router: \(arrived)")
        await bench.router.letGo("vai para o topo")
        #expect(await bench.executor.ownSteps == 1)
        #expect(await bench.executor.steps == 0)
        #expect(!bench.overlay.isAsking && !controller.isShowingFailure)
        controller.cancel()
        await bench.session.stop()
    }

    @Test("a stop said while the request is on its way to the session is for it too: it never starts", arguments: ["pare", "Para.", "stop", "pare já entendi"], [false, true])
    func theStopOnTheWay(words: String, afterAPause: Bool) async {
        let bench = await Bench(.possibleDataLoss, asks: false)
        var says: (() -> Void)?
        // Read as the final is marked, before the session has it.
        let (controller, voice) = await conversation(bench, playing: { says?(); says = nil; return false })
        if afterAPause {
            voice.hear("tela cheia", pause: true)
            await Self.until { controller.waitingClausesForTesting == 1 }
        }
        says = { voice.hear(words, final: true) }
        voice.hear("tela cheia", final: true)
        await Self.until { says == nil }
        voice.hear("rola para baixo", final: true)
        let arrived = await arrivals(bench, controller, until: "rola para baixo")
        #expect(arrived == ["rola para baixo"], "what reached the router: \(arrived)")
        #expect(await bench.executor.steps == 0)
        #expect(!bench.overlay.isAsking, "nor does the one that asked go on")
        controller.cancel()
        await bench.session.stop()
    }

    @Test("a stop that comes while the session is taking the request in: it does not begin after the stop")
    func theStopInTheMiddle() async {
        let bench = await Bench(.possibleDataLoss, asks: false)
        let (controller, voice) = await conversation(bench)
        // The question that gives its place is written down before the request begins: the journal is busy until the stop is there.
        let (busy, isBusy) = AsyncStream.makeStream(of: Void.self)
        let stopped = DispatchSemaphore(value: 0), journal = bench.journal
        Task.detached { await journal.keepBusy(from: isBusy, until: stopped) }
        for await _ in busy { break }
        voice.hear("vai para o topo", final: true)
        await Self.until { await bench.session.pendingQuestion == nil }
        voice.hear("pare", final: true)
        await Self.until { await bench.session.state == .interrupted }
        stopped.signal()
        voice.hear("rola para baixo", final: true)
        let arrived = await arrivals(bench, controller, until: "rola para baixo")
        #expect(arrived == ["rola para baixo"], "what reached the router: \(arrived)")
        controller.cancel()
        await bench.session.stop()
    }

    @Test("words for a question that a stop closed on their way begin nothing")
    func theStopGetsThereFirst() async throws {
        let bench = await Bench(.possibleDataLoss)
        let question = try #require(await bench.session.pendingQuestion)
        await bench.session.interrupt(source: .voice, keepsMicrophone: true)
        let now = Date()
        let turn = await bench.session.handleAnswer(
            Transcript(id: UUID(), text: "vai para o topo", isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test",
                       origin: .openMicrophone, conversation: .silence), to: question)
        await turn?.value
        #expect(turn == nil)
        #expect(await bench.router.requests.count == 1)
        await bench.end()
    }

    @Test("a stop said as the request gets to the router still reaches it")
    func theStopAsItArrives() async {
        let bench = await Bench(.possibleDataLoss, asks: false)
        await bench.router.work(on: "vai para o topo")
        let (controller, voice) = await conversation(bench)
        await bench.router.when("vai para o topo") { voice.hear("pare", final: true) }
        voice.hear("vai para o topo", final: true)
        await Self.until { await bench.router.cutShort == ["vai para o topo"] }
        voice.hear("rola para baixo", final: true)
        let arrived = await arrivals(bench, controller, until: "rola para baixo")
        #expect(arrived == ["vai para o topo", "rola para baixo"], "what reached the router: \(arrived)")
        #expect(await bench.executor.ownSteps <= 1)
        controller.cancel()
        await bench.session.stop()
    }

    /// Who asked did not come from the conversation: the request was typed, and the microphone was opened over its question.
    @Test("over the question of a typed request: the one that takes its place runs, a stop reaches it, and the next one waits for it", arguments: [true, false])
    func theQuestionOfATypedRequest(stops: Bool) async {
        let bench = await Bench(.possibleDataLoss)
        await bench.router.work(on: "vai para o topo")
        let (controller, voice) = await conversation(bench, first: nil)
        #expect(bench.overlay.isAsking)
        voice.hear("vai para o topo", final: true)
        await Self.until { await bench.executor.ownSteps == 1 }
        if stops {
            voice.hear("pare", final: true)
            await Self.until { await bench.router.cutShort == ["vai para o topo"] }
        }
        voice.hear("rola para baixo", final: true)
        voice.hear("tela cheia", final: true)
        if !stops {
            await Self.until { controller.waitingRequestsForTesting == 2 }
            #expect(await bench.router.cutShort.isEmpty)
            await bench.router.letGo("vai para o topo")
        }
        let arrived = await arrivals(bench, controller, until: "tela cheia")
        #expect(arrived == ["vai para o topo", "rola para baixo", "tela cheia"], "what reached the router: \(arrived)")
        #expect(await bench.executor.ownSteps == (stops ? 1 : 2))
        #expect(await bench.executor.steps == 0)
        controller.cancel()
        await bench.end()
    }

    @Test("a stop said over the question of a typed request closes it")
    func theStopOverATypedOne() async {
        let bench = await Bench(.possibleDataLoss)
        let (controller, voice) = await conversation(bench, first: nil)
        #expect(bench.overlay.isAsking)
        voice.hear("pare", final: true)
        await Self.until { !bench.overlay.isAsking }
        #expect(await bench.executor.steps == 0)
        #expect(await bench.router.requests.count == 1)
        controller.cancel()
        await bench.end()
    }

    /// The conversation asked for something before, so words that are no request are left alone, as "pode cancelar" is with nothing running.
    @Test("a stop reaches a typed request, at work or with its question on the screen", arguments: [
        "pare", "pode cancelar", "pare já entendi", "chega, já entendi",
    ], [true, false])
    func theStopOfATypedOne(words: String, asks: Bool) async {
        let bench = await Bench(.possibleDataLoss, asks: false, questions: 0)
        let (controller, voice) = await conversation(bench, asks: false, first: "tela cheia", isRequest: { $0 != words })
        await Self.until { !controller.hasRequestRunningForTesting }
        if asks { await bench.router.ask(on: "vai para o topo") } else { await bench.router.work(on: "vai para o topo") }
        bench.controller.open(voiceSkippedInOnboarding: true)
        bench.model.draft = "vai para o topo"
        bench.model.submit()
        await Self.until { asks ? bench.overlay.isAsking : await bench.executor.ownSteps == 1 }
        voice.hear(words, final: true)
        await Self.until { asks ? !bench.overlay.isAsking : await bench.router.cutShort == ["vai para o topo"] }
        voice.hear("rola para baixo", final: true)
        let arrived = await arrivals(bench, controller, until: "rola para baixo")
        #expect(arrived == ["vai para o topo", "rola para baixo"], "what reached the router: \(arrived)")
        #expect(await bench.executor.steps == 0)
        #expect(await bench.executor.ownSteps == (asks ? 0 : 1))
        controller.cancel()
        await bench.end()
    }

    /// The words came with the shortcut held, and no answer: the conversation runs them in the place of the question.
    @Test("a request said with the shortcut held over the question: a stop reaches it, and the next one waits for it",
          arguments: [true, false], [true, false])
    func theRequestOfTheShortcut(typedFirst: Bool, stops: Bool) async {
        let bench = await Bench(.possibleDataLoss, asks: typedFirst)
        await bench.router.work(on: "vai para o topo")
        let (controller, voice) = typedFirst ? await conversation(bench, first: nil) : await conversation(bench)
        #expect(bench.overlay.isAsking)
        let now = Date()
        #expect(controller.takeOver(with: Transcript(id: UUID(), text: "vai para o topo", isFinal: true, locale: "pt-BR", startedAt: now,
                                                     updatedAt: now, providerID: "test", origin: .shortcut)))
        await Self.until { await bench.executor.ownSteps == 1 }
        if stops {
            voice.hear("pare", final: true)
            await Self.until { await bench.router.cutShort == ["vai para o topo"] }
        }
        voice.hear("rola para baixo", final: true)
        voice.hear("tela cheia", final: true)
        if !stops {
            await Self.until { controller.waitingRequestsForTesting == 2 }
            #expect(await bench.router.cutShort.isEmpty)
            await bench.router.letGo("vai para o topo")
        }
        let arrived = await arrivals(bench, controller, until: "tela cheia")
        #expect(arrived == ["vai para o topo", "rola para baixo", "tela cheia"], "what reached the router: \(arrived)")
        #expect(await bench.executor.ownSteps == (stops ? 1 : 2), "stopped, or done to the end")
        controller.cancel()
        await bench.end()
    }

    /// "…" is where the person paused with the sentence still going on.
    @Test("a stop and then another request: the second one runs, once", arguments: [
        ["pare, rola para baixo"], ["pare…", "pare, rola para baixo"], ["pare", "rola para baixo"], ["pare…", "pare", "rola para baixo"],
    ], [true, false])
    func aStopAndAnother(said: [String], overTheQuestion: Bool) async {
        let bench = await Bench(.possibleDataLoss, asks: false)
        await bench.router.work(on: "vai para o topo")
        let (controller, voice) = await conversation(bench)
        if !overTheQuestion {
            voice.hear("vai para o topo", final: true)
            await Self.until { await bench.executor.ownSteps == 1 }
        }
        for words in said {
            if words.hasSuffix("…") { voice.hear(String(words.dropLast()), pause: true) } else { voice.hear(words, final: true) }
        }
        voice.hear("tela cheia", final: true)
        let arrived = await arrivals(bench, controller, until: "tela cheia")
        #expect(arrived == (overTheQuestion ? [] : ["vai para o topo"]) + ["rola para baixo", "tela cheia"], "what reached the router: \(arrived)")
        #expect(await bench.executor.ownSteps == (overTheQuestion ? 0 : 1))
        #expect(await bench.executor.steps == 0)
        controller.cancel()
        await bench.session.stop()
    }

    enum Moment: CaseIterable { case overTheQuestion, running, afterAPause }

    /// Who writes down what was heard seldom puts the comma.
    @Test("a stop with talk after it stops, and the talk is no request", arguments: [
        "Pare, já entendi.", "pare já entendi", "para tá bom assim", "para de rolar", "para para para", "stop that's fine",
        "Cancela isso.", "cancela tudo", "cancela, por favor", "interrompe isso", "espera um pouco", "para o que você está fazendo", "cancel that", "hold on a second",
    ], Moment.allCases)
    func aStopAndTalk(words: String, moment: Moment) async {
        let bench = await Bench(.possibleDataLoss, asks: false)
        await bench.router.work(on: "vai para o topo")
        let (controller, voice) = await conversation(bench, isRequest: { $0 != words })
        if moment != .overTheQuestion {
            voice.hear("vai para o topo", final: true)
            await Self.until { await bench.executor.ownSteps == 1 }
        }
        if moment == .afterAPause { voice.hear(words, pause: true) }
        voice.hear(words, final: true)
        await Self.until { moment == .overTheQuestion ? !bench.overlay.isAsking : await bench.router.cutShort == ["vai para o topo"] }
        voice.hear("rola para baixo", final: true)
        let arrived = await arrivals(bench, controller, until: "rola para baixo")
        #expect(arrived == (moment == .overTheQuestion ? [] : ["vai para o topo"]) + ["rola para baixo"], "what reached the router: \(arrived)")
        #expect(await bench.executor.steps == 0)
        controller.cancel()
        await bench.session.stop()
    }

    /// "Cancela isso e abre o Notas" stops, and what was asked after it has its turn.
    @Test("a longer stop and then another request", arguments: ["cancela o pedido e rola para baixo", "cancela o que você está fazendo e rola para baixo", "cancela isso, rola para baixo", "espera um pouco, rola para baixo", "para o que você está fazendo, rola para baixo", "cancel that, rola para baixo"], [true, false])
    func aLongerStopAndAnother(words: String, overTheQuestion: Bool) async {
        let bench = await Bench(.possibleDataLoss, asks: false)
        await bench.router.work(on: "vai para o topo")
        let (controller, voice) = await conversation(bench)
        if !overTheQuestion {
            voice.hear("vai para o topo", final: true)
            await Self.until { await bench.executor.ownSteps == 1 }
        }
        voice.hear(words, final: true)
        voice.hear("tela cheia", final: true)
        let arrived = await arrivals(bench, controller, until: "tela cheia")
        let asked = arrived.map { $0.hasPrefix("e ") ? String($0.dropFirst(2)) : $0 }
        #expect(asked == (overTheQuestion ? [] : ["vai para o topo"]) + ["rola para baixo", "tela cheia"], "what reached the router: \(arrived)")
        #expect(await bench.router.cutShort == (overTheQuestion ? [] : ["vai para o topo"]))
        controller.cancel()
        await bench.session.stop()
    }

    @Test("words that only begin like a stop wait for their turn, and what runs goes on", arguments: [
        "cancela a reunião de amanhã", "cancela o alarme", "cancel the alarm", "pausa", "para trás", "espera que eu vou te mostrar",
        "cancela o pedido 12", "cancela a minha assinatura", "pode cancelar o pedido 12", "cancel my order", "cancel the 3 pm meeting",
        "para baixo", "para o topo", "para a próxima aba", "para, o vídeo", "para de seguir a Ana Luz", "pare o cronômetro", "pare, o cronômetro",
        "para mim abre o Safari", "stop the timer", "stop sharing",
    ])
    func whatIsNoStop(words: String) async {
        let bench = await Bench(.possibleDataLoss, asks: false)
        await bench.router.work(on: "vai para o topo")
        let (controller, voice) = await conversation(bench)
        voice.hear("vai para o topo", final: true)
        await Self.until { await bench.executor.ownSteps == 1 }
        voice.hear(words, final: true)
        voice.hear("rola para baixo", final: true)
        await Self.until { controller.waitingRequestsForTesting == 2 }
        await bench.router.letGo("vai para o topo")
        await Self.until { await bench.executor.ownSteps == 2 }
        #expect(await bench.router.cutShort.isEmpty)
        controller.cancel()
        await bench.session.stop()
    }

    /// The rule of any stop: a command of a pause that did not start is dropped, and a whole request said before still has its turn.
    @Test("what waited since before the question follows the same rule when a stop reaches the one that took its place")
    func whatWaitedBefore() async {
        let bench = await Bench(.possibleDataLoss, asks: false)
        await bench.router.hold("fecha o documento")
        await bench.router.work(on: "vai para o topo")
        let (controller, voice) = await conversation(bench, asks: false, first: "fecha o documento")
        voice.hear("tela cheia", pause: true)
        await Self.until { controller.waitingClausesForTesting == 1 }
        voice.hear("tela cheia", final: true)
        voice.hear("rola para baixo", final: true)
        await Self.until { controller.waitingRequestsForTesting == 3 }
        await bench.router.letGo("fecha o documento")
        await Self.until { bench.overlay.isAsking }
        voice.hear("vai para o topo", final: true)
        await Self.until { await bench.executor.ownSteps == 1 }
        voice.hear("pare", final: true)
        let arrived = await arrivals(bench, controller, until: "rola para baixo")
        #expect(arrived == ["vai para o topo", "rola para baixo"], "what reached the router: \(arrived)")
        #expect(await bench.executor.ownSteps == 1)
        controller.cancel()
        await bench.session.stop()
    }

    @Test("a conversation listens again after an answer with the shortcut")
    func theConversationListensAgain() async {
        let bench = await Bench(asks: false)
        let (controller, voice) = await conversation(bench)
        controller.answerBegan()
        // As the session does with the microphone both share.
        await voice.stopListening()
        #expect(await voice.starts == 1, "while the answer has the microphone, the conversation does not take it")
        controller.answerEnded()
        // At least once more: the end of the request may open it too, when it comes this late.
        await Self.until { await voice.starts >= 2 }
        #expect(await voice.isListeningNow)
        controller.cancel()
        await bench.session.stop()
    }

    // MARK: The keys

    @Test func theKeysOverAQuestion() {
        let start = ContinuousClock.now
        func at(_ milliseconds: Int) -> ContinuousClock.Instant { start.advanced(by: .milliseconds(milliseconds)) }
        var hold = ShortcutHold()
        #expect(hold.press(at: at(0), canHold: false, canAnswer: true) == .answer)
        #expect(hold.press(at: at(10), canHold: false, canAnswer: true) == .none, "a repeated press")
        #expect(hold.release(at: at(300)) == .passThrough, "a tap closes, as before")
        #expect(hold.press(at: at(400), canHold: false, canAnswer: true) == .answer)
        hold.closed()
        #expect(hold.release(at: at(701)) == .endAnswer, "whatever happens to the pill")
        #expect(hold.press(at: at(800), canHold: false, canAnswer: true) == .answer)
        #expect(hold.cancel() == .dropAnswer)
        #expect(hold.release(at: at(1_500)) == .none)
        #expect(hold.press(at: at(1_600), canHold: false) == .none)
        #expect(hold.release(at: at(3_000)) == .passThrough, "with no question, a busy press is what it was")
        // The answer before it still becomes text: a tap must not close the request.
        #expect(hold.press(at: at(4_000), canHold: false, canAnswer: true, answerWaits: true) == .answer)
        #expect(hold.release(at: at(4_100)) == .dropAnswer)
        #expect(hold.press(at: at(5_000), canHold: false, canAnswer: true, answerWaits: true) == .answer)
        #expect(hold.release(at: at(6_000)) == .endAnswer)
    }

    @Test(arguments: [("Fn+Control", "Fn+Control"), ("Option+Space", "Option+\(ShortcutRules.space)"), ("Ctrl+Cmd+k", "⌃⌘K"), ("Control+Option+Space", "⌃⌥\(ShortcutRules.space)")])
    func theShortcutInASentence(stored: String, written: String) {
        #expect(ShortcutRules.written(stored) == written)
    }
}

private extension ActionJournal {
    /// Whoever writes here waits until `end`.
    func keepBusy(from beginning: AsyncStream<Void>.Continuation, until end: DispatchSemaphore) {
        beginning.yield()
        end.wait()
    }
}
