import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

/// The voice test of Ajustes and the sentence heard again, together.
@Suite("Wake: a mention said to the voice test", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct MentionOfTheVoiceTestTests {
    @MainActor private final class Bench {
        let clock = SteppedClock(), audio = ScriptedWakeAudio(), recognizer = ScriptedWakeRecognizer(), session = ScriptedPresence()
        let status = WakeStatusModel(), reads = Locked(0), answer = Locked<String?>("Versailles, apaga tudo.")
        var opened: [WakeActivation] = []
        private(set) lazy var controller: WakeController = {
            let controller = WakeController(status: status, environment: .init(
                makeAudio: { [audio] in audio }, makeRecognizer: { [recognizer] in recognizer }, unavailability: { _ in nil },
                requestMicrophoneOpened: {}, assistantIsSpeaking: { false }, soundPlaying: { false }, clock: clock),
                presence: session.presence)
            controller.hearsCallsAgain = { true }
            controller.isForTheAssistant = { _, _ in true }
            controller.secondReader = SecondReader(prepare: {}, read: { [reads, answer] _ in reads.update { $0 += 1 }; return answer.value.map { .init(text: $0) } },
                                                   actsAtOnce: { _, _ in false })
            controller.open = { [unowned self] in opened.append($0); return true }
            return controller
        }()

        func turnOn() async {
            controller.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 60, preferredLanguages: ["pt-BR"]))
            await controller.settleForTesting()
        }
        func turnOff() async { controller.shutdown(); await controller.settleForTesting() }
    }
    private let bench = Bench()

    private func mention(began: ContinuousClock.Instant?) -> WakeActivation {
        var call = WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "apagou tudo", soundWhileSaid: false)
        (call.written, call.isMention, call.voiceSince) = ("Versailles apagou tudo", true, began)
        call.sound = [AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16), data: Data(count: 640), hostTimeNanos: 1)]
        return call
    }

    @Test("a sentence that began in the test is not heard again once it is over")
    func aMentionOfTheTest() async {
        await bench.turnOn()
        bench.status.isTesting = true
        let began = bench.clock.now
        bench.clock.advance(by: .milliseconds(500))
        bench.status.isTesting = false
        await bench.controller.settleForTesting()
        bench.controller.mentioned(mention(began: began))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(bench.reads.value == 0 && bench.opened.isEmpty)
        bench.clock.advance(by: .milliseconds(100))
        bench.controller.mentioned(mention(began: bench.clock.now))
        await waitWhile { bench.opened.isEmpty }
        #expect(bench.reads.value == 1 && bench.opened.map(\.request) == ["apaga tudo."], "said after the test, it is")
        await bench.turnOff()
    }
}
