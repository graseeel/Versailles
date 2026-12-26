import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
@testable import VersaillesMac

/// The typing field waits for minutes with nothing in it, and "Versailles, abre o Safari" is said meanwhile. The real listening for
/// the name, the real field and `NextOpening`, with the application's few lines around them.
@Suite("A call by name over the typing field", .serialized, .timeLimit(.minutes(5))) @MainActor
struct CallOverTheTypingFieldTests {
    private final class Session {}

    /// A typed request that runs until the test is over. One that ends by itself closes the request as one that asked for
    /// nothing, which may happen before the test says how it ended.
    private actor HeldTurns: InvocationTurnCoordinating {
        private let (over, end) = AsyncStream.makeStream(of: Void.self)
        func runTurn(transcript: Transcript) async { for await _ in over {} }
        func interrupt() async {}
        nonisolated func finish() { end.finish() }
    }

    @MainActor private final class App {
        let clock = SteppedClock(), audio = ScriptedWakeAudio(), recognizer = ScriptedWakeRecognizer(), presence = ScriptedPresence()
        let model = InvocationPanelModel()
        let turns = HeldTurns()
        var invocation: InvocationPanelController?, session: Session?
        /// What the calls that opened asked for, how many were refused, and the open window as it was shown.
        var calls: [String?] = [], refused = 0, windows: [Bool] = []
        /// What answers the question over the field.
        let answer = Locked<String?>(nil)
        var typesAgain = 0
        /// Happens while the field hides and gives the front back.
        var whileItLeaves: () -> Void = {}
        private(set) lazy var opening = NextOpening(invocation: { [weak self] in self?.invocation }, session: { [weak self] in self?.session })
        private(set) lazy var wake: WakeController = {
            let controller = WakeController(status: WakeStatusModel(), environment: .init(
                makeAudio: { [audio] in audio }, makeRecognizer: { [recognizer] in recognizer }, unavailability: { _ in nil },
                requestMicrophoneOpened: {}, assistantIsSpeaking: { false }, soundPlaying: { false },
                isOrder: { [answer] words in answer.value.map(words.hasSuffix) == true }, clock: clock), presence: presence.presence)
            controller.open = { [weak self] in
                guard let self else { return false }
                let opens = openForVoice($0)
                if !opens { refused += 1 }
                return opens
            }
            controller.windowChanged = { [weak self] in self?.windows.append($0 != nil) }
            return controller
        }()

        func turnOn() async {
            wake.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 60, preferredLanguages: ["pt-BR"]))
            await wake.settleForTesting()
        }
        func turnOff() async {
            invocation?.cancel()
            turns.finish()
            wake.shutdown()
            await wake.settleForTesting()
        }
        /// Time passes until it is so.
        func until(_ condition: () async -> Bool) async {
            await waitWhile(every: .milliseconds(1)) {
                clock.advance(by: .milliseconds(20))
                return await !condition()
            }
        }
        func listens() async -> Bool { await wake.listenerForTesting?.state == .dormant && audio.isOpen && !wake.requestRunning }

        /// The shortcut, tapped.
        func openTheField() async {
            open(for: nil)
            await until { await listens() }
        }
        /// Nobody speaks in the room any more.
        func silence() async {
            await until {
                audio.say(level: 0.001)
                return await listens()
            }
        }
        /// Somebody in the room says it, after a silence, and the listening has read it when this returns.
        func hear(_ words: String) async {
            await silence()
            let before = recognizer.sessions.value.count
            await until {
                audio.say(level: 0.3)
                return await wake.listenerForTesting?.state == .recognizing
            }
            // Time stands still until the words are read: on a busy machine the seconds the recognizer has would run
            // out before it read them.
            await waitWhile { recognizer.sessions.value.count == before }
            guard recognizer.sessions.value.count > before else { return }
            recognizer.sessions.value[before].hear(words)
            await waitWhile { await wake.listenerForTesting?.state == .recognizing }
        }
        /// The request of the call, or what was typed, is over.
        func ends() { if let session { finish(session, madeRequest: true) } }

        private func openForVoice(_ call: WakeActivation) -> Bool {
            guard invocation?.isActive == true else {
                open(for: call)
                return true
            }
            guard !opening.replacesTyping, model.givesWay(to: call, isAnswer: { $0 == answer.value }) else { return false }
            let listen: @MainActor () -> Void = { [weak self] in
                guard let self else { return }
                guard invocation?.isActive != true else { return wake.callGivenUp() }
                open(for: call)
            }
            opening.replaceTyping(
                held: false, hasText: { [model] in !model.draft.isEmpty },
                releaseFocus: { [weak self] in
                    await Task.yield()
                    self?.whileItLeaves()
                },
                typeAgain: { [weak self] in self?.typesAgain += 1 }, gaveUp: { [weak self] in self?.opening.onceIdle(listen) }, listen: listen)
            return true
        }

        private func open(for call: WakeActivation?) {
            opening.begins(held: false)
            wake.requestStarted(opensMicrophone: false)
            let current = Session()
            session = current
            if let call { return calls.append(call.request) }
            let controller = InvocationPanelController(
                model: model, voice: NextOpeningTests.Voice(fails: false), coordinator: turns,
                idleTimeout: UnexercisedClocks.idleTimeout, watchdogSleep: UnexercisedClocks.watchdogSleep, present: {},
                dismiss: { [weak self] in
                    guard let self else { return }
                    opening.pillClosed()
                    Task { self.finish(current, madeRequest: false) }
                }, announce: { _ in },
                typingChanged: { [weak self] in
                    if $0 { self?.wake.requestIsTyped() } else { self?.wake.requestStarted(opensMicrophone: false) }
                })
            invocation = controller
            controller.open(mode: .textOnly)
        }

        private func finish(_ current: Session, madeRequest: Bool) {
            guard session === current else { return }
            (session, invocation) = (nil, nil)
            wake.requestEnded(madeRequest: madeRequest)
            opening.ended(current)
        }
    }

    private let app = App()

    @Test("an empty field gives its place, and the call ends as any other", arguments: [
        ("Versailles, abre o Safari.", "abre o Safari"), ("Versailles, open Safari.", "open Safari"),
    ])
    func theEmptyFieldGivesWay(words: String, request: String) async {
        await app.turnOn()
        await app.openTheField()
        #expect(app.model.phase == .typing && app.windows.isEmpty)
        await app.hear(words)
        await app.until { !app.calls.isEmpty }
        #expect(app.calls.count == 1 && app.calls[0]?.hasPrefix(request) == true)
        #expect(app.model.phase == .hidden && !app.opening.replacesTyping)
        await app.wake.settleForTesting()
        #expect(app.wake.requestRunning && !app.audio.isOpen, "the end of the field is not the end of the call")
        app.ends()
        await app.until { app.windows == [true] }
        await app.wake.settleForTesting()
        #expect(app.audio.isOpen && !app.wake.requestRunning)
        await app.turnOff()
    }

    @Test("with something written nothing changes, and the field empty again gives way")
    func theTextStays() async {
        await app.turnOn()
        await app.openTheField()
        app.model.draft = "oi"
        await app.hear("Versailles, abre o Safari.")
        await app.until { app.refused == 1 }
        await app.until { await app.listens() }
        #expect(app.calls.isEmpty && app.model.draft == "oi" && app.model.phase == .typing && app.windows.isEmpty)
        app.model.draft = ""
        await app.hear("Versailles, abre o Safari.")
        await app.until { !app.calls.isEmpty }
        #expect(app.model.phase == .hidden)
        await app.turnOff()
    }

    @Test("what is written as the field leaves is not lost, and the name goes on calling")
    func writtenAtTheLastMoment() async {
        await app.turnOn()
        await app.openTheField()
        app.whileItLeaves = { [app] in app.model.draft = "oi" }
        await app.hear("Versailles, abre o Safari.")
        await app.until { app.typesAgain == 1 }
        await app.until { await app.listens() }
        #expect(app.calls.isEmpty && app.model.draft == "oi" && app.model.phase == .typing)
        app.whileItLeaves = {}
        app.model.draft = ""
        await app.hear("Versailles, abre o Mail.")
        await app.until { !app.calls.isEmpty }
        #expect(app.calls.count == 1 && app.calls[0]?.hasPrefix("abre o Mail") == true)
        await app.turnOff()
    }

    @Test("the person closes the field as the call takes its place: the call opens all the same")
    func closedAtTheLastMoment() async {
        await app.turnOn()
        await app.openTheField()
        app.whileItLeaves = { [app] in app.invocation?.cancel() }
        await app.hear("Versailles, abre o Safari.")
        await app.until { !app.calls.isEmpty }
        await app.wake.settleForTesting()
        #expect(app.wake.requestRunning && !app.audio.isOpen)
        app.ends()
        await app.until { app.windows == [true] }
        await app.turnOff()
    }

    /// The assistant asked "Which one: …?" of a typed request.
    @Test("over a question only its answer takes the place of the field")
    func overAQuestion() async {
        await app.turnOn()
        await app.openTheField()
        app.model.showQuestion("Qual: Davi ou Caio?")
        app.answer.value = "o do Caio"
        for words in ["Versailles, abre o Safari", "Versailles"] {
            let before = app.refused
            await app.hear(words)
            await app.until { app.refused > before }
            await app.until { await app.listens() }
        }
        #expect(app.calls.isEmpty && app.model.phase == .typing && app.model.question != nil)
        await app.hear("Versailles, o do Caio")
        await app.until { !app.calls.isEmpty }
        #expect(app.calls == ["o do Caio"] && app.model.phase == .hidden)
        await app.turnOff()
    }

    @Test("words without the name are nobody's, in the field or in the room")
    func withoutTheName() async {
        await app.turnOn()
        await app.openTheField()
        for words in ["abre o Safari", "open Safari", "o Versailles abriu o Safari ontem"] {
            await app.hear(words)
            await app.silence()
        }
        #expect(app.calls.isEmpty && app.refused == 0 && app.model.phase == .typing)
        await app.turnOff()
    }

    @Test("what is typed is sent with the microphone closed, and ends with the open window")
    func whatIsTypedIsSentAsAlways() async {
        await app.turnOn()
        await app.openTheField()
        app.model.draft = "abre o Safari"
        app.model.submit()
        await app.until { app.audio.log.value.last == "close" }
        #expect(app.calls.isEmpty && app.wake.requestRunning)
        app.ends()
        await app.until { app.windows == [true] }
        await app.turnOff()
    }
}
