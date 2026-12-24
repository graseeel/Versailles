import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesMac

/// The shortcut pressed again while what was said with it still becomes text.
@Suite("The shortcut pressed again before the text", .timeLimit(.minutes(2)))
@MainActor
struct PressedAgainTests {
    private actor Voice: InvocationVoiceControlling {
        nonisolated let events: AsyncStream<VoiceEvent>
        private let continuation: AsyncStream<VoiceEvent>.Continuation
        nonisolated let errors = AsyncStream<VersaillesError> { _ in }
        nonisolated let level = AsyncStream<Float> { _ in }
        private(set) var starts = 0, stops = 0, finishes = 0

        init() { (events, continuation) = AsyncStream.makeStream(of: VoiceEvent.self) }
        func startListening(locale: String, format: AudioFormat) async throws { starts += 1 }
        func stopListening() async { stops += 1 }
        func finishUtterance() async { finishes += 1 }
        var isListeningNow: Bool { starts > stops }
        nonisolated func write(_ text: String?) {
            let now = Date()
            if let text {
                continuation.yield(.transcript(Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now,
                                                          updatedAt: now, providerID: "t")))
            }
            continuation.yield(.endpointReached)
        }
    }

    private actor Turns: InvocationTurnCoordinating {
        private(set) var said: [String] = []
        private(set) var interrupts = 0
        func runTurn(transcript: Transcript) async { said.append(transcript.text) }
        func interrupt() async { interrupts += 1 }
    }

    /// The keys and the pill, joined as the app joins them.
    @MainActor private final class Bench {
        let voice = Voice(), turns = Turns(), model = InvocationPanelModel()
        var hold = ShortcutHold(), panel: InvocationPanelController!, closed = 0, time = ContinuousClock.now
        var learned = 0

        init() {
            panel = InvocationPanelController(
                model: model, voice: voice, coordinator: turns, idleTimeout: UnexercisedClocks.idleTimeout,
                watchdogSleep: UnexercisedClocks.watchdogSleep, present: {},
                dismiss: { [weak self] in
                    self?.closed += 1
                    self?.hold.closed()
                }, announce: { _ in }, presentForVoice: {})
        }

        @discardableResult func press(asking: Bool = false) -> ShortcutHold.Action {
            let action = hold.press(at: time, canHold: !panel.isActive, canAnswer: asking, requestWaits: panel.isWaitingForWords)
            if action == .none { panel.pressedWhileWaiting() }
            return action
        }

        func teaches() {
            model.offerTalk(hint: "Segure ⌥V para falar", learned: { [weak self] in self?.learned += 1 }, talk: {})
        }

        func release(after milliseconds: Int) {
            time += .milliseconds(milliseconds)
            switch hold.release(at: time) {
            case .passThrough: panel.shortcutPressed()
            case let .end(release): panel.endHold(release)
            default: break
            }
        }

        /// A request said and let go, not text yet.
        func ask() async {
            #expect(press() == .open)
            panel.open(hold: true)
            #expect(hold.opened() == .none)
            await waitWhile { await self.voice.starts == 0 }
            release(after: 1_000)
            await waitWhile { await self.voice.finishes == 0 }
            #expect(panel.isWaitingForWords && model.phase == .submitting)
        }
    }

    @Test("the request goes on, whatever the next presses are", arguments: [[1_000], [100], [100, 1_000, 200]])
    func theRequestGoesOn(presses: [Int]) async {
        let bench = Bench()
        await bench.ask()
        for length in presses {
            #expect(bench.press() == .none)
            bench.release(after: length)
            #expect(bench.model.phase == .submitting, "no typing field, and nothing cancelled")
        }
        #expect(await bench.voice.starts == 1, "no other microphone")
        bench.voice.write("abre o Safari")
        await waitWhile { bench.closed == 0 }
        #expect(await bench.turns.said == ["abre o Safari"])
        #expect(await bench.turns.interrupts == 0)
        // And the next press is a request of its own.
        #expect(bench.press() == .open)
    }

    @Test("the pill says that the words before still become text, until they do")
    func theWaitIsSaid() async {
        let bench = Bench()
        await bench.ask()
        #expect(!bench.model.isStillTranscribing, "nobody pressed again")
        bench.press()
        #expect(bench.model.isStillTranscribing && bench.model.phase == .submitting)
        bench.release(after: 100)
        #expect(bench.model.isStillTranscribing)
        bench.voice.write("abre o Safari")
        await waitWhile { bench.panel.isWaitingForWords }
        #expect(!bench.model.isStillTranscribing)
        await waitWhile { bench.closed == 0 }
    }

    @Test("a cancelled wait is not said on the next request")
    func theWaitIsForgotten() async {
        let bench = Bench()
        await bench.ask()
        bench.press()
        bench.panel.cancel()
        #expect(!bench.model.isStillTranscribing)
        bench.panel.pressedWhileWaiting()
        #expect(!bench.model.isStillTranscribing)
    }

    @Test("Escape in another app cancels the wait, and nothing else of a request", arguments: [false, true])
    func escapeFromAnotherApp(isWaiting: Bool) {
        let model = InvocationPanelModel(), window = InvocationPanelWindow(model: model)
        var cancelled = 0
        window.onCancel = { cancelled += 1 }
        window.isWaitingForWords = { isWaiting }
        window.escapePressedElsewhere()
        #expect(cancelled == (isWaiting ? 1 : 0))
    }

    @Test("the line that teaches the shortcut leaves with the first request said with it")
    func theLineLeaves() async {
        let bench = Bench()
        bench.teaches()
        await bench.ask()
        #expect(bench.learned == 0, "not before there are words")
        bench.voice.write("abre o Safari")
        await waitWhile { bench.closed == 0 }
        #expect(bench.learned == 1 && bench.model.talkHint == nil && bench.model.canTalk)
    }

    @Test("held with nothing said, the line stays", arguments: [nil, ""])
    func theLineStays(text: String?) async {
        let bench = Bench()
        bench.teaches()
        await bench.ask()
        bench.voice.write(text)
        await waitWhile { bench.model.phase == .submitting }
        #expect(bench.learned == 0 && bench.model.talkHint != nil)
        bench.panel.cancel()
    }

    @Test("the text comes with the keys down again: letting go cancels nothing")
    func theTextComesWithTheKeysDown() async {
        let bench = Bench()
        await bench.ask()
        bench.press()
        bench.voice.write("abre o Safari")
        await waitWhile { bench.panel.isWaitingForWords }
        bench.release(after: 1_000)
        await waitWhile { bench.closed == 0 }
        #expect(await bench.turns.said == ["abre o Safari"])
        #expect(await bench.turns.interrupts == 0)
        #expect(bench.press() == .open)
    }

    @Test("a question on the screen does not take the press: answering it would close the microphone of the request")
    func aQuestionWaitsForTheRequest() async {
        let bench = Bench()
        await bench.ask()
        #expect(bench.press(asking: true) == .none)
        bench.release(after: 1_000)
        bench.voice.write("abre o Safari")
        await waitWhile { bench.closed == 0 }
        #expect(await bench.turns.said == ["abre o Safari"])
        #expect(bench.press(asking: true) == .answer)
    }

    @Test("Escape cancels at once, with the keys down again or not", arguments: [false, true])
    func escapeStillCancels(keysDown: Bool) async {
        let bench = Bench()
        await bench.ask()
        bench.press()
        if !keysDown { bench.release(after: 1_000) }
        bench.panel.cancel()
        #expect(bench.closed == 1 && bench.model.phase == .hidden)
        if keysDown { bench.release(after: 1_000) }
        bench.voice.write("abre o Safari")
        await waitWhile { await bench.voice.stops == 0 }
        #expect(await bench.turns.said.isEmpty)
        #expect(bench.press() == .open)
    }

    @Test("with no word, the pill says so and never stays thinking", arguments: [nil, ""])
    func noWords(text: String?) async {
        let bench = Bench()
        await bench.ask()
        bench.press()
        bench.voice.write(text)
        await waitWhile { bench.model.phase == .submitting }
        #expect(bench.model.phase == .failed && !bench.panel.isWaitingForWords)
        bench.release(after: 1_000)
        #expect(bench.model.phase == .failed, "the message stays to be read")
        // From here on the shortcut is what it was: over the message it types.
        #expect(bench.press() == .none)
        bench.release(after: 100)
        #expect(bench.model.phase == .typing)
        bench.panel.cancel()
    }

    @Test("pressed again before the pill opened, and let go after it")
    func pressedAgainWhileThePillOpens() {
        let start = ContinuousClock.now
        var hold = ShortcutHold()
        #expect(hold.press(at: start, canHold: true) == .open)
        #expect(hold.release(at: start + .seconds(1)) == .none)
        #expect(hold.press(at: start + .milliseconds(1_100), canHold: false) == .none)
        #expect(hold.heldFor(at: start + .milliseconds(1_200)) == nil, "the release of the request stays when it was")
        #expect(hold.opened() == .end(.talk))
        #expect(hold.release(at: start + .seconds(2)) == .none)
        #expect(hold.release(at: start + .seconds(3)) == .passThrough)
    }

    @Test("over an empty typing field: held it talks, tapped it closes, before the pill opens and after")
    func overTheTypingField() {
        let start = ContinuousClock.now
        for opensFirst in [false, true] {
            for (length, expected) in [(100, ShortcutHold.Action.cancel), (1_000, .end(.talk))] {
                var hold = ShortcutHold()
                #expect(hold.press(at: start, canHold: true, tapCloses: true) == .open)
                if opensFirst { #expect(hold.opened() == .none) }
                let released = hold.release(at: start + .milliseconds(length))
                #expect(!opensFirst || released == expected)
                #expect(hold.isCalledOff == (!opensFirst && length == 100))
                if !opensFirst { #expect(released == .none && hold.opened() == expected) }
                // The next one is an ordinary press: a tap types again.
                #expect(hold.press(at: start + .seconds(5), canHold: true) == .open)
                _ = hold.opened()
                #expect(hold.release(at: start + .milliseconds(5_100)) == .end(.tap))
            }
        }
    }

    @Test("a tap called off before the pill opens leaves the keys free")
    func calledOffBeforeOpening() {
        let start = ContinuousClock.now
        var hold = ShortcutHold()
        _ = hold.press(at: start, canHold: true, tapCloses: true)
        _ = hold.release(at: start + .milliseconds(100))
        hold.closed()
        #expect(!hold.isHolding && !hold.isCalledOff)
        #expect(hold.press(at: start + .seconds(1), canHold: true) == .open)
    }

    @Test("listening takes the place of the typing field only with nothing written and no question")
    func whatListeningMayReplace() {
        let model = InvocationPanelModel()
        var talks = 0
        model.offerTalk(hint: nil, talk: { talks += 1 })
        #expect(!model.listensInstead)
        model.update(phase: .typing, mode: .textOnly, announcement: nil, audioLevel: 0)
        #expect(model.listensInstead)
        model.draft = "abre"
        model.talk()
        #expect(!model.listensInstead && model.offersTalk && talks == 0)
        model.draft = ""
        model.showQuestion("Qual das duas pastas?")
        #expect(!model.offersTalk)
        model.showQuestion(nil)
        model.talk()
        #expect(talks == 1)
        model.offerTalk(hint: nil, talk: nil)
        #expect(!model.offersTalk)
    }

    @Test("a call by name takes the place of the typing field with nothing written, and of a question only with its answer")
    func whatACallMayReplace() {
        let model = InvocationPanelModel()
        func gives(_ request: String?, name: String? = "Versailles", bySound: Bool = false) -> Bool {
            var call = WakeActivation(source: .wakePhrase, phrase: name, request: request)
            call.isByTheSound = bySound
            return model.givesWay(to: call, isAnswer: { $0 == "o do Caio" })
        }
        #expect(!gives("abre o Safari"), "there is no field")
        model.update(phase: .typing, mode: .textOnly, announcement: nil, audioLevel: 0)
        #expect(gives("abre o Safari") && gives("abre o Safari", name: nil, bySound: true))
        #expect(!gives("abre o Safari", name: nil), "nobody called")
        #expect(!gives(nil), "with no voice chosen the name alone opens this same field")
        model.offerTalk(hint: nil, talk: {})
        #expect(gives(nil))
        model.draft = "oi"
        #expect(!gives("abre o Safari") && !gives(nil))
        model.draft = ""
        model.showQuestion("Qual: Davi ou Caio?")
        #expect(!gives("abre o Safari") && !gives(nil) && gives("o do Caio"))
        model.showQuestion(nil)
        model.update(phase: .submitting, mode: .textOnly, announcement: nil, audioLevel: 0)
        #expect(!gives("abre o Safari"), "what was typed is running")
    }

    @Test("another key with the second press does not cancel the request")
    func anotherKeyWithTheSecondPress() {
        let start = ContinuousClock.now
        var hold = ShortcutHold()
        _ = hold.press(at: start, canHold: true)
        _ = hold.release(at: start + .seconds(1))
        _ = hold.press(at: start + .milliseconds(1_100), canHold: false)
        #expect(hold.cancel() == .none)
        #expect(hold.opened() == .end(.talk))
        #expect(hold.press(at: start + .seconds(2), canHold: false, requestWaits: true) == .none)
        #expect(hold.cancel() == .none)
    }
}
