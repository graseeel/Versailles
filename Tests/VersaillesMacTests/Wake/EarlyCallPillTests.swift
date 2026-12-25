import AppKit
import Foundation
import SwiftUI
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesMac

/// From the microphone to the pill, with what the recognizer writes given by the test.
@Suite("Wake: the pill from the name on", .serialized, .timeLimit(.minutes(3)))
@MainActor
struct EarlyCallPillTests {
    struct Language: Sendable, CustomTestStringConvertible {
        var locale: String
        var phrases: [String]
        var short: String
        var long: [String]
        var mention: String
        var testDescription: String { locale }
    }
    nonisolated static let languages = [
        Language(locale: "pt-BR", phrases: ["Versailles", "Oi Versailles"], short: "pausa",
                 long: ["abre", "o", "YouTube", "e", "toca", "uma", "música"], mention: "Versailles é lindo na primavera"),
        Language(locale: "en-US", phrases: ["Versailles", "Hey Versailles"], short: "pause",
                 long: ["open", "YouTube", "and", "play", "a", "song"], mention: "Versailles was built in the 17th century"),
    ]

    /// A session that remembers what ran.
    private actor Coordinator: InvocationTurnCoordinating {
        private(set) var turns: [String] = []
        func runTurn(transcript: Transcript) async { turns.append(transcript.text) }
        func interrupt() async {}
    }

    /// The window: what is on screen, and how many times it came and went.
    private final class Screen {
        var isVisible = false
        var opened = 0
        var closed = 0
        func show() {
            guard !isVisible else { return }
            isVisible = true
            opened += 1
        }
        func hide() {
            guard isVisible else { return }
            isVisible = false
            closed += 1
        }
    }

    @MainActor private final class Bench {
        let clock = SteppedClock()
        let pillClock = SteppedClock()
        let audio = ScriptedWakeAudio()
        let recognizer = ScriptedWakeRecognizer()
        let session = ScriptedPresence()
        let model = InvocationPanelModel()
        let screen = Screen()
        let coordinator = Coordinator()
        let playing = Locked<Bool?>(false)
        let measured = Locked<MeasuredVoice?>(nil)
        var placeIsFree = true
        var opened: [WakeActivation] = []
        /// Calls that reached the app, opened or refused.
        var answered = 0
        var shownAt: ContinuousClock.Instant?
        var panel: InvocationPanelController?
        private var heardSessions = 0
        let language: Language

        private(set) lazy var pill = EarlyCallPill(
            model: model, mayShow: { [unowned self] in placeIsFree },
            present: { [unowned self] in
                screen.show()
                shownAt = clock.now
            },
            dismiss: { [unowned self] in screen.hide() },
            sleep: { [pillClock] in try await pillClock.sleep(for: $0) })

        private(set) lazy var controller: WakeController = {
            let controller = WakeController(status: WakeStatusModel(), environment: .init(
                makeAudio: { [audio] in audio }, makeRecognizer: { [recognizer] in recognizer }, unavailability: { _ in nil },
                requestMicrophoneOpened: {}, assistantIsSpeaking: { false }, soundPlaying: { [playing] in playing.value },
                clock: clock), presence: session.presence)
            controller.measureBySound = { [measured] _ in measured.value }
            controller.callHeard = { [unowned self] in pill.hear($0) }
            controller.callLevel = { [unowned self] in pill.level($0) }
            controller.callEnded = { [unowned self] in pill.end() }
            controller.open = { [unowned self] call in
                answered += 1
                guard !pill.refuses(call) else { return false }
                opened.append(call)
                open(call)
                return true
            }
            return controller
        }()

        init(_ language: Language) { self.language = language }

        /// As the app does: takes the pill, prepares, opens.
        func open(_ call: WakeActivation?, hold: Bool = false) {
            pill.take()
            controller.requestStarted(opensMicrophone: false)
            let voice = HeardVoice(request: call?.request ?? "", origin: .wakePhrase, locale: language.locale)
            let panel = InvocationPanelController(
                model: model, voice: voice, coordinator: coordinator, idleTimeout: UnexercisedClocks.idleTimeout,
                watchdogSleep: UnexercisedClocks.watchdogSleep,
                present: { [unowned self] in screen.show() }, dismiss: { [unowned self] in screen.hide() }, announce: { _ in },
                presentForVoice: { [unowned self] in screen.show() })
            self.panel = panel
            guard call?.request != nil || hold else { return }
            panel.open(mode: .voiceOnly, hold: hold, words: call != nil && model.isEarlyCall ? call?.request : nil)
            pill.openingEnded()
        }

        func turnOn() async {
            controller.apply(WakeSettings(isEnabled: true, phrases: language.phrases, followUpEnabled: true, followUpSeconds: 60,
                                          preferredLanguages: [language.locale]))
            await controller.settleForTesting()
        }

        /// Somebody starts to speak: the recognizer of this utterance.
        func speak() async -> ScriptedWakeRecognizer.Session? {
            await waitWhile {
                audio.say(level: 0.3)
                clock.advance(by: .milliseconds(20))
                return recognizer.sessions.value.count == heardSessions
            }
            // The sound is read beside the audio, every tenth of a second.
            for _ in 0..<12 {
                audio.say(level: 0.3)
                clock.advance(by: .milliseconds(20))
                try? await Task.sleep(for: .milliseconds(4))
            }
            heardSessions = recognizer.sessions.value.count
            return recognizer.sessions.value.last
        }

        /// Quiet, until the listening rests.
        func hush() async {
            await waitWhile {
                audio.say(level: 0.001)
                clock.advance(by: .milliseconds(20))
                return await controller.listenerForTesting?.state != .dormant
            }
        }

        func leave() async {
            await waitWhile { pillClock.pending() == 0 }
            pillClock.advance(by: .milliseconds(300))
            await waitWhile { screen.isVisible }
        }

        func finish() async {
            controller.shutdown()
            await controller.settleForTesting()
        }
    }

    // MARK: A call

    @Test(arguments: languages) func aShortCallShowsBeforeItsEnd(language: Language) async throws {
        let bench = Bench(language)
        await bench.turnOn()
        #expect(bench.pill.isIdle && bench.pillClock.pending() == 0, "nothing of it runs while nobody speaks")
        let session = try #require(await bench.speak())
        session.hear("Versailles", isFinal: false)
        await waitWhile { !bench.screen.isVisible }
        #expect(bench.opened.isEmpty)
        #expect(bench.model.showsLiveWords && bench.model.listening == .open && bench.model.phase == .listening)
        #expect(bench.model.liveNote == MentionPanelStrings.speakNow())
        session.hear("Versailles, \(language.short)")
        await waitWhile { bench.opened.isEmpty }
        #expect(bench.opened.map(\.request) == [language.short])
        await waitWhile { await bench.coordinator.turns.isEmpty }
        #expect(await bench.coordinator.turns == [language.short])
        #expect(bench.screen.opened == 1, "one pill, from the name to the request")
        #expect(bench.pill.isIdle)
        await bench.finish()
    }

    @Test(arguments: languages) func theWordsGrowInThePillAndStayWhenItOpens(language: Language) async throws {
        let bench = Bench(language)
        await bench.turnOn()
        let session = try #require(await bench.speak())
        session.hear("Versailles", isFinal: false)
        for count in 1...language.long.count {
            let words = language.long.prefix(count).joined(separator: " ")
            session.hear("Versailles, \(words)", isFinal: false)
            // A last word that could turn it into a sentence about the palace waits for the next one.
            await pollWhile { bench.model.heard != words && count == language.long.count }
        }
        let whole = language.long.joined(separator: " ")
        #expect(bench.model.heard == whole)
        #expect(bench.model.liveNote == nil, "the words, not a notice")
        #expect(bench.opened.isEmpty)
        #expect(await bench.coordinator.turns.isEmpty, "nothing runs before the final")

        // What the opening changes on the pill, in the same turn of the main thread: nothing.
        let call = WakeActivation(source: .wakePhrase, phrase: "Versailles", request: whole)
        bench.controller.open = { _ in
            bench.open(call)
            #expect(bench.model.heard == whole && bench.model.liveNote == nil && bench.model.showsLiveWords)
            #expect(bench.model.listening == .open)
            #expect(!bench.model.isEarlyCall && !bench.model.isLeaving)
            #expect(bench.screen.opened == 1 && bench.screen.closed == 0)
            bench.opened.append(call)
            return true
        }
        session.hear("Versailles, \(whole)")
        await waitWhile { await bench.coordinator.turns.isEmpty }
        #expect(await bench.coordinator.turns == [whole])
        await bench.finish()
    }

    /// Three seconds of request: the pill comes with the name, and what opens it only after the end.
    @Test(arguments: languages) func itDoesNotWaitForTheEndOfTheSentence(language: Language) async throws {
        let bench = Bench(language)
        await bench.turnOn()
        let session = try #require(await bench.speak())
        let named = bench.clock.now
        session.hear("Versailles", isFinal: false)
        await waitWhile { bench.shownAt == nil }
        #expect(bench.shownAt == named)
        for count in 1...language.long.count {
            for _ in 0..<(150 / language.long.count) {
                bench.audio.say(level: 0.3)
                bench.clock.advance(by: .milliseconds(20))
                await Task.yield()
            }
            session.hear("Versailles, " + language.long.prefix(count).joined(separator: " "), isFinal: false)
        }
        await waitWhile { bench.model.heard != language.long.joined(separator: " ") }
        #expect(bench.opened.isEmpty)
        await waitWhile {
            bench.audio.say(level: 0.001)
            bench.clock.advance(by: .milliseconds(20))
            return bench.opened.isEmpty
        }
        #expect(named.duration(to: bench.clock.now) > .seconds(3))
        await bench.finish()
    }

    @Test(arguments: languages) func twoCallsInARow(language: Language) async throws {
        let bench = Bench(language)
        await bench.turnOn()
        for round in 1...2 {
            let session = try #require(await bench.speak())
            session.hear("Versailles, \(language.short)", isFinal: false)
            await waitWhile { bench.screen.opened != round }
            session.hear("Versailles, \(language.short)")
            await waitWhile { await bench.coordinator.turns.count != round }
            // The request ends as in the app: the pill closes and the listening comes back.
            await waitWhile { bench.panel?.isActive == true }
            #expect(!bench.screen.isVisible)
            bench.controller.requestEnded(madeRequest: false)
            await waitWhile { bench.clock.pending(atLeast: .milliseconds(350)) == 0 }
            bench.clock.advance(by: .milliseconds(400))
            await waitWhile { !bench.audio.isOpen }
            bench.clock.advance(by: .seconds(3))
        }
        #expect(bench.opened.count == 2)
        await bench.finish()
    }

    // MARK: No call

    @Test(arguments: languages) func aMentionGoesAwaySoftlyAndInSilence(language: Language) async throws {
        let bench = Bench(language)
        await bench.turnOn()
        let session = try #require(await bench.speak())
        session.hear("Versailles", isFinal: false)
        await waitWhile { !bench.screen.isVisible }
        session.hear(language.mention, isFinal: false)
        await waitWhile { !bench.model.isLeaving }
        #expect(bench.screen.isVisible, "it fades before it goes")
        #expect(bench.model.phase == .listening && bench.model.announcement == nil, "no error, no message")
        await bench.leave()
        #expect(bench.model.phase == .hidden)
        #expect(bench.pill.isIdle && bench.pillClock.pending() == 0)
        #expect(bench.opened.isEmpty)
        await bench.finish()
    }

    @Test(arguments: [languages[0]]) func aCallWhileTheLastOneLeavesUsesTheSamePill(language: Language) async {
        let bench = Bench(language)
        bench.pill.hear("one")
        bench.pill.end()
        #expect(bench.model.isLeaving)
        bench.pill.hear(nil)
        #expect(!bench.model.isLeaving && bench.model.heard.isEmpty, "without the words of the other")
        #expect(bench.screen.opened == 1 && bench.screen.closed == 0)
    }

    // MARK: Asked for again

    private var notUnderstood: WakeActivation {
        var call = WakeActivation(source: .wakePhrase, phrase: nil, request: nil)
        (call.isByTheSound, call.wasTakenBack, call.isNotUnderstood) = (true, true, true)
        return call
    }

    /// What was asked may have been misheard: the other recognizer is still reading, and the pill neither goes nor comes back.
    @Test(arguments: [languages[0]]) func itWaitsForTheOtherRecognizer(language: Language) async {
        let bench = Bench(language)
        for opens in [true, false] {
            bench.pill.hear(language.short)
            #expect(!bench.pill.refuses(notUnderstood))
            bench.pill.end()
            #expect(bench.model.isLeaving && !bench.pill.refuses(notUnderstood))
            bench.pill.hold()
            #expect(!bench.model.isLeaving && bench.screen.isVisible && !bench.pill.refuses(notUnderstood))
            if opens {
                bench.pill.take()
                #expect(bench.screen.opened == 1 && bench.screen.closed == 0 && !bench.model.isLeaving)
                // What opened has it from here on.
                bench.model.update(phase: .listening, mode: .voiceOnly, announcement: nil, audioLevel: 0)
                bench.pill.openingEnded()
                #expect(bench.pill.isIdle)
                bench.screen.hide()
                bench.model.update(phase: .hidden, mode: .voiceOnly, announcement: nil, audioLevel: 0)
            } else {
                bench.pill.end()
                #expect(bench.model.isLeaving)
                await bench.leave()
                #expect(bench.pill.isIdle)
            }
            #expect(bench.pill.refuses(notUnderstood), "nothing opens only to ask again")
        }
    }

    @Test func nobodyAnswersAndItGoesAwayByItself() async {
        let bench = Bench(Self.languages[0])
        bench.pill.hear("abre")
        bench.pill.end()
        bench.pill.hold()
        await waitWhile { bench.pillClock.pending(atLeast: .seconds(1)) == 0 }
        bench.pillClock.advance(by: EarlyCallPill.patience)
        await waitWhile { !bench.model.isLeaving }
        await bench.leave()
        #expect(bench.pill.isIdle)
    }

    /// Only a pill that was there may wait, and never one the person closed.
    @Test func thereIsNothingToHold() async {
        let bench = Bench(Self.languages[0])
        bench.pill.hold()
        #expect(!bench.screen.isVisible && bench.pill.isIdle)
        bench.pill.hear("abre")
        bench.model.cancel()
        bench.pill.end()
        bench.pill.hold()
        #expect(bench.model.isLeaving && bench.pill.refuses(notUnderstood))
        await bench.leave()
        #expect(bench.pill.isIdle)
    }

    /// The line takes the place of "Pode falar", until the first word or the next opening.
    @Test func theLineThatAsksAgain() {
        let model = InvocationPanelModel()
        for listening in [InvocationPanelModel.Listening.open, nil] {
            model.resetComposer()
            model.listening = listening
            #expect(model.askAgain() == MentionPanelStrings.sayItAgain())
            model.update(phase: .listening, mode: .voiceOnly, announcement: InvocationConfiguration.Announcements.voiceOnlyReady, audioLevel: 0)
            #expect(model.liveNote == MentionPanelStrings.sayItAgain())
        }
        model.hear("abre")
        #expect(model.liveNote == nil && model.heard == "abre")
        model.forgetHeard()
        #expect(model.liveNote == MentionPanelStrings.speakNow(), "asked once")
        _ = model.askAgain()
        model.resetComposer()
        #expect(model.liveNote == MentionPanelStrings.speakNow())
        #expect(MentionPanelStrings.sayItAgain(preferredLanguages: ["pt-BR"]) == "Não entendi o pedido. Repita só o pedido.")
        #expect(MentionPanelStrings.sayItAgain(preferredLanguages: ["en-US"]) == "I didn't catch that. Just say the request again.")
    }

    @Test(arguments: [languages[0]]) func aRecognizerThatFailsTakesThePillAway(language: Language) async throws {
        let bench = Bench(language)
        await bench.turnOn()
        let session = try #require(await bench.speak())
        session.hear("Versailles", isFinal: false)
        await waitWhile { !bench.screen.isVisible }
        session.fail()
        await waitWhile { !bench.model.isLeaving }
        await bench.leave()
        #expect(bench.opened.isEmpty)
        await bench.finish()
    }

    @Test func withNoNewsItGoesAwayByItself() async {
        let bench = Bench(Self.languages[0])
        bench.pill.hear(nil)
        await waitWhile { bench.pillClock.pending() == 0 }
        bench.pillClock.advance(by: EarlyCallPill.patience)
        await waitWhile { !bench.model.isLeaving }
        await bench.leave()
        #expect(bench.pill.isIdle)
    }

    @Test func aCallTheAppRefusesTakesThePillAway() async throws {
        let bench = Bench(Self.languages[0])
        await bench.turnOn()
        bench.controller.open = { _ in false }
        let session = try #require(await bench.speak())
        session.hear("Versailles", isFinal: false)
        await waitWhile { !bench.screen.isVisible }
        session.hear("Versailles")
        await waitWhile { !bench.model.isLeaving }
        await bench.leave()
        await bench.finish()
    }

    @Test func closedByThePersonTheCallIsRefusedAndTheNextOneIsNot() async throws {
        let bench = Bench(Self.languages[0])
        await bench.turnOn()
        let session = try #require(await bench.speak())
        session.hear("Versailles, apaga", isFinal: false)
        await waitWhile { !bench.screen.isVisible }
        bench.model.cancel()
        await bench.leave()
        session.hear("Versailles, apaga tudo", isFinal: false)
        session.hear("Versailles, apaga tudo")
        await waitWhile { bench.pill.wasClosed }
        #expect(bench.opened.isEmpty && bench.screen.opened == 1)
        bench.pill.hear(nil)
        #expect(bench.screen.opened == 2)
        await bench.finish()
    }

    /// In the open window words need no name: the recognizer rewriting it takes the pill back, not the person's refusal.
    @Test(arguments: languages) func closedByThePersonTheCallStaysRefusedWhenItsNameIsRewritten(language: Language) async throws {
        let bench = Bench(language)
        await bench.turnOn()
        for closes in [true, false] {
            bench.controller.requestStarted(opensMicrophone: false)
            bench.controller.requestEnded(madeRequest: true)
            await waitWhile { bench.clock.pending(atLeast: .milliseconds(350)) == 0 }
            bench.clock.advance(by: .milliseconds(400))
            await waitWhile { !bench.audio.isOpen }
            let session = try #require(await bench.speak())
            session.hear("Versailles, \(language.short)", isFinal: false)
            await waitWhile { !bench.screen.isVisible }
            if closes { bench.model.cancel() }
            session.hear("For sales \(language.short)", isFinal: false)
            await waitWhile { !bench.model.isLeaving }
            await bench.leave()
            let calls = bench.answered
            session.hear("For sales \(language.short)")
            await waitWhile { bench.answered == calls }
            #expect(bench.opened.isEmpty == closes)
        }
        await bench.finish()
    }

    // MARK: With sound

    @Test("over this Mac's sound it shows early only for a voice in the room", arguments: [
        (true as Bool?, MeasuredVoice.room as MeasuredVoice?, true), (true, .silence, true), (true, nil, false), (nil, nil, false),
        (nil, .room, true), (false, nil, true),
    ], [languages[0]])
    func overSound(sound: (playing: Bool?, measured: MeasuredVoice?, shows: Bool), language: Language) async throws {
        let bench = Bench(language)
        bench.playing.value = sound.playing
        bench.measured.value = sound.measured
        await bench.turnOn()
        let session = try #require(await bench.speak())
        session.hear("Versailles", isFinal: false)
        session.hear("Versailles, \(language.short)", isFinal: false)
        if sound.shows {
            await waitWhile { bench.model.heard != language.short }
        } else {
            try? await Task.sleep(for: .milliseconds(60))
        }
        #expect(bench.screen.isVisible == sound.shows)
        session.hear("Versailles, \(language.short)")
        await waitWhile { bench.opened.isEmpty }
        #expect(bench.opened.map(\.request) == [language.short], "the final calls all the same")
        #expect(bench.screen.opened == 1)
        await bench.finish()
    }

    // MARK: The open window

    @Test(arguments: languages) func inTheOpenWindowOnlyTheNameShowsEarly(language: Language) async throws {
        let bench = Bench(language)
        await bench.turnOn()
        for named in [false, true] {
            bench.controller.requestStarted(opensMicrophone: false)
            bench.controller.requestEnded(madeRequest: true)
            await waitWhile { bench.clock.pending(atLeast: .milliseconds(350)) == 0 }
            bench.clock.advance(by: .milliseconds(400))
            await waitWhile { !bench.audio.isOpen }
            let session = try #require(await bench.speak())
            session.hear((named ? "Versailles, " : "") + language.short, isFinal: false)
            if named {
                await waitWhile { !bench.screen.isVisible }
                #expect(bench.model.heard == language.short)
            } else {
                try? await Task.sleep(for: .milliseconds(60))
                #expect(!bench.screen.isVisible)
            }
            let before = bench.opened.count
            session.hear((named ? "Versailles, " : "") + language.short)
            await waitWhile { bench.opened.count == before }
            await waitWhile { bench.panel?.isActive == true }
        }
        #expect(bench.opened.map(\.phrase) == [nil, "Versailles"])
        await bench.finish()
    }

    // MARK: In the way of nothing

    /// A question, an answer, the typing field: `mayShow` says no.
    @Test(arguments: [languages[0]]) func whatIsOnTheScreenStays(language: Language) async throws {
        let bench = Bench(language)
        bench.placeIsFree = false
        bench.model.update(phase: .typing, mode: .textOnly, announcement: nil, audioLevel: 0)
        bench.model.draft = "x"
        await bench.turnOn()
        let session = try #require(await bench.speak())
        session.hear("Versailles, \(language.short)", isFinal: false)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(!bench.screen.isVisible && bench.pill.isIdle)
        #expect(bench.model.phase == .typing && bench.model.draft == "x" && bench.model.heard.isEmpty)
        await bench.finish()
    }

    @Test(arguments: [languages[0]]) func theShortcutTakesTheSamePill(language: Language) async throws {
        let bench = Bench(language)
        await bench.turnOn()
        let session = try #require(await bench.speak())
        session.hear("Versailles, \(language.short)", isFinal: false)
        await waitWhile { !bench.screen.isVisible }
        bench.pill.take()
        bench.controller.requestStarted(opensMicrophone: false)
        await bench.controller.settleForTesting()
        #expect(!bench.audio.isOpen)
        #expect(bench.screen.isVisible && !bench.model.isLeaving, "the listening gave the call up; the pill is the shortcut's")
        bench.open(nil, hold: true)
        #expect(bench.panel?.isHolding == true)
        #expect(bench.model.listening == .held && bench.model.heard.isEmpty)
        #expect(bench.screen.opened == 1 && bench.screen.closed == 0)
        #expect(bench.pill.isIdle)
        #expect(bench.opened.isEmpty)
        bench.panel?.cancel()
        #expect(!bench.screen.isVisible)
        await bench.finish()
    }

    @Test func anOpeningThatFailsLeavesNoPillBehind() async {
        let bench = Bench(Self.languages[0])
        bench.pill.hear("abre")
        bench.pill.take()
        bench.pill.openingEnded()
        #expect(bench.model.isLeaving)
        await bench.leave()
        #expect(bench.pill.isIdle)
        // One that says why has the pill for itself.
        bench.pill.hear("abre")
        bench.pill.take()
        bench.model.showFailure("sem permissão")
        bench.pill.openingEnded()
        #expect(bench.model.phase == .failed && bench.screen.isVisible && bench.pill.isIdle)
    }

    @Test func theWaveMovesWithTheVoice() {
        let bench = Bench(Self.languages[0])
        bench.pill.level(0.4)
        #expect(bench.model.audioLevel == 0)
        bench.pill.hear(nil)
        bench.pill.level(0.4)
        #expect(abs(bench.model.audioLevel - 0.4) < 0.001)
        bench.pill.end()
        bench.pill.level(0.9)
        #expect(abs(bench.model.audioLevel - 0.4) < 0.001)
    }

    // MARK: How it looks

    /// The image is only written for the person who decides how it looks.
    @Test func itIsThePillOfAnOpenListening() throws {
        _ = NSApplication.shared
        let model = InvocationPanelModel()
        func drawn(_ scheme: ColorScheme) throws -> Data {
            let view = InvocationPanel(model: model, initiallySettled: true)
                .environment(\.pillThemeOverride, scheme == .dark ? .dark : .light).environment(\.pillReduceTransparencyOverride, true)
                .environment(\.colorScheme, scheme).background(Color(dobra: scheme == .dark ? 0x15181f : 0xe9edf4))
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: 510, height: 130)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return try #require(bitmap.representation(using: .png, properties: [:]))
        }
        for (name, words) in [("nome", nil), ("pedido", "abre o YouTube e toca uma música")] as [(String, String?)] {
            for scheme in [ColorScheme.light, .dark] {
                model.clearForTesting()
                model.showEarlyCall(words)
                let early = try drawn(scheme)
                model.resetComposer()
                model.listening = .open
                model.update(phase: .ready, mode: .voiceOnly, announcement: nil, audioLevel: 0)
                model.hear(words ?? "")
                #expect(try drawn(scheme) == early, "\(name): the pill that opens is drawn the same")
                guard let folder = ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"] else { continue }
                try early.write(to: URL(fileURLWithPath: folder)
                    .appendingPathComponent("pilula-antecipada-\(name)-\(scheme == .dark ? "escuro" : "claro").png"))
            }
        }
    }
}

private extension InvocationPanelModel {
    func clearForTesting() {
        resetComposer()
        listening = nil
        update(phase: .hidden, mode: .unified, announcement: nil, audioLevel: 0)
    }
}
