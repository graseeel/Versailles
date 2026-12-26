import CWinNative
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows
import WinSDK

/// Reads a reply until it is told to stop. No sound ever comes, so no speaker opens.
private struct ReadsWithoutEnd: TextToSpeechProvider {
    let id = ProviderID(rawValue: "teste-voz"), kind = ProviderKind.textToSpeech, displayName = "teste", capabilities: Set<Capability> = []
    private let sound = AsyncThrowingStream<AudioChunk, Error>.makeStream()
    func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error> { sound.stream }
}

/// What is asked cannot be done, and nothing is asked before it.
private struct CannotDoIt: TurnRouter, StepExecutor {
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        .local(steps: [ActionStep(id: Foundation.UUID(), action: .wait(milliseconds: 1), origin: .planner)])
    }
    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        ActionExecutionResult(step: step, outcome: .failed(reason: "teste"), duration: .zero, effectApplied: false)
    }
    func resetInterruptState() async {}
    func stopMonitoring() {}
}

/// Each part of a request takes until the test lets it go, while it is thought about or while it is done. It does nothing.
private actor TakesItsTime: TurnRouter, StepExecutor {
    enum Place { case thinking, acting }
    private let place: Place
    private let (held, release) = AsyncStream<Void>.makeStream()
    private(set) var asked = 0, isInPlace = false

    init(_ place: Place) { self.place = place }

    nonisolated func letGo() { release.finish() }
    private func waits(at here: Place) async {
        guard here == place else { return }
        isInPlace = true
        for await _ in held {}
    }

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        asked += 1
        await waits(at: .thinking)
        return .local(steps: [ActionStep(id: Foundation.UUID(), action: .wait(milliseconds: 1), origin: .planner)])
    }
    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        await waits(at: .acting)
        return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
    }
    func resetInterruptState() async {}
    nonisolated func stopMonitoring() {}
}

/// The microphone and the recognizer of an app that just opened: each part takes until the test lets it go.
private final class SlowVoice: AudioInput, SpeechToTextProvider {
    enum Part: CaseIterable { case microphone, recognizer, end, answer }
    let id = ProviderID(rawValue: "teste"), kind = ProviderKind.speechToText, displayName = "Teste"
    let capabilities: Set<Capability> = [.speechToText]
    private let said: String
    private let ready = OSAllocatedUnfairLock(initialState: Set<Part>())
    private let sound = OSAllocatedUnfairLock<AsyncThrowingStream<AudioChunk, Error>.Continuation?>(initialState: nil)

    init(hears said: String) { self.said = said }

    func isReady(_ part: Part) { ready.withLock { _ = $0.insert(part) } }
    func takesItsTimeAgain() { ready.withLock { $0 = [] } }
    private func waits(for part: Part) async {
        while !ready.withLock({ $0.contains(part) }), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
    }

    var level: AsyncStream<Float> { AsyncStream { $0.finish() } }
    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        await waits(for: .microphone)
        let (stream, sound) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        self.sound.withLock { $0 = sound }
        return stream
    }
    func stop() async {
        await waits(for: .end)
        sound.withLock { $0?.finish(); $0 = nil }
    }

    func supportedLocales() async -> [String] { ["pt-BR"] }
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        await waits(for: .recognizer)
        return Session(self)
    }

    private final class Session: SpeechToTextSession {
        let transcripts: AsyncThrowingStream<Transcript, Error>
        private let write: AsyncThrowingStream<Transcript, Error>.Continuation
        private let voice: SlowVoice
        init(_ voice: SlowVoice) {
            self.voice = voice
            (transcripts, write) = AsyncThrowingStream<Transcript, Error>.makeStream()
        }
        func append(_ chunk: AudioChunk) async throws {}
        func finishInput() async throws {
            await voice.waits(for: .answer)
            // As the one of the app: it says nothing when it heard no words.
            guard !voice.said.isEmpty else { return write.finish() }
            write.yield(Transcript(id: Foundation.UUID(), text: voice.said, isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(),
                                   providerID: "teste"))
            write.finish()
        }
        func cancel() async { write.finish() }
    }
}

/// The app as it opens, with its real windows and no hands: the shortcut, the bar and what is said with the shortcut held.
@MainActor private final class AnswerBench {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-win-tests-\(Foundation.UUID().uuidString)", isDirectory: true)
    let host = WindowsUIHost(languages: ["pt-BR"]), time = SteppedInvocationTime(), hands = HandsThatOnlyCount()
    /// Stands still until the answer is listened to.
    let clock = JumpingClock(until: .zero)
    let recording: AgentTestAudioInput
    let assembly: WindowsSessionAssembly
    let hints: UserDefaults
    private(set) var invocation: WindowsInvocation!
    private let suite = "versailles-win-tests-\(Foundation.UUID().uuidString)"

    /// `answer`: what the voice on this computer makes of the recording; nil when there is no such voice.
    /// `fails`: what is asked cannot be done, and the reply that says so is read without end.
    /// `saying`: what is said comes a part at a time, to something that takes its time with each.
    /// `slow`: it is the microphone and the voice that take theirs.
    init(answer: String? = nil, playing: Bool = false, fails: Bool = false, saying: (speech: WrittenSpeech, to: TakesItsTime)? = nil,
         slow: (voice: SlowVoice, to: TakesItsTime)? = nil) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        hints = try #require(UserDefaults(suiteName: suite))
        // Silence, a voice (a tone) and silence.
        let voice = 3_200..<(saying == nil ? 12_800 : 60_000)
        let samples = (0..<64_000).map { voice.contains($0) ? Int16(8_000 * sin(Double($0) * 2 * .pi * 440 / 16_000)) : 0 }
        recording = AgentTestAudioInput(room: AgentTestRoom(recording: AgentTestWAV(samples: samples), clock: clock, hostTime: WindowsAudioInput.hostTimeNanos))
        assembly = WindowsSessionAssembly(uiHost: host, secrets: InMemorySecretStore(),
                                          configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
                                          microphone: slow?.voice ?? recording, voicesFolder: folderWithNoVoices())
        var hooks = WindowsSessionAssembly.TestHooks()
        (hooks.router, hooks.observer, hooks.executor) = (AsksBeforeQuitting(), NotepadInFront(), hands)
        hooks.recognizer = answer.map { words in WindowsParakeetProvider(hear: { _ in words }, reserve: nil) }
        hooks.stopRecognizer = answer.map { WindowsOnDeviceParakeetProvider(inference: HearsOnly(text: $0)) }
        hooks.playback = SoundPlaying(playing)
        hooks.silent = !fails
        if fails { (hooks.router, hooks.executor, hooks.textToSpeech) = (CannotDoIt(), CannotDoIt(), ReadsWithoutEnd()) }
        if let saying { (hooks.recognizer, hooks.router, hooks.executor) = (saying.speech, saying.to, saying.to) }
        if let slow { (hooks.recognizer, hooks.router, hooks.executor) = (slow.voice, slow.to, slow.to) }
        assembly.use(hooks)
        invocation = WindowsInvocation(host, assembly, hints: hints, clock: time, sleep: { [time] in try await time.sleep($0) })
    }

    func end() async {
        await assembly.stopAndClose()
        await recording.stop()
        clock.letGo()
        host.stop()
        hints.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    /// A typed request, up to its question.
    func ask() async throws -> SessionCoordinator {
        await assembly.start()
        let session = try #require(assembly.currentSession())
        // It returns when the request is over, and the question comes before.
        Task { [assembly] in await assembly.submitText("arruma a janela") }
        await until { await session.hasPendingConfirmation && self.assembly.uiOverlay?.isAsking == true }
        await until { self.invocation.situation().canAnswer }
        return session
    }

    /// Holds the shortcut, says what is in the recording and lets go.
    func answerWithTheShortcut() async {
        host.onShortcut?(.pressed, WindowsAudioInput.hostTimeNanos())
        await until { self.assembly.uiOverlay?.presentedHint == HeldAnswer.speakNow }
        clock.goOn(until: .milliseconds(1_000))
        // The voice ends at 800 ms.
        await until { self.recording.positionMs >= 900 }
        // In the time of the recording, which went by in a moment.
        host.onShortcut?(.released, WindowsAudioInput.hostTimeNanos() + 1_000_000_000)
    }

    /// Only the time limit of the test ends a wait for what never comes.
    func until(_ condition: @MainActor () async -> Bool) async {
        while await !condition(), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
    }
}

private func textOf(_ window: HWND?) -> String {
    var text = [WCHAR](repeating: 0, count: Int(GetWindowTextLengthW(window)) + 1)
    GetWindowTextW(window, &text, Int32(text.count))
    return String(decoding: text.dropLast(), as: UTF16.self)
}

extension WindowsPillTests {
    /// As on the Mac: the bar goes at once, with what was typed.
    @Test(.timeLimit(.minutes(1))) @MainActor func aClickInAnotherAppClosesTheBar() async throws {
        let bench = try AnswerBench(), bar = try #require(ownWindow("VersaillesInvocationBar"))
        let field = try #require("EDIT".withCString(encodedAs: UTF16.self) { FindWindowExW(bar, nil, $0, nil) })
        await bench.assembly.start()
        let heard = bench.assembly.filteredActivity()
        func click(_ x: Int32, _ y: Int32) async {
            bench.assembly.input.hub.deliver(kind: 2, x: Double(x), y: Double(y), timestampMs: 1_000)
            for await event in heard where event == .mouseClicked { break }
        }
        bench.host.showInvocation(focusVoice: false)
        await bench.until { IsWindowVisible(bar) && bench.invocation.situation().tapCloses }
        _ = "rascunho".withCString(encodedAs: UTF16.self) { SendMessageW(field, UINT(EM_REPLACESEL), 0, LPARAM(Int(bitPattern: $0))) }
        var place = RECT()
        GetWindowRect(bar, &place)
        await click((place.left + place.right) / 2, (place.top + place.bottom) / 2)
        #expect(!bench.host.invocationGivesWay() && IsWindowVisible(bar), "a click on it leaves it there")
        await click(place.left - 40, place.top - 40)
        await bench.until { !IsWindowVisible(bar) }
        bench.host.showInvocation(focusVoice: false)
        await bench.until { IsWindowVisible(bar) }
        #expect(GetWindowTextLengthW(field) == 0)
        await bench.end()
    }

    /// The question came from a typed request, so no microphone was open. Holding the shortcut opens one for the answer alone.
    @Test(.timeLimit(.minutes(1))) @MainActor func confirmingWithTheShortcutHeldApprovesTheQuestion() async throws {
        let bench = try AnswerBench(answer: "confirmar", playing: true)
        let session = try await bench.ask()
        #expect(await bench.hands.steps == 0)
        #expect(!bench.recording.hasStarted, "whoever typed is not listened to")
        await bench.answerWithTheShortcut()
        await bench.until { await bench.hands.steps == 1 }
        #expect(await !session.hasPendingConfirmation)
        await bench.end()
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func aNoWithTheShortcutHeldRefusesIt() async throws {
        let bench = try AnswerBench(answer: "não")
        let session = try await bench.ask()
        await bench.answerWithTheShortcut()
        await bench.until { await !session.hasPendingConfirmation }
        await bench.until { await session.state != .awaitingConfirmation }
        #expect(await bench.hands.steps == 0)
        await bench.end()
    }

    /// A word people say to each other approves nothing, not even so: the pill says what does.
    @Test(.timeLimit(.minutes(1))) @MainActor func aBareYesTeachesWhatToSay() async throws {
        let bench = try AnswerBench(answer: "sim")
        let session = try await bench.ask()
        await bench.answerWithTheShortcut()
        await bench.until { bench.assembly.uiOverlay?.presentedHint == SpokenMessages.howToConfirm(shortcut: nil, saying: nil) }
        #expect(await session.hasPendingConfirmation)
        #expect(await bench.hands.steps == 0)
        await bench.end()
    }

    /// Its microphone closes with the session that asked, even with the shortcut still down.
    @Test(.timeLimit(.minutes(1))) @MainActor func anAnswerEndsWithTheSessionThatAsked() async throws {
        let bench = try AnswerBench(answer: "sim")
        _ = try await bench.ask()
        bench.host.onShortcut?(.pressed, WindowsAudioInput.hostTimeNanos())
        await bench.until { bench.assembly.uiOverlay?.presentedHint == HeldAnswer.speakNow }
        #expect(bench.invocation.isAnswering)
        await bench.assembly.reloadConfiguration()
        #expect(!bench.invocation.isAnswering)
        #expect(await bench.hands.steps == 0)
        await bench.end()
    }

    /// A tap over the question stops the request, as on the Mac, and approves nothing.
    @Test(.timeLimit(.minutes(1))) @MainActor func aTapOverTheQuestionStopsTheRequest() async throws {
        let bench = try AnswerBench(answer: "sim")
        let session = try await bench.ask()
        let pressed = WindowsAudioInput.hostTimeNanos()
        bench.host.onShortcut?(.pressed, pressed)
        bench.host.onShortcut?(.released, pressed + 100_000_000)
        await bench.until { await !session.hasPendingConfirmation }
        #expect(await bench.hands.steps == 0)
        await bench.end()
    }

    /// The request before did not work, and the pill reads why. Whoever holds the shortcut then has something to say: the reading gives way.
    @Test(.timeLimit(.minutes(1))) @MainActor func theShortcutSpeaksOverAReplyReadAloud() async throws {
        let bench = try AnswerBench(answer: "", fails: true)
        // On a new computer the replies begin silent.
        await bench.assembly.setSilentMode(false)
        await bench.assembly.start()
        let session = try #require(bench.assembly.currentSession())
        Task { [assembly = bench.assembly] in await assembly.submitText("arruma a janela") }
        await bench.until { await session.isReadingAloud && bench.invocation.situation().canHold }
        #expect(await !session.state.isResting, "it still thinks")
        bench.host.onShortcut?(.pressed, WindowsAudioInput.hostTimeNanos())
        await bench.until { await session.state == .listening }
        #expect(await !session.isReadingAloud)
        #expect(bench.recording.hasStarted)
        bench.host.onShortcut?(.cancelled, WindowsAudioInput.hostTimeNanos())
        await bench.until { await session.state == .idle }
        await bench.end()
    }

    /// As right after the app opens, with the model still loading: the end of the press waits for them, and comes. No time goes by here,
    /// so nothing closes by itself.
    @Test("the shortcut comes up before the microphone and the recognizer are ready", .timeLimit(.minutes(1)), arguments: ["", "que horas são"])
    @MainActor func theShortcutComesUpBeforeAnythingIsReady(said: String) async throws {
        let slow = SlowVoice(hears: said), part = TakesItsTime(.thinking)
        let bench = try AnswerBench(slow: (slow, part)), bar = try #require(ownWindow("VersaillesInvocationBar"))
        await bench.assembly.start()
        let session = try #require(bench.assembly.currentSession())
        for press in 1...3 {
            await bench.until { bench.invocation.situation().canHold && !bench.assembly.isWaitingForWords }
            slow.takesItsTimeAgain()
            // A while ago: what the microphone brings after a release is not waited for.
            let released = WindowsAudioInput.hostTimeNanos() - 2_000_000_000
            bench.host.onShortcut?(.pressed, released - 1_000_000_000)
            await bench.until { await session.state == .listening }
            bench.host.onShortcut?(.released, released)
            for each in SlowVoice.Part.allCases { slow.isReady(each) }
            if !said.isEmpty {
                await bench.until { await part.asked == press }
                part.letGo()
            }
            await bench.until { await session.state == .idle && !IsWindowVisible(bar) }
        }
        #expect(await part.asked == (said.isEmpty ? 0 : 3))
        await bench.end()
    }

    /// Nothing of the test runs, not even what is said with the keys down.
    @Test(.timeLimit(.minutes(1))) @MainActor func theShortcutOpensNothingInTheTestOfTheName() async throws {
        let bench = try AnswerBench(answer: "")
        await bench.assembly.start()
        bench.assembly.applyWakeNow(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        bench.assembly.setWakeTesting(true)
        #expect(bench.invocation.situation().isTaken)
        let pressed = WindowsAudioInput.hostTimeNanos()
        bench.host.onShortcut?(.pressed, pressed)
        bench.host.onShortcut?(.released, pressed + 1_000_000_000)
        await bench.until { bench.assembly.wakeTestSnapshot().test.saysNoShortcut }
        #expect(await bench.assembly.currentSession()?.state == .idle)
        #expect(!bench.assembly.wakeStateForTest().busy, "no request took the microphone of the test")
        bench.assembly.setWakeTesting(false)
        #expect(!bench.invocation.situation().isTaken)
        await bench.end()
        bench.assembly.stopWake()
    }

    /// Escape is one of them. The shortcut comes up later, and by then it ends nothing.
    @Test("another key in the middle of a held request closes the microphone", .timeLimit(.minutes(1)), arguments: [true, false])
    @MainActor func anotherKeyInTheMiddleOfAHeldRequest(whileItThinks: Bool) async throws {
        let part = TakesItsTime(whileItThinks ? .thinking : .acting)
        let speech = WrittenSpeech(partials: [(0.6, "rola para baixo e"), (2, "rola para baixo e rola para cima e")],
                                   finals: ["Rola para baixo e rola para cima."], tail: nil)
        let bench = try AnswerBench(saying: (speech, part))
        await bench.assembly.start()
        let assembly = bench.assembly, session = try #require(assembly.currentSession())
        // The router in its place brings no grammar, and without one nothing runs before the end.
        let grammar = assembly.makeFastPath(over: assembly.catalog)
        let called = assembly.stateLock.withLock {
            assembly.fastPath = grammar
            return assembly.voiceState.called
        }
        let voice = try #require(called)
        bench.host.onShortcut?(.pressed, WindowsAudioInput.hostTimeNanos())
        await bench.until { voice.isOpen }
        bench.clock.goOn(until: .seconds(1))
        await bench.until { await part.isInPlace }
        let doing: AgentState = whileItThinks ? .thinking : .acting
        #expect(await session.state == doing)
        bench.host.onShortcut?(.cancelled, WindowsAudioInput.hostTimeNanos())
        await bench.until { !voice.isOpen }
        part.letGo()
        bench.host.onShortcut?(.released, WindowsAudioInput.hostTimeNanos() + 1_000_000_000)
        bench.clock.goOn(until: .seconds(3.5))
        await bench.until { await session.state == .idle }
        await voice.live?.live.queueTask?.value
        await voice.live?.resuming?.value
        #expect(!voice.isOpen && !voice.isMidRequest)
        #expect(await part.asked == 1, "what is said after it is for nobody")
        await bench.end()
    }

    /// Without the voice on this computer nobody would understand the yes, and none is ever sent out to be understood.
    @Test(.timeLimit(.minutes(1))) @MainActor func withoutAVoiceOnThisComputerTheShortcutAnswersNothing() async throws {
        let bench = try AnswerBench()
        bench.assembly.shortcutIs("Ctrl+Alt+Espaço")
        await bench.assembly.start()
        #expect(!bench.assembly.hearsAnswers)
        #expect(bench.assembly.sessionConfiguration().answerShortcut == nil, "the question does not teach what would not work")
        await #expect(throws: VersaillesError.self) { _ = try await bench.assembly.makeAnswerVoice() }
        await bench.end()
    }

    /// Words over the hint, and the hint back when they go.
    @Test(.timeLimit(.minutes(1))) @MainActor func whatIsHeardShowsUnderTheQuestion() async {
        let overlay = WindowsOverlay(headless: true)
        let request = ConfirmationRequest(id: Foundation.UUID(), summary: "Apagar?", risk: .medium,
                                          step: ActionStep(id: Foundation.UUID(), action: .wait(milliseconds: 1), origin: .planner), expiresAt: Date().addingTimeInterval(60))
        #expect(!overlay.isAsking)
        overlay.showAnswerWords("sim")
        #expect(overlay.presentedHint == nil, "there is no question to show it under")
        let asked = Task { await overlay.requestConfirmation(request) }
        while !overlay.isAsking { await Task.yield() }
        await overlay.showConfirmationHint("Segure o atalho e diga sim")
        overlay.showAnswerWords("pode")
        #expect(overlay.presentedHint == "pode")
        overlay.showAnswerWords(nil)
        #expect(overlay.presentedHint == "Segure o atalho e diga sim")
        overlay.resolveConfirmation(id: request.id.uuidString, approved: false)
        _ = await asked.value
        #expect(!overlay.isAsking && overlay.presentedHint == nil)
    }

    /// The bar tells whether there is something in it, and never what.
    @Test(.timeLimit(.minutes(1))) @MainActor func theBarTellsHowItsFieldIs() async throws {
        let host = WindowsUIHost(languages: ["pt-BR"]), (told, tell) = AsyncStream<InvocationField>.makeStream()
        defer { host.stop() }
        host.onInvocationField = { tell.yield($0) }
        let bar = try #require(ownWindow("VersaillesInvocationBar"))
        let field = try #require("EDIT".withCString(encodedAs: UTF16.self) { FindWindowExW(bar, nil, $0, nil) })
        // As it is typed or pasted. A text put there from outside is told to nobody.
        func write(_ text: String) {
            SendMessageW(field, UINT(EM_SETSEL), 0, -1)
            _ = text.withCString(encodedAs: UTF16.self) { SendMessageW(field, UINT(EM_REPLACESEL), 0, LPARAM(Int(bitPattern: $0))) }
        }
        write("rascunho")
        host.showInvocation(focusVoice: false)
        while !IsWindowVisible(bar) { try await Task.sleep(for: .milliseconds(10)) }
        write("que horas são")
        write("")
        host.hideInvocation()
        while IsWindowVisible(bar) { try await Task.sleep(for: .milliseconds(10)) }
        tell.finish()
        // Whether this computer gave it the keyboard changes one word of the blank ones.
        var fields: [InvocationField] = []
        for await field in told where field != fields.last { fields.append(field) }
        #expect(fields.first?.isBlank == true, "closed, it tells nothing; it opens empty")
        #expect(fields.contains(.written))
        #expect(fields.last == .gone)
        #expect(fields.drop { $0 != .written }.dropFirst().first?.isBlank == true)
    }

    /// 120 s with the keyboard and 10 s without it, which this computer may not give to a window of a test.
    @Test(.timeLimit(.minutes(1))) @MainActor func aBarOpenedToTypeInClosesWhenNobodyDoes() async throws {
        let bench = try AnswerBench()
        let bar = try #require(ownWindow("VersaillesInvocationBar"))
        bench.invocation.open()
        await bench.until { IsWindowVisible(bar) && bench.invocation.situation().tapCloses }
        await bench.until {
            bench.time.pass(.seconds(120))
            return !IsWindowVisible(bar)
        }
        await bench.until { !bench.invocation.situation().tapCloses }
        await bench.end()
    }
}
