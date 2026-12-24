import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesMac

/// An open conversation while another process of this Mac plays: the microphone hears the loudspeaker too.
@Suite("AppShell open conversation over sound", .timeLimit(.minutes(5)))
@MainActor
struct ConversationOverSoundTests {
    private actor Voice: InvocationVoiceControlling {
        nonisolated let events: AsyncStream<VoiceEvent>
        private let continuation: AsyncStream<VoiceEvent>.Continuation
        nonisolated let errors = AsyncStream<VersaillesError> { _ in }
        nonisolated let level = AsyncStream<Float> { _ in }
        private(set) var starts = 0
        init() { (events, continuation) = AsyncStream.makeStream(of: VoiceEvent.self) }
        var isListeningNow: Bool { true }
        func startListening(locale: String, format: AudioFormat) async throws { starts += 1 }
        func stopListening() async {}
        nonisolated func emit(_ event: VoiceEvent) { continuation.yield(event) }
    }

    private actor Coordinator: InvocationTurnCoordinating {
        private(set) var turns: [Transcript] = []
        private(set) var drafts: [String] = []
        private(set) var interrupts = 0
        private var holdNext = false
        private var gate: CheckedContinuation<Void, Never>?
        func hold() { holdNext = true }
        func letGo() {
            gate?.resume()
            gate = nil
        }
        func runTurn(transcript: Transcript) async {
            turns.append(transcript)
            guard holdNext else { return }
            holdNext = false
            await withCheckedContinuation { gate = $0 }
        }
        /// A session with no player on the screen.
        func runSubmittedTurn(transcript: Transcript) async -> InvocationTurnEnding {
            await runTurn(transcript: transcript)
            return FastPathEngine().playerRequest(transcript) == nil ? .finished : .ignored
        }
        func speculate(partial: Transcript) async { drafts.append(partial.text) }
        func interrupt() async {
            interrupts += 1
            letGo()
        }
    }

    @MainActor private final class Mac {
        var plays: Bool?
        /// How many times the panel asked whether something plays.
        private(set) var asked = 0
        init(_ plays: Bool?) { self.plays = plays }
        func playing() -> Bool? { asked += 1; return plays }
    }

    /// The two seconds of the hint end when the test says so; the other timers never do.
    private actor HintTime {
        private let end = AsyncStream<Void>.makeStream()
        func sleep(_ duration: Duration) async throws {
            guard duration == InvocationPanelController.soundHintDuration else { return try await UnexercisedClocks.watchdogSleep(duration) }
            for await _ in end.stream { return }
        }
        nonisolated func elapse() { end.continuation.yield() }
    }

    private struct Fixture {
        let voice = Voice(), coordinator = Coordinator(), hintTime = HintTime()
        let model: InvocationPanelModel
        let controller: InvocationPanelController
        let mac: Mac

        /// `measured`: what the microphone says of each final. `recentLine`: what the request before left to go on with.
        /// `here`: what an order may be about on this Mac. `writes`: whether somebody is writing, which nothing nobody measured may cover.
        @MainActor init(plays: Bool?, measured: @escaping (Transcript) async -> MeasuredVoice? = { _ in nil }, byName: Bool = false, here: String? = nil,
                        writes: @escaping (String) -> Bool = { _ in false },
                        watchdogSleep: (@Sendable (Duration) async throws -> Void)? = nil, dismiss: @escaping () -> Void = {},
                        recentLine: @escaping @Sendable () -> String? = { nil }) {
            let mac = Mac(plays)
            self.mac = mac
            let model = InvocationPanelModel()
            self.model = model
            controller = InvocationPanelController(
                model: model, voice: CalledVoice(voice, origin: .shortcut), coordinator: coordinator,
                idleTimeout: UnexercisedClocks.idleTimeout, audioLimit: .seconds(7_000),
                watchdogSleep: watchdogSleep ?? { [hintTime] in try await hintTime.sleep($0) },
                present: {}, dismiss: dismiss, announce: { _ in }, frontmostApplication: { "com.apple.Safari" })
            let fast = RoutingServices(registry: ProviderRegistry(), applications: InstalledAppsCatalog(initialApps: [
                InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app")
            ])).fastPath
            let names = WakePhraseDetector(phrases: ["Versailles"])
            controller.configureLiveSpeech(fastPath: fast, applicationNames: { ["Notas"] }, recentLine: recentLine)
            controller.configureConversation(window: .seconds(60), soundPlaying: { mac.playing() }, isRequest: {
                HeardVoice.isForTheConversation($0, fastPath: fast, locale: "pt-BR", soundPlaying: $1, names: names, lastActionLine: recentLine())
            }, hintOverSound: {
                HeardVoice.hintOverSound(for: $0, fastPath: fast, locale: "pt-BR", phrases: ["Versailles"], preferredLanguages: ["pt-BR"],
                                         lastActionLine: recentLine())
            }, saidByName: { names.wordsAfterTheName(in: $0) }, passesWhenNobodyCanTell: {
                byName && HeardVoice.opensOrClosesByName($0, fastPath: fast, locale: "pt-BR")
            }, measure: measured, isItsTargetHere: { words, measured in measured == nil ? !writes(words) : here.map(words.contains) == true })
        }

        func hear(_ text: String, final: Bool = true, pause: Bool = false) {
            let now = Date()
            voice.emit(.transcript(Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now,
                                              updatedAt: now, providerID: "test", endsSegment: pause)))
            if final { voice.emit(.endpointReached) }
        }

        func say(_ text: String) {
            voice.emit(.userSpeechStarted)
            hear(text)
        }

        /// The turns of everything heard so far: a scroll always passes, so its turn comes after theirs.
        func turns() async -> [Transcript] {
            let scroll = "rola pra baixo"
            func scrolls() async -> Int { await coordinator.turns.count { $0.text == scroll } }
            let before = await scrolls()
            say(scroll)
            await waitWhile { await scrolls() == before }
            return await coordinator.turns.filter { $0.text != scroll }
        }
    }

    @Test("the first words, too, are nobody's request while something plays", arguments: [
        "clica no botão de inscrever", "manda esse vídeo para um amigo", "abre o link na descrição", "abre as Notas",
        "rola pra baixo e manda para a Ana",
    ], [true, nil] as [Bool?])
    func whatTheLoudspeakerSaysIsNoRequest(words: String, plays: Bool?) async {
        let f = Fixture(plays: plays)
        f.controller.open()
        f.say(words)
        #expect(await f.turns().isEmpty)
        f.say(words)
        #expect(await f.turns().isEmpty, "nor after a request")
        await f.controller.shutdown()
    }

    @Test func aPartialOverSoundRunsNothingAndReachesNoModel() async {
        for plays in [true, false] {
            let f = Fixture(plays: plays)
            f.controller.open()
            f.voice.emit(.userSpeechStarted)
            f.hear("manda esse", final: false)
            await waitWhile { await f.voice.starts == 0 }
            f.hear("abre as Notas", final: false, pause: true)
            f.hear("abre as Notas")
            let turns = await f.turns().map { $0.text.lowercased() }
            #expect(turns == (plays ? [] : ["abre as notas"]))
            if plays { #expect(await f.coordinator.drafts.isEmpty) }
            await f.controller.shutdown()
        }
    }

    @Test("a video that stops right after its sentence was still heard")
    func soundThatStopsBeforeTheFinalCounts() async {
        let f = Fixture(plays: true)
        f.controller.open()
        f.voice.emit(.userSpeechStarted)
        f.hear("manda esse vídeo", final: false)
        // The partial has been taken in, over the sound, before the video stops.
        await waitWhile { f.model.heard != "manda esse vídeo" }
        f.mac.plays = false
        f.hear("manda esse vídeo para um amigo")
        #expect(await f.turns().isEmpty)
        // The next utterance is judged by its own silence.
        f.say("manda esse vídeo para um amigo")
        #expect(await f.turns().map(\.text) == ["manda esse vídeo para um amigo"])
        await f.controller.shutdown()
    }

    @Test("a noise over sound says nothing about the words that come later, in silence")
    func aNoiseIsNoUtterance() async {
        let f = Fixture(plays: true)
        f.controller.open()
        f.voice.emit(.userSpeechStarted)
        await waitWhile { f.mac.asked == 0 }
        f.mac.plays = false
        f.say("manda esse vídeo para um amigo")
        #expect(await f.turns().map(\.text) == ["manda esse vídeo para um amigo"])
        await f.controller.shutdown()
    }

    @Test("the gate hears of an open microphone, and whether something played")
    func howTheWordsAreMarked() async throws {
        for plays in [true, false] {
            let f = Fixture(plays: plays)
            f.controller.open()
            f.say("Versailles, manda esse vídeo para um amigo")
            let turn = try #require(await f.turns().first, "called by name, it passes over sound")
            #expect(turn.origin == .openMicrophone)
            #expect(turn.conversation == (plays ? .playing : .silence))
            #expect(turn.speaker(soundPlaying: nil) == (plays ? .loudspeaker : .person))
            #expect(turn.isDeliberate == !plays, "in silence it is read as it always was")
            await f.controller.shutdown()
        }
    }

    @Test("an answer said with the name says so, and one without it says what it was heard over")
    func howAnAnswerIsMarked() async {
        for plays in [true, false] {
            let f = Fixture(plays: plays)
            f.controller.open()
            let now = Date()
            func answer(_ text: String) async -> Transcript {
                await f.controller.markedAsAnswer(Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                                                       providerID: "test", origin: .shortcut))
            }
            let sound: ConversationSound = plays ? .playing : .silence
            let named = await answer("Versailles, pode mandar"), bare = await answer("sim")
            #expect(named.text == "pode mandar" && named.origin == .wakePhrase && named.conversation == sound)
            #expect(bare.text == "sim" && bare.origin == .openMicrophone && bare.conversation == sound)
            await f.controller.shutdown()
        }
    }

    @Test("somebody near the Mac needs no name, and the gate hears somebody in the room", arguments: [true, nil] as [Bool?])
    func aVoiceInTheRoomIsARequest(plays: Bool?) async {
        let f = Fixture(plays: plays, measured: { _ in .room })
        f.controller.open()
        f.say("abre as Notas")
        f.say("manda esse vídeo para um amigo")
        let turns = await f.turns()
        #expect(turns.map { $0.text.lowercased() } == ["abre as notas", "manda esse vídeo para um amigo"])
        for turn in turns {
            #expect(turn.isJudgedRequest && turn.isDeliberate)
            #expect(turn.origin == .openMicrophone && turn.conversation == .playing)
            #expect(turn.measured == .room && turn.speaker(soundPlaying: true) == .anyone, "sending and deleting ask, closing a tab does not")
        }
        #expect(f.model.announcement != Self.hint)
        await f.controller.shutdown()
    }

    @Test("in silence the first words are what the pill was opened for, and the ones after them are judged")
    func onlyTheWordsAfterTheFirstAreJudged() async {
        let f = Fixture(plays: false)
        f.controller.open()
        f.say("manda esse vídeo para um amigo")
        f.say("abre as Notas")
        let turns = await f.turns()
        #expect(turns.map(\.isJudgedRequest) == [false, true])
        #expect(turns.allSatisfy { $0.conversation == .silence && $0.isDeliberate && $0.speaker(soundPlaying: false) == .person }, "read as before")
        await f.controller.shutdown()
    }

    @Test("an output left open that plays nothing is silence")
    func aPausedVideoIsSilence() async {
        let f = Fixture(plays: true, measured: { _ in .silence })
        f.controller.open()
        f.say("fecha o YouTube")
        let turns = await f.turns()
        #expect(turns.map { $0.text.lowercased() } == ["fecha o youtube"])
        #expect(turns.first?.conversation == .silence && turns.first?.speaker(soundPlaying: true) == .person)
        await f.controller.shutdown()
    }

    @Test("talk near the Mac is still nobody's request, and earns no hint")
    func talkInTheRoom() async {
        let f = Fixture(plays: true, measured: { _ in .room })
        f.controller.open()
        f.say("o jogo de ontem foi bom demais")
        f.say("que horas você chega")
        f.say("ela chegou tarde de novo")
        #expect(await f.turns().isEmpty)
        #expect(f.model.announcement != Self.hint)
        await f.controller.shutdown()
    }

    @Test("each utterance is measured once, whole: a partial is not, and the one that may be a video's changes nothing")
    func whatIsMeasured() async {
        var measured: [String] = []
        let f = Fixture(plays: true, measured: { measured.append($0.text); return $0.text != "abre as Notas" ? .room : nil })
        f.controller.open()
        f.voice.emit(.userSpeechStarted)
        f.hear("manda esse", final: false, pause: true)
        f.hear("manda esse vídeo para um amigo")
        f.say("abre as Notas")
        #expect(await f.turns().map(\.text) == ["manda esse vídeo para um amigo"])
        #expect(measured.prefix(2) == ["manda esse vídeo para um amigo", "abre as Notas"])
        measured = []
        f.mac.plays = false
        f.say("abre as Notas")
        _ = await f.turns()
        #expect(measured.isEmpty, "in silence there is nothing to tell apart")
        await f.controller.shutdown()
    }

    @Test("an answer over sound is somebody's in the room only with the proof, and any other sentence never is", arguments: [
        ("confirmar", MeasuredVoice.room as MeasuredVoice?, MeasuredVoice.room as MeasuredVoice?, RequestSpeaker.anyone),
        ("confirm", .room, .room, .anyone), ("confirmar", .silence, .silence, .person),
        // With the question there, "cancela" is a stop whatever comes after it.
        ("cancela a reunião das três", .room, .room, .anyone),
        ("confirmar", nil, nil, .loudspeaker), ("confirm", nil, nil, .loudspeaker), ("abre as Notas", .room, nil, .loudspeaker),
    ])
    func anAnswerInTheRoom(words: String, proof: MeasuredVoice?, measured: MeasuredVoice?, speaker: RequestSpeaker) async {
        let f = Fixture(plays: true, measured: { _ in proof })
        f.controller.open()
        let now = Date()
        let answer = await f.controller.markedAsAnswer(Transcript(id: UUID(), text: words, isFinal: true, locale: "pt-BR", startedAt: now,
                                                            updatedAt: now, providerID: "test"))
        #expect(answer.conversation == .playing && !answer.isJudgedRequest)
        #expect(answer.measured == measured && answer.speaker(soundPlaying: false) == speaker)
        await f.controller.shutdown()
    }

    @Test("what this Mac said does nothing at all, media included, and earns no hint")
    func theLoudspeakerIsIgnored() async {
        let f = Fixture(plays: true, measured: { $0.text.hasPrefix("rola") ? .room : .loudspeaker }, byName: true)
        f.controller.open()
        for words in ["pausa", "aumenta o volume", "abre as Notas", "manda esse vídeo para um amigo", "Versailles, pausa a música"] { f.say(words) }
        #expect(await f.turns().isEmpty)
        #expect(f.model.announcement != Self.hint)
        await f.controller.shutdown()
    }

    @Test("'pode cancelar' is about the request running, unless this Mac said it", arguments: [
        (nil as MeasuredVoice?, true), (.room, true), (.silence, true), (.partly, true), (.loudspeaker, false),
    ])
    func givingUpARequestOverSound(measured: MeasuredVoice?, stops: Bool) async {
        for words in ["pode cancelar", "chega de rolar", "can you cancel it", "enough scrolling"] {
            var heard: [String] = []
            let f = Fixture(plays: true, measured: { heard.append($0.text); return $0.text.hasPrefix("rola") ? .room : measured })
            f.controller.open()
            await f.coordinator.hold()
            f.say("rola pra baixo")
            await waitWhile { await f.coordinator.turns.isEmpty }
            f.say(words)
            await waitWhile { !heard.contains(words) }
            if stops { await waitWhile { await f.coordinator.interrupts == 0 } }
            await f.coordinator.letGo()
            #expect(await f.turns().isEmpty, "\(words)")
            #expect(await f.coordinator.interrupts == (stops ? 1 : 0), "\(words)")
            await f.controller.shutdown()
        }
    }

    @Test("a video says a command and goes on: nothing runs before its sentence is over")
    func mediaWaitsForTheWholeSentence() async {
        let f = Fixture(plays: true, measured: { $0.text.hasPrefix("rola") ? .room : .loudspeaker })
        f.controller.open()
        f.voice.emit(.userSpeechStarted)
        f.hear("aumenta o volume", final: false, pause: true)
        f.hear("aumenta o volume e pausa a música")
        #expect(await f.turns().isEmpty)
        await f.controller.shutdown()
    }

    @Test("a name that exists passes when nobody can tell, not when some of the words were played", arguments: [
        (nil as MeasuredVoice?, ["abre as Notas"]), (.partly, []),
    ])
    func byName(measured: MeasuredVoice?, runs: [String]) async {
        let f = Fixture(plays: true, measured: { _ in measured }, byName: true)
        f.controller.open()
        for words in ["abre as Notas", "fecha a janela", "manda esse vídeo para um amigo", "clica no botão de inscrever"] { f.say(words) }
        #expect(await f.turns().map(\.text) == runs)
        await f.controller.shutdown()
    }

    @Test("a name that exists does not pass in front of whoever is writing, and the pill says how to ask")
    func byNameOverTheWriting() async {
        var isWriting = true, asked: [String] = []
        let f = Fixture(plays: true, byName: true, writes: { asked.append($0); return isWriting })
        f.controller.open()
        f.say("abre as Notas")
        await waitWhile { let turns = await f.coordinator.turns; return turns.isEmpty && f.model.announcement != Self.hint }
        #expect(await f.coordinator.turns.isEmpty && f.model.announcement == Self.hint)
        f.say("pausa a música")
        #expect(await f.turns().map(\.text) == ["pausa a música"])
        #expect(asked == ["abre as Notas"], "what passes over any sound is not asked about")
        isWriting = false
        f.say("abre as Notas")
        let turns = await f.turns()
        #expect(turns.map(\.text) == ["pausa a música", "abre as Notas"])
        #expect(turns.allSatisfy { !$0.isJudgedRequest && $0.speaker(soundPlaying: true) == .loudspeaker }, "with the authority it had")
        await f.controller.shutdown()
    }

    @Test("of somebody measured near nothing is asked, whoever is writing", arguments: [MeasuredVoice.room, .silence])
    func somebodyNearOverTheWriting(measured: MeasuredVoice) async {
        var asked = 0
        let f = Fixture(plays: true, measured: { _ in measured }, byName: true, writes: { _ in asked += 1; return true })
        f.controller.open()
        f.say("abre as Notas")
        #expect(await f.turns().map(\.text) == ["abre as Notas"] && asked == 0)
        await f.controller.shutdown()
    }

    @Test("an order nobody can prove anybody said passes when what it is about is here, and is always asked about", arguments: [
        (MeasuredVoice.partly, true), (.mixed, true), (.loudspeaker, false),
    ])
    func inDoubt(measured: MeasuredVoice, runs: Bool) async throws {
        let f = Fixture(plays: true, measured: { $0.text.hasPrefix("rola") ? .room : measured }, here: "Xadrez")
        f.controller.open()
        for words in ["fecha a aba do Clube de Xadrez", "fecha a aba do banco", "o Xadrez de ontem foi bom", "abre o link na descrição", "vai na aba do Clube de Xadrez"] { f.say(words) }
        let turns = await f.turns()
        #expect(turns.map(\.text) == (runs ? ["fecha a aba do Clube de Xadrez", "vai na aba do Clube de Xadrez"] : []))
        #expect(turns.map(\.isJudgedRequest) == (runs ? [true, false] : []), "what passes over any sound is as before")
        #expect(turns.map { $0.speaker(soundPlaying: true) } == (runs ? [.loudspeaker, .loudspeaker] : []))
        let now = Date()
        let answer = await f.controller.markedAsAnswer(Transcript(id: UUID(), text: "sim", isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test"))
        #expect(!answer.isJudgedRequest && answer.speaker(soundPlaying: true) == .loudspeaker, "an answer is approved as before")
        await f.controller.shutdown()
    }

    @Test("two sentences in a row are measured one after the other, and none is served twice or out of order")
    func twoInARow() async {
        var measuring = 0, most = 0
        let f = Fixture(plays: true, measured: {
            measuring += 1
            most = max(most, measuring)
            // The first one takes longer.
            for _ in 0..<($0.text.hasPrefix("abre") ? 200 : 1) { await Task.yield() }
            measuring -= 1
            return .room
        })
        f.controller.open()
        f.say("abre as Notas")
        f.say("manda esse vídeo para um amigo")
        f.say("pausa a música")
        #expect(await f.turns().map { $0.text.lowercased() } == ["abre as notas", "manda esse vídeo para um amigo", "pausa a música"])
        #expect(most == 1)
        await f.controller.shutdown()
    }

    /// The window lasts until the test says so.
    private actor WindowTime {
        private var ends: [CheckedContinuation<Void, Never>] = []
        func sleep(_ duration: Duration) async throws {
            guard duration == .seconds(60) else { return try await UnexercisedClocks.watchdogSleep(duration) }
            await withCheckedContinuation { ends.append($0) }
        }
        var isWaiting: Bool { !ends.isEmpty }
        func end() { ends.forEach { $0.resume() }; ends = [] }
    }

    @Test("a window that ends while the words are measured waits for them", arguments: [MeasuredVoice.room, .loudspeaker])
    func theWindowEndsMeanwhile(measured: MeasuredVoice) async {
        let time = WindowTime(), answer = AsyncStream<Void>.makeStream()
        var isMeasuring = false, closed = 0
        let f = Fixture(plays: true, measured: { _ in
            isMeasuring = true
            for await _ in answer.stream { break }
            return measured
        }, watchdogSleep: { try await time.sleep($0) }, dismiss: { closed += 1 })
        f.controller.open()
        await waitWhile { await !time.isWaiting }
        f.say("abre as Notas")
        await waitWhile { !isMeasuring }
        await time.end()
        for _ in 0..<50 { await Task.yield() }
        #expect(closed == 0)
        answer.continuation.yield()
        if measured == .room {
            await waitWhile { await f.coordinator.turns.isEmpty }
            #expect(closed == 0, "the request goes on")
        } else {
            await waitWhile { closed == 0 }
            #expect(await f.coordinator.turns.isEmpty)
        }
        await time.end()
        await f.controller.shutdown()
    }

    @Test("a conversation goes on with the request before, over sound and in silence", arguments: [true, false])
    func goingOnWithTheLastRequest(plays: Bool) async {
        let f = Fixture(plays: plays, recentLine: { "skip 10" })
        f.controller.open()
        f.say("avança 10 segundos")
        let said = ["mais 10 segundos", "mais 10", "volta 5", "de novo"]
        for words in said { f.say(words) }
        #expect(await f.turns().map(\.text) == ["avança 10 segundos"] + said)
        for talk in ["mais 10 reais", "mais um pouco de café?", "de novo isso", "mais uma pessoa vem hoje", "mais um pouco?"] { f.say(talk) }
        #expect(await f.turns().count == said.count + 1)
        await f.controller.shutdown()
    }

    @Test("with nothing to go on with, a conversation leaves the same words alone")
    func nothingToGoOnWith() async {
        let f = Fixture(plays: false)
        f.controller.open()
        f.say("avança 10 segundos")
        for words in ["mais", "mais um pouco", "de novo", "mais 10"] { f.say(words) }
        #expect(await f.turns().map(\.text) == ["avança 10 segundos"])
        await f.controller.shutdown()
    }

    private static let hint = "Com som tocando, diga Versailles antes"

    @Test("a clear request ignored over sound is answered with one line, once, and runs nothing")
    func theHint() async {
        let f = Fixture(plays: true)
        f.controller.open()
        f.say("hoje eu vou mostrar três receitas")
        await waitWhile { f.model.phase != .listening }
        let before = f.model.announcement
        #expect(before != Self.hint)
        f.say("abre as Notas")
        await waitWhile { f.model.announcement != Self.hint }
        #expect(f.model.phase == .listening, "it goes on listening")
        f.hintTime.elapse()
        await waitWhile { f.model.announcement == Self.hint }
        #expect(f.model.announcement == before)
        f.say("abre as Notas")
        try? await Task.sleep(for: .milliseconds(120))
        #expect(f.model.announcement == before, "once in a conversation")
        #expect(await f.coordinator.turns.isEmpty)
        await f.controller.shutdown()
    }

    @Test("words for a player that is not on the screen earn the same hint", arguments: ["pula 10", "vai pro meio", "pula pro final"])
    func theHintWithoutAPlayer(words: String) async {
        let f = Fixture(plays: true)
        f.controller.open()
        f.say(words)
        await waitWhile { f.model.announcement != Self.hint }
        #expect(await f.coordinator.turns.map(\.text) == [words])
        #expect(f.model.phase == .listening)
        await f.controller.shutdown()
    }

    @Test func noHintForTalkNorInSilence() async {
        let f = Fixture(plays: true)
        f.controller.open()
        f.say("olha só que legal")
        f.say("o jogo de ontem foi bom demais")
        try? await Task.sleep(for: .milliseconds(120))
        #expect(f.model.announcement != Self.hint)
        f.mac.plays = false
        f.say("abre as Notas")
        await waitWhile { await f.coordinator.turns.isEmpty }
        #expect(f.model.announcement != Self.hint)
        await f.controller.shutdown()
    }

    @Test func whatEarnsTheHint() {
        let fast = RoutingServices(registry: ProviderRegistry(), applications: InstalledAppsCatalog(initialApps: [])).fastPath
        func hint(_ words: String, _ phrases: [String] = ["Oi Versailles", "Versailles"], _ language: String = "pt-BR") -> String? {
            HeardVoice.hintOverSound(for: words, fastPath: fast, locale: language, phrases: phrases, preferredLanguages: [language])
        }
        for request in ["fecha a aba", "manda um oi pra Ana", "resume esse artigo", "aperta enter", "cria uma nova nota"] {
            #expect(hint(request) == "Com som tocando, diga Oi Versailles antes", "\(request)")
        }
        #expect(hint("send a message to Ana", ["Versailles"], "en-US") == "While sound is playing, say Versailles first")
        #expect(hint("manda um oi pra Ana", []) == nil, "no name to say")
        for talk in ["abre às nove da manhã", "vai receber uma exposição", "olha só que legal", "hoje eu vou mostrar três receitas",
                     "deixa o seu like", "é uma das maiores do mundo", "recebeu dez milhões de visitantes", "obrigado", "sim"] {
            #expect(hint(talk) == nil, "\(talk)")
        }
    }

    @Test("after the first request, a question that stands by itself is answered in silence, and only there")
    func questionsInTheConversation() async {
        for plays in [false, true] {
            let f = Fixture(plays: plays)
            f.controller.open()
            _ = await f.turns()
            f.say("qual é a capital da Austrália")
            f.say("que horas você chega")
            f.say("quem é")
            f.say("37 vezes 48")
            f.say("Versailles, quem foi Santos Dumont")
            let asked = ["qual é a capital da Austrália", "37 vezes 48", "Versailles, quem foi Santos Dumont"]
            #expect(await f.turns().map(\.text) == (plays ? [asked[2]] : asked))
            await f.controller.shutdown()
        }
    }

    @Test("words the recognizer wrote in another language reach nobody, and the pill says so")
    func anotherLanguage() async {
        let written = Locked<[String]>([])
        let f = Fixture(plays: false)
        f.controller.transcripts = TranscriptDebugLog(isEnabled: { true }, write: { line in written.update { $0.append(line) } })
        f.controller.open()
        f.voice.emit(.userSpeechStarted)
        await waitWhile { f.model.phase != .listening }
        let before = f.model.announcement
        f.hear("Ouais mais c'est bon.")
        await waitWhile { f.model.announcement != InvocationPanelController.notUnderstood }
        #expect(f.model.phase == .listening, "it goes on listening")
        f.hintTime.elapse()
        await waitWhile { f.model.announcement == InvocationPanelController.notUnderstood }
        #expect(f.model.announcement == before)
        #expect(await f.turns().isEmpty)
        #expect(written.value.contains { $0.contains("stage=discarded") && $0.contains("c'est bon") })
        await f.controller.shutdown()
    }

    @Test("no model starts on another language while it is being said, and one does on the person's own words after it")
    func anotherLanguageIsNotDrafted() async {
        let f = Fixture(plays: false)
        f.controller.open()
        f.voice.emit(.userSpeechStarted)
        f.hear("Ouais mais c'est bon", final: false, pause: true)
        f.hear("Ouais mais c'est bon.")
        await waitWhile { f.model.announcement != InvocationPanelController.notUnderstood }
        f.voice.emit(.userSpeechStarted)
        f.hear("manda esse vídeo para um amigo", final: false, pause: true)
        await waitWhile { await f.coordinator.drafts.isEmpty }
        #expect(await f.coordinator.drafts == ["manda esse vídeo para um amigo"])
        await f.controller.shutdown()
    }

    @Test("words set aside in a conversation are written only when asked for", arguments: [true, false])
    func discardedWordsInTheLog(asked: Bool) async {
        let written = Locked<[String]>([])
        let f = Fixture(plays: true)
        f.controller.transcripts = TranscriptDebugLog(isEnabled: { asked }, write: { line in written.update { $0.append(line) } })
        f.controller.open()
        f.say("manda esse vídeo para um amigo")
        #expect(await f.turns().isEmpty)
        #expect(written.value.contains { $0.contains("stage=discarded") && $0.contains("manda esse vídeo") } == asked)
        #expect(asked || written.value.isEmpty)
        await f.controller.shutdown()
    }

    @Test("a held shortcut is the person, whatever plays")
    func theHeldShortcutDoesNotChange() async throws {
        let f = Fixture(plays: true)
        f.controller.open(hold: true)
        await waitWhile { await f.voice.starts == 0 }
        f.controller.endHold(.talk)
        f.say("manda esse vídeo para um amigo")
        await waitWhile { await f.coordinator.turns.isEmpty }
        let turn = try #require(await f.coordinator.turns.first)
        #expect(turn.origin == .shortcut)
        #expect(turn.conversation == nil)
        #expect(turn.speaker(soundPlaying: nil) == .person)
        await f.controller.shutdown()
    }

    /// Called by name, the pill opens over a video that talks, whose sentence ends before the person speaks.
    @Test func theVideoSpeaksFirstAfterTheName() async {
        let voice = Voice(), coordinator = Coordinator(), model = InvocationPanelModel()
        let controller = InvocationPanelController(
            model: model, voice: CalledVoice(voice, origin: .wakePhrase, soundPlaying: { true }, soundBefore: true,
                                             measure: { $0.text.hasPrefix("abre") ? .room : .loudspeaker }),
            coordinator: coordinator, idleTimeout: UnexercisedClocks.idleTimeout, audioLimit: .seconds(7_000),
            watchdogSleep: UnexercisedClocks.watchdogSleep, present: {}, dismiss: {}, announce: { _ in },
            frontmostApplication: { "com.apple.Safari" })
        controller.open()
        await waitWhile { await voice.starts == 0 }
        func say(_ sentences: String...) {
            let now = Date()
            voice.emit(.userSpeechStarted)
            for text in sentences {
                voice.emit(.transcript(Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test")))
            }
            voice.emit(.endpointReached)
        }
        say("e aí pessoal tudo bem com vocês")
        say("para quem não me conhece, eu sou o apresentador")
        say("hoje tem novidade", "abre as Notas")
        await waitWhile { await coordinator.turns.isEmpty }
        #expect(await coordinator.turns.map(\.text) == ["abre as Notas"])
        await controller.shutdown()
    }

    @Test("a sentence that only starts as a stop does is measured", arguments: [
        "Para quem não me conhece, eu sou o apresentador", "Para começar, abra o aplicativo", "Espera que eu vou te mostrar", "Segura essa informação",
    ])
    func aSentenceThatStartsAsAStop(words: String) async {
        var asked = 0
        let f = Fixture(plays: true, measured: {
            if $0.text.hasPrefix("rola") { return .room }
            asked += 1
            return .loudspeaker
        })
        f.controller.open()
        f.voice.emit(.userSpeechStarted)
        f.hear(words, final: false, pause: true)
        f.hear(words)
        #expect(await f.turns().isEmpty)
        #expect(asked == 1)
        await f.controller.shutdown()
    }
}
