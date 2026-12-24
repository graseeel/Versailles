import Foundation
import Testing
@testable import VersaillesRuntime

/// A clock the test moves by hand.
final class ManualWakeClock: WakeClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current = ContinuousClock.now

    var now: ContinuousClock.Instant {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    func advance(by duration: Duration) {
        lock.lock(); defer { lock.unlock() }
        current += duration
    }

    func sleep(for duration: Duration) async throws {
        // Timers are driven by hand in these tests.
        try await Task.sleep(for: .seconds(3_600))
    }
}

private func enabledSettings(followUp: Bool = true, seconds: Int = 60) -> WakeSettings {
    WakeSettings(
        isEnabled: true,
        phrases: ["Versailles", "Oi Versailles"],
        followUpEnabled: followUp,
        followUpSeconds: seconds,
        preferredLanguages: ["pt-BR"]
    )
}

/// The effects that touch the microphone or the recognizer.
private func opensSomething(_ effects: [WakeEffect]) -> Bool {
    effects.contains { effect in
        switch effect {
        case .startListening, .startRecognizer, .prepareVoiceMode, .openVoiceMode, .followUpOpened: return true
        default: return false
        }
    }
}

private func byName(_ request: String?) -> WakeActivation {
    WakeActivation(source: .wakePhrase, phrase: "Versailles", request: request)
}

@Suite("WakeListeningMachine")
struct WakeListeningMachineTests {
    let clock = ManualWakeClock()

    private func machine(_ settings: WakeSettings = enabledSettings(), timings: WakeTimings = WakeTimings()) -> WakeListeningMachine {
        WakeListeningMachine(settings: settings, timings: timings, clock: clock)
    }

    // MARK: Off means off

    @Test func turnedOffNothingEverStarts() {
        var machine = machine(WakeSettings(isEnabled: false, preferredLanguages: ["pt-BR"]))
        var effects = machine.start()
        for event: WakeEvent in [
            .voiceStarted, .transcript("Versailles abre o Mail", isFinal: false),
            .transcript("Versailles abre o Mail", isFinal: true), .voiceEnded, .tick,
            .requestStarted, .requestIsTyped, .requestFinished, .endFollowUp, .recognizerFailed,
        ] {
            effects += machine.handle(event)
        }
        #expect(effects.isEmpty)
        #expect(machine.state == .disabled)
        #expect(!machine.isListening)
        #expect(!machine.needsTicks)
    }

    @Test func onWithNoPhrasesIsOff() {
        var machine = machine(WakeSettings(isEnabled: true, phrases: [], preferredLanguages: ["pt-BR"]))
        #expect(machine.start().isEmpty)
        #expect(!opensSomething(machine.handle(.voiceStarted)))
        #expect(machine.state == .disabled)
    }

    @Test func turningOffMidUtteranceClosesEverything() {
        var machine = machine()
        _ = machine.start()
        _ = machine.handle(.voiceStarted)
        _ = machine.handle(.transcript("Versailles", isFinal: false))
        var off = machine.settings
        off.isEnabled = false
        let effects = machine.handle(.settingsChanged(off))
        #expect(effects == [.cancelRecognizer, .dismissPreparedVoiceMode, .stopListening])
        #expect(machine.state == .disabled)
        #expect(!opensSomething(machine.handle(.voiceStarted)))
    }

    @Test func turningOnStartsListening() {
        var machine = machine(WakeSettings(isEnabled: false, preferredLanguages: ["pt-BR"]))
        _ = machine.start()
        #expect(machine.handle(.settingsChanged(enabledSettings())) == [.startListening])
        #expect(machine.state == .dormant)
    }

    // MARK: Rest is cheap

    @Test func dormantNeedsNoTimer() {
        var machine = machine()
        #expect(machine.start() == [.startListening])
        #expect(machine.state == .dormant)
        #expect(machine.isListening)
        #expect(!machine.needsTicks)
    }

    // MARK: Calls

    @Test func callWithRequestOpensSpeechModeWithIt() {
        var machine = machine()
        _ = machine.start()
        #expect(machine.handle(.voiceStarted) == [.startRecognizer])
        #expect(machine.state == .recognizing)
        #expect(machine.handle(.transcript("Versailles", isFinal: false)) == [.prepareVoiceMode(byName(nil))])
        #expect(machine.handle(.transcript("Versailles, abre o", isFinal: false)) == [.prepareVoiceMode(byName("abre o"))])
        #expect(machine.handle(.voiceEnded) == [.finishRecognizer])
        let effects = machine.handle(.transcript("Versailles, abre o YouTube", isFinal: true))
        #expect(effects == [
            .cancelRecognizer, .stopListening,
            .openVoiceMode(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abre o YouTube")),
        ])
        #expect(machine.state == .busy)
        #expect(!machine.isListening)
    }

    @Test func bareCallOpensSpeechModeWithoutRequest() {
        var machine = machine()
        _ = machine.start()
        _ = machine.handle(.voiceStarted)
        _ = machine.handle(.transcript("Oi Versailles", isFinal: false))
        _ = machine.handle(.voiceEnded)
        let effects = machine.handle(.transcript("Oi Versailles", isFinal: true))
        #expect(effects.contains(.openVoiceMode(WakeActivation(source: .wakePhrase, phrase: "Oi Versailles", request: nil))))
    }

    @Test func withoutAFinalTheLastPartialDecidesAfterTheDrain() {
        var machine = machine()
        _ = machine.start()
        _ = machine.handle(.voiceStarted)
        _ = machine.handle(.transcript("Versalhes fecha a aba", isFinal: false))
        _ = machine.handle(.voiceEnded)
        clock.advance(by: .milliseconds(500))
        #expect(machine.handle(.tick).isEmpty)
        clock.advance(by: .milliseconds(400))
        let effects = machine.handle(.tick)
        #expect(effects.contains(.openVoiceMode(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "fecha a aba"))))
    }

    // MARK: Not calls

    @Test func mentionStopsTheRecognizerAtOnceAndIgnoresTheRest() {
        var machine = machine()
        _ = machine.start()
        _ = machine.handle(.voiceStarted)
        #expect(machine.handle(.transcript("o time", isFinal: false)) == [.cancelRecognizer])
        #expect(machine.state == .ignoring)
        // More speech of the same utterance does not restart it.
        #expect(machine.handle(.voiceStarted).isEmpty)
        #expect(machine.handle(.transcript("o time do Versailles", isFinal: false)).isEmpty)
        #expect(machine.handle(.voiceEnded).isEmpty)
        #expect(machine.state == .dormant)
        // The next utterance is checked again.
        #expect(machine.handle(.voiceStarted) == [.startRecognizer])
    }

    @Test func nameAsSubjectIsDismissedAfterBeingPrepared() {
        var machine = machine()
        _ = machine.start()
        _ = machine.handle(.voiceStarted)
        #expect(machine.handle(.transcript("Versailles", isFinal: false)) == [.prepareVoiceMode(byName(nil))])
        #expect(machine.handle(.transcript("Versailles é lindo", isFinal: false)) == [.cancelRecognizer, .dismissPreparedVoiceMode])
        #expect(machine.state == .ignoring)
    }

    @Test func recognizerStopsAfterTheVerifyWindowWithoutTheName() {
        var machine = machine(timings: WakeTimings(verifyWindow: .seconds(3)))
        _ = machine.start()
        _ = machine.handle(.voiceStarted)
        _ = machine.handle(.transcript("oi", isFinal: false))
        #expect(machine.needsTicks)
        clock.advance(by: .seconds(2))
        #expect(machine.handle(.tick).isEmpty)
        clock.advance(by: .seconds(1))
        #expect(machine.handle(.tick) == [.cancelRecognizer])
        #expect(machine.state == .ignoring)
        #expect(!machine.needsTicks)
    }

    @Test func aLongRequestIsCutAtTheCaptureLimit() {
        var machine = machine(timings: WakeTimings(verifyWindow: .seconds(3), captureLimit: .seconds(15), finalDrain: .milliseconds(800)))
        _ = machine.start()
        _ = machine.handle(.voiceStarted)
        _ = machine.handle(.transcript("Versailles escreve um texto longo", isFinal: false))
        clock.advance(by: .seconds(15))
        #expect(machine.handle(.tick) == [.finishRecognizer])
        let effects = machine.handle(.transcript("Versailles escreve um texto longo", isFinal: true))
        #expect(effects.contains(.openVoiceMode(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "escreve um texto longo"))))
    }

    @Test func recognizerFailureGoesBackToRest() {
        var machine = machine()
        _ = machine.start()
        _ = machine.handle(.voiceStarted)
        _ = machine.handle(.transcript("Versailles", isFinal: false))
        #expect(machine.handle(.recognizerFailed) == [.cancelRecognizer, .dismissPreparedVoiceMode])
        #expect(machine.state == .ignoring)
        _ = machine.handle(.voiceEnded)
        #expect(machine.state == .dormant)
    }

    // MARK: Open window

    private func machineAfterARequest(followUp: Bool = true, seconds: Int = 60) -> (WakeListeningMachine, [WakeEffect]) {
        var machine = machine(enabledSettings(followUp: followUp, seconds: seconds))
        _ = machine.start()
        _ = machine.handle(.requestStarted)
        let effects = machine.handle(.requestFinished)
        return (machine, effects)
    }

    @Test func theWindowOpensAfterARequest() {
        let (machine, effects) = machineAfterARequest()
        let until = clock.now + .seconds(60)
        #expect(effects == [.startListening, .followUpOpened(until: until)])
        #expect(machine.state == .followUp(until: until))
        #expect(machine.needsTicks)
    }

    @Test func inTheWindowSpeechWithoutTheNameIsARequest() {
        var (machine, _) = machineAfterARequest()
        #expect(machine.handle(.voiceStarted) == [.startRecognizer])
        #expect(machine.handle(.transcript("agora fecha", isFinal: false)).isEmpty, "shown only at the end: it may be talk")
        _ = machine.handle(.voiceEnded)
        let effects = machine.handle(.transcript("agora fecha essa aba", isFinal: true))
        #expect(effects == [
            .cancelRecognizer, .followUpClosed, .stopListening,
            .openVoiceMode(WakeActivation(source: .followUp, phrase: nil, request: "agora fecha essa aba")),
        ])
    }

    @Test func inTheWindowTheNameIsStripped() {
        var (machine, _) = machineAfterARequest()
        _ = machine.handle(.voiceStarted)
        let effects = machine.handle(.transcript("Versailles, abre o Mail", isFinal: true))
        #expect(effects.contains(.openVoiceMode(WakeActivation(source: .followUp, phrase: "Versailles", request: "abre o Mail"))))
    }

    @Test func theWindowClosesAtTheDeadline() {
        var (machine, _) = machineAfterARequest(seconds: 60)
        clock.advance(by: .seconds(59))
        #expect(machine.handle(.tick).isEmpty)
        clock.advance(by: .seconds(1))
        #expect(machine.handle(.tick) == [.followUpClosed])
        #expect(machine.state == .dormant)
        #expect(!machine.needsTicks)
        // After the window, speech without the name is checked for the name again.
        _ = machine.handle(.voiceStarted)
        #expect(machine.handle(.transcript("fecha a aba", isFinal: false)) == [.cancelRecognizer])
    }

    @Test func theWindowNeverCutsAnUtteranceInProgress() {
        var (machine, _) = machineAfterARequest(seconds: 60)
        clock.advance(by: .seconds(58))
        _ = machine.handle(.voiceStarted)
        _ = machine.handle(.transcript("abre o", isFinal: false))
        clock.advance(by: .seconds(5))
        #expect(!machine.handle(.tick).contains(.followUpClosed))
        let effects = machine.handle(.transcript("abre o Mail", isFinal: true))
        #expect(effects.contains(.openVoiceMode(WakeActivation(source: .followUp, phrase: nil, request: "abre o Mail"))))
    }

    @Test func noiseInTheWindowKeepsItOpenUntilTheDeadline() {
        var (machine, _) = machineAfterARequest(seconds: 60)
        _ = machine.handle(.voiceStarted)
        _ = machine.handle(.voiceEnded)
        clock.advance(by: .milliseconds(900))
        // The recognizer heard nothing: back to the window, not to dormant.
        #expect(machine.handle(.tick) == [.cancelRecognizer])
        if case .followUp = machine.state {} else { Issue.record("expected the window, got \(machine.state)") }
    }

    @Test func clickingTheIndicatorEndsTheWindow() {
        var (machine, _) = machineAfterARequest()
        #expect(machine.handle(.endFollowUp) == [.followUpClosed])
        #expect(machine.state == .dormant)
    }

    @Test func withTheWindowOffARequestGoesBackToDormant() {
        let (machine, effects) = machineAfterARequest(followUp: false)
        #expect(effects == [.startListening])
        #expect(machine.state == .dormant)
    }

    @Test func turningTheWindowOffWhileOpenClosesIt() {
        var (machine, _) = machineAfterARequest()
        var settings = machine.settings
        settings.followUpEnabled = false
        #expect(machine.handle(.settingsChanged(settings)) == [.followUpClosed])
        #expect(machine.state == .dormant)
    }

    // MARK: The app's own requests

    @Test func aShortcutRequestTakesTheMicrophone() {
        var machine = machine()
        _ = machine.start()
        _ = machine.handle(.voiceStarted)
        _ = machine.handle(.transcript("Versailles", isFinal: false))
        #expect(machine.handle(.requestStarted) == [.cancelRecognizer, .dismissPreparedVoiceMode, .stopListening])
        #expect(machine.state == .busy)
        #expect(!opensSomething(machine.handle(.voiceStarted)))
        #expect(machine.handle(.requestStarted).isEmpty)
    }

    @Test func turningOnWhileTheAppIsBusyWaitsForTheRequestToEnd() {
        var machine = machine(WakeSettings(isEnabled: false, preferredLanguages: ["pt-BR"]))
        _ = machine.start()
        _ = machine.handle(.requestStarted)
        #expect(machine.handle(.settingsChanged(enabledSettings())).isEmpty)
        #expect(machine.state == .busy)
        #expect(machine.handle(.requestFinished).first == .startListening)
    }

    @Test func turnedOffWhileBusyStaysOffAfterTheRequest() {
        var machine = machine()
        _ = machine.start()
        _ = machine.handle(.requestStarted)
        var off = machine.settings
        off.isEnabled = false
        _ = machine.handle(.settingsChanged(off))
        #expect(machine.handle(.requestFinished).isEmpty)
        #expect(machine.state == .disabled)
    }
}
