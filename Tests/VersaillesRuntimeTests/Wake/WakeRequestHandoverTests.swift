import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

private func settings(followUp: Bool = true) -> WakeSettings {
    WakeSettings(isEnabled: true, phrases: ["Versailles", "Oi Versailles"], followUpEnabled: followUp,
                 followUpSeconds: 60, preferredLanguages: ["pt-BR"])
}

private func eventually(_ condition: () async -> Bool, timeout: Duration = SignalWait.limit) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline, !Task.isCancelled {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return await condition()
}

/// The app opened and no request came of it: a tap that typed nothing, or words in the open window that were
/// not for the assistant. That must not start another minute of open microphone.
@Suite("Wake: opened without a request")
struct WakeRequestDismissedTests {
    let clock = ManualWakeClock()

    @Test func openingWithoutARequestGoesBackToRestWithNoWindow() {
        var machine = WakeListeningMachine(settings: settings(), clock: clock)
        _ = machine.start()
        _ = machine.handle(.requestStarted)
        #expect(machine.handle(.requestDismissed) == [.startListening])
        #expect(machine.state == .dormant)
        #expect(!machine.needsTicks)
    }

    @Test func aWindowInterruptedByWordsThatWereNotARequestKeepsItsOwnDeadline() {
        var machine = WakeListeningMachine(settings: settings(), clock: clock)
        _ = machine.start()
        _ = machine.handle(.requestStarted)
        _ = machine.handle(.requestFinished)
        let until = clock.now + .seconds(60)
        clock.advance(by: .seconds(20))
        _ = machine.handle(.voiceStarted)
        _ = machine.handle(.transcript("o jogo de ontem foi bom", isFinal: true))
        #expect(machine.state == .busy)
        clock.advance(by: .seconds(1))
        #expect(machine.handle(.requestDismissed) == [.startListening, .followUpOpened(until: until)])
        #expect(machine.state == .followUp(until: until))
    }

    @Test func aWindowThatExpiredMeanwhileDoesNotComeBack() {
        var machine = WakeListeningMachine(settings: settings(), clock: clock)
        _ = machine.start()
        _ = machine.handle(.requestStarted)
        _ = machine.handle(.requestFinished)
        _ = machine.handle(.requestStarted)
        clock.advance(by: .seconds(61))
        #expect(machine.handle(.requestDismissed) == [.startListening])
        #expect(machine.state == .dormant)
    }

    @Test func aRealRequestStartsAFullWindowAndForgetsTheOldOne() {
        var machine = WakeListeningMachine(settings: settings(), clock: clock)
        _ = machine.start()
        _ = machine.handle(.requestStarted)
        _ = machine.handle(.requestFinished)
        clock.advance(by: .seconds(30))
        _ = machine.handle(.requestStarted)
        #expect(machine.handle(.requestFinished) == [.startListening, .followUpOpened(until: clock.now + .seconds(60))])
        _ = machine.handle(.endFollowUp)
        _ = machine.handle(.requestStarted)
        #expect(machine.handle(.requestDismissed) == [.startListening], "a window the person closed stays closed")
    }

    @Test func turnedOffItStaysOff() {
        var machine = WakeListeningMachine(settings: WakeSettings(isEnabled: false), clock: clock)
        _ = machine.start()
        _ = machine.handle(.requestStarted)
        #expect(machine.handle(.requestDismissed).isEmpty)
        #expect(machine.state == .disabled)
    }
}

/// The typing field is open and may wait for minutes: the name calls, as with nothing open, and only the name.
@Suite("Wake: with the typing field open")
struct WakeWhileTypingTests {
    let clock = ManualWakeClock()

    /// `after`: the field opened over an open window, this long after it did.
    private func typing(after: Duration? = nil) -> WakeListeningMachine {
        var machine = WakeListeningMachine(settings: settings(), clock: clock)
        _ = machine.start()
        if let after {
            _ = machine.handle(.requestStarted)
            _ = machine.handle(.requestFinished)
            clock.advance(by: after)
        }
        _ = machine.handle(.requestStarted)
        #expect(machine.handle(.requestIsTyped) == [.startListening], "no window: it would be in the same place as the field")
        #expect(machine.state == .dormant && !machine.needsTicks, "and only the gate runs")
        return machine
    }

    private func hear(_ text: String, _ machine: inout WakeListeningMachine) -> [WakeEffect] {
        _ = machine.handle(.voiceStarted)
        _ = machine.handle(.transcript(text, isFinal: false))
        let effects = machine.handle(.transcript(text, isFinal: true))
        return effects + machine.handle(.voiceEnded)
    }

    @Test(arguments: [("Versailles, abre o Safari", "abre o Safari"), ("Versailles, open Safari", "open Safari")])
    func theNameCalls(text: String, request: String) {
        var machine = typing()
        let call = WakeActivation(source: .wakePhrase, phrase: "Versailles", request: request)
        #expect(hear(text, &machine) == [.cancelRecognizer, .stopListening, .openVoiceMode(call)])
        #expect(machine.state == .busy)
        #expect(machine.handle(.requestIsTyped) == [.startListening], "refused, with the field still there")
        #expect(machine.state == .dormant)
    }

    @Test(arguments: ["abre o Safari", "open Safari"])
    func wordsWithoutTheNameAreNoRequest(text: String) {
        var machine = typing(after: .seconds(20))
        #expect(!hear(text, &machine).contains { if case .openVoiceMode = $0 { true } else { false } })
        #expect(machine.state == .dormant)
    }

    @Test func whatWasTypedClosesTheMicrophoneAndEndsAsAnyRequest() {
        var machine = typing()
        #expect(machine.handle(.requestStarted) == [.stopListening])
        #expect(machine.state == .busy)
        #expect(machine.handle(.requestFinished) == [.startListening, .followUpOpened(until: clock.now + .seconds(60))])
    }

    /// Typed, answered with a question, and the field closed over it: the listening is back already.
    @Test func theWindowOfARequestOpensWhenTheFieldCloses() {
        var machine = typing()
        #expect(machine.handle(.requestFinished) == [.followUpOpened(until: clock.now + .seconds(60))])
        #expect(machine.state == .followUp(until: clock.now + .seconds(60)))
    }

    @Test(arguments: [false, true]) func theWindowTheFieldInterruptedWaitsForItToClose(refusedACall: Bool) {
        let until = clock.now + .seconds(60)
        var machine = typing(after: .seconds(20))
        if refusedACall {
            _ = hear("Versailles, abre o Safari", &machine)
            #expect(machine.handle(.requestIsTyped) == [.startListening])
        }
        clock.advance(by: .seconds(20))
        #expect(machine.handle(.requestDismissed) == [.followUpOpened(until: until)], "its own deadline, and the listening is back already")
        #expect(machine.state == .followUp(until: until))
        #expect(machine.handle(.endFollowUp) == [.followUpClosed])
        #expect(machine.handle(.requestDismissed).isEmpty, "once")
    }

    @Test func aWindowThatExpiredBehindTheFieldDoesNotComeBack() {
        var machine = typing(after: .seconds(20))
        clock.advance(by: .seconds(41))
        #expect(machine.handle(.requestDismissed).isEmpty)
        #expect(machine.state == .dormant)
    }

    @Test func theFieldClosesWithoutCuttingWhatIsBeingSaid() {
        var machine = typing(after: .seconds(20))
        _ = machine.handle(.voiceStarted)
        _ = machine.handle(.transcript("Versailles, abre", isFinal: false))
        #expect(machine.handle(.requestDismissed).isEmpty)
        #expect(machine.handle(.transcript("Versailles, abre o Safari", isFinal: true))
            .contains(.openVoiceMode(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abre o Safari"))))
    }

    @Test func turnedOffWhileTypingItStaysOff() {
        var machine = typing(after: .seconds(20))
        #expect(machine.handle(.settingsChanged(WakeSettings(isEnabled: false))) == [.stopListening])
        #expect(machine.handle(.requestDismissed).isEmpty)
        #expect(machine.state == .disabled)
    }
}

/// A microphone that can fail and that records when it was told to step aside.
private final class HandoverAudio: WakeAudioSource, @unchecked Sendable {
    let log = Box<[String]>([])
    let fails = Box(false)
    private let continuation = Box<AsyncStream<WakeAudioFrame>.Continuation?>(nil)

    func startWakeListening() async throws -> AsyncStream<WakeAudioFrame> {
        if fails.value { throw VersaillesError.providerUnavailable("no device") }
        log.update { $0.append("start") }
        let (stream, continuation) = AsyncStream<WakeAudioFrame>.makeStream()
        self.continuation.value = continuation
        return stream
    }
    func stopWakeListening() async {
        log.update { $0.append("stop") }
        continuation.value?.finish()
    }
    func yieldWakeMicrophone() { log.update { $0.append("yield") } }
    func deviceGoesAway() { continuation.value?.finish() }
}

@Suite("Wake: microphone handover and reports")
struct WakeHandoverTests {
    private let audio = HandoverAudio()
    private let reports = Box<[WakeListenerReport]>([])

    private func listener(_ settings: WakeSettings = settings()) -> WakeListener {
        WakeListener(settings: settings, audio: audio, recognizer: FakeWakeRecognizer(), handler: FakeWakeHandler(),
                     locale: "pt-BR", configuration: WakeListenerConfiguration(tickInterval: nil),
                     clock: ManualWakeClock(), onReport: { [reports] report in reports.update { $0.append(report) } })
    }

    /// The shortcut: the listening stops at once, and its microphone closes only after the request's opened.
    @Test func theWakeMicrophoneClosesAfterTheRequestsOpened() async {
        let listener = listener()
        await listener.start()
        #expect(await eventually { audio.log.value == ["start"] })
        let (opened, open) = AsyncStream<Void>.makeStream()
        await listener.requestStarted(closingAfter: { for await _ in opened { return } })
        #expect(await listener.state == .busy, "the listening is over before the other microphone opens")
        try? await Task.sleep(for: .milliseconds(30))
        #expect(audio.log.value == ["start", "yield"], "still open: closing it must not delay the request")
        open.yield()
        await listener.settle()
        #expect(audio.log.value == ["start", "yield", "stop"])
        await listener.shutdown()
    }

    @Test func withoutAHandoverItClosesAtOnce() async {
        let listener = listener()
        await listener.start()
        await listener.settle()
        await listener.requestStarted()
        await listener.settle()
        #expect(audio.log.value == ["start", "stop"])
        await listener.requestDismissed()
        await listener.settle()
        #expect(audio.log.value == ["start", "stop", "start"])
        await listener.shutdown()
    }

    @Test func everyChangeOfStateIsReportedOnce() async {
        let listener = listener(settings(followUp: false))
        await listener.start()
        await listener.settle()
        await listener.requestStarted()
        await listener.requestStarted()
        await listener.requestFinished()
        await listener.shutdown()
        let states = reports.value.compactMap { report -> WakeListeningState? in
            if case .state(let state) = report { return state }
            return nil
        }
        #expect(states == [.dormant, .busy, .dormant, .disabled])
    }

    @Test func aMicrophoneThatDoesNotOpenIsReported() async {
        audio.fails.value = true
        let listener = listener()
        await listener.start()
        await listener.settle()
        #expect(reports.value.contains(.microphoneFailed))
        await listener.shutdown()
    }

    @Test func aMicrophoneThatGoesAwayIsReportedAndOneWeClosedIsNot() async {
        let listener = listener()
        await listener.start()
        await listener.settle()
        #expect(reports.value.contains(.microphoneOpened))
        audio.deviceGoesAway()
        #expect(await eventually { reports.value.contains(.microphoneFailed) })
        await listener.shutdown()

        reports.value = []
        let other = self.listener()
        await other.start()
        await other.settle()
        await other.shutdown()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(!reports.value.contains(.microphoneFailed))
    }
}

@Suite("Wake: why it cannot listen")
struct WakeUnavailabilityTextTests {
    @Test func everyReasonIsOneSentenceInBothLanguages() {
        for reason in WakeUnavailability.allCases {
            for language in ["pt-BR", "en-US"] {
                let text = WakeSettingsText.unavailable(reason, preferredLanguages: [language])
                #expect(text.hasSuffix("."))
                #expect(text.filter { $0 == "." }.count == 1, "\(text)")
            }
            #expect(WakeSettingsText.unavailable(reason, preferredLanguages: ["pt-BR"])
                != WakeSettingsText.unavailable(reason, preferredLanguages: ["en-US"]))
        }
    }
}

@Suite("Wake: how the request is marked")
struct WakeRequestOriginTests {
    @Test func theNameIsACallAndTheOpenWindowIsNot() {
        #expect(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abre o Mail").origin == .wakePhrase)
        #expect(WakeActivation(source: .followUp, phrase: "Versailles", request: "abre o Mail").origin == .wakePhrase)
        #expect(WakeActivation(source: .followUp, phrase: nil, request: "abre o Mail").origin == .openMicrophone)
        #expect(RequestOrigin.wakePhrase.isDeliberate)
    }
}
