import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime
@testable import VersaillesWindows

/// The real `WakeController`, with a microphone the test speaks into.
@Suite("The window after a request has one owner", .timeLimit(.minutes(1)))
@MainActor
struct WindowsWakeStateTests {
    private let clock = SteppedClock(), audio = ScriptedWakeAudio(), recognizer = ScriptedWakeRecognizer(), session = ScriptedPresence()
    private let wake = WindowsWakeState()
    private let shown = Locked<[Bool]>([]), opened = Locked<[String?]>([]), told = Locked(0), downloads = Locked(0)
    private let missing = Locked<WakeUnavailability?>(nil)

    init() {
        let controller = WakeController(status: wake.status, environment: .init(
            makeAudio: { [audio] in audio }, makeRecognizer: { [recognizer] in recognizer }, unavailability: { [missing] _ in missing.value },
            requestMicrophoneOpened: {}, assistantIsSpeaking: { false }, soundPlaying: { false }, clock: clock,
            download: { [downloads] _, _ in downloads.update { $0 += 1 } }), presence: session.presence)
        controller.open = { [opened] call in
            opened.update { $0.append(call.request) }
            return true
        }
        wake.hearsHere = { true }
        wake.tellHow = { [told] in told.update { $0 += 1 } }
        wake.connect(controller) { [shown] until in shown.update { $0.append(until != nil) } }
    }

    private func settings(name: Bool = false, followUp: Bool = true) -> WakeSettings {
        WakeSettings(isEnabled: name, phrases: ["Versailles"], followUpEnabled: followUp, followUpSeconds: 60, preferredLanguages: ["pt-BR"])
    }

    /// A spoken request, up to the window after it.
    private func ask() async throws {
        wake.requestStarted(opensMicrophone: true)
        await settle()
        #expect(!audio.isOpen, "the microphone of the request is the only one")
        await wake.requestEnded(goesOn: true)
        await waitWhile { clock.pending(atLeast: .milliseconds(350)) == 0 }
        clock.advance(by: .milliseconds(400))
    }

    /// The window is told of a moment before its microphone opens and its time starts to count.
    private func windowOpens() async {
        await waitWhile { shown.value.last != true || !audio.isOpen || clock.pending() == 0 }
    }

    private func settle() async { await wake.controller?.settleForTesting() }

    /// A silence, and then a voice, until the recognizer is there to write what it says.
    private func speak() async {
        let before = recognizer.sessions.value.count
        for step in 0..<1_000 where recognizer.sessions.value.count == before && audio.isOpen {
            audio.say(level: step < 40 ? 0.001 : 0.3)
            clock.advance(by: .milliseconds(20))
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    @Test("with the name off, the window opens after a spoken request and takes the listening away with it")
    func aWindowOfItsOwn() async throws {
        wake.apply(settings())
        #expect(wake.controller?.isIdle == true)
        try await ask()
        await windowOpens()
        #expect(audio.isOpen && wake.isLent)
        clock.advance(by: .seconds(61))
        await waitWhile { audio.isOpen || wake.controller?.isIdle != true }
        #expect(shown.value.last == false && !wake.isLent, "nothing listens, observes or counts any more")
    }

    @Test func theNextRequestNeedsNoShortcut() async throws {
        wake.apply(settings())
        try await ask()
        await windowOpens()
        await speak()
        recognizer.sessions.value.last?.hear("abre a calculadora")
        await waitWhile { opened.value.isEmpty }
        #expect(opened.value == ["abre a calculadora"])
        // It runs, and has a window of its own.
        try await ask()
        await windowOpens()
        #expect(audio.isOpen && wake.isLent)
    }

    /// As in the app: nothing holds back the end of a request answered in silence, and what the listening needs is looked for on the disk.
    @Test("a request that ends before the listening is there has its window, unless another one began", arguments: [false, true])
    func theListeningTakesItsTime(another: Bool) async throws {
        let (looking, found) = AsyncStream<Void>.makeStream()
        let controller = WakeController(status: wake.status, environment: .init(
            makeAudio: { [audio] in audio }, makeRecognizer: { [recognizer] in recognizer },
            unavailability: { _ in
                for await _ in looking {}
                return nil
            },
            requestMicrophoneOpened: {}, assistantIsSpeaking: { false }, soundPlaying: { false }, clock: clock, tail: MicrophoneTail(now: { 0 })),
            presence: session.presence)
        wake.connect(controller) { [shown] until in shown.update { $0.append(until != nil) } }
        wake.apply(settings())
        wake.requestStarted(opensMicrophone: true)
        let ending = Task { await wake.requestEnded(goesOn: true) }
        // The end goes as far as it can.
        for _ in 0..<1_000 { await Task.yield() }
        if another { wake.requestStarted(opensMicrophone: true) }
        found.finish()
        await ending.value
        if another {
            await settle()
            #expect(controller.requestRunning, "the end of the one before is not its end")
            #expect(!audio.isOpen && !shown.value.contains(true))
        } else {
            await windowOpens()
            #expect(audio.isOpen && wake.isLent)
        }
    }

    @Test("turned off, the window closes at once, with what was being said in it", arguments: [true, false])
    func turnedOff(name: Bool) async throws {
        wake.apply(settings(name: name))
        try await ask()
        await windowOpens()
        await speak()
        #expect(recognizer.sessions.value.count == 1, "somebody is being heard")
        wake.apply(settings(name: name, followUp: false))
        await settle()
        #expect(shown.value.last == false)
        #expect(audio.isOpen == name, "with the name on, only the name is listened to")
        recognizer.sessions.value.last?.hear("abre a calculadora")
        await settle()
        #expect(opened.value.isEmpty)
        #expect(wake.isLate(WakeActivation(source: .followUp, phrase: nil, request: "abre a calculadora")))
        #expect(!wake.isLate(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abre a calculadora")))
        var rest = WakeActivation(source: .followUp, phrase: nil, request: "e fecha o Edge")
        rest.goesOnWith = "abre a calculadora"
        #expect(!wake.isLate(rest), "its name was said with what ran at the pause")
    }

    @Test("turned off while a request runs, no window comes, and the request is left alone")
    func turnedOffMeanwhile() async throws {
        wake.apply(settings())
        wake.requestStarted(opensMicrophone: true)
        await settle()
        wake.apply(settings(followUp: false))
        #expect(wake.controller?.requestRunning == true)
        await wake.requestEnded(goesOn: true)
        await settle()
        #expect(!audio.log.value.contains("open") && wake.controller?.isIdle == true)
    }

    @Test("a tap, or a typed request, turns nothing on with the name off", arguments: [true, false])
    func nothingToWaitFor(typed: Bool) async throws {
        wake.apply(settings())
        wake.requestStarted(opensMicrophone: !typed)
        await settle()
        await wake.requestEnded(goesOn: typed)
        await settle()
        #expect(!audio.log.value.contains("open") && wake.controller?.isIdle == true && shown.value.allSatisfy { !$0 })
        #expect(told.value == 0)
    }

    @Test("after a request the person stopped the window comes with the name on, as on the Mac, and not with it off", arguments: [true, false])
    func afterAStop(name: Bool) async throws {
        wake.apply(settings(name: name))
        wake.requestStarted(opensMicrophone: true)
        await settle()
        await wake.requestEnded(goesOn: true, wasStopped: true)
        await settle()
        guard name else {
            #expect(!audio.log.value.contains("open") && wake.controller?.isIdle == true && shown.value.allSatisfy { !$0 })
            return
        }
        await waitWhile { clock.pending(atLeast: .milliseconds(350)) == 0 }
        clock.advance(by: .milliseconds(400))
        await windowOpens()
        #expect(shown.value.last == true && audio.isOpen)
    }

    @Test("the test of the name is refused with the name off, and what is said in the window after a request is still a request")
    func noTestWithTheNameOff() async throws {
        wake.apply(settings())
        wake.setTesting(true)
        await settle()
        #expect(!wake.status.isTesting && wake.testStarted == nil && wake.controller?.isIdle == true && !audio.log.value.contains("open"))
        try await ask()
        await windowOpens()
        wake.setTesting(true)
        #expect(!wake.status.isTesting, "also while the window has the listening")
        await speak()
        recognizer.sessions.value.last?.hear("abre a calculadora")
        await waitWhile { opened.value.isEmpty }
        #expect(opened.value == ["abre a calculadora"])
    }

    @Test("the name turned off ends its test, with the microphone closed")
    func theTestEndsWithTheName() async throws {
        wake.apply(settings(name: true))
        wake.setTesting(true)
        await waitWhile { !audio.isOpen }
        #expect(wake.status.isTesting && audio.isOpen)
        #expect(wake.status.takesTheShortcut())
        wake.tellTheTest(settings(name: true)) { _ in false }
        #expect(wake.voiceTest.saysNoShortcut)
        wake.status.hearing = .words("Versailles")
        for _ in 1...2 { wake.tellTheTest(settings(name: true)) { _ in false } }
        #expect(!wake.voiceTest.saysNoShortcut, "the line goes with the next words, however often it is asked")
        wake.apply(settings())
        await waitWhile { audio.isOpen || wake.controller?.isIdle != true }
        #expect(!wake.status.isTesting && wake.testStarted == nil)
        // The next window is no test either.
        try await ask()
        await windowOpens()
        clock.advance(by: .seconds(61))
        await waitWhile { audio.isOpen || wake.controller?.isIdle != true }
        #expect(!audio.isOpen && !wake.isLent)
    }

    @Test("a voice test over the open window takes it away, and nothing listens after it")
    func aVoiceTestOverTheWindow() async throws {
        wake.apply(settings())
        try await ask()
        await windowOpens()
        wake.requestStarted(opensMicrophone: true)
        await waitWhile { audio.isOpen }
        await wake.requestEnded(goesOn: false)
        await waitWhile { wake.controller?.isIdle != true }
        #expect(!audio.isOpen && !wake.isLent && shown.value.last == false && clock.pending() == 0)
    }

    @Test("with no voice model, nothing listens and none is downloaded: the shortcut is how to speak again")
    func nobodyHere() async throws {
        wake.hearsHere = { false }
        missing.value = .speechModelNotInstalled
        wake.apply(settings())
        wake.requestStarted(opensMicrophone: true)
        await settle()
        await wake.requestEnded(goesOn: true)
        await settle()
        #expect(told.value == 1 && downloads.value == 0 && !audio.log.value.contains("open"))
        #expect(wake.controller?.isIdle == true)
    }

    @Test("the recognizer that fails in the window closes it, and the pill says how to speak again")
    func itFails() async throws {
        wake.apply(settings())
        try await ask()
        await windowOpens()
        for failures in 1...2 {
            await speak()
            #expect(recognizer.sessions.value.count == failures)
            recognizer.sessions.value.last?.fail()
            await waitWhile { wake.controller?.recognizerFailures != failures && wake.isLent }
        }
        await waitWhile { told.value == 0 }
        await settle()
        #expect(!wake.isLent && opened.value.isEmpty)
        #expect(!audio.isOpen)
    }

    @Test("a microphone that does not open is no window, and with the name off it is not tried again")
    func noMicrophone() async throws {
        wake.apply(settings())
        audio.fails.value = true
        try await ask()
        await waitWhile { told.value == 0 }
        await settle()
        #expect(!wake.isLent && wake.controller?.isIdle == true && clock.pending(atLeast: .seconds(20)) == 0)
    }

    @Test("not listening notice runs once per reason after a request ends")
    func notListeningNoticeRunsOnceAfterARequest() async throws {
        var notices: [WakeUnavailability] = []
        wake.tellNotListening = { [wake] in
            if let reason = wake.notListening.reason(wake.status.unavailability, isSolvingItself: wake.status.downloadProgress != nil) {
                notices.append(reason)
                wake.notListening.wasSaid(reason)
            }
        }
        missing.value = .speechModelNotInstalled
        wake.apply(settings(name: true))
        await settle()
        #expect(notices.isEmpty, "nothing is said before a request ends")

        wake.requestStarted(opensMicrophone: false)
        await settle()
        await wake.requestEnded(goesOn: true)
        await waitWhile { clock.pending(atLeast: .milliseconds(350)) == 0 }
        clock.advance(by: .milliseconds(400))
        await waitWhile { notices.isEmpty }
        #expect(notices == [.speechModelNotInstalled])

        wake.requestStarted(opensMicrophone: false)
        await settle()
        await wake.requestEnded(goesOn: true)
        await waitWhile { clock.pending(atLeast: .milliseconds(350)) == 0 }
        clock.advance(by: .milliseconds(400))
        await settle()
        #expect(notices == [.speechModelNotInstalled], "the same reason is not repeated")
    }
}
