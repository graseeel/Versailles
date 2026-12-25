import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime
@testable import VersaillesMac

/// The real listening for the name, the real place of the words in doubt, and the real panel and session that ask the model about
/// them, with the application's few lines around them. The model answers when the test says so.
@Suite("Words in doubt beside whoever calls", .serialized, .timeLimit(.minutes(2))) @MainActor
struct WordsInDoubtBesideACallTests {
    private actor Model: TurnRouter {
        private(set) var asked: [String] = []
        private var answers: [AsyncThrowingStream<PlannedStep, Error>.Continuation] = []

        func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
            let (steps, answer) = AsyncThrowingStream.makeStream(of: PlannedStep.self)
            asked.append(transcript.text)
            answers.append(answer)
            return .planner(stream: steps)
        }
        func says(_ step: PlannedStep) { answers.last?.yield(step) }
        func ends(with step: PlannedStep) {
            says(step)
            answers.last?.finish()
        }
    }

    private struct Gate: StepGate {
        func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision { .allow }
    }

    private nonisolated static let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 7)

    /// What two sessions look at.
    private actor Screen: Observer {
        private(set) var isObserved = false
        func beginActiveObservation() async { isObserved = true }
        func endActiveObservation() async { isObserved = false }
        func currentObservation() async throws -> ObservationUpdate {
            ObservationUpdate(snapshot: AccessibilitySnapshot(app: finder, elements: [], capturedAt: Date()))
        }
        func reobserve(after action: Action) async throws -> ObservationUpdate { try await currentObservation() }
    }

    @MainActor private final class App {
        let clock = SteppedClock(), audio = ScriptedWakeAudio(), recognizer = ScriptedWakeRecognizer(), presence = ScriptedPresence()
        let model = Model(), screen = Screen(), pill = FakeOverlay(), keyboard = FakeInputDriver()
        /// What the calls that opened asked for, the words in doubt that became a request, how many others were refused meanwhile,
        /// and until when each open window went.
        var calls: [String?] = [], taken: [String] = [], refused = 0, windows: [ContinuousClock.Instant?] = []
        /// A name was written, of a sentence that still goes on.
        private(set) var hearsACall = false
        private var isBusy = false, session: SessionCoordinator?, invocation: InvocationPanelController?
        let inDoubt = WordsInDoubt()
        private(set) lazy var wake: WakeController = {
            let controller = WakeController(status: WakeStatusModel(), environment: .init(
                makeAudio: { [audio] in audio }, makeRecognizer: { [recognizer] in recognizer }, unavailability: { _ in nil },
                requestMicrophoneOpened: { [weak self] in
                    while await self?.isBusy == false, (try? await Task.sleep(for: .milliseconds(1))) != nil {}
                }, assistantIsSpeaking: { false }, soundPlaying: { false }, clock: clock,
                // Joined, as in the app: the microphone that hears the name closes only once the one of a request is open.
                tail: MicrophoneTail(now: { 5_000_000_000 })), presence: presence.presence)
            controller.open = { [weak self] in self?.opens(for: $0) == true }
            controller.isForTheAssistant = { _, _ in false }
            controller.mayGoOn = { _ in true }
            controller.callHeard = { [weak self] _ in self?.hearsACall = true }
            controller.windowChanged = { [weak self] in self?.windows.append($0) }
            controller.personLeft = { [weak self] in self?.inDoubt.leave() }
            controller.takenBack = { [weak self] in self?.inDoubt.takeBack() == true }
            return controller
        }()

        /// With the window open: something was asked for and done.
        func turnOn() async {
            wake.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 60, preferredLanguages: ["pt-BR"]))
            await wake.settleForTesting()
            wake.requestStarted(opensMicrophone: false)
            wake.requestEnded(madeRequest: true)
            await until { windows.count == 1 && windows.last != .some(nil) }
        }
        func turnOff() async {
            inDoubt.leave()
            await inDoubt.gone()
            wake.shutdown()
            await settle()
        }
        /// The listening did all it was told, and time passes for what waits for some.
        func settle() async {
            let isSettled = Locked(false)
            Task { [wake] in
                await wake.settleForTesting()
                isSettled.update { $0 = true }
            }
            await until { isSettled.value }
        }
        /// Time passes until it is so, twenty seconds at most; after them only the work of others is waited for. What clearly will not
        /// happen fails here, and the other tests still run.
        func until(passing step: Duration = .milliseconds(20), _ condition: () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
            let limit = ContinuousClock.now + TestEnvironment.signalWaitLimit
            var steps = 0
            while steps < 1_000 || ContinuousClock.now < limit {
                if step > .zero, steps < 1_000 { clock.advance(by: step) }
                steps += 1
                if await condition() { return }
                try? await Task.sleep(for: .milliseconds(1))
            }
            Issue.record("it never came to be so", sourceLocation: sourceLocation)
        }

        /// Somebody in the room begins to say something, after a silence.
        func speaks() async -> ScriptedWakeRecognizer.Session? {
            await until {
                audio.say(level: 0.001)
                switch await wake.listenerForTesting?.state {
                case .dormant?, .followUp?: return audio.isOpen
                default: return false
                }
            }
            let before = recognizer.sessions.value.count
            await until {
                audio.say(level: 0.3)
                return recognizer.sessions.value.count > before
            }
            return recognizer.sessions.value.count > before ? recognizer.sessions.value[before] : nil
        }
        func hear(_ words: String) async { await speaks()?.hear(words) }

        /// Up to the model, which has not told yet.
        func hearInDoubt(_ words: String) async {
            await hear(words)
            await until { await model.asked.last == words }
        }

        /// Nothing of the words in doubt was seen, and nothing was done for them.
        var leftNoSign: Bool {
            taken.isEmpty && keyboard.recordedPrimitives().isEmpty && pill.recordedStates().isEmpty && pill.hideCount() == 0
        }

        /// The shortcut, or a call by name.
        func begins(_ request: String? = nil, byShortcut: Bool = false) {
            inDoubt.leave()
            calls.append(request)
            isBusy = true
            wake.requestStarted(opensMicrophone: byShortcut)
        }
        func ends(madeRequest: Bool = true) {
            isBusy = false
            wake.requestEnded(madeRequest: madeRequest)
        }

        private func opens(for call: WakeActivation) -> Bool {
            if call.goesOn == .perhaps { return judge(call) }
            guard !isBusy else { return false }
            begins(call.request)
            return true
        }

        private func judge(_ call: WakeActivation) -> Bool {
            guard !isBusy, let request = call.request, let ticket = inDoubt.begin() else {
                refused += 1
                return false
            }
            Task { [self] in
                await inDoubt.gone()
                let catalog = InstalledAppsCatalog(initialApps: [])
                let current = SessionCoordinator(
                    dependencies: .init(
                        router: model, gate: Gate(),
                        executor: ActionExecutor(input: keyboard, applications: FakeApplicationController(), accessibility: FakeAccessibilityReader(frontmost: finder),
                                                 applicationResolver: catalog),
                        observer: screen, voice: VoicePipeline(dependencies: .init(audioInput: FakeAudioInput(chunks: []), speechToText: FakeSpeechToText())),
                        overlay: pill, journal: ActionJournal(), eventBus: EventBus(),
                        mayTakeWordsInDoubt: { [weak self] in await self?.mayTake(ticket) == true }),
                    applicationResolver: catalog)
                let panel = InvocationPanelController(
                    model: InvocationPanelModel(), voice: HeardVoice(request: request, origin: call.origin, locale: "pt-BR",
                                                                     soundWhileSaid: call.soundWhileSaid, goesOn: call.goesOn),
                    coordinator: InvocationCoordinatorAdapter(session: current), idleTimeout: UnexercisedClocks.idleTimeout,
                    watchdogSleep: UnexercisedClocks.watchdogSleep, present: {},
                    dismiss: { [weak self] in
                        guard let self else { return }
                        guard session === current else { return inDoubt.end(ticket) }
                        Task { await self.finish(current) }
                    }, announce: { _ in }, frontmostApplication: { "com.apple.finder" })
                await panel.prepareVoice()
                let isWanted = inDoubt.judge(ticket, taken: { [weak self] in
                    guard let self else { return }
                    taken.append(request)
                    (session, invocation, isBusy) = (current, panel, true)
                    wake.wordsInDoubtTaken()
                }, stop: { await current.stop(quietly: true) })
                if isWanted { panel.open(mode: .voiceOnly) }
            }
            return true
        }

        private func mayTake(_ ticket: WordsInDoubt.Ticket) async -> Bool {
            await inDoubt.take(ticket) { [weak self] in await self?.wake.nobodyCalls() == true }
        }

        private func finish(_ current: SessionCoordinator) async {
            await current.stop()
            (session, invocation) = (nil, nil)
            ends()
        }
    }

    private static let close = PlannedStep.action(ActionStep(
        id: UUID(), action: .press(try! KeyCombo(key: "w", modifiers: [.command])), risk: .low, origin: .planner))
    private nonisolated static let doubt = "que barulho foi esse"

    private let app = App()

    // MARK: Who calls meanwhile

    @Test("the name is attended to at once and whole, and the doubt is left with no sign", arguments: [
        (doubt, "Versailles, abre o Safari.", "abre o Safari"), ("what was that noise", "Versailles, open Safari.", "open Safari"),
    ])
    func theName(_ said: String, _ call: String, _ request: String) async {
        await app.turnOn()
        await app.hearInDoubt(said)
        #expect(app.leftNoSign && !app.wake.requestRunning)
        await app.hear(call)
        await app.until { !app.calls.isEmpty }
        #expect(app.calls.count == 1 && app.calls[0]?.hasPrefix(request) == true)
        await app.inDoubt.gone()
        #expect(await !app.screen.isObserved, "whoever called looks at it next")
        // The model tells at last, and there is nobody to tell.
        await app.model.ends(with: Self.close)
        await app.settle()
        #expect(app.leftNoSign && !app.inDoubt.areJudged)
        #expect(app.wake.requestRunning && !app.audio.isOpen, "the end of the doubt is not the end of the call")
        app.ends()
        await app.until { app.windows.last != .some(nil) && !app.wake.requestRunning }
        await app.turnOff()
    }

    @Test("so is the shortcut")
    func theShortcut() async {
        await app.turnOn()
        await app.hearInDoubt(Self.doubt)
        app.begins(byShortcut: true)
        await app.inDoubt.gone()
        #expect(await !app.screen.isObserved)
        await app.model.ends(with: Self.close)
        await app.settle()
        #expect(app.leftNoSign && app.wake.requestRunning)
        app.ends(madeRequest: false)
        await app.turnOff()
    }

    /// The model says yes with the name half said: both cannot be attended to, and only one of them called.
    @Test("a call being said as the model takes them goes first")
    func aCallBeingSaid() async throws {
        await app.turnOn()
        await app.hearInDoubt(Self.doubt)
        let call = try #require(await app.speaks())
        await app.model.says(Self.close)
        for _ in 0..<200 { await Task.yield() }
        #expect(app.leftNoSign)
        call.hear("Versailles, abre o Safari.")
        await app.until { !app.calls.isEmpty }
        await app.inDoubt.gone()
        #expect(app.calls.count == 1 && app.leftNoSign)
        app.ends()
        await app.turnOff()
    }

    /// Its sentence takes longer than a voice that says no name is waited for.
    @Test("so does one with the name said and the rest still coming")
    func aLongCall() async throws {
        await app.turnOn()
        await app.hearInDoubt(Self.doubt)
        let call = try #require(await app.speaks())
        call.hear("Versailles, abre", isFinal: false)
        await app.until(passing: .zero) { app.hearsACall }
        await app.model.says(Self.close)
        await app.until { !app.inDoubt.areJudged }
        #expect(app.leftNoSign)
        call.hear("Versailles, abre o Safari.")
        await app.until { !app.calls.isEmpty }
        #expect(app.calls.count == 1 && app.leftNoSign)
        app.ends()
        await app.turnOff()
    }

    /// The recognizer writes about once a second: a voice with nothing written by the end of the wait may be saying the name.
    @Test("a voice with no words yet goes first, and what it says is not cut")
    func aVoiceWithNoWordsYet() async throws {
        await app.turnOn()
        await app.hearInDoubt(Self.doubt)
        let call = try #require(await app.speaks())
        await app.model.says(Self.close)
        await app.until {
            app.audio.say(level: 0.3)
            return !app.inDoubt.areJudged
        }
        #expect(app.leftNoSign)
        call.hear("Versailles, abre o Safari.")
        await app.until { !app.calls.isEmpty }
        #expect(app.calls.count == 1 && app.leftNoSign)
        app.ends()
        await app.turnOff()
    }

    /// It never pauses: the listening alone would follow it for fifteen seconds.
    @Test("a voice that goes on and calls nobody holds them for a second at most")
    func aVoiceThatCallsNobody() async throws {
        await app.turnOn()
        await app.hearInDoubt(Self.doubt)
        let voice = try #require(await app.speaks()), start = app.clock.now
        await app.model.says(Self.close)
        var said = "foi lá na cozinha"
        await app.until {
            said += " e"
            app.audio.say(level: 0.3)
            voice.hear(said, isFinal: false)
            return !app.taken.isEmpty
        }
        #expect(app.taken == [Self.doubt] && app.clock.now - start < .seconds(5))
        await app.model.ends(with: .control(.done))
        await app.until { !app.wake.requestRunning }
        await app.turnOff()
    }

    @Test("more words with no name are for nobody until the model tells of the first")
    func moreWords() async {
        await app.turnOn()
        await app.hearInDoubt(Self.doubt)
        await app.hear("foi lá na cozinha")
        await app.until { app.refused == 1 }
        #expect(await app.model.asked == [Self.doubt])
        #expect(app.inDoubt.areJudged && app.leftNoSign)
        await app.turnOff()
    }

    /// Nothing shows that they are being judged, so whoever said them takes them back as one does to a person.
    @Test("taken back before the model tells, they are left", arguments: ["deixa pra lá", "esquece", "mudei de ideia", "não", "never mind", "forget it"])
    func takenBack(_ said: String) async {
        await app.turnOn()
        await app.hearInDoubt("essa também")
        await app.hear(said)
        await app.until { app.refused == 1 || !app.inDoubt.areJudged }
        await app.model.ends(with: Self.close)
        await app.until { !app.inDoubt.areJudged }
        await app.settle()
        #expect(app.leftNoSign)
        await app.turnOff()
    }

    @Test("so are they with that still being said as the model takes them")
    func beingTakenBack() async throws {
        await app.turnOn()
        await app.hearInDoubt("essa também")
        let voice = try #require(await app.speaks())
        await app.model.says(Self.close)
        await app.until {
            app.audio.say(level: 0.3)
            voice.hear("deixa pra lá", isFinal: false)
            return !app.inDoubt.areJudged
        }
        #expect(app.leftNoSign)
        await app.turnOff()
    }

    @Test("with nothing being judged, that is said to nobody or to the model, as any other words")
    func nothingToTakeBack() async {
        await app.turnOn()
        await app.hearInDoubt("deixa pra lá")
        #expect(app.inDoubt.areJudged && app.leftNoSign)
        await app.turnOff()
    }

    @Test("with nobody at the Mac any more they are left")
    func thePersonLeaves() async {
        await app.turnOn()
        await app.hearInDoubt(Self.doubt)
        app.wake.personLeft()
        await app.inDoubt.gone()
        await app.model.ends(with: Self.close)
        await app.settle()
        #expect(app.leftNoSign && !app.inDoubt.areJudged)
        await app.turnOff()
    }

    // MARK: What the model tells

    @Test("turned down, the window goes on as if nothing had been said, and the name still calls")
    func turnedDown() async {
        await app.turnOn()
        let window = app.windows, microphone = app.audio.log.value
        await app.hearInDoubt(Self.doubt)
        await app.model.ends(with: .control(.notForIt))
        await app.until { !app.inDoubt.areJudged }
        await app.inDoubt.gone()
        #expect(app.leftNoSign)
        #expect(await !app.screen.isObserved)
        #expect(app.audio.log.value == microphone + ["yield", "open"], "the microphone that hears the name went on, and never closed")
        #expect(app.windows.allSatisfy { $0 == nil || $0 == window.last }, "and the window ends when it would")
        await app.hear("Versailles, abre o Safari.")
        await app.until { !app.calls.isEmpty }
        #expect(app.calls.count == 1)
        app.ends()
        await app.turnOff()
    }

    @Test("taken, they are a request like any other from there on", arguments: [doubt, "close that window too"])
    func taken(_ words: String) async {
        await app.turnOn()
        await app.hearInDoubt(words)
        let start = app.clock.now
        await app.model.says(Self.close)
        // In silence nobody is waited for: no time passes.
        await app.until(passing: .zero) { !app.keyboard.recordedPrimitives().isEmpty }
        #expect(app.clock.now == start && app.taken == [words] && app.keyboard.recordedPrimitives().count == 1)
        let shown = app.pill.recordedStates().first
        #expect(shown?.state == .thinking && shown?.detail == words)
        await app.settle()
        #expect(app.wake.requestRunning && !app.audio.isOpen, "only \"pare\" is listened for now")
        await app.model.ends(with: .control(.done))
        await app.until { !app.wake.requestRunning }
        await app.until { app.audio.isOpen && app.windows.last != .some(nil) }
        #expect(app.windows.last != app.windows.first, "what was done opens a window of its own")
        await app.turnOff()
    }
}
