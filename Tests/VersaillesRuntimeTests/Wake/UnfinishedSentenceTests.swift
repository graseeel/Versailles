import Foundation
import Testing
@testable import VersaillesRuntime

@Suite("A sentence that stopped in the middle, in the open window")
struct UnfinishedSentenceTests {
    private let clock = ManualWakeClock()

    private func inTheWindow() -> WakeListeningMachine {
        var machine = WakeListeningMachine(
            settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 60, preferredLanguages: ["pt-BR"]),
            clock: clock)
        _ = machine.start()
        _ = machine.handle(.requestStarted)
        _ = machine.handle(.requestFinished)
        return machine
    }

    private func request(_ effects: [WakeEffect]) -> String? {
        effects.lazy.compactMap { if case let .openVoiceMode(call) = $0 { call.request } else { nil } }.first
    }

    /// `text` said and ended by silence; what its final text brings.
    private func say(_ text: String, to machine: inout WakeListeningMachine) -> [WakeEffect] {
        _ = machine.handle(.voiceStarted)
        clock.advance(by: .milliseconds(600))
        #expect(machine.handle(.voiceEnded) == [.finishRecognizer])
        clock.advance(by: .milliseconds(200))
        return machine.handle(.transcript(text, isFinal: true))
    }

    @Test("who stopped to think goes on in the same request", arguments: [("Vai pro", "Vai pro meio do vídeo"), ("Go to the", "Go to the middle of the video")])
    func theRestIsHeard(start: String, whole: String) {
        var machine = inTheWindow()
        let again = say(start, to: &machine)
        #expect(again.first == .cancelRecognizer)
        #expect(again.contains { if case .startRecognizerFrom = $0 { true } else { false } })
        #expect(request(again) == nil)
        clock.advance(by: .milliseconds(700))
        #expect(machine.handle(.tick).isEmpty)
        #expect(machine.handle(.voiceStarted).isEmpty)
        clock.advance(by: .milliseconds(1_000))
        #expect(machine.handle(.tick).isEmpty)
        #expect(machine.handle(.voiceEnded) == [.finishRecognizer])
        #expect(request(machine.handle(.transcript(whole, isFinal: true))) == whole)
    }

    @Test func whoFinishedWaitsForNothing() {
        for whole in ["Vai pro meio", "Pausa o vídeo", "Go to the middle", "turn it on", "Fecha essa", "Clica no A", "Por quê?", "Manda"] {
            var machine = inTheWindow()
            #expect(request(say(whole, to: &machine)) == whole)
        }
    }

    @Test func whoDoesNotGoOnIsHeardAsBefore() {
        for fails in [false, true] {
            var machine = inTheWindow()
            _ = say("Vai pro", to: &machine)
            clock.advance(by: .milliseconds(1_100))
            #expect(request(machine.handle(fails ? .recognizerFailed : .tick)) == "Vai pro")
        }
    }

    @Test("a second reading that writes less, or nothing, takes no word away", arguments: ["", "Vai"])
    func knownWordsStay(second: String) {
        var machine = inTheWindow()
        _ = say("Vai pro", to: &machine)
        _ = machine.handle(.voiceStarted)
        clock.advance(by: .milliseconds(300))
        _ = machine.handle(.voiceEnded)
        #expect(request(machine.handle(.transcript(second, isFinal: true))) == "Vai pro")
    }

    @Test func itWaitsOnce() {
        var machine = inTheWindow()
        _ = say("Vai pro", to: &machine)
        _ = machine.handle(.voiceStarted)
        clock.advance(by: .milliseconds(500))
        _ = machine.handle(.voiceEnded)
        #expect(request(machine.handle(.transcript("Vai pro meio do", isFinal: true))) == "Vai pro meio do")
    }

    @Test func overASoundThatGoesOnTheTextWaitsLonger() {
        for (text, waits) in [("Vai pro", true), ("Vai pro meio", false)] {
            var machine = inTheWindow()
            _ = machine.handle(.voiceStarted)
            _ = machine.handle(.transcript(text, isFinal: false))
            clock.advance(by: .milliseconds(1_400))
            #expect(machine.handle(.tick) == (waits ? [] : [.finishRecognizer]))
            clock.advance(by: .milliseconds(1_200))
            if waits { #expect(machine.handle(.tick) == [.finishRecognizer]) }
        }
    }
}
