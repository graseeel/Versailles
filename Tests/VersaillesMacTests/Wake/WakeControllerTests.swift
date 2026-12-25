import AppKit
import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime
@testable import VersaillesMac

@Suite("Wake: life cycle in the app", .serialized, .timeLimit(.minutes(3)))
@MainActor
struct WakeControllerTests {
    @MainActor private final class Bench {
        let clock = SteppedClock()
        let audio = ScriptedWakeAudio()
        let recognizer = ScriptedWakeRecognizer()
        let session = ScriptedPresence()
        let status = WakeStatusModel()
        let made = Locked(0)
        let reason = Locked<WakeUnavailability?>(nil)
        let speaking = Locked(false)
        let playing = Locked<Bool?>(false)
        let playbackReads = Locked(0)
        let downloads = Locked<[AsyncThrowingStream<Double, any Error>.Continuation]>([])
        var whileReadingPlayback: () -> Void = {}
        let requestMicrophone = AsyncStream<Void>.makeStream()
        var opened: [WakeActivation] = []
        var accepts = true
        var windows: [Bool] = []
        var left = 0
        var tail: MicrophoneTail?
        let time = Locked<UInt64>(5_000_000_000)
        private(set) lazy var controller: WakeController = {
            let controller = WakeController(status: status, environment: .init(
                makeAudio: { [audio, made] in made.update { $0 += 1 }; return audio },
                makeRecognizer: { [recognizer, made] in made.update { $0 += 1 }; return recognizer },
                unavailability: { [reason] _ in reason.value },
                requestMicrophoneOpened: { [stream = requestMicrophone.stream] in for await _ in stream { return } },
                assistantIsSpeaking: { [speaking] in speaking.value },
                soundPlaying: { [unowned self] in
                    playbackReads.update { $0 += 1 }
                    await MainActor.run { whileReadingPlayback() }
                    return playing.value
                },
                clock: clock, tail: tail,
                download: { [downloads] _, progress in
                    let (parts, next) = AsyncThrowingStream<Double, any Error>.makeStream()
                    downloads.update { $0.append(next) }
                    for try await part in parts { progress(part) }
                }), presence: session.presence)
            controller.open = { [unowned self] in
                guard accepts else { return false }
                opened.append($0)
                return true
            }
            controller.windowChanged = { [unowned self] in windows.append($0 != nil) }
            controller.personLeft = { [unowned self] in left += 1 }
            return controller
        }()

        func turnOn() async {
            controller.apply(on)
            await controller.settleForTesting()
        }
        /// The microphones are joined, as in the app.
        func joinMicrophones() -> MicrophoneTail {
            let tail = MicrophoneTail(now: { [time] in time.value })
            self.tail = tail
            return tail
        }
        /// Lets the wait after a request start, and time pass for it.
        func afterSpeech() async {
            await waitWhile { clock.pending(atLeast: .milliseconds(350)) == 0 }
            clock.advance(by: .milliseconds(400))
        }
    }

    private static let on = WakeSettings(isEnabled: true, phrases: ["Versailles", "Oi Versailles"], followUpEnabled: true,
                                         followUpSeconds: 60, preferredLanguages: ["pt-BR"])
    private let bench = Bench()
    private var controller: WakeController { bench.controller }

    // MARK: Off

    @Test func offMakesNothingAtAll() async {
        controller.apply(WakeSettings(isEnabled: false))
        #expect(controller.isIdle, "no listener, observer, timer or task, not even for a moment")
        controller.requestStarted(opensMicrophone: true)
        controller.requestIsTyped()
        controller.requestEnded(madeRequest: true)
        controller.refresh()
        #expect(controller.isIdle)
        #expect(bench.made.value == 0, "neither the microphone nor the recognizer was even created")
        #expect(bench.audio.log.value.isEmpty)
        #expect(!bench.session.presence.isObserving)
        #expect(bench.clock.pending() == 0)
    }

    @Test func turningOffReleasesEverythingAtOnce() async {
        await bench.turnOn()
        #expect(bench.audio.isOpen)
        #expect(bench.clock.pending() == 0, "resting there is no timer, only the microphone's level")
        weak let listener = controller.listenerForTesting
        #expect(listener != nil)
        controller.apply(WakeSettings(isEnabled: false))
        await controller.settleForTesting()
        #expect(bench.audio.log.value == ["open", "close"])
        await waitWhile { !controller.isIdle || listener != nil }
        #expect(controller.isIdle)
        #expect(listener == nil, "nothing keeps the listener alive")
        #expect(bench.clock.pending() == 0)
    }

    @Test func turningOffInTheOpenWindowEndsItsTimerToo() async {
        await bench.turnOn()
        controller.requestStarted(opensMicrophone: false)
        controller.requestEnded(madeRequest: true)
        await bench.afterSpeech()
        await waitWhile { bench.windows != [true] }
        controller.apply(WakeSettings(isEnabled: false))
        await controller.settleForTesting()
        await waitWhile { !controller.isIdle || bench.clock.pending() > 0 }
        #expect(controller.isIdle)
        #expect(bench.clock.pending() == 0)
        #expect(!bench.audio.isOpen)
        #expect(bench.windows == [true, false], "the indicator leaves with it")
    }

    // MARK: Ajustes

    @Test func theSwitchInAjustesTakesEffectAtOnce() async {
        _ = controller
        bench.status.settingsChanged(Self.on)
        await controller.settleForTesting()
        #expect(bench.audio.isOpen)
        bench.status.settingsChanged(WakeSettings(isEnabled: false))
        await controller.settleForTesting()
        #expect(!bench.audio.isOpen)
    }

    @Test(arguments: [WakeUnavailability.microphonePermission, .speechModelNotInstalled])
    func withoutWhatItNeedsItSaysWhyAndOpensNothing(reason: WakeUnavailability) async {
        bench.reason.value = reason
        await bench.turnOn()
        #expect(bench.status.unavailability == reason)
        #expect(bench.made.value == 0)
        // Solved outside; the person comes back to the app.
        bench.reason.value = nil
        bench.status.refresh()
        await controller.settleForTesting()
        #expect(bench.status.unavailability == nil)
        #expect(bench.audio.isOpen)
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func aMicrophoneThatFailsIsShownAndTriedAgainLater() async {
        bench.audio.fails.value = true
        await bench.turnOn()
        await waitWhile { bench.status.unavailability == nil }
        #expect(bench.status.unavailability == .microphoneUnavailable)
        await waitWhile { bench.clock.pending(atLeast: .seconds(29)) == 0 }
        bench.audio.fails.value = false
        bench.clock.advance(by: .seconds(30))
        await waitWhile { !bench.audio.isOpen || bench.status.unavailability != nil }
        #expect(bench.audio.isOpen)
        #expect(bench.status.unavailability == nil)
        #expect(bench.clock.pending() == 0, "listening again: no more retries")
        controller.shutdown()
        await controller.settleForTesting()
    }

    // MARK: The speech model

    @Test func turningItOnDownloadsTheMissingModelAndThenListens() async throws {
        bench.reason.value = .speechModelNotInstalled
        await bench.turnOn()
        await waitWhile { bench.downloads.value.isEmpty }
        #expect(bench.status.downloadProgress == 0 && bench.status.unavailability == .speechModelNotInstalled)
        let download = try #require(bench.downloads.value.first)
        download.yield(0.5)
        await waitWhile { bench.status.downloadProgress != 0.5 }
        #expect(bench.status.downloadProgress == 0.5)
        bench.reason.value = nil
        download.finish()
        await waitWhile { !bench.audio.isOpen }
        #expect(bench.audio.isOpen)
        #expect(bench.status.unavailability == nil && bench.status.downloadProgress == nil && bench.status.downloadProblem == nil)
        controller.shutdown()
        await controller.settleForTesting()
        #expect(controller.isIdle)
    }

    @Test func aDownloadThatFailsSaysWhyAndIsNotRepeatedByItself() async throws {
        bench.reason.value = .speechModelNotInstalled
        await bench.turnOn()
        await waitWhile { bench.downloads.value.isEmpty }
        try #require(bench.downloads.value.first).finish(throwing: URLError(.notConnectedToInternet))
        await waitWhile { bench.status.downloadProblem == nil }
        #expect(bench.status.downloadProblem == .offline && bench.status.downloadProgress == nil)
        // The app in front again, the screen locked and back: nobody asked.
        controller.refresh()
        bench.status.settingsChanged(Self.on)
        await controller.settleForTesting()
        #expect(bench.downloads.value.count == 1 && bench.clock.pending() == 0)
        bench.status.tryAgain()
        await waitWhile { bench.downloads.value.count < 2 }
        #expect(bench.downloads.value.count == 2 && bench.status.downloadProblem == nil)
        // Turned off: the download stops, and nothing is left of it.
        controller.apply(WakeSettings(isEnabled: false))
        await controller.settleForTesting()
        #expect(bench.status.downloadProgress == nil && controller.isIdle)
    }

    @Test func offNeverAsksForTheModel() async {
        bench.reason.value = .speechModelNotInstalled
        controller.apply(WakeSettings(isEnabled: false))
        bench.status.tryAgain()
        bench.status.refresh()
        bench.status.speechLanguageChanged()
        await controller.settleForTesting()
        #expect(bench.downloads.value.isEmpty && controller.isIdle)
    }

    @Test(arguments: [(URLError(.timedOut) as NSError, WakeDownloadProblem.offline),
                      (NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError), .noSpace),
                      (NSError(domain: "Speech", code: 1, userInfo: [NSUnderlyingErrorKey: URLError(.cannotFindHost) as NSError]), .offline),
                      (NSError(domain: "Speech", code: 1), .failed)])
    func whyADownloadFailed(error: NSError, problem: WakeDownloadProblem) {
        #expect(WakeController.problem(of: error) == problem)
    }

    // MARK: A recognizer that fails

    /// After a silence, speaks until the recognizer was started once more.
    private func speakAgain() async {
        let before = bench.recognizer.sessions.value.count
        for _ in 0..<2_000 where await controller.listenerForTesting?.state != .dormant {
            bench.audio.say(level: 0.001)
            bench.clock.advance(by: .milliseconds(20))
            try? await Task.sleep(for: .milliseconds(1))
        }
        for _ in 0..<2_000 where bench.recognizer.sessions.value.count == before {
            bench.audio.say(level: 0.3)
            bench.clock.advance(by: .milliseconds(20))
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    private func failOnce() async {
        let failures = controller.recognizerFailures
        await speakAgain()
        bench.recognizer.sessions.value.last?.fail()
        await waitWhile { controller.recognizerFailures == failures }
    }

    @Test func aRecognizerThatFailsTwiceIsShownAndTriedAgainLaterAndLater() async throws {
        await bench.turnOn()
        await failOnce()
        #expect(bench.status.unavailability == nil, "once may be chance")
        await failOnce()
        #expect(bench.status.unavailability == .recognizerFailed)
        await waitWhile { bench.clock.pending(atLeast: .seconds(4)) == 0 }
        let made = bench.made.value
        bench.clock.advance(by: .seconds(5))
        await waitWhile { bench.made.value == made }
        await controller.settleForTesting()
        #expect(bench.audio.isOpen && bench.status.unavailability == .recognizerFailed, "still failing until it writes something")
        await failOnce()
        await waitWhile { bench.clock.pending(atLeast: .seconds(29)) == 0 }
        #expect(bench.clock.pending(atLeast: .seconds(29)) == 1, "waits longer each time")
        bench.clock.advance(by: .seconds(30))
        await controller.settleForTesting()
        await speakAgain()
        bench.recognizer.sessions.value.last?.hear("oi", isFinal: false)
        await waitWhile { bench.status.unavailability != nil }
        #expect(bench.status.unavailability == nil && controller.recognizerFailures == 0)
        controller.shutdown()
        await controller.settleForTesting()
        #expect(controller.isIdle)
    }

    @Test func whileItWaitsNoVoiceReachesTheRecognizerWhateverHappens() async {
        await bench.turnOn()
        await failOnce()
        await failOnce()
        await waitWhile { bench.audio.isOpen }
        let tries = bench.recognizer.sessions.value.count, made = bench.made.value
        // The app in front again, another setting, the screen locked and unlocked.
        controller.refresh()
        controller.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        bench.clock.advance(by: .seconds(3))
        controller.refresh()
        for _ in 0..<50 {
            bench.audio.say(level: 0.001)
            bench.audio.say(level: 0.3)
            await controller.settleForTesting()
        }
        #expect(bench.recognizer.sessions.value.count == tries && bench.made.value == made && !bench.audio.isOpen)
        #expect(bench.status.unavailability == .recognizerFailed)
        // What was left of the 5 s, not 5 s more.
        await waitWhile { bench.clock.pending() == 0 }
        bench.clock.advance(by: .seconds(2))
        await waitWhile { !bench.audio.isOpen }
        await failOnce()
        await waitWhile { bench.audio.isOpen }
        bench.status.tryAgain()
        await controller.settleForTesting()
        await waitWhile { !bench.audio.isOpen }
        #expect(bench.audio.isOpen, "whoever asks does not wait")
        controller.shutdown()
        await controller.settleForTesting()
        #expect(controller.isIdle)
    }

    @Test func lookingAgainAtAMicrophoneThatFailedOpensIt() async {
        bench.audio.fails.value = true
        await bench.turnOn()
        await waitWhile { bench.status.unavailability == nil }
        bench.audio.fails.value = false
        bench.status.refresh()
        await controller.settleForTesting()
        await waitWhile { !bench.audio.isOpen }
        #expect(bench.audio.isOpen, "the warning never goes away with the microphone still closed")
        controller.shutdown()
        await controller.settleForTesting()
    }

    // MARK: What the screen is told

    @Test func whatTheWindowSetsAsideSaysWhy() async {
        controller.isForTheAssistant = { _, _ in false }
        await bench.turnOn()
        await controller.called(WakeActivation(source: .followUp, phrase: nil, request: "o jogo de ontem foi bom"))
        #expect(bench.status.hearing == .setAside("o jogo de ontem foi bom", .notARequest))
        bench.playing.value = true
        await controller.called(WakeActivation(source: .followUp, phrase: nil, request: "abre as Notas"))
        #expect(bench.status.hearing == .setAside("abre as Notas", .soundPlaying))
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func aCallShownBeginsOnceHoweverManyWordsFollow() async {
        var began = 0, heard = 0
        controller.callBegan = { began += 1 }
        controller.callHeard = { _ in heard += 1 }
        await bench.turnOn()
        #expect(began == 0, "nothing before the name")
        for request in [nil, "abre", "abre o YouTube"] {
            controller.calling(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: request, soundWhileSaid: false))
        }
        #expect(began == 1 && heard == 3)
        controller.notCalling()
        controller.calling(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: nil, soundWhileSaid: false))
        #expect(began == 2)
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func theTestHearsAndDoesNothing() async {
        var shown = 0
        controller.callHeard = { _ in shown += 1 }
        controller.callBegan = { shown += 1 }
        bench.status.isTesting = true
        await bench.turnOn()
        let call = WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abre o YouTube", soundWhileSaid: false)
        controller.calling(call)
        await controller.called(call)
        #expect(bench.opened.isEmpty && shown == 0)
        await controller.settleForTesting()
        #expect(!controller.requestRunning)
        bench.status.isTesting = false
        await controller.called(call)
        #expect(bench.opened.count == 1)
        controller.shutdown()
        await controller.settleForTesting()
    }

    /// The window closed, "Encerrar" or the end of the minute, before the last words are written.
    @Test("what was being said when the test ended is still of the test", arguments: [false, true])
    func theTestEndsInTheMiddleOfASentence(listenerKnew: Bool) async throws {
        await bench.turnOn()
        bench.status.isTesting = true
        if listenerKnew { await controller.settleForTesting() }
        await speakAgain()
        let session = try #require(bench.recognizer.sessions.value.last)
        bench.status.isTesting = false
        var shown = 0
        controller.callHeard = { _ in shown += 1 }
        session.hear("Versailles, apaga", isFinal: false)
        session.hear("Versailles, apaga tudo.")
        await waitWhile { await controller.listenerForTesting?.state == .recognizing }
        await controller.settleForTesting()
        #expect(bench.opened.isEmpty && shown == 0)
        #expect(!controller.requestRunning && bench.status.hearing == .quiet)
        // The next sentence is a call as always, and says how loud it was.
        await speakAgain()
        for _ in 0..<40 { bench.audio.say(level: 0.3) }
        await waitWhile { await controller.listenerForTesting?.levels.loudestVoice != 0.3 }
        try #require(bench.recognizer.sessions.value.last).hear("Versailles, abre o Safari.")
        await waitWhile { bench.opened.isEmpty }
        #expect(bench.opened.first?.request?.hasPrefix("abre o Safari") == true)
        controller.shutdown()
        await controller.settleForTesting()
    }

    /// The window is closed, and something is heard before the final text.
    @Test("a noise after the test does not make its sentence a request", arguments: [(Float(0.3), 10), (0.03, 7), (0.015, 10)])
    func aNoiseAfterTheTest(level: Float, steps: Int) async throws {
        func hear(_ level: Float, for steps: Int) async {
            for _ in 0..<steps {
                bench.audio.say(level: level)
                try? await Task.sleep(for: .milliseconds(1))
                bench.clock.advance(by: .milliseconds(20))
            }
        }
        await bench.turnOn()
        bench.status.isTesting = true
        await controller.settleForTesting()
        await waitWhile {
            bench.audio.say(level: 0.3)
            bench.clock.advance(by: .milliseconds(20))
            return bench.recognizer.sessions.value.isEmpty
        }
        let session = try #require(bench.recognizer.sessions.value.last)
        session.hear("Versailles, apaga", isFinal: false)
        await waitWhile { bench.status.hearing != .words("Versailles, apaga") }
        await hear(0.001, for: 30)
        bench.status.isTesting = false
        await controller.settleForTesting()
        await hear(level, for: steps)
        session.hear("Versailles, apaga tudo.")
        await waitWhile { await controller.listenerForTesting?.state == .recognizing }
        await controller.settleForTesting()
        #expect(bench.opened.isEmpty)
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func theShortcutBelongsToTheTestWhileItIsOn() {
        #expect(!bench.status.takesTheShortcut() && bench.status.shortcutPresses == 0)
        bench.status.isTesting = true
        #expect(bench.status.takesTheShortcut() && bench.status.takesTheShortcut())
        #expect(bench.status.shortcutPresses == 2)
        bench.status.isTesting = false
        #expect(bench.status.shortcutPresses == 0 && !bench.status.takesTheShortcut())
    }

    // MARK: The call

    @Test func callingByNameOpensWithTheRestOfTheSentence() async throws {
        await bench.turnOn()
        // The gate measures how long the voice lasts.
        await waitWhile {
            bench.audio.say(level: 0.3)
            bench.clock.advance(by: .milliseconds(20))
            return bench.recognizer.sessions.value.isEmpty
        }
        try #require(bench.recognizer.sessions.value.first).hear("Versailles, abre o YouTube.")
        await waitWhile { bench.opened.isEmpty }
        #expect(bench.opened.count == 1)
        #expect(bench.opened.first?.request?.lowercased().contains("abre o youtube") == true)
        #expect(bench.opened.first?.origin == .wakePhrase)
        await controller.settleForTesting()
        #expect(!bench.audio.isOpen, "listening stops while the app is open")
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func talkInTheOpenWindowThatIsNotForTheAssistantOpensNothing() async {
        controller.isForTheAssistant = { _, _ in false }
        await bench.turnOn()
        await controller.called(WakeActivation(source: .followUp, phrase: nil, request: "o jogo de ontem foi bom"))
        #expect(bench.opened.isEmpty)
        await controller.called(WakeActivation(source: .followUp, phrase: "Versailles", request: "o jogo de ontem"))
        #expect(bench.opened.count == 1, "with the name it is a call, whatever the words")
        controller.shutdown()
        await controller.settleForTesting()
    }

    /// "Line it up" right after something was done says nothing of whom it is for: only the model can tell.
    @Test("what may go on with the last request opens marked, in silence or said by somebody near", arguments: [
        (false as Bool?, nil as MeasuredVoice?, true), (true, .room, true), (nil, .silence, true),
        (true, nil, false), (nil, nil, false), (true, .loudspeaker, false), (true, .partly, false),
    ])
    func whatMayGoOn(playing: Bool?, measured: MeasuredVoice?, opens: Bool) async {
        let inFront = Locked(false)
        var asked: [String] = []
        controller.isForTheAssistant = { _, _ in false }
        controller.isNamedInFront = { _ in inFront.value }
        controller.mayGoOn = { asked.append($0); return $0 == "alinha pela esquerda" }
        controller.measure = { _ in measured }
        bench.playing.value = playing
        await bench.turnOn()
        func say(_ request: String) async { await controller.called(WakeActivation(source: .followUp, phrase: nil, request: request, soundWhileSaid: playing)) }
        await say("alinha pela esquerda")
        #expect(bench.opened.map(\.goesOn) == (opens ? [.perhaps] : []))
        #expect(bench.opened.allSatisfy { !$0.isJudgedRequest && $0.origin == .openMicrophone }, "nobody judged that it is for the assistant")
        await say("o jogo de ontem foi bom")
        #expect(bench.opened.count == (opens ? 1 : 0), "and what may not is set aside, as it was")
        // A name on the screen says it without a model.
        inFront.value = true
        asked = []
        await say("alinha pela esquerda")
        #expect(bench.opened.count == (opens ? 2 : 0) && (!opens || bench.opened.last?.goesOn == nil && bench.opened.last?.isJudgedRequest == true))
        #expect(playing != false || asked.isEmpty)
        controller.shutdown()
        await controller.settleForTesting()
    }

    /// Refused by the filter with nothing running: what may take back what was done goes to the model, and a stop to nobody.
    @Test("right after something done, only what is more than a stop goes on", arguments: [
        ("pode cancelar", true), ("chega mais", true), ("can you cancel it", true),
        ("para", false), ("chega", false), ("cancela", false), ("stop", false), ("cancel", false), ("that's enough", false),
    ])
    func aStopSaidAloneOpensNothing(_ said: String, opens: Bool) async {
        let conversation = RecentConversation()
        conversation.note(.init(said: "marca o dentista na sexta", outcome: .did(["press cmd+n"])), at: .now)
        controller.isForTheAssistant = { _, _ in false }
        controller.mayGoOn = { conversation.mayGoOn($0, locale: "pt-BR") }
        await bench.turnOn()
        await controller.called(WakeActivation(source: .followUp, phrase: nil, request: said, soundWhileSaid: false))
        #expect(bench.opened.map(\.goesOn) == (opens ? [.perhaps] : []))
        controller.shutdown()
        await controller.settleForTesting()
    }

    /// The model took words in doubt with a call by name already on its way, and the app is busy with them.
    @Test func aCallThatComesRightAfterThemDoesNotEndThem() async throws {
        await bench.turnOn()
        controller.wordsInDoubtTaken()
        bench.accepts = false
        await controller.called(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abre o Mail"))
        #expect(bench.opened.isEmpty)
        try #require(controller.requestRunning)
        // Their own end brings the listening back, with the window that follows a request.
        controller.requestEnded(madeRequest: true)
        await bench.afterSpeech()
        await waitWhile { bench.windows.last != true }
        #expect(!controller.requestRunning && bench.windows.last == true)
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func aCallByNameAndWhatPassesTheFilterAreNotInDoubt() async {
        controller.isForTheAssistant = { request, _ in request == "abre as Notas" }
        controller.mayGoOn = { _ in true }
        await bench.turnOn()
        await controller.called(WakeActivation(source: .followUp, phrase: nil, request: "abre as Notas"))
        await controller.called(WakeActivation(source: .followUp, phrase: "Versailles", request: "alinha pela esquerda"))
        #expect(bench.opened.count == 2 && bench.opened.allSatisfy { $0.goesOn == nil })
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test("what the open window sets aside is written only when asked for", arguments: [true, false])
    func discardedWordsInTheLog(asked: Bool) async {
        let written = Locked<[String]>([])
        controller.transcripts = TranscriptDebugLog(isEnabled: { asked }, write: { line in written.update { $0.append(line) } })
        controller.isForTheAssistant = { _, _ in false }
        await bench.turnOn()
        await controller.called(WakeActivation(source: .followUp, phrase: nil, request: "o jogo de ontem foi bom"))
        #expect(written.value == (asked ? ["transcript stage=discarded chars=23 text=\"o jogo de ontem foi bom\""] : []))
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func theMacsSoundIsReadOnlyForARequestWithoutTheName() async {
        var asked: [Bool?] = []
        controller.isForTheAssistant = { _, playing in asked.append(playing); return playing == false }
        await bench.turnOn()
        await controller.called(WakeActivation(source: .followUp, phrase: "Versailles", request: "abre as Notas"))
        #expect(bench.playbackReads.value == 0 && bench.opened.count == 1)
        for playing in [true, nil, false] as [Bool?] {
            bench.playing.value = playing
            await controller.called(WakeActivation(source: .followUp, phrase: nil, request: "abre as Notas"))
        }
        #expect(asked == [false, true, false, nil, false], "over sound, first whether it would be a request in silence")
        #expect(bench.playbackReads.value == 3)
        #expect(bench.opened.count == 2, "only the one said in silence")
        #expect(bench.opened.map(\.isJudgedRequest) == [false, true])
        await controller.called(WakeActivation(source: .followUp, phrase: nil, request: "abre as Notas", soundWhileSaid: true))
        #expect(asked.last == true, "over by now, but heard with the words")
        #expect(bench.playbackReads.value == 3 && bench.opened.count == 2)
        controller.shutdown()
        await controller.settleForTesting()
    }

    /// The person said "fecha o YouTube" in the open window with a song on, and it was thrown away.
    @Test("in the open window over sound, what the microphone measured decides as in silence", arguments: [
        (MeasuredVoice.room as MeasuredVoice?, true as Bool?), (.silence, true), (.room, nil), (nil, true), (nil, nil),
    ])
    func whatWasMeasuredInTheWindow(measured: MeasuredVoice?, playing: Bool?) async {
        let fast = RoutingServices(registry: ProviderRegistry(), applications: InstalledAppsCatalog()).fastPath
        controller.isForTheAssistant = { HeardVoice.isForTheAssistant($0, fastPath: fast, locale: "pt-BR", soundPlaying: $1) }
        var times: [[UInt64]?] = []
        controller.measure = { times.append($0.wordTimes); return measured }
        bench.playing.value = playing
        await bench.turnOn()
        var call = WakeActivation(source: .followUp, phrase: nil, request: "fecha o YouTube", soundWhileSaid: playing)
        call.wordTimes = [1, 2, 3, 4]
        await controller.called(call)
        #expect(times == [[1, 2, 3, 4]])
        #expect(bench.opened.count == (measured == nil ? 0 : 1))
        #expect(bench.opened.allSatisfy { $0.isJudgedRequest && $0.measured == measured })
        call.request = "o jogo de ontem foi bom"
        await controller.called(call)
        #expect(bench.opened.count == (measured == nil ? 0 : 1), "talk is nobody's request, whoever says it")
        #expect(times.count == 1, "and is not worth writing down what this Mac played")
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test("what this Mac said in the open window is ignored, media included, and a stop waits for no proof", arguments: [
        ("pausa a música", MeasuredVoice.loudspeaker as MeasuredVoice?, false, 1), ("pausa a música", .partly, true, 1), ("pausa a música", nil, true, 1),
        ("abre o Notas", .loudspeaker, false, 1), ("abre o Notas", .partly, false, 1), ("abre o Notas", nil, true, 1),
        ("fecha a janela", nil, false, 1), ("pare", .loudspeaker, true, 0),
    ])
    func whatThisMacSaidInTheWindow(request: String, measured: MeasuredVoice?, opens: Bool, asked: Int) async {
        let fast = RoutingServices(registry: ProviderRegistry(), applications: InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app")
        ])).fastPath
        controller.isForTheAssistant = { HeardVoice.isForTheAssistant($0, fastPath: fast, locale: "pt-BR", soundPlaying: $1) }
        controller.passesWhenNobodyCanTell = { HeardVoice.opensOrClosesByName($0, fastPath: fast, locale: "pt-BR") }
        var measures = 0
        controller.measure = { _ in measures += 1; return measured }
        await bench.turnOn()
        await controller.called(WakeActivation(source: .followUp, phrase: nil, request: request, soundWhileSaid: true))
        #expect(bench.opened.count == (opens ? 1 : 0))
        #expect(bench.opened.allSatisfy { !$0.isJudgedRequest })
        #expect(measures == asked)
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func aCallThisMacPlayedWholeIsNoCall() async {
        controller.measure = { _ in .loudspeaker }
        await bench.turnOn()
        await controller.called(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abre as Notas", soundWhileSaid: true))
        #expect(bench.opened.isEmpty)
        await controller.called(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "pare", soundWhileSaid: true))
        #expect(bench.opened.count == 1)
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func aCallByNameIsMeasuredToo() async {
        controller.measure = { _ in .room }
        await bench.turnOn()
        await controller.called(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abre as Notas", soundWhileSaid: true))
        await controller.called(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abre as Notas", soundWhileSaid: false))
        #expect(bench.opened.map(\.measured) == [.room, nil], "in silence there is nothing to tell apart")
        #expect(bench.opened.allSatisfy { !$0.isJudgedRequest })
        controller.shutdown()
        await controller.settleForTesting()
    }

    /// The final text comes in the recognizer's own task, over by then: there, reading what this Mac played ended at once, and
    /// nobody could tell who spoke.
    @Test("from the final text on, what this Mac played is read to the end, by name and in the open window", arguments: [false, true])
    func theFinalTextWaitsForTheComparison(inTheWindow: Bool) async throws {
        controller.isForTheAssistant = { _, playing in playing == false }
        let ended = Locked<[Bool]>([])
        controller.measure = { _ in
            var player = PlayedSpeech { _ in
                try? await Task.sleep(for: .milliseconds(300))
                return .init(text: "o preço subiu", times: [0, 0.2, 0.4, 0.6])
            }
            player.limit = .seconds(30)
            let words = await player.words(in: [], startingAt: 0)
            ended.update { $0.append(words?.count == 3) }
            return words == nil ? nil : .room
        }
        bench.playing.value = true
        await bench.turnOn()
        if inTheWindow {
            controller.requestStarted(opensMicrophone: false)
            controller.requestEnded(madeRequest: true)
            await bench.afterSpeech()
            await waitWhile { bench.windows != [true] || !bench.audio.isOpen }
        }
        let before = bench.recognizer.sessions.value.count
        await waitWhile {
            bench.audio.say(level: 0.3)
            bench.clock.advance(by: .milliseconds(20))
            return bench.recognizer.sessions.value.count == before
        }
        try #require(bench.recognizer.sessions.value.last).hear(inTheWindow ? "fecha o YouTube" : "Versailles, fecha o YouTube.")
        await waitWhile { ended.value.isEmpty }
        try #require(ended.value == [true], "cut short")
        await waitWhile { bench.opened.isEmpty }
        #expect(bench.opened.map(\.measured) == [.room] && bench.opened.first?.source == (inTheWindow ? .followUp : .wakePhrase))
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func theShortcutPressedWhileTheSoundIsReadGoesFirst() async {
        await bench.turnOn()
        bench.whileReadingPlayback = { [controller] in controller.requestStarted(opensMicrophone: false) }
        await controller.called(WakeActivation(source: .followUp, phrase: nil, request: "abre as Notas"))
        #expect(bench.opened.isEmpty)
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func aCallAfterTheSwitchWentOffOpensNothing() async {
        await bench.turnOn()
        controller.apply(WakeSettings(isEnabled: false))
        await controller.called(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abre o Mail"))
        #expect(bench.opened.isEmpty)
        await controller.settleForTesting()
        // Off while the sound is read.
        await bench.turnOn()
        bench.whileReadingPlayback = { [controller] in controller.apply(WakeSettings(isEnabled: false)) }
        await controller.called(WakeActivation(source: .followUp, phrase: nil, request: "abre as Notas"))
        #expect(bench.opened.isEmpty)
        await controller.settleForTesting()
        #expect(controller.isIdle)
    }

    @Test func aCallWithTheScreenAlreadyLockedIsRefused() async {
        await bench.turnOn()
        // Locked, and the notification has not come yet.
        bench.session.facts.locked = true
        await controller.called(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abre o Mail"))
        #expect(bench.opened.isEmpty)
        await controller.settleForTesting()
        #expect(!bench.audio.isOpen)
        controller.shutdown()
        await controller.settleForTesting()
    }

    // MARK: Requests

    @Test func theRequestsMicrophoneOpensFirstAndTheWakeOneClosesAfter() async {
        await bench.turnOn()
        controller.requestStarted(opensMicrophone: true)
        await waitWhile { bench.audio.log.value != ["open", "yield"] }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(bench.audio.log.value == ["open", "yield"], "it waits for the request's first audio")
        bench.requestMicrophone.continuation.yield()
        await waitWhile { bench.audio.isOpen }
        #expect(bench.audio.log.value == ["open", "yield", "close"])
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func aRequestMicrophoneThatNeverOpensDoesNotKeepTheWakeOneOpen() async {
        await bench.turnOn()
        controller.requestStarted(opensMicrophone: true)
        await waitWhile { bench.clock.pending(atLeast: .seconds(2)) == 0 }
        bench.clock.advance(by: .seconds(3))
        await waitWhile { bench.audio.isOpen }
        #expect(!bench.audio.isOpen)
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func aTapThatTypesClosesItAtOnceAndOpensNoWindow() async {
        await bench.turnOn()
        controller.requestStarted(opensMicrophone: true)
        controller.requestMicrophoneNotNeeded()
        await controller.settleForTesting()
        #expect(!bench.audio.isOpen)
        controller.requestEnded(madeRequest: false)
        await bench.afterSpeech()
        await waitWhile { !bench.audio.isOpen }
        #expect(bench.audio.isOpen, "listening for the name again")
        #expect(bench.windows.isEmpty, "nothing was asked: no minute of open microphone")
        controller.shutdown()
        await controller.settleForTesting()
    }

    // MARK: The typing field, which waits for minutes (`CallOverTheTypingFieldTests` has the calls)

    /// Time passes until it is so.
    private func until(_ condition: () -> Bool) async {
        await waitWhile {
            bench.clock.advance(by: .milliseconds(20))
            return !condition()
        }
    }

    private func openTheTypingField() async {
        controller.requestStarted(opensMicrophone: true)
        controller.requestMicrophoneNotNeeded()
        controller.requestIsTyped()
        await until { !controller.requestRunning }
        await controller.settleForTesting()
    }

    @Test func theWindowTheTypingFieldInterruptedComesBackWithItsEnd() async {
        await bench.turnOn()
        controller.requestStarted(opensMicrophone: false)
        controller.requestEnded(madeRequest: true)
        await until { bench.windows == [true] }
        await openTheTypingField()
        #expect(bench.audio.isOpen && bench.windows == [true, false], "the name calls, and the indicator is not over the field")
        controller.requestEnded(madeRequest: false)
        await until { bench.windows.count > 2 }
        #expect(bench.windows == [true, false, true])
        controller.shutdown()
        await controller.settleForTesting()
    }

    /// The shortcut held over the field: it closes, and the listening opens in its place at once.
    @Test func theWindowDoesNotShowBetweenTheFieldAndWhatTakesItsPlace() async {
        await bench.turnOn()
        controller.requestStarted(opensMicrophone: false)
        controller.requestEnded(madeRequest: true)
        await until { bench.windows == [true] }
        await openTheTypingField()
        controller.requestEnded(madeRequest: false)
        controller.requestStarted(opensMicrophone: true)
        bench.requestMicrophone.continuation.yield()
        await until { !bench.audio.isOpen }
        #expect(controller.requestRunning && bench.windows == [true, false])
        controller.shutdown()
        await controller.settleForTesting()
    }

    /// A question read aloud, with the field open for its answer, and closed over it.
    @Test func withTheTypingFieldOpenItNeverHearsItselfEither() async {
        await bench.turnOn()
        bench.speaking.value = true
        controller.requestStarted(opensMicrophone: false)
        controller.requestIsTyped()
        for _ in 0..<5 {
            await waitWhile { bench.clock.pending() == 0 }
            bench.clock.advance(by: .milliseconds(100))
        }
        #expect(!bench.audio.isOpen && controller.requestRunning)
        controller.requestEnded(madeRequest: true)
        #expect(controller.requestRunning, "the voice goes on, and so does the wait for its end")
        bench.speaking.value = false
        await until { bench.windows == [true] }
        #expect(bench.audio.isOpen && !controller.requestRunning)
        controller.shutdown()
        await controller.settleForTesting()
    }

    /// The listening was back already: words said as the field closes are for who listens next, as with nothing open.
    @Test func whatIsSaidAsTheFieldClosesIsNotLost() async {
        let tail = bench.joinMicrophones()
        await bench.turnOn()
        await openTheTypingField()
        for tenths in UInt64(51)...70 { _ = tail.take(sound(endingAt: tenths), level: 0.1, from: .wake, keeps: true) }
        bench.time.value = 7_000_000_000
        controller.requestEnded(madeRequest: false)
        tail.opening(.request)
        let heard = tail.take(sound(endingAt: 71), level: 0.1, from: .request, keeps: false)
        #expect(heard.first.map { Double($0.start) / 1e9 < 6 } == true)
        controller.shutdown()
        await controller.settleForTesting()
    }

    /// "Pare" is listened to from the moment the request runs, and "para" said in the room before that stops nothing.
    @Test func whatTheRoomSaidBeforeTheTextWasSentIsNobodys() async {
        let tail = bench.joinMicrophones()
        await bench.turnOn()
        await openTheTypingField()
        for tenths in UInt64(51)...70 { _ = tail.take(sound(endingAt: tenths), level: 0.1, from: .wake, keeps: true) }
        bench.time.value = 7_000_000_000
        controller.requestStarted(opensMicrophone: false)
        tail.opening(.request, toStop: true)
        let heard = tail.take(sound(endingAt: 71), level: 0.1, from: .request, keeps: false)
        #expect(heard.first.map { Double($0.start) / 1e9 } == 7)
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func itListensAgainOnlyAfterItsOwnVoiceEnded() async {
        await bench.turnOn()
        controller.requestStarted(opensMicrophone: false)
        bench.speaking.value = true
        controller.requestEnded(madeRequest: true)
        for _ in 0..<5 {
            await waitWhile { bench.clock.pending() == 0 }
            bench.clock.advance(by: .milliseconds(100))
        }
        // Asleep again before the voice ends: otherwise it may already read the end, start the 400 ms of after speech,
        // and have them cut short by the 100 ms below.
        await waitWhile { bench.clock.pending() == 0 }
        await controller.settleForTesting()
        #expect(!bench.audio.isOpen, "the assistant is still talking")
        bench.speaking.value = false
        bench.clock.advance(by: .milliseconds(100))
        await bench.afterSpeech()
        await waitWhile { bench.windows != [true] }
        #expect(bench.audio.isOpen)
        #expect(bench.windows == [true])
        controller.endWindow()
        await waitWhile { bench.windows != [true, false] }
        #expect(bench.windows == [true, false], "a click on the indicator ends it")
        #expect(bench.audio.isOpen, "and the name still works")
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func aNewRequestDuringTheReplyKeepsItClosed() async {
        await bench.turnOn()
        controller.requestStarted(opensMicrophone: false)
        bench.speaking.value = true
        controller.requestEnded(madeRequest: true)
        await waitWhile { bench.clock.pending() == 0 }
        controller.requestStarted(opensMicrophone: false)
        bench.speaking.value = false
        await waitWhile { bench.clock.pending() > 0 }
        bench.clock.advance(by: .seconds(5))
        await controller.settleForTesting()
        #expect(!bench.audio.isOpen)
        #expect(bench.windows.isEmpty)
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func turnedOnDuringARequestItWaitsForItsEnd() async {
        controller.requestStarted(opensMicrophone: true)
        await bench.turnOn()
        #expect(bench.audio.log.value.isEmpty)
        controller.requestEnded(madeRequest: true)
        await bench.afterSpeech()
        await waitWhile { !bench.audio.isOpen }
        #expect(bench.audio.isOpen)
        controller.shutdown()
        await controller.settleForTesting()
    }

    // MARK: A free moment

    /// "Abre o Mail" in the open window: the window closes a moment before the app opens for the request. A restart that
    /// waits for a free moment must not take that one, nor wait for ever when the request is refused.
    @Test func aRequestFromTheWindowLeavesNoFreeMoment() async throws {
        await bench.turnOn()
        controller.requestStarted(opensMicrophone: false)
        controller.requestEnded(madeRequest: true)
        await bench.afterSpeech()
        await waitWhile { bench.windows != [true] }
        await controller.settleForTesting()
        let busy = Locked<[Bool]>([]), rested = Locked(0)
        controller.windowChanged = { [controller, bench] until in
            bench.windows.append(until != nil)
            if until == nil { Task { let now = await controller.isBusy; busy.update { $0.append(now) } } }
        }
        controller.rested = { rested.update { $0 += 1 } }
        bench.accepts = false
        await waitWhile {
            bench.audio.say(level: 0.3)
            bench.clock.advance(by: .milliseconds(20))
            return bench.recognizer.sessions.value.isEmpty
        }
        try #require(bench.recognizer.sessions.value.last).hear("Abre o Mail.")
        await waitWhile { busy.value.isEmpty }
        #expect(busy.value == [true])
        await waitWhile { bench.windows != [true, false, true] || rested.value == 0 }
        #expect(rested.value > 0)
        #expect(await !controller.isBusy)
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func theReplyStillReadOutIsNoFreeMoment() async {
        let rested = Locked(0)
        await bench.turnOn()
        controller.requestStarted(opensMicrophone: false)
        await controller.settleForTesting()
        controller.rested = { rested.update { $0 += 1 } }
        bench.speaking.value = true
        controller.requestEnded(madeRequest: true)
        await waitWhile { bench.clock.pending() == 0 }
        #expect(await controller.isBusy)
        #expect(rested.value == 0)
        bench.speaking.value = false
        bench.clock.advance(by: .milliseconds(100))
        await bench.afterSpeech()
        await waitWhile { rested.value == 0 }
        #expect(rested.value == 1)
        #expect(await !controller.isBusy, "the window listens, and says so itself")
        controller.shutdown()
        await controller.settleForTesting()
    }

    // MARK: With no hole between the microphones

    @Test func afterASilentRequestItListensAgainAtOnce() async {
        _ = bench.joinMicrophones()
        await bench.turnOn()
        controller.requestStarted(opensMicrophone: false)
        await controller.settleForTesting()
        #expect(!bench.audio.isOpen)
        controller.requestEnded(madeRequest: true)
        await waitWhile { bench.windows != [true] }
        await controller.settleForTesting()
        #expect(bench.audio.isOpen, "nothing was said aloud: there is no voice to wait for")
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func afterAReplyItStillWaitsForTheLoudspeaker() async {
        let tail = bench.joinMicrophones()
        await bench.turnOn()
        controller.requestStarted(opensMicrophone: false)
        tail.assistantSpeaks(true)
        tail.assistantSpeaks(false)
        controller.requestEnded(madeRequest: true)
        await waitWhile { bench.clock.pending(atLeast: .milliseconds(350)) == 0 }
        await controller.settleForTesting()
        #expect(!bench.audio.isOpen)
        await bench.afterSpeech()
        await waitWhile { bench.windows != [true] }
        controller.shutdown()
        await controller.settleForTesting()
    }

    /// "Versailles, abre o Mail": its words are here, and "pare" is heard from 0.25 s on. The name's microphone goes on
    /// until then, and no longer than the limit.
    @Test("a call leaves its microphone open for the next one", arguments: ["opened", "tooLong", "over"])
    func afterACall(end: String) async throws {
        _ = bench.joinMicrophones()
        await bench.turnOn()
        await waitWhile {
            bench.audio.say(level: 0.3)
            bench.clock.advance(by: .milliseconds(20))
            return bench.recognizer.sessions.value.isEmpty
        }
        controller.open = { [controller, bench] in
            bench.opened.append($0)
            controller.requestStarted(opensMicrophone: $0.request == nil)
            return true
        }
        try #require(bench.recognizer.sessions.value.first).hear("Versailles, abre o Mail.")
        await waitWhile { bench.opened.isEmpty || bench.clock.pending(atLeast: .milliseconds(500)) == 0 }
        #expect(bench.audio.log.value == ["open", "yield"])
        switch end {
        case "opened": bench.requestMicrophone.continuation.yield()
        case "tooLong": bench.clock.advance(by: .milliseconds(700))
        default: controller.requestEnded(madeRequest: true)
        }
        if end == "over" {
            await waitWhile { bench.windows != [true] }
            await controller.settleForTesting()
            #expect(bench.audio.log.value == ["open", "yield", "open"], "the same one goes on, never closed")
        } else {
            await waitWhile { bench.audio.isOpen }
            #expect(bench.audio.log.value == ["open", "yield", "close"])
        }
        controller.shutdown()
        await controller.settleForTesting()
        #expect(!bench.audio.isOpen)
    }

    /// The shortcut held as a request by voice ends: what was said during that one, before the key, is not of the new one.
    @Test func theShortcutRightAfterACallStartsAtThePress() async throws {
        let tail = bench.joinMicrophones()
        await bench.turnOn()
        await waitWhile {
            bench.audio.say(level: 0.3)
            bench.clock.advance(by: .milliseconds(20))
            return bench.recognizer.sessions.value.isEmpty
        }
        controller.open = { [controller, bench] in
            bench.opened.append($0)
            controller.requestStarted(opensMicrophone: false)
            return true
        }
        try #require(bench.recognizer.sessions.value.first).hear("Versailles, abre o Mail.")
        await waitWhile { bench.opened.isEmpty }
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        func hear(_ milliseconds: Int) -> [MicrophoneTail.Heard] {
            bench.time.update { $0 += UInt64(milliseconds) * 1_000_000 }
            return tail.take(AudioChunk(format: format, data: Data(count: milliseconds * 32), hostTimeNanos: bench.time.value),
                             level: 0.1, from: .request, keeps: true)
        }
        for _ in 0..<20 { _ = hear(100) }
        controller.requestEnded(madeRequest: true)
        controller.requestStarted(opensMicrophone: true)
        tail.opening(.request)
        let heard = hear(100).reduce(0) { $0 + $1.chunk.data.count / 32 }
        #expect(heard <= 250, "0.15 s before the key, and on")
        controller.shutdown()
        await controller.settleForTesting()
    }

    /// Only the name was written, and the person went on: 1 s of quiet and 2 s of the call.
    @Test("only a recognizer that writes the whole request hears the call again", arguments: [(true, 1.0), (false, 3.0)])
    func aCallHeardAgain(hearsAgain: Bool, from: Double) async throws {
        let tail = bench.joinMicrophones()
        await bench.turnOn()
        controller.hearsCallsAgain = { hearsAgain }
        let call = try callInTheLine(of: tail)
        await controller.called(call)
        #expect(bench.opened.first?.isUnfinished == hearsAgain)
        #expect(firstHeard(by: .request, of: tail) == from)
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func aCallThatCouldNotOpenGivesNothingToTheRequestThatDid() async throws {
        let tail = bench.joinMicrophones()
        await bench.turnOn()
        controller.hearsCallsAgain = { true }
        bench.accepts = false
        await controller.called(try callInTheLine(of: tail))
        #expect(firstHeard(by: .request, of: tail) == 3)
        controller.shutdown()
        await controller.settleForTesting()
    }

    private static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
    private func sound(endingAt tenths: UInt64) -> AudioChunk {
        AudioChunk(format: Self.format, data: Data(count: 3_200), hostTimeNanos: tenths * 100_000_000)
    }

    private func callInTheLine(of tail: MicrophoneTail) throws -> WakeActivation {
        tail.keep(true)
        for tenths in UInt64(1)...30 { _ = tail.take(sound(endingAt: tenths), level: 0.1, from: .wake, keeps: true) }
        let isKept = tail.begin(at: 3_000_000_000, offering: 1_000_000_000)
        #expect(isKept)
        var call = WakeActivation(source: .wakePhrase, phrase: "Versailles", request: nil, soundWhileSaid: false)
        call.isUnfinished = isKept
        return call
    }

    private func firstHeard(by microphone: MicrophoneTail.Microphone, of tail: MicrophoneTail) -> Double? {
        tail.opening(microphone)
        return tail.take(sound(endingAt: 31), level: 0.1, from: microphone, keeps: false).first.map { Double($0.start) / 1e9 }
    }

    /// Called by name with no recognizer chosen for requests: the person types, and no microphone comes.
    @Test func aCallThatOpensNoMicrophoneKeepsNoneOpen() async throws {
        _ = bench.joinMicrophones()
        await bench.turnOn()
        await waitWhile {
            bench.audio.say(level: 0.3)
            bench.clock.advance(by: .milliseconds(20))
            return bench.recognizer.sessions.value.isEmpty
        }
        controller.open = { [controller, bench] in
            bench.opened.append($0)
            controller.requestStarted(opensMicrophone: false)
            return true
        }
        try #require(bench.recognizer.sessions.value.first).hear("Oi Versailles")
        await waitWhile { bench.opened.isEmpty }
        #expect(bench.opened.first?.request == nil)
        for _ in 0..<50 where bench.audio.isOpen { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!bench.audio.isOpen, "nobody else is about to listen")
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func turnedOffNothingIsKept() async {
        let tail = bench.joinMicrophones()
        #expect(!tail.isKept)
        await bench.turnOn()
        #expect(tail.isKept)
        controller.apply(WakeSettings(isEnabled: false))
        await controller.settleForTesting()
        #expect(!tail.isKept)
    }

    // MARK: Nobody at the Mac

    @Test func lockedItClosesAndUnlockedItComesBack() async {
        await bench.turnOn()
        bench.session.distributed.post(name: SessionPresence.screenLocked, object: nil)
        await controller.settleForTesting()
        #expect(bench.audio.log.value == ["open", "close"])
        #expect(controller.listenerForTesting == nil)
        #expect(bench.left == 1)
        bench.session.distributed.post(name: SessionPresence.screenUnlocked, object: nil)
        await controller.settleForTesting()
        #expect(bench.audio.log.value == ["open", "close", "open"])
        controller.shutdown()
        await controller.settleForTesting()
        #expect(!bench.session.presence.isObserving)
    }

    @Test func lockedDuringAHandoverItClosesWithoutWaiting() async {
        await bench.turnOn()
        controller.requestStarted(opensMicrophone: true)
        await waitWhile { bench.audio.log.value != ["open", "yield"] }
        bench.session.distributed.post(name: SessionPresence.screenLocked, object: nil)
        await controller.settleForTesting()
        #expect(!bench.audio.isOpen)
        controller.shutdown()
        await controller.settleForTesting()
    }

    // MARK: Log

    @Test func theLogSaysWhyAStateEndedAndAtWhatLevels() {
        let line = WakeController.line(leaving: .recognizing, by: .text, after: .milliseconds(1_240),
                                       levels: WakeVoiceGate().levels)
        #expect(line == "checking ended by=text after=1240 ms floor=0.0040 start=0.0120 hold=0.0096")
    }

    // MARK: Cost

    /// What the listening adds to the shortcut's own path, on the main thread, in this process. Opening the two
    /// microphones side by side can only be measured on a Mac with a microphone.
    @Test func thePressPaysAlmostNothingForTheListening() async {
        await bench.turnOn()
        var spent: [Duration] = []
        for _ in 0..<60 {
            let began = ContinuousClock.now
            controller.requestStarted(opensMicrophone: true)
            spent.append(ContinuousClock.now - began)
            controller.requestMicrophoneNotNeeded()
            await controller.settleForTesting()
        }
        spent.sort()
        print("wake press overhead median=\(spent[30]) p95=\(spent[57]) max=\(spent[59])")
        #expect(spent[30] < .milliseconds(1))
        controller.shutdown()
        await controller.settleForTesting()
    }
}

@Suite("Wake: whether the person is at the Mac", .timeLimit(.minutes(3)))
@MainActor
struct SessionPresenceTests {
    private let session = ScriptedPresence()
    private var presence: SessionPresence { session.presence }

    @Test func everyAbsenceCounts() async {
        var changes: [Bool] = []
        presence.start { changes.append($0) }
        #expect(presence.isPresent)
        for (gone, back) in [(NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
                             (NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification),
                             (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification)] {
            changes = []
            session.workspace.post(name: gone, object: nil)
            #expect(changes == [false], "before the notification returns: the Mac may be going to sleep")
            session.workspace.post(name: back, object: nil)
            #expect(!presence.isPresent, "not yet: the lock may be announced right after")
            await waitWhile { session.clock.pending() == 0 }
            session.clock.advance(by: .seconds(1))
            await waitWhile { !presence.isPresent }
            #expect(changes == [false, true])
        }
        presence.stop()
    }

    @Test func wakingUpLockedStaysAway() async {
        presence.start { _ in }
        session.workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        session.facts.locked = true
        session.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        await waitWhile { session.clock.pending() == 0 }
        session.clock.advance(by: .seconds(1))
        await waitWhile { presence.absences != [.locked] }
        #expect(presence.absences == [.locked])
        session.distributed.post(name: SessionPresence.screenUnlocked, object: nil)
        #expect(presence.isPresent)
        presence.stop()
    }

    @Test func startsFromWhatTheSystemSaysAndStopsObserving() {
        session.facts = .init(locked: true, onScreen: false)
        presence.start { _ in }
        #expect(presence.absences == [.locked, .otherUser])
        presence.stop()
        #expect(!presence.isObserving)
        session.distributed.post(name: SessionPresence.screenLocked, object: nil)
        #expect(presence.absences.isEmpty)
    }
}
