import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesWindows

/// A microphone that hears what the test says.
private final class Source: WindowsRequestVoice, @unchecked Sendable {
    let (events, input) = AsyncStream<VoiceEvent>.makeStream()
    private let lock = NSLock()
    private var isOpen = false
    private var held = false
    var isHeld: Bool { lock.withLock { held } }
    func setManualEndpointing(_ manual: Bool) async { lock.withLock { held = manual } }
    func finishUtterance() async { input.yield(.endpointReached) }
    var open: Bool { lock.withLock { isOpen } }
    func startListening(locale: String, format: AudioFormat) async throws { lock.withLock { isOpen = true } }
    func stopListening() async { lock.withLock { isOpen = false } }
    private var speaks: (@Sendable () -> Void)?
    var whileSpeaking: (@Sendable () -> Void)? { get { lock.withLock { speaks } } set { lock.withLock { speaks = newValue } } }
    func speak(_ text: String, voice: String?, locale: String) async throws {
        whileSpeaking?()
        whileSpeaking = nil
    }
    func stopSpeaking() async {}
    func say(_ text: String) {
        input.yield(.transcript(Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                           startedAt: Date(), updatedAt: Date(), providerID: "openai-stt")))
    }
}

private let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

@Suite("Voice after pressing Falar")
struct CalledVoiceIOTests {
    @Test func onlyTheHeldRequestWaitsForTheKey() async throws {
        let source = Source(), voice = CalledVoiceIO(source)
        var events = voice.events.makeAsyncIterator()
        voice.press(held: true)
        try await voice.startListening(locale: "pt-BR", format: format)
        #expect(source.isHeld)
        await voice.finishUtterance()
        #expect(await events.next() == .endpointReached)
        await voice.stopListening()
        voice.goOn()
        try await voice.startListening(locale: "pt-BR", format: format)
        #expect(!source.isHeld, "the conversation ends on silence again")
        await voice.stopListening()
    }

    /// The session says it listens before the microphone is open, and the time to talk is counted from then: a held shortcut taken for
    /// anything else, or anything else for one, waited a minute for nobody.
    @Test func whatItListensForIsKnownBeforeTheMicrophoneOpens() async throws {
        let voice = CalledVoiceIO(Source())
        voice.press(held: true)
        #expect(voice.listensFor == .request(held: true), "the first press since the app opened")
        #expect(voice.lowersTheSound == ShortcutHold.tapLimit)
        try await voice.startListening(locale: "pt-BR", format: format)
        #expect(voice.listensFor == .request(held: true))
        await voice.stopListening()
        #expect(voice.listensFor == .answer, "the session opens the next one by itself, for what it asked")
        voice.press()
        #expect(voice.listensFor == .request(held: false))
        try await voice.startListening(locale: "pt-BR", format: format)
        await voice.stopListening()
        voice.goOn()
        #expect(voice.listensFor == .conversation)
    }

    /// As on the Mac: music goes on over a microphone that may wait for long.
    @Test func onlyWhoIsSpeakingHasTheSoundLowered() async throws {
        let voice = CalledVoiceIO(Source())
        func opened() async throws -> Duration? {
            try await voice.startListening(locale: "pt-BR", format: format)
            return voice.lowersTheSound
        }
        voice.press(held: true)
        #expect(try await opened() == ShortcutHold.tapLimit)
        voice.press(origin: .wakePhrase)
        #expect(try await opened() == .zero)
        voice.press(conversation: true)
        #expect(try await opened() == nil)
        voice.goOn()
        #expect(try await opened() == nil)
        #expect(try await opened() == nil, "for a question of the assistant")
    }

    /// The shortcut speaks over it.
    @Test func whatIsReadAloudIsKnownWhileItLasts() async throws {
        let source = Source(), voice = CalledVoiceIO(source)
        #expect(!voice.isSpeaking)
        source.whileSpeaking = { #expect(voice.isSpeaking) }
        try await voice.speak("Não deu", voice: nil, locale: "pt-BR")
        #expect(source.whileSpeaking == nil && !voice.isSpeaking)
    }

    @Test("the sentence after the press is a request; later ones pass only when they are for the assistant")
    func marksAndFilters() async throws {
        let source = Source()
        let voice = CalledVoiceIO(source, isRequest: { words, playing in words.hasPrefix("abre") && !playing })
        var events = voice.events.makeAsyncIterator()
        func next() async -> Transcript? {
            guard case let .transcript(heard)? = await events.next() else { return nil }
            return heard
        }
        voice.press()
        try await voice.startListening(locale: "pt-BR", format: format)
        source.say("o bloco de notas, abre e escreve um poema")
        #expect(await next()?.origin == .shortcut)

        // Talk with somebody else never reaches the session; the next request does.
        source.say("e depois disse que vinha jantar")
        source.say("abre o navegador")
        let request = await next()
        #expect(request?.text == "abre o navegador")
        #expect(request?.origin == .openMicrophone && request?.conversation == .silence)

        // A "sim" is only an answer while something is asked, and it keeps its own proof of who said it.
        source.say("sim")
        voice.setAsking(false)
        source.say("para")
        #expect(await next()?.text == "para")
        voice.setAsking(true)
        source.say("sim")
        let yes = await next()
        #expect(yes?.text == "sim" && yes?.conversation == nil && yes?.origin == .openMicrophone)

        // The session opened it for the answer to its own question: any words.
        try await voice.startListening(locale: "pt-BR", format: format)
        source.say("para a minha irmã Joana")
        #expect(await next()?.text == "para a minha irmã Joana")
    }

    /// "O segundo" is an answer only for a question that offers two, and that one is the session's to know.
    @Test("what answers the question on the screen reaches it, with what the microphone says of it over sound")
    func theQuestionTellsWhatAnswersIt() async throws {
        let source = Source(), playing = Flag(false), asked = Foundation.UUID()
        let voice = CalledVoiceIO(source, soundPlaying: { playing.value }, isRequest: { _, _ in false }, isForeign: { _ in true },
                                  measure: { _ in .room })
        voice.answers(.init(pending: { asked }, isAnswer: { $0 == "o segundo" }))
        var events = voice.events.makeAsyncIterator()
        func next() async -> Transcript? {
            guard case let .transcript(heard)? = await events.next() else { return nil }
            return heard
        }
        voice.goOn()
        try await voice.startListening(locale: "pt-BR", format: format)
        #expect(voice.listensFor == .conversation)
        voice.setAsking(true)
        // Said to somebody else, it goes no further.
        source.say("o terceiro")
        source.say("o segundo")
        let first = try #require(await next())
        #expect(first.text == "o segundo")
        #expect(first.origin == .openMicrophone && first.soundWhileSaid == nil && first.measured == nil, "in silence the question knows")
        #expect(voice.question(of: first) == asked)
        #expect(voice.question(of: first) == nil, "asked once")
        playing.value = true
        source.say("o segundo")
        let second = await next()
        #expect(second?.soundWhileSaid == true && second?.measured == .room)
    }

    /// A video can say the name. What follows it is a request, but no key vouches for who made it.
    @Test("the sentence after the name alone is a request called by name, with what played while it was said")
    func afterTheNameAlone() async throws {
        let source = Source(), playing = Flag(false), measured = OSAllocatedUnfairLock<MeasuredVoice?>(initialState: .room)
        let voice = CalledVoiceIO(source, soundPlaying: { playing.value }, measure: { _ in measured.withLock { $0 } })
        var events = voice.events.makeAsyncIterator()
        func next() async -> Transcript? {
            guard case let .transcript(heard)? = await events.next() else { return nil }
            return heard
        }
        func ask() async throws -> Transcript? {
            voice.press(origin: .wakePhrase)
            try await voice.startListening(locale: "pt-BR", format: format)
            source.say("abre o navegador")
            let heard = await next()
            await voice.stopListening()
            return heard
        }
        let quiet = try await ask()
        #expect(quiet?.origin == .wakePhrase && quiet?.soundWhileSaid == false && quiet?.measured == nil)
        playing.value = true
        let near = try await ask()
        #expect(near?.origin == .wakePhrase && near?.soundWhileSaid == true && near?.measured == .room)
        measured.withLock { $0 = .loudspeaker }
        #expect(try await ask()?.text == "", "what this computer said is nobody's request")
        voice.press()
        try await voice.startListening(locale: "pt-BR", format: format)
        source.say("abre o navegador")
        #expect(await next()?.origin == .shortcut, "the next press is a press again")
    }

    @Test("words heard while the person types do not reach the session")
    func typingWins() async throws {
        let source = Source(), typing = Flag(true)
        let voice = CalledVoiceIO(source, wordsCount: { !typing.value })
        var events = voice.events.makeAsyncIterator()
        voice.press()
        try await voice.startListening(locale: "pt-BR", format: format)
        source.say("abre o navegador")
        source.input.yield(.endpointReached)
        guard case .endpointReached? = await events.next() else { Issue.record("the words passed"); return }
        typing.value = false
        source.say("abre o navegador")
        guard case .transcript? = await events.next() else { Issue.record("the words did not pass"); return }
    }

    @Test("words still being judged when the conversation ends go nowhere, and the next request is heard")
    func theEndDropsWhatIsBeingJudged() async throws {
        let source = Source(), (judging, begins) = AsyncStream<Void>.makeStream(), (verdicts, verdict) = AsyncStream<Bool>.makeStream()
        let voice = CalledVoiceIO(source, isRequest: { _, _ in
            begins.yield()
            return await verdicts.first { _ in true } ?? false
        })
        var events = voice.events.makeAsyncIterator()
        voice.press()
        voice.goOn()
        try await voice.startListening(locale: "pt-BR", format: format)
        source.say("o jogo é às nove")
        _ = await judging.first { _ in true }
        voice.endConversation()
        voice.press()
        try await voice.startListening(locale: "pt-BR", format: format)
        verdict.yield(true)
        source.say("que horas são")
        guard case let .transcript(heard)? = await events.next() else { Issue.record("nothing was heard"); return }
        #expect(heard.text == "que horas são" && heard.origin == .shortcut)
    }

    @Test("words said while the computer plays sound are marked, even when it ends with them")
    func remembersSound() async throws {
        let source = Source(), playing = Flag(true)
        let voice = CalledVoiceIO(source, soundPlaying: { playing.value })
        var events = voice.events.makeAsyncIterator()
        voice.goOn()
        try await voice.startListening(locale: "pt-BR", format: format)
        source.input.yield(.userSpeechStarted)
        _ = await events.next()
        playing.value = false
        source.say("aumenta o volume")
        guard case let .transcript(heard)? = await events.next() else { Issue.record("no transcript"); return }
        #expect(heard.conversation == .playing)
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    var value: Bool { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
}

@Suite("Microphone left open after a request")
struct OpenConversationTests {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [String] { lock.withLock { lines } }
    }

    private func conversation(_ voice: CalledVoiceIO, _ log: Log, window: Duration = .milliseconds(200),
                              hearsHere: Bool = true, isSomebodyThere: Bool = true, pause: Duration = .milliseconds(10)) -> OpenConversation {
        OpenConversation(
            voice: voice,
            session: .init(listen: {
                log.add("listen")
                guard isSomebodyThere else { return false }
                try? await voice.startListening(locale: "pt-BR", format: format)
                return true
            }, close: {
                log.add("close")
                await voice.stopListening()
            }, hearsHere: { hearsHere }, tellHow: { log.add("tell") }, over: { log.add("over") }),
            window: { window }, volume: { if $0 { log.add("low") } }, pause: pause, reading: .milliseconds(10))
    }

    @Test("with nobody on this computer to hear it, it closes, and the pill says how to speak again, unless it has something to read",
          .timeLimit(.minutes(1)), arguments: [AgentState.acting, .error])
    func nobodyHere(before state: AgentState) async throws {
        let (source, voice) = try await pressed()
        let log = Log(), open = conversation(voice, log, hearsHere: false), told = state == .error ? ["low", "over"] : ["low", "over", "tell"]
        for state in [AgentState.listening, .thinking, state, .idle] { await open.handle(.stateChanged(state)) }
        while log.all.count < told.count { try await Task.sleep(for: .milliseconds(5)) }
        #expect(log.all == told && !source.open && !voice.isConversing)
    }

    @Test("with nobody at the computer it does not listen again, and is over", .timeLimit(.minutes(1)))
    func nobodyThere() async throws {
        let (source, voice) = try await pressed()
        await voice.stopListening()
        let log = Log(), open = conversation(voice, log, isSomebodyThere: false)
        for state in [AgentState.listening, .thinking, .idle] { await open.handle(.stateChanged(state)) }
        while log.all.last != "over" { try await Task.sleep(for: .milliseconds(5)) }
        #expect(log.all == ["low", "listen", "over"] && !source.open && !voice.isConversing)
    }

    private func pressed() async throws -> (Source, CalledVoiceIO) {
        let source = Source(), voice = CalledVoiceIO(source)
        voice.press(conversation: true)
        try await voice.startListening(locale: "pt-BR", format: format)
        return (source, voice)
    }

    @Test("it listens again after the request, without lowering the sound, and closes when nobody speaks")
    func listensAgainThenCloses() async throws {
        let (source, voice) = try await pressed()
        let log = Log(), open = conversation(voice, log)
        for state in [AgentState.listening, .thinking, .acting, .idle] { await open.handle(.stateChanged(state)) }
        for _ in 0..<300 where !(log.all.contains("listen") && source.open) { try await Task.sleep(for: .milliseconds(10)) }
        await open.handle(.stateChanged(.listening))
        #expect(log.all == ["low", "listen"] && source.open)
        for _ in 0..<300 where source.open || voice.isConversing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(log.all == ["low", "listen", "close"] && !source.open && !voice.isConversing)
    }

    @Test("stopped by the person, or not asked for as a conversation, the microphone does not stay open",
          arguments: [InterruptSource.escapeKey, .shortcut, .ui, .safety, nil])
    func closesForGood(stopped: InterruptSource?) async throws {
        let (source, voice) = try await pressed()
        // The shortcut, and not "Ativar escuta".
        if stopped == nil { voice.press() }
        let log = Log(), open = conversation(voice, log, window: .seconds(60))
        await open.handle(.stateChanged(.thinking))
        if let stopped {
            await open.handle(.interrupted(stopped))
            await open.handle(.stateChanged(.interrupted))
        }
        await open.handle(.stateChanged(.idle))
        try await Task.sleep(for: .milliseconds(200))
        #expect(log.all.isEmpty && !source.open)
        #expect(!voice.isConversing)
    }

    @Test("\"para\" and a hand on the mouse end the request, and the conversation goes on",
          .timeLimit(.minutes(1)), arguments: [InterruptSource.voice, .userMouse, .userKeyboard])
    func aStoppedRequestIsNotTheEnd(source stop: InterruptSource) async throws {
        let (source, voice) = try await pressed()
        await voice.stopListening()
        let log = Log(), open = conversation(voice, log, window: .seconds(60))
        for event in [AgentEvent.stateChanged(.thinking), .interrupted(stop), .stateChanged(.interrupted), .stateChanged(.idle)] {
            await open.handle(event)
        }
        while !source.open { try await Task.sleep(for: .milliseconds(5)) }
        #expect(log.all == ["listen"] && voice.isConversing)
        await open.end()
    }

    @Test("ended in the pause between two requests, it does not open again, and is over", .timeLimit(.minutes(1)))
    func endsInThePause() async throws {
        let (source, voice) = try await pressed()
        let log = Log(), open = conversation(voice, log, pause: .milliseconds(300))
        for state in [AgentState.listening, .thinking, .idle] { await open.handle(.stateChanged(state)) }
        voice.endConversation()
        while log.all.last != "over" { try await Task.sleep(for: .milliseconds(5)) }
        #expect(log.all == ["low", "over"] && !source.open)
    }

    @Test("a typed request opens no microphone")
    func typedStaysQuiet() async throws {
        let source = Source(), log = Log(), open = conversation(CalledVoiceIO(source), log)
        for state in [AgentState.thinking, .idle] { await open.handle(.stateChanged(state)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(log.all.isEmpty && !source.open)
    }
}
