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
            hold.press(at: time, canHold: !panel.isActive, canAnswer: asking, requestWaits: panel.isWaitingForWords)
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
