import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

/// "Que barulho foi esse", said in the open window, went to the model, which takes some seconds to tell whom it was for. Meanwhile
/// somebody asks for something by name.
@Suite("A call by name while the model tells whom some words were for", .serialized, .timeLimit(.minutes(5))) @MainActor
struct CallDuringTheDoubtTests {
    private let clock = SteppedClock(), audio = ScriptedWakeAudio(), recognizer = ScriptedWakeRecognizer(), presence = ScriptedPresence()

    /// Time passes until it is so, twenty seconds at most: the check after it decides.
    private func until(_ condition: () async -> Bool) async {
        for _ in 0..<1_000 {
            clock.advance(by: .milliseconds(20))
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    /// Whether the microphone that hears the name is open, with nobody speaking.
    private func rests(_ controller: WakeController) async -> Bool {
        audio.say(level: 0.001)
        switch await controller.listenerForTesting?.state {
        case .dormant?, .followUp?: return audio.isOpen
        default: return false
        }
    }

    /// Somebody says it after a silence, when there is a microphone to hear it.
    private func say(_ words: String, to controller: WakeController) async {
        await until { await rests(controller) }
        let before = recognizer.sessions.value.count
        await until {
            audio.say(level: 0.3)
            return recognizer.sessions.value.count > before
        }
        guard recognizer.sessions.value.count > before else { return }
        recognizer.sessions.value[before].hear(words)
    }

    @Test("whoever called is attended to", arguments: [
        ("que barulho foi esse", "Versailles, abre o Safari.", "abre o Safari"), ("what was that noise", "Versailles, open Safari.", "open Safari"),
    ])
    func theNameIsHeard(_ said: String, _ call: String, _ request: String) async {
        let controller = WakeController(status: WakeStatusModel(), environment: .init(
            makeAudio: { [audio] in audio }, makeRecognizer: { [recognizer] in recognizer }, unavailability: { _ in nil },
            requestMicrophoneOpened: {}, assistantIsSpeaking: { false }, soundPlaying: { false }, clock: clock), presence: presence.presence)
        var opened: [WakeActivation] = []
        // As the application does: a request takes the microphone, and of words in doubt it says nothing.
        controller.open = { [unowned controller] in
            opened.append($0)
            if $0.goesOn == nil { controller.requestStarted(opensMicrophone: false) }
            return true
        }
        controller.isForTheAssistant = { _, _ in false }
        controller.mayGoOn = { _ in true }
        controller.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 60, preferredLanguages: ["pt-BR"]))
        await controller.settleForTesting()
        // Something was asked for and done: the window is open.
        controller.requestStarted(opensMicrophone: false)
        controller.requestEnded(madeRequest: true)
        await until {
            if case .followUp? = await controller.listenerForTesting?.state { return true }
            return false
        }
        await say(said, to: controller)
        await until { !opened.isEmpty }
        #expect(opened.map(\.goesOn) == [.perhaps])
        // The model is still telling.
        await say(call, to: controller)
        await until { opened.count > 1 }
        #expect(opened.count == 2 && opened.last?.request?.hasPrefix(request) == true)
        controller.shutdown()
        await controller.settleForTesting()
    }
}
