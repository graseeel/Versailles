import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

@Suite("Wake: the session connection on Windows", .serialized, .timeLimit(.minutes(2)))
struct WindowsSessionWakeTests {
    @Test @MainActor func aCallWithARequestReachesTheSessionAndTheListeningComesBack() async throws {
        let router = RecordingRouter()
        let assembly = WindowsSessionAssembly(
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            microphone: AgentTestAudioInput(recording: AgentTestWAV(samples: [Int16](repeating: 0, count: 1_600))), voicesFolder: folderWithNoVoices(),
            presence: { SessionPresence(observe: { _ in {} }, read: { .init(locked: false, onScreen: true) }) })
        defer { assembly.stopWake() }
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.router = router
        // A busy computer takes longer to read the real screen than these tests wait.
        hooks.observer = NotepadInFront()
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "Versailles, abre a Calculadora" }, reserve: nil)
        assembly.use(hooks)
        assembly.applyWakeNow(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        await assembly.start()

        let opened = await assembly.openWakeCall(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abre a Calculadora"))
        #expect(opened)
        let heard = try #require(router.heard)
        #expect(heard.text == "abre a Calculadora")
        #expect(heard.origin == .wakePhrase)
        // The end of the request is told to the listening a moment after it.
        await waitWhile { await !assembly.wakeIsAtRest() }
        #expect(await assembly.wakeIsAtRest())
        await assembly.stop()
    }

    @Test @MainActor func theRoomCallsTheSessionThroughTheRealController() async throws {
        let router = RecordingRouter()
        let tone = (0..<16_000).map { Int16(8_000 * sin(Double($0) * 2 * .pi * 440 / 16_000)) }
        // The recording's time is the test's, not the wall clock's: a machine busy with the whole suite
        // stretches real-time pacing (and every sleep in it) past any limit, though the recording is two seconds.
        let clock = JumpingClock(until: .zero)
        let recording = AgentTestAudioInput(room: AgentTestRoom(
            recording: AgentTestWAV(samples: [Int16](repeating: 0, count: 1_600) + tone + [Int16](repeating: 0, count: 16_000)),
            clock: clock,
            // The blocks carry the recording's own time, as a microphone's would: the end of the utterance
            // is told by their stamps, so a busy machine cannot stretch the silence between them.
            hostTime: {
                let parts = clock.now.components
                return UInt64(parts.seconds) * 1_000_000_000 + UInt64(parts.attoseconds / 1_000_000_000)
            }))
        let assembly = WindowsSessionAssembly(
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            microphone: recording, voicesFolder: folderWithNoVoices(),
            presence: { SessionPresence(observe: { _ in {} }, read: { .init(locked: false, onScreen: true) }) })
        defer { assembly.stopWake() }
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.router = router
        // A busy computer takes longer to read the real screen than these tests wait.
        hooks.observer = NotepadInFront()
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "Versailles, abre a Calculadora" }, reserve: nil)
        // The room is quiet in this recording; what this computer plays during the whole suite is not the test's to hear.
        hooks.measured = .silence
        // The limits of the listening count by the recording too: on a busy machine it plays slower than the wall clock.
        hooks.wakeClock = RoomWakeClock(clock)
        assembly.use(hooks)
        assembly.applyWakeNow(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        await assembly.start()
        // Stepped in real time, as a microphone delivers: the pipeline ends the utterance by the blocks'
        // own timestamps, so a burst (or stopping early) never lets the trailing silence accumulate.
        func isIdle() async -> Bool { await MainActor.run { assembly.wakeStateForTest().idle } }
        await waitWhile { await isIdle() }
        #expect(!assembly.wakeStateForTest().idle)
        #expect(assembly.wakeStateForTest().observing)
        let driving = Task {
            for step in 1...600 where !Task.isCancelled && router.heard == nil {
                clock.goOn(until: .milliseconds(100 * step))
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        defer { driving.cancel() }

        await waitWhile { router.heard == nil }
        #expect(router.heard?.text == "abre a Calculadora")
        #expect(router.heard?.origin == .wakePhrase)
        await assembly.stop()
    }

    @Test("with the name off, the sentence after a request needs no shortcut, and then nothing listens")
    @MainActor func theWindowAfterASpokenRequest() async throws {
        // Somebody who talks now and then: whenever the window opens, there is a sentence still to be heard in it.
        let clock = JumpingClock(until: .zero), room = AgentTestWAV(samples: (0..<60_000 * 16).map { index in
            (200..<900).contains(index / 16 % 4_000) ? Int16(8_000 * sin(Double(index) * 2 * .pi * 440 / 16_000)) : 0
        })
        let recording = AgentTestAudioInput(room: AgentTestRoom(recording: room, clock: clock, hostTime: WindowsAudioInput.hostTimeNanos))
        let assembly = makeAssembly(recording)
        defer { clock.letGo(); assembly.stopWake() }
        let isPortuguese = WindowsSessionAssembly.speechLocale().hasPrefix("pt")
        let left = Locked(isPortuguese ? ["quanto é 2 mais 2", "quanto é 3 mais 3"] : ["what is 2 plus 2", "what is 3 plus 3"])
        let answered = Locked(0)
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in left.update { $0.isEmpty ? "" : $0.removeFirst() } }, reserve: nil)
        hooks.timing = { event in if event.stage == .turnFinished, event.detail == "answered" { answered.update { $0 += 1 } } }
        (hooks.observer, hooks.executor, hooks.silent) = (NotepadInFront(), HandsThatOnlyCount(), true)
        hooks.playback = SoundPlaying(false)
        hooks.wakeClock = RoomWakeClock(clock)
        assembly.use(hooks)
        assembly.applyWakeNow(WakeSettings(isEnabled: false, followUpEnabled: true))
        await assembly.start()
        #expect(assembly.wakeStateForTest().idle)
        // The room is quiet until the session listens: a microphone opened ahead of it does not wait for ever, and a busy computer is slow.
        #expect(await assembly.listenForTheBar())
        clock.goOn(until: .milliseconds(2_400))
        await waitWhile { answered.value == 0 }
        let openings = recording.openedSpans.count
        let talking = Task {
            for step in 1...570 where !Task.isCancelled {
                clock.goOn(until: .milliseconds(2_400 + 100 * step))
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        defer { talking.cancel() }
        await waitWhile { answered.value == 1 }
        #expect(answered.value == 2 && left.value.isEmpty && recording.openedSpans.count == openings, "the microphone of the request did not open again")
        assembly.applyWakeNow(WakeSettings(isEnabled: false, followUpEnabled: false))
        await waitWhile { !assembly.wakeStateForTest().idle }
        #expect(assembly.wakeStateForTest().idle)
        await assembly.stopAndClose()
        await recording.stop()
    }

    @Test("a press with nothing said, and a request that ran, both bring the listening for the name back", arguments: [true, false])
    @MainActor func theListeningComesBack(nothingSaid: Bool) async throws {
        let assembly = makeAssembly(AgentTestAudioInput(recording: AgentTestWAV(samples: [Int16](repeating: 0, count: 1_600))))
        defer { assembly.stopWake() }
        var hooks = WindowsSessionAssembly.TestHooks()
        (hooks.router, hooks.observer) = (RecordingRouter(), NotepadInFront())
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "" }, reserve: nil)
        assembly.use(hooks)
        assembly.applyWakeNow(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        await assembly.start()
        if nothingSaid {
            #expect(await assembly.listenForTheBar())
            #expect(assembly.wakeStateForTest().busy, "one microphone at a time")
            await assembly.endListening()
        } else {
            await assembly.submitText("abre a Calculadora")
        }
        await waitWhile { assembly.wakeStateForTest().busy }
        #expect(!assembly.wakeStateForTest().busy)
        await assembly.stop()
    }

    @MainActor private func makeAssembly(_ microphone: AgentTestAudioInput, overlay: (any Overlay)? = nil) -> WindowsSessionAssembly {
        WindowsSessionAssembly(
            overlay: overlay,
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            microphone: microphone, voicesFolder: folderWithNoVoices(), presence: { SessionPresence(observe: { _ in {} }, read: { .init(locked: false, onScreen: true) }) })
    }

    @Test func aWakeRefusalLogKeepsTheReasonAndCountButNeverTheWords() {
        let secret = "frase particular que não pode vazar"
        let line = ShortcutTrace.transcriptLine(.wake, secret, reason: "notARequest")
        #expect(line == "transcript stage=wake by=notARequest chars=\(secret.count)")
        #expect(!line.contains(secret))
        #expect(!line.contains("text="))
        let other = ShortcutTrace.transcriptLine(.planner, secret, reason: nil)
        #expect(other.contains(secret), "other stages keep their existing diagnostic form")
    }

    @Test @MainActor func offByDefaultMakesNoControllerAndOpensNoMicrophone() async throws {
        let assembly = WindowsSessionAssembly(
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            microphone: AgentTestAudioInput(recording: AgentTestWAV(samples: [])), voicesFolder: folderWithNoVoices(),
            presence: { SessionPresence(observe: { _ in {} }, read: { .init(locked: false, onScreen: true) }) })
        assembly.refreshWake()
        assembly.wakeRequestIsTyped()
        assembly.wakeRequestMicrophoneNotNeeded()
        #expect(assembly.wakeListeningProblem() == nil)
        #expect(await assembly.wakeIsAtRest())
        #expect(!assembly.hasWakeController)
        #expect(assembly.wakeStateForTest().idle)
        assembly.stopWake()
    }

    @Test @MainActor func theListeningForTheNameHasItsOwnPresenceAndForgetsTheConversationOnLock() async throws {
        let scripted = ScriptedPresence()
        let assembly = WindowsSessionAssembly(
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            microphone: AgentTestAudioInput(recording: AgentTestWAV(samples: [])), voicesFolder: folderWithNoVoices(),
            presence: { scripted.presence })
        defer { assembly.stopWake() }
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "" }, reserve: nil)
        assembly.use(hooks)
        assembly.applyWakeNow(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        await waitWhile { assembly.wakeOnMainForTest.controller?.listenerForTesting == nil }
        let endedBefore = assembly.recentRequest.conversation.timesEnded

        scripted.facts = .init(locked: true, onScreen: false)
        scripted.send(.screenLocked)
        scripted.clock.advance(by: .seconds(2))
        await waitWhile {
            assembly.recentRequest.conversation.timesEnded == endedBefore
                || assembly.wakeOnMainForTest.controller?.listenerForTesting != nil
        }
        #expect(assembly.recentRequest.conversation.timesEnded > endedBefore)
        #expect(assembly.wakeOnMainForTest.controller?.listenerForTesting == nil)
    }

    @Test @MainActor func theWindowExpiryForgetsTheLineWhileAnEarlyCloseKeepsIt() async throws {
        let clock = SteppedClock()
        let assembly = makeAssembly(AgentTestAudioInput(recording: AgentTestWAV(samples: [Int16](repeating: 0, count: 1_600))))
        defer { assembly.stopWake() }
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "" }, reserve: nil)
        hooks.wakeClock = clock
        assembly.use(hooks)
        assembly.applyWakeNow(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 60,
                                           preferredLanguages: ["pt-BR"]))
        await waitWhile { assembly.wakeOnMainForTest.controller?.listenerForTesting == nil }

        func openWindow() async {
            assembly.wakeOnMainForTest.requestStarted(opensMicrophone: false)
            await assembly.wakeOnMainForTest.controller?.settleForTesting()
            await assembly.wakeOnMainForTest.requestEnded(goesOn: true)
            await waitWhile { !assembly.wakeOnMainForTest.windowIsOpen }
        }

        assembly.recentRequest.note("scroll down", at: .now)
        await openWindow()
        assembly.endTheWindow()
        await waitWhile { assembly.wakeOnMainForTest.windowIsOpen }
        #expect(assembly.recentRequest.line() == "scroll down")

        await openWindow()
        await waitWhile { clock.pending() == 0 }
        clock.advance(by: .seconds(61))
        await waitWhile { assembly.wakeOnMainForTest.windowIsOpen }
        #expect(assembly.recentRequest.line() == nil)
    }

    @Test @MainActor func wordsInDoubtRejectedByModelStayQuietAndLeaveTheSessionAlone() async throws {
        let overlay = FakeOverlay()
        let router = PlannedRouter(steps: [.control(.notForIt)])
        let assembly = makeAssembly(AgentTestAudioInput(recording: AgentTestWAV(samples: [Int16](repeating: 0, count: 1_600))), overlay: overlay)
        defer { assembly.stopWake() }
        var hooks = WindowsSessionAssembly.TestHooks()
        (hooks.router, hooks.observer, hooks.silent) = (router, NotepadInFront(), true)
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "" }, reserve: nil)
        assembly.use(hooks)
        assembly.applyWakeNow(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 60,
                                           preferredLanguages: ["pt-BR"]))
        await assembly.start()
        let original = try #require(assembly.currentSession())
        let states = Locked<[AgentState]>([])
        let stream = await assembly.eventBus.subscribe()
        let watch = Task { for await event in stream { if case let .stateChanged(state) = event { states.update { $0.append(state) } } } }
        defer { watch.cancel() }

        var call = WakeActivation(source: .followUp, phrase: nil, request: "que barulho foi esse")
        call.goesOn = .perhaps
        let taken = await assembly.openWakeCall(call)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!taken)
        #expect(assembly.currentSession() === original)
        #expect(!assembly.wakeOnMainForTest.inDoubt.areJudged)
        #expect(await router.heard?.goesOn == .perhaps)
        #expect(overlay.recordedStates().allSatisfy { $0.state != .thinking })
        #expect(states.value.isEmpty)
        await assembly.stop()
    }

    @Test @MainActor func wordsInDoubtAcceptedByModelTakeOverTheSession() async throws {
        let router = PlannedRouter(steps: [.control(.answer(PlannerAnswer(text: "Foi o Brasil.")))])
        let assembly = makeAssembly(AgentTestAudioInput(recording: AgentTestWAV(samples: [Int16](repeating: 0, count: 1_600))))
        defer { assembly.stopWake() }
        var hooks = WindowsSessionAssembly.TestHooks()
        (hooks.router, hooks.observer, hooks.silent) = (router, NotepadInFront(), true)
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "" }, reserve: nil)
        assembly.use(hooks)
        assembly.applyWakeNow(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 60,
                                           preferredLanguages: ["pt-BR"]))
        await assembly.start()
        let original = try #require(assembly.currentSession())
        let states = Locked<[AgentState]>([])
        let stream = await assembly.eventBus.subscribe()
        let watch = Task { for await event in stream { if case let .stateChanged(state) = event { states.update { $0.append(state) } } } }
        defer { watch.cancel() }

        var call = WakeActivation(source: .followUp, phrase: nil, request: "e quem ganhou?")
        call.goesOn = .perhaps
        let taken = await assembly.openWakeCall(call)
        #expect(taken)
        let accepted = try #require(assembly.currentSession())
        #expect(accepted !== original)
        #expect(!assembly.wakeOnMainForTest.inDoubt.areJudged)
        await waitWhile { states.value.count < 2 }
        #expect(states.value == [.thinking, .idle])

        await assembly.submitText("segunda pergunta")
        #expect(assembly.currentSession() === accepted)
        await waitWhile { states.value.count < 4 }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(states.value == [.thinking, .idle, .thinking, .idle])
        await waitWhile { assembly.wakeStateForTest().busy }
        #expect(!assembly.wakeStateForTest().busy)
        await assembly.stop()
    }

    @Test @MainActor func judgedSessionReturnsItsOwnFastPathWithoutReplacingTheCurrentOne() async throws {
        let assembly = makeAssembly(AgentTestAudioInput(recording: AgentTestWAV(samples: [Int16](repeating: 0, count: 1_600))))
        defer { assembly.stopWake() }
        #expect(assembly.stateLock.withLock { assembly.fastPath } == nil)
        let built = await assembly.makeJudgedSession(events: EventBus()) { false }
        #expect(built.fastPath != nil)
        #expect(assembly.stateLock.withLock { assembly.fastPath } == nil)
        _ = assembly.installJudgedSession(built.coordinator, called: built.called, fastPath: built.fastPath)
        #expect(assembly.stateLock.withLock { assembly.fastPath } != nil)
        await assembly.stop()
    }

    @Test @MainActor func wordsInDoubtTakenBackWhileJudgingAreDropped() async throws {
        let router = PlannedRouter(steps: [.control(.answer(PlannerAnswer(text: "Foi o Brasil.")))], hold: true)
        let assembly = makeAssembly(AgentTestAudioInput(recording: AgentTestWAV(samples: [Int16](repeating: 0, count: 1_600))))
        defer { assembly.stopWake() }
        var hooks = WindowsSessionAssembly.TestHooks()
        (hooks.router, hooks.observer, hooks.silent) = (router, NotepadInFront(), true)
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "" }, reserve: nil)
        assembly.use(hooks)
        assembly.applyWakeNow(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 60,
                                           preferredLanguages: ["pt-BR"]))
        await assembly.start()
        let original = try #require(assembly.currentSession())
        let wake = assembly.wakeOnMainForTest
        let ticket = try #require(wake.inDoubt.begin())
        var call = WakeActivation(source: .followUp, phrase: nil, request: "e quem ganhou?")
        call.goesOn = .perhaps
        let judging = Task { @MainActor in
            await assembly.judgeWordsInDoubt(call, ticket: ticket, wake: wake)
        }
        await waitWhile { await router.heard == nil }
        #expect(wake.controller?.takenBack() == true)
        #expect(!wake.inDoubt.areJudged)
        await router.release()
        await judging.value
        #expect(assembly.currentSession() === original)
        await assembly.stop()
    }

    @Test @MainActor func mayGoOnRequiresAnEnabledGeneratorModel() async throws {
        let assembly = makeAssembly(AgentTestAudioInput(recording: AgentTestWAV(samples: [Int16](repeating: 0, count: 1_600))))
        defer { assembly.stopWake() }
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "" }, reserve: nil)
        hooks.configuration = ProvidersConfiguration(providers: [])
        assembly.use(hooks)
        assembly.applyWakeNow(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 60,
                                           preferredLanguages: ["pt-BR"]))
        await waitWhile { assembly.wakeOnMainForTest.controller == nil }
        assembly.recentRequest.conversation.note(.init(said: "qual a capital da França", outcome: .answered("Paris.")), at: .now)
        #expect(assembly.wakeOnMainForTest.controller?.mayGoOn("e da Espanha?") == false)

        hooks.configuration = ProvidersConfiguration(providers: [
            ConfiguredProvider(id: ProviderID(rawValue: "gen"), type: .openAICompatible,
                               capabilities: [.textGeneration, .streamingOutput], priority: 1, model: "gpt-4o-mini")
        ])
        assembly.use(hooks)
        #expect(assembly.wakeOnMainForTest.controller?.mayGoOn("e da Espanha?") == true)
    }

    @Test @MainActor func secondReaderStaysNilWithoutASecondModelAndMapsWordTimes() async throws {
        let assembly = makeAssembly(AgentTestAudioInput(recording: AgentTestWAV(samples: [Int16](repeating: 0, count: 1_600))))
        defer { assembly.stopWake() }
        #expect(assembly.makeSecondReader() == nil)

        struct TimedTranscriber: ParakeetTranscribing {
            func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
                ("Versailles, scroll down", nil)
            }
            func read(_ samples: [Float]) async throws -> ParakeetReading {
                ParakeetReading(text: "Versailles, scroll down", confidence: nil, wordMarks: [0, 160, 320])
            }
        }
        let provider = WindowsOnDeviceParakeetProvider(inference: TimedTranscriber())
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let reading = try #require(await provider.read([
            AudioChunk(format: format, data: Data(count: 640), hostTimeNanos: 1_000_000_000),
            AudioChunk(format: format, data: Data(count: 640), hostTimeNanos: 1_020_000_000),
        ]))
        #expect(reading.text == "Versailles, scroll down")
        #expect(reading.wordTimes == [980_000_000, 990_000_000, 1_000_000_000])
    }

    @Test @MainActor func targetHereIsWiredAndCalledVoiceChecksDoubtfulOrders() async throws {
        let assembly = makeAssembly(AgentTestAudioInput(recording: AgentTestWAV(samples: [Int16](repeating: 0, count: 1_600))))
        defer { assembly.stopWake() }
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "" }, reserve: nil)
        assembly.use(hooks)
        assembly.stateLock.withLock { assembly.fastPath = assembly.makeFastPath(over: assembly.namedApplications()) }
        assembly.applyWakeNow(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        await waitWhile { assembly.wakeOnMainForTest.controller == nil }
        let check = try #require(assembly.wakeOnMainForTest.controller?.isItsTargetHere)
        #expect(await check("deixa pra lá", .partly) == false)

        final class ScriptedRequestVoice: WindowsRequestVoice, @unchecked Sendable {
            let events: AsyncStream<VoiceEvent>
            private let continuation: AsyncStream<VoiceEvent>.Continuation
            let errors = AsyncStream<VersaillesError> { _ in }
            init() { (events, continuation) = AsyncStream.makeStream() }
            func send(_ event: VoiceEvent) { continuation.yield(event) }
            func finish() { continuation.finish() }
            func startListening(locale: String, format: AudioFormat) async throws {}
            func stopListening() async {}
            func speak(_ text: String, voice: String?, locale: String) async throws {}
            func stopSpeaking() async {}
            func setManualEndpointing(_ manual: Bool) async {}
            func finishUtterance() async {}
        }

        for expected in [true, false] {
            let base = ScriptedRequestVoice()
            let asked = Locked<[String]>([])
            let called = CalledVoiceIO(
                base,
                soundPlaying: { true },
                measure: { _ in .partly },
                isItsTargetHere: { words, measured in
                    asked.update { $0.append("\(words):\(measured?.rawValue ?? "nil")") }
                    return expected
                }
            )
            let stream = called.events
            await called.press(origin: .openMicrophone, isJudged: true) {
                try? await called.startListening(locale: "pt-BR", format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
            }
            let now = Date()
            base.send(.transcript(Transcript(id: UUID(), text: "fecha a aba do clube", isFinal: true,
                                             locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test")))
            base.finish()
            var received: Transcript?
            for await event in stream {
                if case let .transcript(transcript) = event { received = transcript }
            }
            #expect(asked.value == ["fecha a aba do clube:partly"])
            #expect(received?.isJudgedRequest == expected)
        }
    }

    @Test func secondsSinceLastKeyIgnoresMouseAndModifiersAndResetsWhenStopped() throws {
        let clock = SteppedClock()
        let hub = WindowsUserActivityHub(agentTag: 1, now: { clock.now })
        #expect(hub.secondsSinceLastKey == nil)

        hub.deliver(kind: 1, x: 10, y: 20, timestampMs: 1_000)
        hub.deliver(kind: 2, x: 10, y: 20, timestampMs: 1_000)
        hub.deliver(kind: 4, x: 0, y: 0, timestampMs: 1_000)
        #expect(hub.secondsSinceLastKey == nil)

        hub.deliver(kind: 3, x: 0, y: 0, timestampMs: 1_000)
        #expect(hub.secondsSinceLastKey == 0)

        clock.advance(by: .seconds(4))
        hub.deliver(kind: 1, x: 50, y: 60, timestampMs: 5_000)
        hub.deliver(kind: 2, x: 50, y: 60, timestampMs: 5_000)
        hub.deliver(kind: 4, x: 0, y: 0, timestampMs: 5_000)
        let afterMouseAndModifier = try #require(hub.secondsSinceLastKey)
        #expect(afterMouseAndModifier == 4)

        clock.advance(by: .seconds(1))
        hub.deliver(kind: 0, x: 0, y: 0, timestampMs: 6_000)
        #expect(hub.secondsSinceLastKey == 0)

        hub.stopHooks()
        #expect(hub.secondsSinceLastKey == nil)
        #expect(WindowsInputDriver().secondsSinceLastKey == nil)
    }

    @Test @MainActor func wakeWatchesKeysOnlyWithoutASessionAndClearsWhenTurnedOff() async throws {
        let assembly = makeAssembly(AgentTestAudioInput(recording: AgentTestWAV(samples: [])))
        defer { assembly.stopWake() }
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "" }, reserve: nil)
        assembly.use(hooks)
        #expect(assembly.currentSession() == nil)
        #expect(!assembly.input.hub.hookState.hasHook)
        #expect(assembly.input.secondsSinceLastKey == nil)

        assembly.applyWakeNow(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        #expect(assembly.input.hub.hookState.hasHook)
        #expect(!assembly.input.hub.hookState.includesMouse)
        assembly.input.hub.deliver(kind: 4, x: 0, y: 0, timestampMs: 0)
        #expect(assembly.input.secondsSinceLastKey == nil)
        assembly.input.hub.deliver(kind: 3, x: 0, y: 0, timestampMs: 0)
        #expect(assembly.input.secondsSinceLastKey != nil)

        // Subscribing to userActivity upgrades to keyboard+mouse without losing lastKeyAt; ending it downgrades back.
        let events = Locked<[UserInputEvent]>([])
        let activity = assembly.input.userActivity
        let watcher = Task { for await event in activity { events.update { $0.append(event) } } }
        await waitWhile { !assembly.input.hub.hookState.includesMouse }
        #expect(assembly.input.hub.hookState.hasHook)
        #expect(assembly.input.secondsSinceLastKey != nil)
        assembly.input.hub.deliver(kind: 4, x: 0, y: 0, timestampMs: 1_000)
        await waitWhile { events.value.isEmpty }
        #expect(events.value.first == .keyPressed)
        watcher.cancel()
        await waitWhile { assembly.input.hub.hookState.includesMouse }
        #expect(assembly.input.hub.hookState.hasHook)
        #expect(assembly.input.secondsSinceLastKey != nil)

        assembly.applyWakeNow(WakeSettings(isEnabled: false, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        #expect(!assembly.input.hub.hookState.hasHook)
        #expect(assembly.input.secondsSinceLastKey == nil)
    }

    @Test("saying stop listening in the follow-up window closes the window and microphone when wake name is off",
          arguments: ["pare de ouvir", "para de ouvir", "parar de ouvir", "pode parar de ouvir", "stop listening", "Pare de ouvir."])
    @MainActor func endConversationPhrasesCloseWindowAndMicrophoneWithNameOff(phrase: String) async throws {
        let clock = SteppedClock()
        let router = RecordingRouter()
        let assembly = makeAssembly(AgentTestAudioInput(recording: AgentTestWAV(samples: [Int16](repeating: 0, count: 1_600))))
        defer { assembly.stopWake() }
        var hooks = WindowsSessionAssembly.TestHooks()
        (hooks.router, hooks.observer, hooks.silent) = (router, NotepadInFront(), true)
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "" }, reserve: nil)
        hooks.wakeClock = clock
        assembly.use(hooks)
        assembly.stateLock.withLock { assembly.fastPath = assembly.makeFastPath(over: assembly.namedApplications()) }
        assembly.applyWakeNow(WakeSettings(isEnabled: false, followUpEnabled: true, followUpSeconds: 60, preferredLanguages: ["pt-BR"]))
        await assembly.start()

        let wake = assembly.wakeOnMainForTest
        wake.requestStarted(opensMicrophone: true)
        await wake.controller?.settleForTesting()
        await wake.requestEnded(goesOn: true)
        await waitWhile { !wake.windowIsOpen || !wake.isLent || wake.controller?.listenerForTesting == nil }
        assembly.recentRequest.note("scroll down", at: .now)

        #expect(wake.controller?.isForTheAssistant(phrase, false) == true)
        let opened = await assembly.openWakeCall(WakeActivation(source: .followUp, phrase: nil, request: phrase))
        #expect(opened)
        await waitWhile { wake.controller?.requestRunning == true }
        await wake.controller?.settleForTesting()
        #expect(!wake.windowIsOpen)
        #expect(!wake.isLent)
        #expect(wake.controller?.listenerForTesting == nil)
        #expect(wake.controller?.isIdle == true)
        #expect(router.heard == nil)
        #expect(assembly.recentRequest.line() == nil)

        clock.advance(by: .seconds(5))
        await wake.controller?.settleForTesting()
        #expect(!wake.windowIsOpen && wake.controller?.isIdle == true)
        clock.advance(by: .seconds(61))
        await wake.controller?.settleForTesting()
        #expect(!wake.windowIsOpen && wake.controller?.isIdle == true)
        await assembly.stop()
    }

    @Test("saying stop listening in the follow-up window closes the window and keeps wake-name listening on",
          arguments: ["pare de ouvir", "stop listening"])
    @MainActor func endConversationPhrasesCloseWindowAndKeepWakeNameListening(phrase: String) async throws {
        let clock = SteppedClock()
        let router = RecordingRouter()
        let assembly = makeAssembly(AgentTestAudioInput(recording: AgentTestWAV(samples: [Int16](repeating: 0, count: 1_600))))
        defer { assembly.stopWake() }
        var hooks = WindowsSessionAssembly.TestHooks()
        (hooks.router, hooks.observer, hooks.silent) = (router, NotepadInFront(), true)
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "" }, reserve: nil)
        hooks.wakeClock = clock
        assembly.use(hooks)
        assembly.stateLock.withLock { assembly.fastPath = assembly.makeFastPath(over: assembly.namedApplications()) }
        assembly.applyWakeNow(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 60,
                                           preferredLanguages: ["pt-BR"]))
        await assembly.start()

        let wake = assembly.wakeOnMainForTest
        await waitWhile { wake.controller?.listenerForTesting == nil }
        wake.requestStarted(opensMicrophone: false)
        await wake.controller?.settleForTesting()
        await wake.requestEnded(goesOn: true)
        await waitWhile { !wake.windowIsOpen }
        assembly.recentRequest.note("scroll down", at: .now)

        #expect(wake.controller?.isForTheAssistant(phrase, false) == true)
        let opened = await assembly.openWakeCall(WakeActivation(source: .followUp, phrase: nil, request: phrase))
        #expect(opened)
        await waitWhile { wake.controller?.requestRunning == true }
        await wake.controller?.settleForTesting()
        #expect(!wake.windowIsOpen)
        #expect(wake.controller?.listenerForTesting != nil)
        #expect(await wake.controller?.listenerForTesting?.state == .dormant)
        #expect(router.heard == nil)
        #expect(assembly.recentRequest.line() == nil)

        clock.advance(by: .seconds(5))
        await wake.controller?.settleForTesting()
        #expect(!wake.windowIsOpen)
        #expect(await wake.controller?.listenerForTesting?.state == .dormant)

        wake.requestStarted(opensMicrophone: false)
        await wake.controller?.settleForTesting()
        await wake.requestEnded(goesOn: true)
        await waitWhile { !wake.windowIsOpen }
        #expect(wake.windowIsOpen)
        await assembly.stop()
    }

    @Test("a stop with nothing running keeps the follow-up window for the time it had left, with the name off",
          arguments: ["para", "pare", "stop"])
    @MainActor func aStopWithNothingRunningKeepsTheWindow(phrase: String) async throws {
        let clock = SteppedClock()
        let router = RecordingRouter()
        let assembly = makeAssembly(AgentTestAudioInput(recording: AgentTestWAV(samples: [Int16](repeating: 0, count: 1_600))))
        defer { assembly.stopWake() }
        var hooks = WindowsSessionAssembly.TestHooks()
        (hooks.router, hooks.observer, hooks.silent) = (router, NotepadInFront(), true)
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "" }, reserve: nil)
        hooks.wakeClock = clock
        assembly.use(hooks)
        assembly.stateLock.withLock { assembly.fastPath = assembly.makeFastPath(over: assembly.namedApplications()) }
        assembly.applyWakeNow(WakeSettings(isEnabled: false, followUpEnabled: true, followUpSeconds: 60, preferredLanguages: ["pt-BR"]))
        await assembly.start()

        let wake = assembly.wakeOnMainForTest
        wake.requestStarted(opensMicrophone: true)
        await wake.controller?.settleForTesting()
        await wake.requestEnded(goesOn: true)
        await waitWhile { !wake.windowIsOpen || wake.controller?.listenerForTesting == nil }

        clock.advance(by: .seconds(20))
        #expect(await assembly.openWakeCall(WakeActivation(source: .followUp, phrase: nil, request: phrase)))
        await waitWhile { wake.controller?.requestRunning == true }
        await wake.controller?.settleForTesting()
        #expect(wake.windowIsOpen && wake.isLent)
        #expect(wake.controller?.listenerForTesting != nil)
        #expect(router.heard == nil)

        clock.advance(by: .seconds(41))
        await waitWhile { wake.windowIsOpen || wake.isLent }
        #expect(!wake.windowIsOpen && !wake.isLent)
        await assembly.stop()
    }
}

private actor PlannedRouter: TurnRouter {
    private let steps: [PlannedStep]
    private let hold: Bool
    private var gate: CheckedContinuation<Void, Never>?
    private(set) var heard: Transcript?

    init(steps: [PlannedStep], hold: Bool = false) {
        self.steps = steps
        self.hold = hold
    }

    func release() {
        gate?.resume()
        gate = nil
    }

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        heard = transcript
        let steps = self.steps
        let hold = self.hold
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: PlannedStep.self)
        Task {
            if hold {
                await withCheckedContinuation { continuation in
                    wait(continuation)
                }
            }
            for step in steps { continuation.yield(step) }
            continuation.finish()
        }
        return .planner(stream: stream)
    }

    private func wait(_ continuation: CheckedContinuation<Void, Never>) {
        gate = continuation
    }
}

private final class RecordingRouter: TurnRouter, @unchecked Sendable {
    private let lock = NSLock()
    private var transcript: Transcript?
    var heard: Transcript? { lock.withLock { transcript } }

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        lock.withLock { self.transcript = transcript }
        return .local(steps: [])
    }
}

private extension WindowsSessionAssembly {
    var hasWakeController: Bool {
        MainActor.assumeIsolated { storedWake?.controller != nil }
    }
}
