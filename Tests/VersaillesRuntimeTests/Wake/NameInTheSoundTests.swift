import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

/// Says of every sentence what the test tells it to, and remembers what it was asked.
private final class ScriptedNameSound: NameSoundScoring, @unchecked Sendable {
    /// `onlyAt`: the only one of the three starts that sounds like it.
    let score = Box<Float>(0), onlyAt = Box<Int?>(nil), asked = Box(0), loads = Box(0), unloads = Box(0), works = Box(true)
    func load() -> Bool { loads.update { $0 += 1 }; return works.value }
    func unload() { unloads.update { $0 += 1 } }
    func score(_ window: [Float]) -> Float? {
        asked.update { $0 += 1 }
        guard window.count == NameWindow.length else { return nil }
        return onlyAt.value.map { $0 == (asked.value - 1) % 3 } == false ? 0.1 : score.value
    }
}

@Suite("Wake: the name in the sound")
struct NameInTheSoundTests {
    private static let settings = WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"])
    /// What the grammar does at once, for these sentences.
    private static let done: @Sendable (String) -> Bool = { ["abre o safari", "mute", "nova aba", "fecha o safari", "pausar", "para", "pare", "stop", "pausa", "enough", "basta", "chega", "para ingles"].contains(WakeText.normalize($0)) }

    // MARK: Where the name ends

    @Test("what follows the first one to three words, when it is a request", arguments: [
        ("Nessa abre o Safari", "abre o Safari"), ("For sales, mute", "mute"), ("There's I, close this tab", "close this tab"),
        ("Ver sai abre o Safari", "abre o Safari"), ("Mensagem fecha o Safari", "fecha o Safari"), ("Nessa me lembra de comprar pão", "me lembra de comprar pão"),
        ("Nessa que horas são", "que horas são"), ("Marcels what time is it in Tokyo", "what time is it in Tokyo"),
        ("Essa manda um oi pra Ana", "manda um oi pra Ana"),
        // Talk, whatever it sounds like.
        ("Nessa fica na França", nil), ("O palácio fica na França", nil), ("Nessa olha só que legal", nil), ("Nessa a gente vai jantar", nil),
        ("Nessa abre às nove da manhã", nil),
        // Not cut in the middle of what is said.
        ("Nessa não fecha o Safari", nil), ("The sails don't close this tab", nil),
        // The name left out, as the other recognizer may write it: the opposite would be done.
        ("Não fecha o Safari", nil), ("Não abre o Safari", nil), ("Never close this tab", nil), ("Don't mute", nil), ("Não sei que horas são", nil),
        // Somebody else does it, or it is how the sentence ends.
        ("Ele abre o Safari", nil), ("Vê se ela fecha o Safari", nil), ("A gente abre o Safari", nil), ("O Safari travou de novo", nil),
        ("My phone died again", nil), ("Nessa você pode abrir o Safari", "você pode abrir o Safari"),
        // An order already: nothing before it is the name.
        ("Fecha o YouTube", nil), ("mute", nil), ("", nil),
    ] as [(String, String?)])
    func request(text: String, request: String?) {
        #expect(NameInTheSound.request(in: text, score: 1, actsAtOnce: Self.done) == request)
    }

    @Test("done at once goes before a clear order that loses fewer words")
    func atOnceFirst() {
        func asked(_ text: String, atOnce: Bool) -> String? {
            NameInTheSound.request(in: text, score: 1, actsAtOnce: { atOnce && $0 == "nova aba" })
        }
        #expect(asked("Nessa seleciona nova aba", atOnce: true) == "nova aba")
        #expect(asked("Nessa seleciona nova aba", atOnce: false) == "seleciona nova aba")
        #expect(asked("Casa verde muito grande nova aba", atOnce: true) == nil, "four words are not the name")
    }

    @Test("what goes to the model, and a stop, need a surer name than what is done at once", arguments: [
        ("Nessa abre o Safari", 0.599, nil), ("Nessa abre o Safari", 0.6, "abre o Safari"),
        ("Essa manda um oi pra Ana", 0.902, nil), ("Essa manda um oi pra Ana", 0.903, "manda um oi pra Ana"),
        ("Nessa qual a previsão do tempo", 0.902, nil), ("Nessa qual a previsão do tempo", 0.903, "qual a previsão do tempo"),
        // Told by this Mac, and not by the model; of another place it may not know.
        ("Nessa que horas são", 0.6, "que horas são"), ("Marcels what's the date today", 0.6, "what's the date today"),
        ("Nessa quanto é 50 vezes 62", 0.6, "quanto é 50 vezes 62"), ("Nessa que horas são em Tóquio", 0.902, nil), ("Nessa que horas são", 0.599, nil),
        ("Nessa para", 0.902, nil), ("Nessa para", 0.903, "para"), ("Nessa, pare", 0.903, "pare"), ("For sales, stop", 0.903, "stop"),
        ("Veja aí pausa", 0.902, nil), ("Veja aí pausa", 0.903, "pausa"),
        // The end of a sentence, and no stop.
        ("They're safe enough", 1, nil), ("Nessa basta", 1, nil), ("Nessa chega", 1, nil), ("Universal traduz isso para inglês", 1, "traduz isso para inglês"),
    ] as [(String, Float, String?)])
    func howSure(text: String, score: Float, request: String?) {
        #expect(NameInTheSound.request(in: text, score: score, actsAtOnce: Self.done) == request)
    }

    @Test("words that call somebody else are not the name", arguments: [
        ("Rafael abre o Safari", nil), ("Oi, Rafael, abre o Safari", nil), ("Ô Rafael, que horas são", nil), ("Ei Siri abre o Safari", nil),
        ("Hey Google, mute", nil), ("Alexa mute", nil), ("Adriana, abre o Safari", nil), ("Claude, mute", nil),
        ("Mãe, que horas são", nil), ("Gente, abre o Safari", nil), ("Oi mãe amor, abre o Safari", nil), ("João Pedro abre o Safari", nil),
        ("Oi Ana Paula, mute", nil),
        // With more words after their name.
        ("Mãe, você sabe que horas são", nil), ("Rafael, então abre o Safari", nil), ("Mãe do céu, abre o Safari", nil), ("Dad, come here, mute", nil),
        ("Nessa Rafael abre o Safari", "abre o Safari"), ("Nessa abre o Google", "abre o Google"),
    ] as [(String, String?)])
    func forSomebodyElse(text: String, request: String?) {
        #expect(NameInTheSound.request(in: text, score: 1, actsAtOnce: { Self.done($0) || $0 == "abre o Google" }) == request)
    }

    @Test("what recognizers write for this name is nobody else's", arguments: [
        "Nessa", "Miles", "Percy", "Sales", "Man", "Ver", "Versa", "Rai", "Ry", "Marcels", "Mersai", "Malles", "Dalles", "Verside", "Riles", "Versal",
    ])
    func leftOutOfTheList(written: String) {
        #expect(NameInTheSound.request(in: "\(written), abre o Safari", score: 1, actsAtOnce: Self.done) == "abre o Safari")
        #expect(NameInTheSound.mayBeTheNameAlone(written))
    }

    /// With the grammar of the app, and the sound sure of the name.
    private func asked(_ text: String) -> String? { NameInTheSound.request(in: text, score: 0.95, actsAtOnce: isDone) }

    private func isDone(_ request: String) -> Bool {
        let now = Date(timeIntervalSince1970: 1_000)
        return FastPathEngine().evaluate(
            transcript: Transcript(id: UUID(), text: request, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                                   providerID: "apple-speech", origin: .wakePhrase, soundWhileSaid: false),
            sessionOpen: true, snapshot: nil, lastActionLine: nil).isDoneAtOnce
    }

    /// "Nessa" is the name, written wrong. As with "não", what is left without "para de" asks for the opposite.
    @Test(arguments: [
        "Nessa para de descer a página", "Nessa para de tocar a música", "Nessa para de aumentar o volume", "Nessa para de repostar esse post",
        "Nessa para de seguir a Ana Luz",
    ])
    func cuttingTheNameNeverTurnsTheRequestAround(_ text: String) {
        #expect(asked(text).map { !text.hasSuffix(" de " + $0) } ?? true)
        // The same, with "não".
        #expect(asked(text.replacingOccurrences(of: "para de", with: "não vai")) == nil)
    }

    @Test("what a word stops is not asked without that word", arguments: [
        ("Nessa pare de rolar para baixo", nil), ("Nessa pari de descer a página", nil), ("Nessa chega de tocar a música", nil),
        ("Nessa deixa de aumentar o volume", nil), ("Nessa desiste de abrir o Safari", nil), ("Nessa nada de tela cheia", nil),
        ("Nessa stop scroll down", nil), ("Nessa stop scrolling down", nil), ("For sales, please stop play music", nil),
        // Tied by "de" to any other word: "lembra de ligar" is not "liga".
        ("Nessa cansei de tocar a música", nil), ("Nessa lembra de abrir o Safari", nil),
        // "Para já de tocar", as a recognizer wrote it.
        ("Nessa para Jade tocar a música", nil),
        // The name left out.
        ("Para de aumentar o volume", nil), ("Para já de tocar a música", nil), ("Stop full screen", nil),
        // The model gets it whole.
        ("Nessa cancela tela cheia", "cancela tela cheia"), ("Nessa deixa de seguir a Ana Luz", "deixa de seguir a Ana Luz"),
        ("Nessa me lembra de abrir o Safari", "me lembra de abrir o Safari"),
        // The media stops, and the assistant is asked for it.
        ("Nessa para o vídeo", "para o vídeo"), ("Nessa para a música", "para a música"), ("Nessa pare a música", "pare a música"),
        ("For sales, stop the music", "stop the music"), ("Nessa stop the video", "stop the video"),
        ("Nessa para", "para"), ("For sales, stop", "stop"), ("For sales, quit full screen", "quit full screen"),
        // Something else, or no stop.
        ("Nessa para, abre o Safari", "abre o Safari"), ("Nessa cancela, abre o Safari", nil),
        ("Nessa vai para baixo", "vai para baixo"), ("Deixa de uma nova aba", "uma nova aba"),
    ] as [(String, String?)])
    func whatIsStopped(text: String, request: String?) {
        #expect(asked(text) == request)
    }

    /// The grammar does "scroll down" at the end of a sentence, whatever comes before it.
    @Test("a denial or a stop after what is left of the name is not lost either", arguments: [
        ("First, I não desce a página", nil), ("Vê se não rola para baixo", nil), ("Vê se nunca mais desce a página", nil),
        ("For sales, don't scroll down", nil), ("For sales, stop scroll down", nil), ("Nessa jamais desce a página", nil),
        ("Nessa jamais fecha a janela", nil), ("For sales, you cannot scroll down", nil),
        // "Para de descer", with the verb written wrong.
        ("First, I para de desce a página", nil), ("Nessa para agora de desce a página", nil),
        // For the model, which reads the stop too.
        ("Verse sign, please stop scroll down", "sign, please stop scroll down"), ("Ver aí para de desce a página", "aí para de desce a página"),
        // The verb after "de" is what is asked for, and the first of three orders is not lost.
        ("Nessa me lembra de ligar para o banco", "me lembra de ligar para o banco"), ("Nessa gostaria de ver as fotos", "gostaria de ver as fotos"),
        ("For sales, scroll down, stop the video, scroll up", "scroll down, stop the video, scroll up"),
        ("Nessa scroll down, stop the video, scroll up", "scroll down, stop the video, scroll up"),
        // Said after an answer, written down, whole for the model, or not denied.
        ("First, I não, desce a página", "não, desce a página"), ("Nessa digita não aumenta o volume", "digita não aumenta o volume"),
        ("For sales, type don't mute", "type don't mute"), ("Nessa o que é stop motion", "o que é stop motion"),
        ("Ver sai, nunca mais desce a página", "sai, nunca mais desce a página"),
        ("Nessa rola sem parar", "rola sem parar"), ("For sales, scroll down and don't stop", "scroll down and don't stop"),
        ("First, I desce a página", "desce a página"), ("For sales, scroll down", "scroll down"),
    ] as [(String, String?)])
    func whatIsDeniedFurtherOn(text: String, request: String?) {
        #expect(asked(text) == request)
        // The name left out, and the first word late.
        let late = NameInTheSound.request(in: text, score: 0.95, wordTimes: [2_400_000_000], voiceBegan: 2_000_000_000, actsAtOnce: isDone)
        #expect((late == nil) == (request == nil))
    }

    @Test("a sentence of more than twelve words is not cut")
    func aLongOne() {
        #expect(NameInTheSound.request(in: "Nessa abre um dois três quatro cinco seis sete oito nove dez", score: 1, actsAtOnce: { _ in true }) != nil)
        #expect(NameInTheSound.request(in: "Nessa abre um dois três quatro cinco seis sete oito nove dez onze", score: 1, actsAtOnce: { _ in true }) == nil)
    }

    /// `after`: when each word began, in milliseconds after the voice, and the end of the last.
    private func asked(_ text: String, score: Float = 1, after: [Int]) -> String? {
        NameInTheSound.request(in: text, score: score, wordTimes: after.map { 2_000_000_000 + UInt64($0) * 1_000_000 }, voiceBegan: 2_000_000_000,
                               actsAtOnce: Self.done)
    }

    @Test("an order for the model starts where the name may end; one done at once, anywhere", arguments: [
        (399, false), (400, true), (1_300, true), (1_301, false),
    ])
    func whereTheNameEnds(after: Int, isAsked: Bool) {
        let rest = [after + 100, after + 200, after + 300, after + 400, after + 500]
        #expect(asked("Essa manda um oi pra Ana", after: [0, after] + rest) == (isAsked ? "manda um oi pra Ana" : nil))
        #expect(asked("Nessa abre o Safari", after: [0, after, after + 100, after + 200, after + 300]) == "abre o Safari")
        #expect(asked("Essa manda um oi pra Ana", after: [0, after]) == "manda um oi pra Ana", "these are not the times of its words")
    }

    @Test("the first word came long after the voice: the name was not written, and nothing is cut", arguments: [(350, "Fecha o YouTube"), (349, nil)])
    func theNameLeftOut(after: Int, request: String?) {
        #expect(asked("...", after: [after, 700]) == nil, "no word at all")
        #expect(asked("Fecha o YouTube", after: [after, 700, 800, 1_400]) == request)
        #expect(asked("Fecha o YouTube", score: 0.9, after: [after, 700, 800, 1_400]) == nil, "for the model")
        #expect(asked("Pausar", score: 0.903, after: [after, 900]) == (request == nil ? nil : "Pausar"))
        #expect(asked("Nessa fecha o YouTube", after: [after, 700, 800, 900, 1_400]) == "fecha o YouTube")
    }

    @Test("asked only with a sensitivity and a name it is for", arguments: [
        (WakeSensitivity.strict, ["Versailles"], nil), (.balanced, ["Versailles"], 0.6), (.lenient, ["Oi Versailles"], 0.6),
        (.balanced, ["Computador"], nil), (.balanced, ["Computador", "Versailles"], 0.6), (.balanced, ["Versailles Dois"], nil),
    ] as [(WakeSensitivity, [String], Float?)])
    func limit(sensitivity: WakeSensitivity, phrases: [String], limit: Float?) {
        #expect(NameInTheSound.limit(for: WakeSettings(isEnabled: true, phrases: phrases, sensitivity: sensitivity)) == limit)
    }

    // MARK: The listening

    private final class Handler: WakeActivationHandler, @unchecked Sendable {
        let calls = Box<[WakeActivation]>([]), mentions = Box<[WakeActivation]>([]), shown = Box<[WakeActivation]>([]), dismissed = Box(0)
        func prepareVoiceMode(_ call: WakeActivation) async { shown.update { $0.append(call) } }
        func dismissPreparedVoiceMode() async { dismissed.update { $0 += 1 } }
        func openVoiceMode(_ activation: WakeActivation) async { calls.update { $0.append(activation) } }
        func followUpWindowChanged(isOpen: Bool, until: ContinuousClock.Instant?) async {}
        func hearAgain(_ mention: WakeActivation) async { mentions.update { $0.append(mention) } }
    }

    private let audio = FakeWakeAudio(), handler = Handler(), recognizer = FakeWakeRecognizer(), sound = ScriptedNameSound(), clock = ManualWakeClock()
    private let refused = Box<[String]>([])

    private func eventually(_ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + SignalWait.limit
        while ContinuousClock.now < deadline, !Task.isCancelled {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return await condition()
    }

    private func listening(_ settings: WakeSettings = Self.settings, isHeardAgain: Bool = false) async -> WakeListener {
        let listener = WakeListener(
            settings: settings, audio: audio, recognizer: recognizer, handler: handler, locale: "pt-BR",
            configuration: WakeListenerConfiguration(gate: WakeVoiceGateConfiguration(minimumVoiceDuration: .zero, hangover: .zero), tickInterval: nil),
            clock: clock, soundPlaying: { false }, onRefusal: { [refused] refusal in refused.update { $0.append(refusal.text) } },
            hearsAgain: { isHeardAgain }, nameSound: sound, actsAtOnce: Self.done)
        await listener.start()
        _ = await eventually { audio.isOpen }
        return listener
    }

    /// A voice, up to its recognizer. Little was heard yet.
    private func speak() async throws -> FakeWakeSession {
        let before = recognizer.sessions.value.count
        #expect(await eventually { recognizer.sessions.value.count > before || { audio.send(level: 0.3); return false }() })
        let session = try #require(recognizer.sessions.value.last)
        #expect(await eventually { !session.appended.value.isEmpty })
        return session
    }

    /// The voice goes on for as long as the model needs.
    private func goOn() async {
        for _ in 0..<80 { audio.send(level: 0.3) }
        #expect(await eventually { sound.asked.value > 0 })
    }

    @Test("Apple's words alone: the sound says the name, and what is left has to be a request", arguments: [
        ("Nessa abre o Safari", 0.6, ["abre o Safari"]), ("Nessa abre o Safari", 0.59, []), ("Essa manda um oi pra Ana", 0.91, ["manda um oi pra Ana"]),
        ("Essa manda um oi pra Ana", 0.9, []), ("For sales, mute", 0.99, ["mute"]),
        ("Versailles fica na França", 0.99, []), ("Nessa fica na França", 0.99, []), ("O palácio de Versailles abre o Safari", 0.99, []),
        ("Nessa", 0.93, [nil]), ("Nessa", 0.92, []), ("Ver sai", 0.96, [nil]), ("Nessa ficou cara", 0.99, []),
        // For somebody else.
        ("Rafael, abre o Safari", 0.99, []), ("Rafael", 0.99, []), ("Oi Rafael", 0.99, []), ("Mãe", 0.99, []), ("João Pedro", 0.99, []), ("Ei Siri", 0.99, []), ("Ei Siri, mute", 0.99, []),
        ("Oi Nessa, abre o Safari", 0.99, ["abre o Safari"]),
    ] as [(String, Float, [String?])])
    func appleAlone(text: String, score: Float, asked: [String?]) async throws {
        sound.score.value = score
        let listener = await listening(), session = try await speak()
        await goOn()
        session.say(text, isFinal: true)
        if asked.isEmpty { #expect(await eventually { await listener.state != .recognizing }) } else {
            #expect(await eventually { !handler.calls.value.isEmpty })
        }
        #expect(handler.calls.value.map(\.request) == asked)
        for call in handler.calls.value {
            #expect(call.isByTheSound && call.phrase == nil && call.source == .wakePhrase)
            // Whoever is near the microphone, and not who called by name.
            #expect(call.origin == .openMicrophone && call.origin.speaker(soundPlaying: false) == .anyone)
            #expect(call.soundWhileSaid == false)
        }
        #expect(handler.mentions.value.isEmpty && sound.asked.value == 3)
        await listener.shutdown()
    }

    @Test("the best of the three starts counts", arguments: 0..<3)
    func theBestOfThree(which: Int) async throws {
        (sound.score.value, sound.onlyAt.value) = (0.95, which)
        let listener = await listening(), session = try await speak()
        await goOn()
        session.say("Nessa abre o Safari", isFinal: true)
        #expect(await eventually { handler.calls.value.map(\.request) == ["abre o Safari"] })
        #expect(handler.calls.value.first?.nameScore == 0.95)
        await listener.shutdown()
    }

    @Test func aNameThatIsWrittenCallsAsAlways() async throws {
        sound.score.value = 0.99
        let listener = await listening(), session = try await speak()
        await goOn()
        session.say("Versailles, abre o Safari", isFinal: true)
        #expect(await eventually { !handler.calls.value.isEmpty })
        let call = try #require(handler.calls.value.first)
        #expect(!call.isByTheSound && call.phrase == "Versailles" && call.origin == .wakePhrase)
        await listener.shutdown()
    }

    @Test("a short sentence is scored with what there is of it")
    func shorterThanTheWindow() async throws {
        sound.score.value = 0.95
        let listener = await listening(), session = try await speak()
        for _ in 0..<30 { audio.send(level: 0.3) }
        #expect(await eventually { session.appended.value.count > 30 })
        #expect(sound.asked.value == 0)
        session.say("For sales, mute", isFinal: true)
        #expect(await eventually { handler.calls.value.map(\.request) == ["mute"] })
        await listener.shutdown()
    }

    @Test("the first word came late, and may be the end of the name", arguments: [
        ("sai, que horas são em Tóquio.", "que horas são em Tóquio."), ("sigh, what time is it in Tokyo", "what time is it in Tokyo"),
        ("sales, mute", "mute"), ("vai para", "para"),
        // Whole: nothing is asked in what follows, or it is all done at once.
        ("sai da conta", "sai da conta"), ("vai nova aba", "vai nova aba"), ("vai para a casa do lago", "vai para a casa do lago"),
        ("sai, vai para o meio.", "vai para o meio."),
    ])
    func theEndOfTheName(text: String, request: String) {
        let words = text.split(separator: " ").count, times = (0...words).map { 2_400_000_000 + UInt64($0) * 300_000_000 }
        func asked(_ text: String, isWhole: Bool) -> String? {
            NameInTheSound.request(in: text, score: 0.98, wordTimes: times, voiceBegan: 2_000_000_000, isWhole: isWhole,
                                   actsAtOnce: { Self.done($0) || $0 == "vai nova aba" })
        }
        #expect(asked(text, isWhole: true) == request)
        #expect(asked("sai, que horas", isWhole: false) == nil, "nobody knows yet what follows")
    }

    @Test func theListeningKnowsWhenTheNameWasLeftOut() async throws {
        sound.score.value = 0.95
        let listener = await listening(), session = try await speak()
        await goOn()
        // The sounds of this test all end at 0: the voice began there.
        session.say("Fecha o YouTube", isFinal: true, wordTimes: [500_000_000, 800_000_000, 900_000_000, 1_400_000_000])
        #expect(await eventually { handler.calls.value.map(\.request) == ["Fecha o YouTube"] })
        await listener.shutdown()
    }

    @Test("the sentence is not given up before the sound tells, and with the name in it, not before its end", arguments: [0.5, 0.95] as [Float])
    func heardToItsEnd(score: Float) async throws {
        sound.score.value = score
        let listener = await listening(), session = try await speak()
        session.say("Nessa a gente", isFinal: false)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await listener.state == .recognizing, "nobody knows yet")
        await goOn()
        guard score > 0.86 else {
            #expect(await eventually { await listener.state == .ignoring })
            #expect(session.cancelled.value)
            await listener.shutdown()
            return
        }
        session.say("Nessa a gente vai jantar com a minha mãe hoje de noite e depois", isFinal: false)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await listener.state == .recognizing)
        session.say("Nessa a gente vai jantar com a minha mãe hoje de noite e depois dormir", isFinal: true)
        #expect(await eventually { await listener.state == .ignoring })
        #expect(handler.calls.value.isEmpty && handler.shown.value.isEmpty)
        #expect(refused.value == ["Nessa a gente"], "what is heard only for the name goes to no log")
        await listener.shutdown()
    }

    @Test func thePillComesWithTheNameAndAnOrder() async throws {
        sound.score.value = 0.95
        let listener = await listening(), session = try await speak()
        session.say("Nessa abre o Safari", isFinal: false)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(handler.shown.value.isEmpty, "the words alone show nothing")
        await goOn()
        #expect(await eventually { handler.shown.value.map(\.request) == ["abre o Safari"] })
        #expect(handler.shown.value.first?.isByTheSound == true)
        session.say("Nessa abre o Safari", isFinal: true)
        #expect(await eventually { !handler.calls.value.isEmpty })
        #expect(handler.dismissed.value == 0)
        await listener.shutdown()
    }

    @Test("the sound alone shows no pill", arguments: ["Nessa", "Nessa a gente vai", "Nessa que horas"])
    func noPillForTheSoundAlone(text: String) async throws {
        sound.score.value = 0.99
        let listener = await listening(), session = try await speak()
        await goOn()
        session.say(text, isFinal: false)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(handler.shown.value.isEmpty)
        #expect(await listener.state == .recognizing)
        await listener.shutdown()
    }

    /// Apple writes "Versalhes" and, with the whole sentence, "Vê Sales, abre o Safari".
    @Test("the name written and then taken back is still in the sound", arguments: [false, true])
    func theNameTakenBack(theSoundComesLast: Bool) async throws {
        sound.score.value = 0.99
        let listener = await listening(isHeardAgain: true), session = try await speak()
        if !theSoundComesLast { await goOn() }
        session.say("Versalhes", isFinal: false)
        #expect(await eventually { handler.shown.value.map(\.phrase) == ["Versailles"] })
        session.say("Vê Sales, abre o Safari", isFinal: false)
        if theSoundComesLast { await goOn() }
        #expect(await eventually { handler.shown.value.last?.request == "abre o Safari" })
        session.say("Vê Sales, abre o Safari", isFinal: true)
        #expect(await eventually { !handler.calls.value.isEmpty })
        #expect(handler.calls.value.map(\.request) == ["abre o Safari"] && handler.calls.value.first?.isByTheSound == true)
        #expect(handler.dismissed.value == 0 && handler.mentions.value.isEmpty)
        await listener.shutdown()
    }

    @Test("with nothing asked, or no name in the sound, such a sentence is heard again once", arguments: [
        ("Vê Sales, abri um", 0.99, true), ("Vê Sales, abre o Safari", 0.5, false), ("Versailles é lindo", 0.99, false),
    ] as [(String, Float, Bool)])
    func theNameTakenBackAndNothingAsked(final: String, score: Float, isByTheSound: Bool) {
        var machine = WakeListeningMachine(settings: Self.settings, clock: clock, actsAtOnce: Self.done)
        (machine.hearsMentionsAgain, machine.asksTheSound) = (true, true)
        _ = machine.start()
        _ = machine.handle(.voiceStarted)
        _ = machine.handle(.nameScored(score))
        let shown = machine.handle(.transcript("Versalhes", isFinal: false))
        #expect(shown.contains { if case .prepareVoiceMode = $0 { true } else { false } })
        let effects = machine.handle(.transcript(final, isFinal: true))
        let again = effects.compactMap { effect -> WakeActivation? in if case .hearAgain(let sentence) = effect { sentence } else { nil } }
        #expect(again.map(\.isByTheSound) == [isByTheSound] && again.first?.isMention == !isByTheSound)
        #expect(again.first?.nameScore == score && again.first?.wasTakenBack == true, "how sure the name was, and that the pill was there")
        #expect(effects.contains(.dismissPreparedVoiceMode) && !effects.contains { if case .openVoiceMode = $0 { true } else { false } })
    }

    @Test func withNoRequestWrittenTheOtherRecognizerHearsIt() async throws {
        sound.score.value = 0.9
        let listener = await listening(isHeardAgain: true), session = try await speak()
        await goOn()
        session.say("Nessa abri um", isFinal: true)
        #expect(await eventually { handler.mentions.value.count == 1 })
        let mention = try #require(handler.mentions.value.first)
        #expect(mention.isByTheSound && mention.mayHoldTheName && mention.written == "Nessa abri um" && mention.sound?.isEmpty == false)
        #expect(handler.calls.value.isEmpty)
        await listener.shutdown()
    }

    @Test("somebody else's name written: only the name in the other recognizer's words may call")
    func somebodyElseIsHeardAsWithNoSound() async throws {
        sound.score.value = 0.99
        let listener = await listening(isHeardAgain: true), session = try await speak()
        await goOn()
        session.say("Rafael abre o Safari", isFinal: true)
        #expect(await eventually { await listener.state != .recognizing })
        #expect(handler.calls.value.isEmpty && handler.shown.value.isEmpty)
        #expect(handler.mentions.value.allSatisfy { $0.mayHoldTheName && !$0.isByTheSound })
        await listener.shutdown()
    }

    @Test("\"Exata\", and a name that is not this one, do not even load it", arguments: [
        WakeSettings(isEnabled: true, phrases: ["Versailles"], sensitivity: .strict), WakeSettings(isEnabled: true, phrases: ["Computador"]),
    ])
    func notAsked(settings: WakeSettings) async throws {
        sound.score.value = 0.99
        let listener = await listening(settings), session = try await speak()
        for _ in 0..<80 { audio.send(level: 0.3) }
        session.say("Nessa abre o Safari", isFinal: true)
        #expect(await eventually { await listener.state != .recognizing })
        #expect(handler.calls.value.isEmpty && sound.loads.value == 0 && sound.asked.value == 0)
        await listener.shutdown()
        #expect(sound.unloads.value == 0)
    }

    @Test func inMemoryOnlyWhileTheListeningIsOn() async throws {
        let listener = await listening()
        #expect(sound.loads.value == 1 && sound.unloads.value == 0)
        for _ in 0..<80 { audio.send(level: 0.001) }
        #expect(sound.asked.value == 0, "nothing runs without a voice")
        var exact = Self.settings
        exact.sensitivity = .strict
        await listener.update(settings: exact)
        #expect(sound.unloads.value == 1)
        await listener.update(settings: Self.settings)
        #expect(sound.loads.value == 2)
        await listener.shutdown()
        #expect(sound.unloads.value == 2)
    }

    @Test func withoutTheFileAllIsAsBefore() async throws {
        sound.works.value = false
        let listener = await listening(), session = try await speak()
        session.say("Nessa a gente", isFinal: false)
        #expect(await eventually { await listener.state == .ignoring }, "given up by the words")
        #expect(sound.asked.value == 0)
        await listener.shutdown()
    }

    @Test("a call written after the start that sounded like the name is heard at once, as without the sound", arguments: [
        ("Versão nova do app saiu ontem. Versailles, abre", true), ("Versão nova do app saiu ontem e abre", false),
        // Asked already: the name in it is only where the photo was taken.
        ("Nessa abre o Safari de Versailles hoje", false),
    ])
    func calledFurtherOn(text: String, isHeardNow: Bool) {
        var machine = WakeListeningMachine(settings: Self.settings, clock: clock, actsAtOnce: { $0.hasPrefix("abre o Safari") })
        machine.asksTheSound = true
        _ = machine.start()
        _ = machine.handle(.voiceStarted)
        clock.advance(by: .milliseconds(1_500))
        _ = machine.handle(.nameScored(0.95))
        #expect(machine.handle(.transcript("Versão nova do app", isFinal: false)).isEmpty)
        clock.advance(by: .milliseconds(500))
        let since = clock.now
        #expect(machine.handle(.voiceRose(WakeRise(kind: .afterPause, since: since))).isEmpty)
        clock.advance(by: .milliseconds(800))
        let effects = machine.handle(.transcript(text, isFinal: false))
        #expect(effects.contains(.startRecognizerFrom(since)) == isHeardNow)
        guard isHeardNow else { return }
        let opened = machine.handle(.transcript("Versailles, abre o Safari", isFinal: true))
        #expect(opened.contains { if case .openVoiceMode(let call) = $0 { call.phrase == "Versailles" && call.request == "abre o Safari" } else { false } })
    }

    @Test("handed over while the next speech is heard already, it keeps when its own voice began")
    func whenItsVoiceBegan() async throws {
        sound.score.value = 0.95
        let listener = await listening(isHeardAgain: true)
        var time: UInt64 = 10_000_000_000, session: FakeWakeSession?
        /// 20 ms on both clocks, and the listening took it in.
        func say(_ level: Float) async throws {
            time += 20_000_000
            clock.advance(by: .milliseconds(20))
            let before = session?.appended.value.count ?? 0
            audio.send(level: level, at: time)
            if session == nil {
                #expect(await eventually { !recognizer.sessions.value.isEmpty })
                session = recognizer.sessions.value.first
            }
            #expect(await eventually { (session?.appended.value.count ?? 0) > before })
        }
        for _ in 0..<80 { try await say(0.3) }
        #expect(await eventually { sound.asked.value == 3 })
        // Somebody louder, before the words of this one are over.
        for _ in 0..<3 { try await say(0.9) }
        session?.say("Nessa a gente foi", isFinal: true)
        #expect(await eventually { handler.mentions.value.count == 1 && recognizer.sessions.value.count == 2 })
        let began = try #require(handler.mentions.value.first?.voiceBegan)
        #expect(began <= 10_040_000_000, "\(began)")
        await listener.shutdown()
    }

    // MARK: The window of sound

    private static func chunks(_ sounds: [(seconds: Double, level: Float)]) -> [AudioChunk] {
        var sign: Int16 = 1
        return sounds.flatMap { seconds, level in
            (0..<Int((seconds / 0.02).rounded())).map { _ in
                let samples = (0..<320).map { _ -> Int16 in sign = -sign; return sign * Int16(level * 32_767) }
                return AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
                                  data: samples.withUnsafeBytes { Data($0) }, hostTimeNanos: 0)
            }
        }
    }

    @Test("speech starts 0.15 s into the window, wherever the gate opened", arguments: [0.04, 0.12, 0.2])
    func theWindow(late: Double) throws {
        let before = Self.chunks([(1, 0.002), (0.2, 0.2)])
        var window = NameWindow(Array(before.dropLast(Int((0.2 - late) / 0.02))), voiceAgo: .seconds(late))
        #expect(window.reading(isOver: false) == .waits)
        for chunk in before.suffix(Int((0.2 - late) / 0.02)) + Self.chunks([(1.4, 0.2)]) { window.append(chunk) }
        guard case .windows(let windows) = window.reading(isOver: false) else { Issue.record("it was all heard"); return }
        #expect(windows.count == 3 && windows.allSatisfy { $0.count == NameWindow.length })
        let starts = try windows.map { try #require($0.firstIndex { abs($0) > 0.1 }) }
        #expect(abs(starts[1] - NameWindow.lead) <= 480, "\(starts)")
        #expect(starts[0] - starts[1] == 800 && starts[1] - starts[2] == 800, "50 ms before, and 50 ms after")
    }

    @Test func overASoundThatGoesOnTheGateTells() throws {
        var window = NameWindow(Self.chunks([(0.5, 0.2)]), voiceAgo: .seconds(0.2))
        // 50 ms more than the window from the voice on.
        Self.chunks([(1.18, 0.2)]).forEach { window.append($0) }
        #expect(window.reading(isOver: false) == .waits)
        Self.chunks([(0.02, 0.2)]).forEach { window.append($0) }
        guard case .windows(let windows) = window.reading(isOver: false) else { Issue.record("it was all heard"); return }
        #expect(windows.joined().allSatisfy { $0 != 0 }, "from 0.15 s before the voice, which was heard too")
    }

    @Test func tooLittleOrAnotherFormatIsNotHeard() {
        #expect(NameWindow(Self.chunks([(0.3, 0.2)]), voiceAgo: .seconds(0.2)).reading(isOver: true) == .none)
        let other = AudioChunk(format: AudioFormat(sampleRate: 48_000, channelCount: 1, encoding: .pcmInt16), data: Data(count: 640), hostTimeNanos: 0)
        #expect(NameWindow([other], voiceAgo: .zero).reading(isOver: false) == .none)
    }
}
