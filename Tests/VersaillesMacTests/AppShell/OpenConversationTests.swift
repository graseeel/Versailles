import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesMac

/// "Ativar escuta" opens a conversation: the pill takes one request after another. A tap of the shortcut never does.
@Suite("AppShell open conversation", .timeLimit(.minutes(5)))
@MainActor
struct OpenConversationTests {
    private static let window = Duration.seconds(60)

    /// The panel's timers, elapsed only when the test says so.
    private actor Clock {
        private var sleepers: [UUID: Sleeper] = [:]
        private var begun: [Duration] = []
        private struct Sleeper {
            let duration: Duration
            let end: AsyncStream<Void>.Continuation
        }

        func sleep(_ duration: Duration) async throws {
            let id = UUID()
            let (ended, end) = AsyncStream<Void>.makeStream()
            sleepers[id] = Sleeper(duration: duration, end: end)
            begun.append(duration)
            var elapsed = false
            for await _ in ended { elapsed = true; break }
            sleepers[id] = nil
            if !elapsed { throw CancellationError() }
        }
        func count(_ duration: Duration) -> Int { sleepers.values.count { $0.duration == duration } }
        func started(_ duration: Duration) -> Int { begun.count { $0 == duration } }
        func elapse(_ duration: Duration) {
            for sleeper in sleepers.values where sleeper.duration == duration { sleeper.end.yield() }
        }
    }

    /// How long the words have stayed the same, moved only by the test.
    private final class SpeechClock: @unchecked Sendable {
        private let lock = NSLock()
        private let origin = ContinuousClock.now
        private var elapsed = Duration.zero
        private var sleepers: [UUID: (wake: Duration, end: AsyncStream<Void>.Continuation)] = [:]

        var time: SpeechTime {
            SpeechTime(now: { [self] in lock.withLock { origin.advanced(by: elapsed) } }, sleep: { [self] in try await sleep($0) })
        }
        var sleeping: Int { lock.withLock { sleepers.count } }

        private func sleep(_ duration: Duration) async throws {
            let id = UUID()
            let (ended, end) = AsyncStream<Void>.makeStream()
            lock.withLock { sleepers[id] = (elapsed + duration, end) }
            for await _ in ended { return }
            lock.withLock { sleepers[id] = nil }
            throw CancellationError()
        }

        func advance(by duration: Duration) {
            let due = lock.withLock {
                elapsed += duration
                let due = sleepers.filter { $0.value.wake <= elapsed }
                due.keys.forEach { sleepers[$0] = nil }
                return due.values.map(\.end)
            }
            due.forEach { $0.yield() }
        }
    }

    private actor Voice: InvocationVoiceControlling {
        nonisolated let events: AsyncStream<VoiceEvent>
        private let continuation: AsyncStream<VoiceEvent>.Continuation
        nonisolated let errors = AsyncStream<VersaillesError> { _ in }
        nonisolated let level = AsyncStream<Float> { _ in }
        private(set) var starts = 0
        private(set) var stops = 0
        private(set) var manual: [Bool] = []
        private var listening = false

        init() { (events, continuation) = AsyncStream.makeStream(of: VoiceEvent.self) }
        var isListeningNow: Bool { listening }
        func startListening(locale: String, format: AudioFormat) async throws {
            starts += 1
            listening = true
        }
        func stopListening() async {
            stops += 1
            listening = false
        }
        func setManualEndpointing(_ value: Bool) async { manual.append(value) }
        nonisolated func emit(_ event: VoiceEvent) { continuation.yield(event) }
    }

    private actor Coordinator: InvocationTurnCoordinating {
        private(set) var turns: [String] = []
        private(set) var interrupts = 0
        private var holdNext = false
        private var gate: CheckedContinuation<Void, Never>?

        /// Screen readings asked for.
        private(set) var readings = 0
        func beginSpeech(handsOverPartials: Bool) async { readings += 1 }
        func hold() { holdNext = true }
        func runTurn(transcript: Transcript) async {
            turns.append(transcript.text)
            if holdNext {
                holdNext = false
                await withCheckedContinuation { gate = $0 }
            }
        }
        func letGo() {
            gate?.resume()
            gate = nil
        }
        func interrupt() async {
            interrupts += 1
            gate?.resume()
            gate = nil
        }
    }

    private final class Keyboard {
        var taken = 0
        var released = 0
        var front = "com.apple.Safari"
        /// The pill shown again, the session's pill sent away, and the listening pill hidden for an answer.
        var shown = 0
        var yielded = 0
        var hidden = 0
    }

    private struct Fixture {
        let keyboard = Keyboard()
        let controller: InvocationPanelController
        let model: InvocationPanelModel
        let voice = Voice()
        let coordinator = Coordinator()
        let clock = Clock()

        @MainActor init(conversation: Bool = true, speechTime: SpeechTime = SpeechTime()) {
            let model = InvocationPanelModel()
            self.model = model
            let clock = clock
            controller = InvocationPanelController(
                model: model, voice: voice, coordinator: coordinator,
                idleTimeout: UnexercisedClocks.idleTimeout, audioLimit: .seconds(7_000),
                watchdogSleep: { try await clock.sleep($0) }, speechTime: speechTime,
                present: {}, dismiss: {}, announce: { _ in },
                releaseFocus: { [keyboard] in keyboard.released += 1 },
                presentForVoice: { [keyboard] in keyboard.shown += 1 }, focusForTyping: { [keyboard] in keyboard.taken += 1 },
                sessionPillYields: { [keyboard] in keyboard.yielded += 1 }, hideForAnswer: { [keyboard] in keyboard.hidden += 1 },
                frontmostApplication: { [keyboard] in keyboard.front })
            let fastPath = RoutingServices(registry: ProviderRegistry(),
                                           applications: InstalledAppsCatalog(initialApps: [])).fastPath
            controller.configureLiveSpeech(fastPath: fastPath)
            guard conversation else { return }
            controller.configureConversation(window: OpenConversationTests.window, soundPlaying: { false }) {
                HeardVoice.isForTheAssistant($0, fastPath: fastPath, locale: "pt-BR", soundPlaying: $1)
            }
        }

        func say(_ text: String, final: Bool = true, pause: Bool = false) {
            let now = Date()
            voice.emit(.userSpeechStarted)
            voice.emit(.transcript(Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR",
                                              startedAt: now, updatedAt: now, providerID: "test", endsSegment: pause)))
            if final { voice.emit(.endpointReached) }
        }
    }

    private func wait(_ condition: () async -> Bool) async {
        await waitWhile { await !condition() }
    }

    /// The first request is over once the window is armed again and the one of the opening is gone.
    private func firstRequestEnded(_ f: Fixture) async {
        await wait {
            let armed = await f.clock.started(Self.window), waiting = await f.clock.count(Self.window)
            return armed == 2 && waiting == 1
        }
    }

    private func settle() async {
        try? await Task.sleep(for: .milliseconds(150))
    }

    /// The order of the owner's run: scroll, scroll the other way, "para".
    @Test func threeThingsSaidOneAfterTheOther() async {
        let f = Fixture()
        f.controller.open()
        await wait { await f.voice.starts == 1 }
        f.say("Rola pra baixo.")
        await wait { await f.coordinator.turns.count == 1 }
        f.say("Agora rola para cima.")
        await wait { await f.coordinator.turns.count == 2 }
        f.say("Para")
        await settle()
        #expect(await f.coordinator.turns == ["Rola pra baixo.", "Agora rola para cima."])
        #expect(await f.coordinator.interrupts == 0, "nothing was running")
        #expect(f.controller.isActive)
        #expect(!f.controller.isHolding)
        #expect(f.model.phase == .listening)
        #expect(await f.voice.starts == 1, "the microphone stayed open")
        #expect(await f.voice.stops == 0)
        #expect(await f.voice.manual.last == false, "a pause ends the utterance again")
        #expect(f.keyboard.released == 2, "a command that arrives whole, as a final, runs with the pill out of the way")
        await f.controller.shutdown()
    }

    /// Field log of 22/12/2026: the request ended with nothing done, and the listening pill covered the reason at once.
    @Test func whatTheSessionSaidOfTheRequestStaysOnTheListeningPill() async {
        let f = Fixture()
        f.controller.open()
        await wait { await f.voice.starts == 1 }
        await f.coordinator.hold()
        f.say("Rola pra baixo.")
        await wait { await f.coordinator.turns.count == 1 }
        #expect(!f.controller.absorbSessionState(.thinking, detail: nil))
        #expect(!f.controller.absorbSessionState(.error, detail: "Não entendi"), "the session's own pill shows it too")
        #expect(!f.controller.absorbSessionState(.idle, detail: nil))
        await f.coordinator.letGo()
        await wait { f.model.announcement == "Não entendi" }
        #expect(f.model.announcement == "Não entendi")
        #expect(f.model.phase == .listening && f.controller.isActive)

        // The next request that goes well says nothing of the one before.
        f.say("Rola pra baixo.")
        await wait { await f.coordinator.turns.count == 2 }
        await wait { f.model.announcement == HeldAnswer.speakNow }
        #expect(f.model.announcement == HeldAnswer.speakNow)
        await f.controller.shutdown()
    }

    @Test func aLocalCommandActsOnTheStablePartialAndTalkNeverActs() async {
        let f = Fixture()
        f.controller.open()
        f.say("Tela cheia.", final: false, pause: true)
        await wait { await f.coordinator.turns.count == 1 }
        #expect(await f.coordinator.turns == ["Tela cheia"])
        f.say("Tela cheia.")
        await settle()
        let talk = "hoje o dia está bonito e eu acho que vou almoçar mais tarde"
        f.say(talk, final: false, pause: true)
        f.say(talk)
        await settle()
        #expect(await f.coordinator.turns == ["Tela cheia"])
        f.say("Rola pra baixo.")
        await wait { await f.coordinator.turns.count == 2 }
        #expect(await f.coordinator.turns.last == "Rola pra baixo.")
        await f.controller.shutdown()
    }

    /// The owner's run: the partial had every word 10 ms after the speech ended and no pause mark; the final took
    /// 800 ms more.
    /// `after`: how long the words stay the same before it runs. "Tela cheia" may go on, so it takes the longer pause.
    @Test(arguments: [("Rola pra baixo", 300), ("rola para cima", 300), ("role para baixo", 300), ("agora rola pra cima", 300),
                      ("tela cheia", 1_200), ("pausa a música", 300)])
    func aWholeLocalCommandDoesNotWaitForTheFinal(command: String, after milliseconds: Int) async {
        let speech = SpeechClock()
        let f = Fixture(speechTime: speech.time)
        f.controller.open()
        f.say(command, final: false)
        // In a full run the main actor may take seconds to get here; only the words' own time decides, and the test moves it.
        await waitWhile { speech.sleeping == 0 }
        if milliseconds > 300 {
            speech.advance(by: .milliseconds(300))
            await waitWhile { speech.sleeping == 0 }
        }
        speech.advance(by: .milliseconds(milliseconds > 300 ? milliseconds - 301 : 299))
        await settle()
        #expect(await f.coordinator.turns.isEmpty, "the words may still change")
        speech.advance(by: .milliseconds(1))
        await waitWhile { await f.coordinator.turns.isEmpty }
        #expect(await f.coordinator.turns.map { $0.lowercased() } == [command.lowercased()])
        await f.controller.shutdown()
    }

    /// Acting on the partial keeps the pill where it is, unless it still has the keyboard: nothing may run under it.
    @Test func thePillWithTheKeyboardNeverStaysOverAnAction() async {
        let f = Fixture()
        f.controller.open()
        f.say("Tela cheia.", final: false, pause: true)
        await wait { await f.coordinator.turns.count == 1 }
        #expect(f.keyboard.released >= 1, "opened from the menu, it had the keyboard: given back before anything runs")
        f.say("Tela cheia.")
        await settle()
        // On a slow machine the screen reading hands it back a second time, after the action; both are that first one.
        let given = f.keyboard.released
        f.say("Rola pra baixo.", final: false, pause: true)
        await wait { await f.coordinator.turns.count == 2 }
        #expect(f.keyboard.released == given, "the next action leaves the pill where it is, listening")
        await f.controller.shutdown()
    }

    @Test func sixtySecondsWithoutARequestCloseIt() async {
        let f = Fixture()
        f.controller.open()
        await wait { await f.clock.count(Self.window) == 1 }
        f.say("Rola pra baixo.")
        await wait { await f.coordinator.turns.count == 1 }
        await firstRequestEnded(f)
        #expect(await f.clock.count(Self.window) == 1, "one window, started again")
        #expect(f.controller.isActive)
        await f.clock.elapse(Self.window)
        await wait { !f.controller.isActive }
        #expect(!f.controller.isActive)
        await f.controller.shutdown()
    }

    @Test(arguments: ["shortcut", "escape", "words"])
    func itClosesInTheMiddleOfARequest(how: String) async {
        let f = Fixture()
        f.controller.open()
        await f.coordinator.hold()
        f.say("Rola pra baixo.")
        await wait { await f.coordinator.turns.count == 1 }
        switch how {
        case "shortcut": f.controller.shortcutPressed()
        case "escape": f.controller.cancel()
        default: f.say("Pare de ouvir.")
        }
        await wait { await f.coordinator.interrupts >= 1 }
        #expect(!f.controller.isActive)
        #expect(await f.coordinator.interrupts >= 1)
        await f.controller.shutdown()
    }

    @Test func paraStopsWhatIsRunning() async {
        let f = Fixture()
        f.controller.open()
        await f.coordinator.hold()
        f.say("Rola pra baixo.")
        await wait { await f.coordinator.turns.count == 1 }
        f.say("Para")
        await wait { await f.coordinator.interrupts == 1 }
        #expect(await f.coordinator.interrupts == 1)
        #expect(f.controller.isActive)
        await f.controller.shutdown()
    }

    /// Each sentence of a conversation is read by itself, and "pode cancelar" is still about the request running.
    @Test func podeCancelarStopsWhatIsRunningToo() async {
        let speech = SpeechClock()
        let f = Fixture(speechTime: speech.time)
        f.controller.open()
        await f.coordinator.hold()
        f.say("Rola pra baixo.")
        await wait { await f.coordinator.turns.count == 1 }
        f.say("Pode cancelar", final: false)
        for milliseconds in [300, 900] {
            await waitWhile { speech.sleeping == 0 }
            speech.advance(by: .milliseconds(milliseconds))
        }
        await pollWhile { await f.coordinator.interrupts == 0 }
        #expect(await f.coordinator.interrupts == 1)
        await f.controller.shutdown()
    }

    /// Said whole, with no pause before, it does not wait behind the request either. With nothing running it is talk.
    @Test(arguments: ["Pode cancelar.", "Você pode cancelar isso?", "Chega de rolar.", "Chega, já entendi.", "Can you cancel it?", "Enough scrolling.",
                      "Versailles, pode cancelar."])
    func whatGivesUpARequestStopsItAsAFinalToo(words: String) async {
        let f = Fixture()
        f.controller.open()
        await f.coordinator.hold()
        f.say("Rola pra baixo.")
        await wait { await f.coordinator.turns.count == 1 }
        f.say(words)
        await wait { await f.coordinator.interrupts == 1 }
        #expect(await f.coordinator.interrupts == 1)
        await firstRequestEnded(f)
        #expect(await f.coordinator.turns == ["Rola pra baixo."])
        #expect(f.controller.isActive)
        await f.controller.shutdown()
    }

    @Test(arguments: ["Pode cancelar.", "Você pode cancelar isso?", "Chega de rolar.", "Chega, já entendi.", "Can you cancel it?", "Enough scrolling."])
    func withNothingRunningTheSameWordsAreTalk(words: String) async {
        let f = Fixture()
        f.controller.open()
        f.say("Rola pra baixo.")
        await wait { await f.coordinator.turns.count == 1 }
        await firstRequestEnded(f)
        f.say(words)
        f.say("Rola pra cima.")
        await wait { await f.coordinator.turns.count == 2 }
        #expect(await f.coordinator.turns == ["Rola pra baixo.", "Rola pra cima."])
        #expect(await f.coordinator.interrupts == 0)
        await f.controller.shutdown()
    }

    /// What names a thing to cancel is the next request, and what runs goes on.
    @Test(arguments: ["Cancela a reunião das três.", "Pode cancelar a consulta de sexta.", "Cancel my two o'clock."])
    func cancellingAThingWaitsItsTurn(words: String) async {
        let f = Fixture()
        f.controller.open()
        await f.coordinator.hold()
        f.say("Rola pra baixo.")
        await wait { await f.coordinator.turns.count == 1 }
        f.say(words)
        await settle()
        #expect(await f.coordinator.interrupts == 0)
        await f.coordinator.letGo()
        await wait { await f.coordinator.turns.count == 2 }
        #expect(await f.coordinator.turns == ["Rola pra baixo.", words])
        await f.controller.shutdown()
    }

    /// The owner's rule of 20/12: hold to talk, tap to type, with the listening configured or not.
    @Test(arguments: [true, false])
    func aTapOfTheShortcutTypes(conversation: Bool) async {
        let f = Fixture(conversation: conversation)
        f.controller.open(hold: true)
        await wait { await f.voice.starts == 1 }
        f.controller.endHold(.tap)
        await wait { await f.voice.stops >= 1 }
        #expect(f.model.phase == .typing)
        #expect(f.keyboard.taken == 1)
        #expect(!f.controller.isConversing)
        f.say("Rola pra baixo.")
        await settle()
        #expect(await f.coordinator.turns.isEmpty, "nothing listens")
        await f.controller.shutdown()
    }

    /// A press while the pill is open reaches the controller as `shortcutPressed`: it ends the listening.
    @Test func aTapWhileListeningEndsItWithoutOpeningTheField() async {
        let f = Fixture()
        f.controller.open()
        await wait { await f.voice.starts == 1 }
        f.say("Rola pra baixo.")
        await wait { await f.coordinator.turns.count == 1 }
        await firstRequestEnded(f)
        f.controller.shortcutPressed()
        await wait { await f.voice.stops >= 1 }
        #expect(!f.controller.isActive)
        #expect(f.model.phase != .typing)
        #expect(f.controller.closedConversation, "no open window may bring the microphone back")
        await f.controller.shutdown()
    }

    @Test func aRequestSpokenWithTheShortcutHeldIsNotAConversation() async {
        let f = Fixture()
        f.controller.open(hold: true)
        await wait { await f.voice.starts == 1 }
        #expect(!f.controller.isConversing)
        f.controller.endHold(.talk)
        f.say("Rola pra baixo.")
        await wait { !f.controller.isActive }
        #expect(await f.coordinator.turns == ["Rola pra baixo."])
        #expect(!f.controller.isActive)
        await f.controller.shutdown()
    }

    /// The owner's measurement: "role para baixo", two seconds, "agora rola pra cima". Each acts on its partial.
    @Test func theSecondCommandActsOnItsPartialToo() async {
        let f = Fixture()
        f.controller.open()
        f.say("Role para baixo", final: false)
        await wait { await f.coordinator.turns.count == 1 }
        f.say("Role para baixo.")
        await settle()
        f.say("Agora rola pra cima", final: false)
        await wait { await f.coordinator.turns.count == 2 }
        #expect(await f.coordinator.turns.count == 2, "no final of the second one was given")
        f.say("Agora rola pra cima.")
        await settle()
        #expect(await f.coordinator.turns.count == 2, "and its final does not run it again")
        await f.controller.shutdown()
    }

    /// Read while the person speaks, as with the shortcut held, not after the final sentence.
    @Test func theScreenIsReadWhenSpeechStartsAndWhenTheAppInFrontChanges() async {
        let f = Fixture()
        f.controller.open()
        await wait { await f.coordinator.readings == 1 }
        // The first words give the keyboard back, and the screen is read with their app in front.
        f.say("hoje o dia", final: false)
        await wait { await f.coordinator.readings == 2 }
        #expect(f.keyboard.released == 1)
        f.say("hoje o dia está", final: false)
        await wait { await f.coordinator.readings == 3 }
        #expect(f.keyboard.released == 1)
        f.keyboard.front = "com.apple.Notes"
        f.voice.emit(.transcript(Transcript(id: UUID(), text: "hoje o dia está bonito", isFinal: false,
                                            locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "test")))
        await wait { await f.coordinator.readings == 4 }
        #expect(await f.coordinator.readings == 4)
        #expect(await f.coordinator.turns.isEmpty)
        await f.controller.shutdown()
    }

    @Test func activatingTheListeningLastsAsLongWithTheOpenWindowOff() {
        let off = WakeSettings(followUpEnabled: false)
        #expect(off.followUpDuration == nil)
        #expect(off.listeningDuration == .seconds(60))
        #expect(WakeSettings(followUpEnabled: false, followUpSeconds: 90).listeningDuration == .seconds(90))
    }

    @Test func typingTurnsItIntoTheField() async {
        let f = Fixture()
        f.controller.open()
        await wait { await f.voice.starts == 1 }
        f.controller.keyPressed()
        await wait { await f.voice.stops >= 1 }
        f.say("Rola pra baixo.")
        await settle()
        #expect(f.model.phase == .typing)
        #expect(await f.coordinator.turns.isEmpty)
        await f.controller.shutdown()
    }

    /// The answer has the listening pill's place until it was read; the conversation goes on meanwhile.
    @Test func anAnswerTakesThePlaceAndTheNextWordsTakeItBack() async {
        let f = Fixture()
        f.controller.open()
        await wait { await f.voice.starts == 1 }
        await f.coordinator.hold()
        f.say("Qual é a capital da Austrália?")
        await wait { await f.coordinator.turns.count == 1 }
        #expect(f.controller.answerTakesThePlace() && f.controller.answerTakesThePlace())
        #expect(f.keyboard.hidden == 1)
        let (shown, yielded) = (f.keyboard.shown, f.keyboard.yielded)
        await f.coordinator.interrupt()
        await firstRequestEnded(f)
        #expect(f.keyboard.shown == shown && f.keyboard.yielded == yielded, "the end of the request leaves the answer there")
        #expect(f.model.liveNote == MentionPanelStrings.speakNow() && f.model.heard.isEmpty)

        f.say("E da", final: false)
        await wait { f.keyboard.shown == shown + 1 }
        #expect(f.keyboard.yielded == yielded + 1 && f.model.heard == "E da")
        f.controller.answerLeft()
        #expect(f.keyboard.shown == shown + 1)
        await f.controller.shutdown()
    }

    @Test func anAnswerReadToTheEndBringsTheListeningPillBack() async {
        let f = Fixture()
        f.controller.open()
        await wait { await f.voice.starts == 1 }
        #expect(f.controller.answerTakesThePlace())
        let shown = f.keyboard.shown
        f.controller.answerLeft()
        #expect(f.keyboard.shown == shown + 1)
        await f.controller.shutdown()
    }

    @Test func heldTheListeningPillKeepsThePlace() async {
        let f = Fixture(conversation: false)
        f.controller.open(hold: true)
        #expect(!f.controller.answerTakesThePlace() && f.keyboard.hidden == 0)
        await f.controller.shutdown()
    }
}
