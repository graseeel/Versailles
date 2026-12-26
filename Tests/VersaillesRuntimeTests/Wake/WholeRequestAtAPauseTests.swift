import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

private struct OpenApps: FastPathApplicationResolving {
    static let names = ["Notas", "Mail", "Google Chrome", "Safari"]
    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        Self.names.first { TextNormalizer.normalize($0) == TextNormalizer.normalize(name) }
            .map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") }
    }
    func isApplicationNameContinued(_ name: String) -> Bool? {
        Self.names.contains { TextNormalizer.normalize($0).hasPrefix(TextNormalizer.normalize(name) + " ") }
    }
    func isApplicationRunning(bundleID: String) -> Bool? { true }
}

private let pause = RequestAtAPause(fastPath: FastPathEngine(appResolver: OpenApps()), applicationNames: { OpenApps.names }, locale: "pt-BR")

private func words(_ text: String) -> [String] { TextNormalizer.words(TextNormalizer.normalize(text)) }

/// The rules, event by event.
@Suite("A whole request does not wait for the end of the silence")
struct WholeRequestAtAPauseTests {
    private let clock = ManualWakeClock()

    private func machine(inTheWindow: Bool = false, quiet: Bool = true) -> WakeListeningMachine {
        var machine = WakeListeningMachine(
            settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: inTheWindow, preferredLanguages: ["pt-BR"]),
            clock: clock, mayRunAtAPause: { pause.mayRun($0) })
        _ = machine.start()
        machine.isKnownToBeQuiet = quiet
        if inTheWindow {
            _ = machine.handle(.requestStarted)
            _ = machine.handle(.requestFinished)
        }
        return machine
    }

    private func opened(_ effects: [WakeEffect]) -> WakeActivation? {
        effects.lazy.compactMap { if case let .openVoiceMode(call) = $0 { call } else { nil } }.first
    }

    /// A voice of `length` and the pause after it.
    private func speak(_ length: Int = 1_500, to machine: inout WakeListeningMachine) -> [WakeEffect] {
        _ = machine.handle(.voiceStarted)
        clock.advance(by: .milliseconds(length + 200))
        return machine.handle(.voicePaused)
    }

    @Test("by name and in the open window", arguments: [("Versailles, abre o Notas.", false), ("Abre o Notas.", true)])
    func runsAtThePause(said: String, inTheWindow: Bool) {
        var machine = machine(inTheWindow: inTheWindow)
        #expect(speak(to: &machine) == [.finishRecognizer])
        let effects = machine.handle(.transcript(said, isFinal: true))
        #expect(opened(effects)?.request.map(words) == ["abre", "o", "notas"])
        #expect(machine.changedBy == .pause)
        #expect(machine.state == .busy)
    }

    @Test("what may go on waits as before, and has nothing left to read then", arguments: [
        "Versailles, abre o", "Versailles, escreve que", "Versailles, fecha o Notas", "Versailles, manda um oi pra Ana", "Versailles, que horas são",
        "Versailles",
    ])
    func waitsForTheEnd(said: String) {
        var machine = machine()
        _ = speak(to: &machine)
        #expect(machine.handle(.transcript(said, isFinal: true)).isEmpty)
        clock.advance(by: .milliseconds(200))
        #expect(machine.handle(.tick).isEmpty)
        clock.advance(by: .milliseconds(120))
        let end = machine.handle(.voiceEnded)
        // "Abre o" is heard again, for what comes after half a second too.
        #expect(opened(end) != nil || end.contains { if case .startRecognizerFrom = $0 { true } else { false } })
        #expect(!end.contains(.finishRecognizer))
    }

    @Test("the end may come before the words", arguments: ["Versailles, abre o Notas", "Versailles, fecha o Notas"])
    func theEndComesFirst(said: String) {
        var machine = machine()
        _ = speak(to: &machine)
        clock.advance(by: .milliseconds(340))
        #expect(machine.handle(.voiceEnded).isEmpty)
        #expect(opened(machine.handle(.transcript(said, isFinal: true)))?.request != nil)
        #expect(machine.changedBy == .silence)
    }

    @Test("who goes on is heard from the first word", arguments: [WakeEvent.voiceWentOn, .voiceRose(WakeRise(kind: .afterPause, since: .now))], [true, false])
    func goesOn(event: WakeEvent, isRead: Bool) {
        var machine = machine()
        let began = clock.now
        _ = speak(to: &machine)
        if isRead { _ = machine.handle(.transcript("Versailles, abre o", isFinal: true)) }
        clock.advance(by: .milliseconds(80))
        #expect(machine.handle(event) == [.cancelRecognizer, .startRecognizerFrom(began - .milliseconds(500))])
        clock.advance(by: .milliseconds(600))
        #expect(machine.handle(.voicePaused) == [.finishRecognizer])
        #expect(opened(machine.handle(.transcript("Versailles, abre o Notas", isFinal: true)))?.request == "abre o Notas")
    }

    @Test func whatIsShownDoesNotGoBackWhileItIsReadAgain() {
        var machine = machine()
        _ = machine.handle(.voiceStarted)
        _ = machine.handle(.transcript("Versailles, abre o", isFinal: false))
        clock.advance(by: .milliseconds(1_500))
        _ = machine.handle(.voicePaused)
        _ = machine.handle(.transcript("Versailles, abre o", isFinal: true))
        _ = machine.handle(.voiceWentOn)
        #expect(machine.handle(.transcript("Vers", isFinal: false)).isEmpty)
        #expect(machine.handle(.transcript("Versailles", isFinal: false)).isEmpty)
        #expect(machine.state == .recognizing)
        #expect(machine.handle(.transcript("Versailles, abre o Notas", isFinal: false)).count == 1)
    }

    @Test("the words before a pause are not the request once the person went on", arguments: [true, false], [nil, "Versailles, fecha a", "Versailles, fecha a janela"])
    func theRestIsLate(comes: Bool, partial: String?) {
        var machine = machine()
        _ = speak(to: &machine)
        _ = machine.handle(.transcript("Versailles, fecha a janela", isFinal: true))
        _ = machine.handle(.voiceWentOn)
        clock.advance(by: .milliseconds(1_000))
        if let partial { _ = machine.handle(.transcript(partial, isFinal: false)) }
        #expect(machine.handle(.voiceEnded) == [.finishRecognizer])
        clock.advance(by: .milliseconds(900))
        #expect(machine.handle(.tick).isEmpty)
        if comes {
            #expect(opened(machine.handle(.transcript("Versailles, fecha a janela do Safari", isFinal: true)))?.request == "fecha a janela do Safari")
        } else {
            clock.advance(by: .milliseconds(800))
            #expect(opened(machine.handle(.tick)) == nil && machine.state == .dormant)
        }
    }

    @Test func aRecognizerThatIsCatchingUpIsNotOneThatStopped() {
        var machine = machine()
        _ = speak(to: &machine)
        _ = machine.handle(.transcript("Versailles, abre o Notas e escreve", isFinal: true))
        _ = machine.handle(.voiceWentOn)
        clock.advance(by: .milliseconds(1_200))
        _ = machine.handle(.transcript("Versailles, abre", isFinal: false))
        clock.advance(by: .milliseconds(200))
        #expect(machine.handle(.tick).isEmpty)
    }

    @Test("a recognizer that wrote nothing new yet is not one that stopped", arguments: [true, false])
    func nothingNewIsWrittenYet(ran: Bool) {
        var machine = machine()
        let known = ran ? "Versailles, abre o Notas" : "Versailles, fecha a janela"
        _ = speak(to: &machine)
        #expect((opened(machine.handle(.transcript(known, isFinal: true))) != nil) == ran)
        if ran {
            _ = machine.handle(.requestFinished)
            machine.voiceGoesOnWithTheSentence(true)
            _ = machine.handle(.voiceStarted)
        } else {
            _ = machine.handle(.voiceWentOn)
        }
        // Apple's writes every 0.96 s, and a busy machine makes it more.
        _ = machine.handle(.transcript(known, isFinal: false))
        clock.advance(by: .milliseconds(1_900))
        #expect(machine.handle(.tick).isEmpty)
        // A room that is never quiet again does not hold the request for ever.
        clock.advance(by: .milliseconds(1_000))
        #expect(machine.handle(.tick) == [.finishRecognizer])
    }

    @Test func overSoundNothingRunsEarly() {
        var machine = machine(quiet: false)
        #expect(speak(to: &machine).isEmpty)
    }

    @Test("the pause after the name, and a sentence too long to be read again, are left alone", arguments: [700, 2_600])
    func whatIsNotRead(length: Int) {
        var machine = machine()
        #expect(speak(length, to: &machine).isEmpty)
        #expect(machine.handle(.voiceEnded) == [.finishRecognizer])
    }

    @Test func withNoRuleNothingChanges() {
        var machine = WakeListeningMachine(settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]), clock: clock)
        _ = machine.start()
        machine.isKnownToBeQuiet = true
        #expect(speak(to: &machine).isEmpty)
    }

    @Test func thePausesOfOneSentenceAreReadAFewTimes() {
        var machine = machine()
        _ = machine.handle(.voiceStarted)
        clock.advance(by: .milliseconds(1_100))
        var read = 0
        for _ in 0..<8 {
            if machine.handle(.voicePaused) == [.finishRecognizer] { read += 1 }
            _ = machine.handle(.voiceWentOn)
            clock.advance(by: .milliseconds(100))
        }
        #expect(read == 3)
    }

    @Test("the rest of a sentence needs no name, once, and right after it", arguments: [false, true])
    func theRest(isTheSameSentence: Bool) {
        var machine = machine()
        _ = speak(to: &machine)
        _ = machine.handle(.transcript("Versailles, abre o Notas", isFinal: true))
        _ = machine.handle(.requestFinished)
        machine.voiceGoesOnWithTheSentence(isTheSameSentence)
        #expect(speak(to: &machine).isEmpty || !isTheSameSentence, "it waits for the end")
        clock.advance(by: .milliseconds(320))
        _ = machine.handle(.voiceEnded)
        let call = opened(machine.handle(.transcript("Versailles, abre o Notas e fecha o Mail", isFinal: true)))
        #expect(call?.request == "abre o Notas e fecha o Mail")
        #expect(call?.goesOnWith == (isTheSameSentence ? "abre o Notas" : nil))
        #expect(call?.origin == .wakePhrase)
        guard isTheSameSentence else { return }
        _ = machine.handle(.requestFinished)
        machine.voiceGoesOnWithTheSentence(false)
        _ = machine.handle(.voiceStarted)
        clock.advance(by: .milliseconds(1_000))
        _ = machine.handle(.voiceEnded)
        #expect(opened(machine.handle(.transcript("e fecha o Mail", isFinal: true))) == nil)
    }

    @Test("a noise after what ran shows nothing and opens nothing", arguments: ["", "Versailles", "Versailles, abre o Notas."])
    func aCough(final: String) {
        var machine = machine()
        _ = speak(to: &machine)
        _ = machine.handle(.transcript("Versailles, abre o Notas", isFinal: true))
        _ = machine.handle(.requestFinished)
        machine.voiceGoesOnWithTheSentence(true)
        _ = speak(to: &machine)
        for partial in ["Versailles", "Versailles, abre", "Versailles, abre o Notas"] { #expect(machine.handle(.transcript(partial, isFinal: false)).isEmpty) }
        _ = machine.handle(.voiceEnded)
        let call = opened(machine.handle(.transcript(final, isFinal: true)))
        // The app knows that a sentence that is only what ran asks for nothing more.
        #expect(call == nil || call?.request == "abre o Notas." && call?.goesOnWith == "abre o Notas")
    }

    @Test func aSoundThatBeganWithTheLastWordKeepsTheRequestWaiting() {
        var machine = machine()
        #expect(speak(to: &machine) == [.finishRecognizer])
        machine.isKnownToBeQuiet = false
        #expect(machine.handle(.transcript("Versailles, abre o Notas", isFinal: true)).isEmpty)
        #expect(opened(machine.handle(.voiceEnded))?.request == "abre o Notas")
    }

    /// Without the pause these words are taken for somebody talking about the app.
    @Test func theRestIsOfACallEvenIfItReadsAsAMention() {
        var machine = machine()
        _ = speak(to: &machine)
        #expect(opened(machine.handle(.transcript("Versailles, abre o Notas", isFinal: true))) != nil)
        _ = machine.handle(.requestFinished)
        machine.voiceGoesOnWithTheSentence(true)
        _ = speak(to: &machine)
        _ = machine.handle(.voiceEnded)
        let call = opened(machine.handle(.transcript("Versilles abre o Notas e marca uma reunião na sexta", isFinal: true)))
        #expect(call?.goesOnWith == "abre o Notas")
        #expect(call?.request?.hasSuffix("abre o Notas e marca uma reunião na sexta") == true)
    }
}

/// The real listener, when what it hears and what it reads cross.
@Suite("A pause, while the listener is told of something else", .timeLimit(.minutes(5)))
struct PausesThatCrossTests {
    /// The screen, which takes its time when asked to.
    private final class SlowScreen: WakeActivationHandler, @unchecked Sendable {
        let calls = Box<[WakeActivation]>([]), told = Box<[WakeHearing]>([]), isSlow = Box(false), waits = Box(0)
        func prepareVoiceMode(_ call: WakeActivation) async {}
        func dismissPreparedVoiceMode() async {}
        func voiceLevelChanged(_ level: Float) {}
        func openVoiceMode(_ activation: WakeActivation) async { calls.update { $0.append(activation) } }
        func followUpWindowChanged(isOpen: Bool, until: ContinuousClock.Instant?) async {}
        func hearingChanged(_ hearing: WakeHearing, minimumLevel: Float?) async {
            told.update { $0.append(hearing) }
            guard isSlow.value else { return }
            waits.update { $0 += 1 }
            _ = await SignalWait.poll { !isSlow.value }
        }
    }

    private let audio = FakeWakeAudio(), screen = SlowScreen(), recognizer = FakeWakeRecognizer(), clock = ManualWakeClock()
    private let heard = Box<UInt64>(0)
    private let playing = Box(false), playingIsSlow = Box(false)

    /// The listening of the open window, in the middle of a sentence.
    private func listening() async throws -> WakeListener {
        let listener = WakeListener(
            settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, preferredLanguages: ["pt-BR"]),
            audio: audio, recognizer: recognizer, handler: screen, locale: "pt-BR",
            configuration: WakeListenerConfiguration(tickInterval: nil), clock: clock,
            soundPlaying: { [playing, playingIsSlow] in
                if playingIsSlow.value { _ = await SignalWait.poll { !playingIsSlow.value } }
                return playing.value
            }, mayRunAtAPause: { pause.mayRun($0) })
        await listener.start()
        await listener.requestStarted()
        await listener.settle()
        await listener.requestFinished()
        try #require(await SignalWait.poll { audio.isOpen })
        for _ in 0..<4 { await hear(0.001) }
        for _ in 0..<14 { await hear(0.2) }
        try #require(await SignalWait.poll { recognizer.sessions.value.count == 1 })
        return listener
    }

    /// 80 ms of sound, heard to the end unless the screen holds it up.
    private func hear(_ level: Float) async {
        clock.advance(by: .milliseconds(80))
        heard.update { $0 += 80_000_000 }
        audio.send(level: level, at: heard.value)
        guard !screen.isSlow.value else { return }
        await audio.allTaken()
    }

    private func pauses() async throws -> FakeWakeSession {
        for _ in 0..<4 { await hear(0.001) }
        let session = try #require(recognizer.sessions.value.last)
        try #require(await SignalWait.poll { session.finished.value })
        return session
    }

    @Test func theWordsBeforeThePauseComeTooLate() async throws {
        let listener = try await listening(), session = try await pauses()
        screen.isSlow.value = true
        session.say("fecha a janela", isFinal: true)
        try #require(await SignalWait.poll { screen.waits.value > 0 })
        await hear(0.2)
        try #require(await SignalWait.poll { recognizer.sessions.value.count == 2 })
        screen.isSlow.value = false
        await session.allTaken()
        await listener.settle()
        #expect(screen.calls.value.isEmpty)
        await listener.shutdown()
    }

    @Test func theVoiceThatWentOnComesBeforeTheWords() async throws {
        let listener = try await listening(), session = try await pauses()
        screen.isSlow.value = true
        await hear(0.25)
        try #require(await SignalWait.poll { screen.waits.value > 0 })
        session.say("abre o Notas", isFinal: true)
        _ = await SignalWait.poll(limit: .milliseconds(200)) { !screen.calls.value.isEmpty }
        #expect(screen.calls.value.isEmpty)
        screen.isSlow.value = false
        #expect(await SignalWait.poll { recognizer.sessions.value.count == 2 })
        await listener.shutdown()
    }

    /// The second reading may lose the end that the first one had.
    @Test func aDenialThatWasReadStays() async throws {
        let listener = try await listening(), session = try await pauses()
        session.say("fecha a janela não", isFinal: true)
        await session.allTaken()
        for _ in 0..<3 { await hear(0.2) }
        try #require(await SignalWait.poll { recognizer.sessions.value.count == 2 })
        let again = try #require(recognizer.sessions.value.last)
        again.say("fecha", isFinal: false)
        await again.allTaken()
        for _ in 0..<8 { await hear(0.001) }
        try #require(await SignalWait.poll { again.finished.value })
        again.say("fecha a janela", isFinal: true)
        #expect(await SignalWait.poll { !screen.calls.value.isEmpty })
        #expect(screen.calls.value.map(\.request) == ["fecha a janela não"])
        await listener.shutdown()
    }

    @Test func aSoundThatBeganWithTheLastWordIsWaitedFor() async throws {
        let listener = try await listening()
        playingIsSlow.value = true
        let session = try await pauses()
        session.say("abre o Notas", isFinal: true)
        playing.value = true
        playingIsSlow.value = false
        await session.allTaken()
        await hear(0.001)
        #expect(screen.calls.value.isEmpty)
        for _ in 0..<4 { await hear(0.001) }
        #expect(await SignalWait.poll { !screen.calls.value.isEmpty })
        #expect(screen.calls.value.map(\.request) == ["abre o Notas"] && screen.calls.value.first?.soundWhileSaid == true)
        await listener.shutdown()
    }

    /// Meanwhile the microphone may still be open, and what it hears is not for this listener.
    @Test func theRestIsKnownHoweverLongTheLastRecognizerTakesToGo() async throws {
        let listener = try await listening(), session = try await pauses(), paused = clock.now
        session.isSlow.value = true
        session.say("abre o Notas", isFinal: true)
        try #require(await SignalWait.poll { session.cancelled.value })
        for level in [0.001, 0.2, 0.2, 0.001, 0.001, 0.001, 0.001, 0.001, 0.001, 0.001] as [Float] { await hear(level) }
        session.isSlow.value = false
        try #require(await SignalWait.poll { screen.calls.value.count == 1 })
        await listener.settle()
        await listener.requestFinished()
        try #require(await SignalWait.poll { audio.isOpen })
        // The microphone between the two kept it, and gives it back.
        for index in 1...3 {
            audio.send(level: 0.2, at: heard.value + UInt64(index), age: clock.now - paused - .milliseconds(80 * index))
        }
        await audio.allTaken()
        for _ in 0..<8 { await hear(0.001) }
        let again = try #require(recognizer.sessions.value.last)
        try #require(recognizer.sessions.value.count == 2)
        try #require(await SignalWait.poll { again.finished.value })
        again.say("abre o Notas e fecha o Mail", isFinal: true)
        #expect(await SignalWait.poll { screen.calls.value.count == 2 })
        #expect(screen.calls.value.last?.goesOnWith == "abre o Notas")
        await listener.shutdown()
    }

    /// Apple's session takes some 45 ms to close, and a busy machine makes it more.
    @Test func thePersonIsHeardWhileTheWordsAreRead() async throws {
        let listener = try await listening(), session = try #require(recognizer.sessions.value.last)
        session.isSlow.value = true
        _ = try await pauses()
        async let voice: Void = hear(0.2)
        #expect(await SignalWait.poll(limit: .seconds(20)) { session.cancelled.value })
        session.isSlow.value = false
        await voice
        #expect(await SignalWait.poll { recognizer.sessions.value.count == 2 })
        await listener.shutdown()
    }

    @Test("the app takes the microphone while the last recognizer goes away", arguments: [true, false])
    func nothingIsReadForNobody(bySettings: Bool) async throws {
        let listener = try await listening(), session = try await pauses()
        session.isSlow.value = true
        async let voice: Void = hear(0.2)
        try #require(await SignalWait.poll { session.cancelled.value })
        async let end: Void = bySettings ? listener.shutdown() : listener.requestStarted()
        try #require(await SignalWait.poll { await listener.state != .recognizing })
        session.isSlow.value = false
        _ = await (voice, end)
        await listener.settle()
        #expect(recognizer.sessions.value.count == 1)
        await listener.shutdown()
    }

    @Test func theWordsStayOnTheScreenWhileTheyAreReadAgain() async throws {
        let listener = try await listening()
        let first = try #require(recognizer.sessions.value.last)
        first.say("abre o", isFinal: false)
        await first.allTaken()
        let session = try await pauses()
        session.say("abre o", isFinal: true)
        await session.allTaken()
        for _ in 0..<3 { await hear(0.2) }
        try #require(await SignalWait.poll { recognizer.sessions.value.count == 2 })
        let again = try #require(recognizer.sessions.value.last)
        for text in ["abre", "abre o", "abre o Notas"] { again.say(text, isFinal: false) }
        await again.allTaken()
        let shown = try #require(screen.told.value.firstIndex(of: .words("abre o")))
        #expect(screen.told.value[shown...] == [.words("abre o"), .words("abre o Notas")])
        await listener.shutdown()
    }
}

/// The real listener in a room, with words, pauses and noise, and time by hand.
@Suite("Whole requests and pauses, in a room")
struct PausesInARoomTests {
    /// What is said, with "|" where somebody may pause.
    private static let sentences = [
        "abre o Notas | e fecha o Mail", "abre o | Notas", "abre o Google | Chrome", "abre o Notas | não | o Mail", "pausa | o vídeo",
        "pausa o vídeo | daqui a dez minutos", "rola pra baixo | um pouco", "rola | pra baixo", "vai pro topo | e abre o Mail",
        "escreve que | eu vou me atrasar", "manda um oi | pra Ana", "fecha a janela | do Safari", "volta | dez segundos",
        "tela cheia | não", "abre o Notas | e escreve comprar leite", "aumenta o volume | da música", "abre | o Mail | por favor",
    ]

    private struct Outcome { var calls: [(call: WakeActivation, at: Duration)]; var end: Duration; var sessions: Int; var story: String }

    private func outcome(_ sentence: String, pause length: Int, pace: Double = 1, voice: Float = 0.12, window: Bool = true, playing: Bool? = false,
                         early: Bool, sound: @escaping (Duration) -> Float = Room.fan(0.002)) async -> Outcome {
        let mayRun: (@Sendable (String) -> Bool)? = early ? { @Sendable in pause.mayRun($0) } : nil
        let room = Room(voice: voice, window: window, soundPlaying: { playing }, mayRunAtAPause: mayRun, sound: sound)
        await room.open()
        let end = room.say("Versailles " + sentence.replacing("|", with: "\(length)"), at: .seconds(4), pace: pace)
        let calls = await room.live(until: end + .seconds(5))
        let story = room.story
        await room.listener.shutdown()
        return Outcome(calls: calls, end: end, sessions: room.recognizer.sessions.value.count, story: story)
    }

    private func said(_ sentence: String) -> [String] { words(sentence.replacing("|", with: " ")) }
    /// The words of each sentence once: a call that goes on with another has the words of both.
    private func heard(_ calls: [WakeActivation]) -> [String] {
        calls.indices.filter { $0 + 1 == calls.count || calls[$0 + 1].goesOnWith == nil }.compactMap { calls[$0].request }.flatMap(words)
    }

    @Test("no word is lost, whatever the pause", arguments: [120, 200, 240, 280, 320, 360, 400, 440], [0.8, 1, 1.4])
    func noWordIsLost(length: Int, pace: Double) async {
        for sentence in Self.sentences {
            for window in [true, false] {
                let now = await outcome(sentence, pause: length, pace: pace, window: window, early: true)
                let before = await outcome(sentence, pause: length, pace: pace, window: window, early: false)
                let heard = heard(now.calls.map(\.call))
                #expect(heard == said(sentence) || heard == self.heard(before.calls.map(\.call)),
                        "\(sentence), \(length) ms, window \(window): \(now.calls.map(\.call.request)) instead of \(before.calls.map(\.call.request)); \(now.story)")
                // What runs early is only the start of the sentence, and the rest knows it.
                #expect(now.calls.count <= 2)
                if now.calls.count == 2 {
                    #expect(now.calls[1].call.goesOnWith == now.calls[0].call.request && now.calls[1].call.origin == .wakePhrase)
                    #expect(pause.mayRun(now.calls[0].call.request ?? ""))
                }
            }
        }
    }

    @Test("a sentence begun while the last request ran is not cut by its pause", arguments: [200, 320, 440], [Duration.milliseconds(900), .milliseconds(1_800)])
    func begunBeforeAnybodyListened(length: Int, request: Duration) async {
        for sentence in ["Versailles fecha a janela | do Safari", "Versailles abre o Mail | e fecha o Notas", "abre o Mail | e fecha o Notas"] {
            var words: [[String]] = []
            for early in [true, false] {
                let mayRun: (@Sendable (String) -> Bool)? = early ? { @Sendable in pause.mayRun($0) } : nil
                let room = Room(voice: 0.12, soundPlaying: { false }, mayRunAtAPause: mayRun, sound: Room.fan(0.002))
                await room.open()
                let end = room.say("Versailles manda um oi pra Ana", at: .seconds(4))
                let last = room.say(sentence.replacing("|", with: "\(length)"), at: end + .milliseconds(1_000))
                words.append(heard(await room.live(until: last + .seconds(5), request: request).map(\.call)))
                await room.listener.shutdown()
            }
            #expect(words[0] == words[1], "\(sentence), \(length) ms, \(request)")
        }
    }

    /// From another start, the recognizer writes other words for the same sound (measured with recorded voices).
    @Test("a sentence is read again from where it was read first", arguments: ["abre o 320 Notas", "abre o Notas 320 e fecha o Mail", "abre o Notas 320 e 640 fecha o Mail"],
          [Duration.seconds(4), .milliseconds(4_080)])
    func readFromTheSameStart(sentence: String, begins: Duration) async {
        let room = Room(voice: 0.12, soundPlaying: { false }, mayRunAtAPause: { pause.mayRun($0) }, sound: Room.fan(0.002))
        await room.open()
        let end = room.say("Versailles " + sentence, at: begins)
        let calls = await room.live(until: end + .seconds(5))
        let starts = room.recognizer.sessions.value.map(\.hearsFrom.value)
        #expect(starts.count > 1 && Set(starts).count == 1, "\(starts)")
        #expect(calls.last.flatMap(\.call.request).map(words) == words(sentence).filter { Int($0) == nil })
        await room.listener.shutdown()
    }

    @Test func theRestOfWhatWasRefusedIsNoRequest() async {
        let room = Room(voice: 0.12, soundPlaying: { false }, mayRunAtAPause: { pause.mayRun($0) }, sound: Room.fan(0.002))
        await room.open()
        let end = room.say("Versailles abre o Notas 320 e fecha o Mail", at: .seconds(4))
        let calls = await room.live(until: end + .seconds(5), isTaken: false)
        #expect(calls.map(\.call.request) == ["abre o Notas"])
        await room.listener.shutdown()
    }

    @Test("a whole request runs about a quarter of a second after its last word", arguments: ["abre o Notas", "pausa o vídeo", "rola pra baixo", "vai pro topo"],
          [Float(0.0005), 0.002, 0.0126])
    func soon(request: String, noise: Float) async throws {
        let voice = max(0.12, noise * 6)
        let now = await outcome(request, pause: 0, voice: voice, early: true, sound: Room.fan(noise))
        let before = await outcome(request, pause: 0, voice: voice, early: false, sound: Room.fan(noise))
        let after = try #require(now.calls.first, "\(now.story)").at - now.end, was = try #require(before.calls.first).at - before.end
        #expect(now.calls.map(\.call.request) == [request])
        #expect(after <= .milliseconds(340), "\(after)")
        #expect(was - after >= .milliseconds(240), "\(was) before")
    }

    @Test("over music, or with this Mac playing, all waits as before", arguments: [true, nil] as [Bool?])
    func overMusic(playing: Bool?) async throws {
        for sentence in ["abre o Notas", "abre o Notas | e fecha o Mail"] {
            let now = await outcome(sentence, pause: 320, playing: playing, early: true)
            let before = await outcome(sentence, pause: 320, playing: playing, early: false)
            #expect(now.calls.map(\.call.request) == before.calls.map(\.call.request))
            #expect(now.calls.map(\.at) == before.calls.map(\.at))
        }
        // From somewhere else in the room: no pause is heard in it.
        let now = await outcome("abre o Notas", pause: 0, voice: 0.16, early: true, sound: Room.music(0.04))
        #expect(now.calls.map(\.call.request) == ["abre o Notas"], "\(now.story)")
    }

    @Test("a request that waits comes no later, and is read at most twice", arguments: ["fecha o Notas", "manda um oi pra Ana", "que horas são"])
    func noLater(request: String) async throws {
        let now = await outcome(request, pause: 0, early: true), before = await outcome(request, pause: 0, early: false)
        #expect(now.calls.map(\.call.request) == [request])
        let after = try #require(now.calls.first).at, was = try #require(before.calls.first).at
        #expect(after <= was)
        #expect(now.sessions <= before.sessions + 1)
    }
}
