import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

/// From the microphone to the app, with what the sound says and what each recognizer writes given by the test.
@Suite("Wake: a call by the sound of the name", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct NameInTheSoundCallTests {
    private final class ScriptedNameSound: NameSoundScoring, @unchecked Sendable {
        let score = Locked<Float>(0.95), isLoaded = Locked(false), asked = Locked(0)
        func load() -> Bool { isLoaded.value = true; return true }
        func unload() { isLoaded.value = false }
        func score(_ window: [Float]) -> Float? {
            asked.update { $0 += 1 }
            return score.value
        }
    }

    @MainActor private final class Bench {
        let clock = SteppedClock(), audio = ScriptedWakeAudio(), recognizer = ScriptedWakeRecognizer(), session = ScriptedPresence()
        let sound = ScriptedNameSound(), playing = Locked<Bool?>(false)
        /// What the second recognizer reads, who said it, and how long it takes; nothing when it is not the chosen one.
        let answer = Locked<String?>(nil), saidBy = Locked<MeasuredVoice?>(nil), takes = Locked<Duration>(.zero), reads = Locked(0)
        var isChosen = false, opened: [WakeActivation] = [], shown: [String?] = [], ended = 0, held = 0, accepts = true
        /// Who said Apple's words.
        let measured = Locked<MeasuredVoice?>(nil)
        let status = WakeStatusModel()
        private(set) lazy var controller: WakeController = {
            let fast = wakeFastPath(applications: InstalledAppsCatalog(initialApps: [
                InstalledApp(displayName: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
                InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app"),
            ]))
            let acts: @Sendable (String) -> Bool = { HeardVoice.actsAtOnce($0, calledByName: true, fastPath: fast, locale: "pt-BR") }
            let controller = WakeController(status: status, environment: .init(
                makeAudio: { [audio] in audio }, makeRecognizer: { [recognizer] in recognizer }, unavailability: { _ in nil },
                requestMicrophoneOpened: {}, assistantIsSpeaking: { false }, soundPlaying: { [playing] in playing.value },
                actsAtOnce: acts, nameSound: sound, clock: clock), presence: session.presence)
            controller.isForTheAssistant = { HeardVoice.isForTheAssistant($0, fastPath: fast, locale: "pt-BR", soundPlaying: $1) }
            controller.hearsCallsAgain = { [unowned self] in isChosen }
            controller.measure = { [measured] _ in measured.value }
            controller.measureBySound = { [measured] _ in measured.value }
            controller.secondReader = SecondReader(
                prepare: {},
                read: { [answer, reads, takes, clock] _ in
                    reads.update { $0 += 1 }
                    if takes.value > .zero { try? await clock.sleep(for: takes.value) }
                    return answer.value.map { .init(text: $0, wordTimes: [1, 2]) }
                },
                measure: { [saidBy] _ in saidBy.value }, actsAtOnce: { request, _ in acts(request) })
            controller.open = { [unowned self] in opened.append($0); return accepts }
            controller.callHeard = { [unowned self] in shown.append($0) }
            controller.callEnded = { [unowned self] in ended += 1 }
            controller.callHeld = { [unowned self] in held += 1 }
            return controller
        }()

        func turnOn() async {
            controller.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
            await controller.settleForTesting()
        }
        func turnOff() async {
            controller.shutdown()
            await controller.settleForTesting()
        }
        nonisolated func speak() async throws -> ScriptedWakeRecognizer.Session {
            let listener = await controller.listenerForTesting
            let before = recognizer.sessions.value.count
            await pollWhile {
                guard recognizer.sessions.value.count == before else { return false }
                if await listener?.state != .recognizing { say() }
                return true
            }
            let session = recognizer.sessions.value.dropFirst(before).first
            if session == nil { await turnOff() }
            return try #require(session, "The voice did not start a new recognition session")
        }
        /// The voice goes on until the sound was asked: words that came before it would be judged without it.
        func goOn() async {
            for _ in 0..<80 { say() }
            await pollWhile { sound.asked.value < 3 }
            #expect(sound.asked.value == 3)
        }
        nonisolated func say() {
            audio.say(level: 0.3)
            clock.advance(by: .milliseconds(20))
        }
    }

    private let bench = Bench()
    private var controller: WakeController { bench.controller }

    /// What the listening hands over for such a call. `request`: nil with the name alone.
    private func call(_ written: String, request: String?, sound: Bool? = false, forTheOther: Bool = false, score: Float = 0.96) -> WakeActivation {
        var call = WakeActivation(source: .wakePhrase, phrase: nil, request: request, soundWhileSaid: sound)
        call.isByTheSound = true
        call.nameScore = score
        call.mayHoldTheName = forTheOther
        call.written = written
        call.wordTimes = [1, 2, 3]
        if bench.isChosen { call.sound = [AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16), data: Data(count: 640), hostTimeNanos: 1)] }
        return call
    }

    // MARK: Through the listening

    @Test("the whole way, with Apple's words alone", arguments: [
        ("Nessa abre o Safari", 0.6, ["abre o Safari"]), ("Nessa abre o Safari", 0.5, []), ("Nessa qual a previsão do tempo", 0.6, []), ("Nessa que horas são", 0.6, ["que horas são"]), ("Versailles fica na França", 0.99, []), ("Nessa", 0.96, [nil]),
    ] as [(String, Float, [String?])])
    func theWholeWay(text: String, score: Float, asked: [String?]) async throws {
        bench.sound.score.value = score
        await bench.turnOn()
        #expect(bench.sound.isLoaded.value)
        let session = try await bench.speak()
        await bench.goOn()
        session.hear(text)
        await pollWhile { bench.opened.count < asked.count }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(bench.opened.map(\.request) == asked)
        #expect(bench.opened.allSatisfy { $0.origin == .openMicrophone && $0.isJudgedRequest && $0.phrase == nil && $0.sound == nil })
        #expect(bench.reads.value == 0)
        await bench.turnOff()
        #expect(!bench.sound.isLoaded.value, "off, nothing of it is in memory")
    }

    @Test func thePillStaysFromTheOrderToTheRequest() async throws {
        await bench.turnOn()
        let session = try await bench.speak()
        await bench.goOn()
        session.hear("Nessa", isFinal: false)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(bench.shown.isEmpty, "never by the sound alone")
        session.hear("Nessa abre o Safari", isFinal: false)
        await pollWhile { bench.shown.isEmpty }
        session.hear("Nessa abre o Safari")
        await pollWhile { bench.opened.isEmpty }
        #expect(bench.shown == ["abre o Safari"] && bench.ended == 0)
        await bench.turnOff()
    }

    // MARK: Who said it

    @Test("over sound, only measured to be somebody here", arguments: [
        (MeasuredVoice.room, true), (.silence, true), (.loudspeaker, false), (.partly, false), (nil, false),
    ] as [(MeasuredVoice?, Bool)])
    func overSound(measured: MeasuredVoice?, opens: Bool) async {
        bench.measured.value = measured
        await bench.turnOn()
        await controller.called(call("Nessa abre o Safari", request: "abre o Safari", sound: true))
        #expect(bench.opened.map(\.request) == (opens ? ["abre o Safari"] : []))
        #expect(bench.opened.allSatisfy { $0.measured == measured && $0.isJudgedRequest })
        await bench.turnOff()
    }

    @Test("the name alone opens only in silence", arguments: [(false, true), (true, false), (nil, false)] as [(Bool?, Bool)])
    func theNameAlone(sound: Bool?, opens: Bool) async {
        bench.measured.value = .room
        await bench.turnOn()
        await controller.called(call("Nessa", request: nil, sound: sound))
        #expect(bench.opened.count == (opens ? 1 : 0))
        await bench.turnOff()
    }

    // MARK: With the other recognizer

    @Test("its words first, by the name or by the same cut; Apple's when it says nothing", arguments: [
        ("Versailles, abre o Notas.", "abre o Notas.", true), ("Nessa abre o Notas.", "abre o Notas.", false), (nil, "abre o Safari", false),
        ("Versailles fica na França.", nil, false), ("Nessa fica na França.", nil, false),
        // The name left out.
        ("Abre o Safari.", "abre o Safari", false), ("Versailles.", "abre o Safari", false),
        // The same request, written wrong.
        ("Vê Sales. Abri o safar.", "abre o Safari", false), ("Versailles abre safári.", "abre safári.", true), ("Nessa não abre o Safári.", nil, false),
        // For somebody else.
        ("Rafael, abre o Notas.", nil, false), ("Ei Siri, abre o Notas.", nil, false),
    ] as [(String?, String?, Bool)])
    func bothVoices(second: String?, asked: String?, isByName: Bool) async {
        bench.isChosen = true
        bench.answer.value = second
        await bench.turnOn()
        await controller.called(call("Nessa abre o Safari", request: "abre o Safari"))
        #expect(bench.opened.map(\.request) == (asked.map { [$0] } ?? []))
        #expect(bench.opened.allSatisfy { ($0.origin == .wakePhrase) == isByName && $0.isByTheSound != isByName && $0.isJudgedRequest != isByName })
        #expect(bench.reads.value == 1)
        await bench.turnOff()
    }

    @Test("its words go by the same score: for the model the name has to be surer", arguments: [
        ("Nessa abre o Notas.", Float(0.6), "abre o Notas." as String?), ("Nessa qual a previsão do tempo?", 0.6, nil),
        ("Nessa qual a previsão do tempo?", 0.91, "qual a previsão do tempo?"),
    ])
    func theSameScore(second: String, score: Float, asked: String?) async {
        bench.isChosen = true
        bench.answer.value = second
        await bench.turnOn()
        await controller.called(call("Nessa abre o Safari", request: "abre o Safari", score: score))
        #expect(bench.opened.map(\.request) == (asked.map { [$0] } ?? []))
        await bench.turnOff()
    }

    @Test func tooLateAppleWordsStand() async {
        bench.isChosen = true
        bench.answer.value = "Versailles, abre o Notas."
        bench.takes.value = .seconds(5)
        await bench.turnOn()
        async let done: Void = controller.called(call("Nessa abre o Safari", request: "abre o Safari"))
        await pollWhile { bench.reads.value == 0 || bench.clock.pending(atLeast: .milliseconds(600)) < 2 }
        bench.clock.advance(by: .milliseconds(750))
        await done
        #expect(bench.opened.map(\.request) == ["abre o Safari"])
        bench.clock.advance(by: .seconds(5))
        await bench.turnOff()
    }

    @Test("nothing asked in Apple's words: the other one is asked, with no brake", arguments: [
        ("Versailles, abre o Safari.", "abre o Safari."), ("Nessa abre o Safari.", "abre o Safari."), ("Nessa abri um.", nil),
    ] as [(String, String?)])
    func onlyTheOtherWroteIt(second: String, asked: String?) async {
        bench.isChosen = true
        bench.answer.value = second
        await bench.turnOn()
        for count in 1...5 {
            controller.mentioned(call("Nessa abri um", request: "Nessa abri um", forTheOther: true))
            await pollWhile { bench.reads.value < count || (asked != nil && bench.opened.count < count) }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(bench.opened.map(\.request) == Array(repeating: asked, count: asked == nil ? 0 : 5))
        await bench.turnOff()
    }

    @Test("over sound its words are measured too", arguments: [
        (MeasuredVoice.room, "abre o Notas."), (.loudspeaker, nil), (nil, "abre o Safari"),
    ] as [(MeasuredVoice?, String?)])
    func bothOverSound(second: MeasuredVoice?, asked: String?) async {
        bench.isChosen = true
        bench.measured.value = .room
        bench.saidBy.value = second
        bench.answer.value = "Nessa abre o Notas."
        await bench.turnOn()
        await controller.called(call("Nessa abre o Safari", request: "abre o Safari", sound: true))
        #expect(bench.opened.map(\.request) == (asked.map { [$0] } ?? []))
        await bench.turnOff()
    }

    @Test("of the two measures the one that heard this Mac in the sentence counts for both texts, and no proof takes nothing away", arguments: [
        ("abre o Safari", MeasuredVoice.room, "Abre o Safari.", MeasuredVoice.mixed, nil), ("abre o Safari", .room, "Abre o Safari.", .partly, "abre o Safari"),
        ("rola pra baixo", .mixed, "Nessa abre o Notas.", .room, nil), ("rola pra baixo", .partly, "Nessa abre o Notas.", .room, "abre o Notas."),
    ] as [(String, MeasuredVoice, String, MeasuredVoice, String?)])
    func measuredTwice(request: String, first: MeasuredVoice, second: String, secondMeasure: MeasuredVoice, asked: String?) async {
        bench.isChosen = true
        (bench.measured.value, bench.saidBy.value, bench.answer.value) = (first, secondMeasure, second)
        await bench.turnOn()
        await controller.called(call("Nessa " + request, request: request, sound: true))
        #expect(bench.opened.map(\.request) == (asked.map { [$0] } ?? []) && bench.opened.allSatisfy { $0.measured == .room })
        await bench.turnOff()
    }

    // MARK: Called, and not understood

    /// Set aside as talk about the name, with the pill already on screen.
    private func setAside(_ written: String, sound: Bool? = false, score: Float = 0.96, hadThePill: Bool = true) -> WakeActivation {
        var mention = call(written, request: written, sound: sound, score: score)
        (mention.phrase, mention.isByTheSound, mention.isMention, mention.wasTakenBack) = ("Versailles", false, true, hadThePill)
        return mention
    }
    private func hears(_ mention: WakeActivation, readings: Int = 1) async {
        let before = bench.reads.value
        controller.mentioned(mention)
        await pollWhile { bench.reads.value < before + readings }
        try? await Task.sleep(for: .milliseconds(30))
    }

    @Test("through the listening: the pill stays and asks again; for talk it closes as always", arguments: [
        ("Versalhes Malaba.", "Versalhes, malvada.", true), ("Versailles, a new tub.", "Versailles, anew.", true),
        ("Versalhes Malaba.", "Versailles passa por uma grande reforma.", false), ("Versailles é lindo", "Versalhes. Oh.", false),
    ] as [(String, String, Bool)])
    func nobodyUnderstoodTheRequest(first: String, second: String, asksAgain: Bool) async throws {
        bench.isChosen = true
        bench.answer.value = second
        await bench.turnOn()
        let session = try await bench.speak()
        await bench.goOn()
        session.hear("Versailles", isFinal: false)
        await pollWhile { bench.shown.isEmpty }
        session.hear(first)
        await pollWhile { bench.reads.value == 0 || bench.ended == 0 }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(bench.opened.map(\.isNotUnderstood) == (asksAgain ? [true] : []))
        // What comes next counts as after the name that only the sound had: never more.
        #expect(bench.opened.allSatisfy { $0.request == nil && $0.phrase == nil && $0.origin == .openMicrophone && $0.isByTheSound && !$0.isMention && $0.sound == nil })
        #expect(bench.held == (first == "Versailles é lindo" ? 0 : 1), "talk is given up at once")
        #expect(bench.ended == 1 + (bench.held - bench.opened.count), "one that waited for nothing goes away")
        await bench.turnOff()
    }

    @Test("it stays only where it was, and only when the sound is surely the name", arguments: [
        (Float(0.93), true, true), (0.92, true, false), (0.99, false, false),
    ])
    func onlyAPillThatWasThere(score: Float, hadThePill: Bool, asksAgain: Bool) async {
        bench.isChosen = true
        bench.answer.value = "Versalhes, malvada."
        await bench.turnOn()
        await hears(setAside("Versalhes Malaba.", score: score, hadThePill: hadThePill))
        #expect(bench.opened.map(\.isNotUnderstood) == (asksAgain ? [true] : []) && bench.held == (asksAgain ? 1 : 0) && bench.ended == 0)
        await bench.turnOff()
    }

    @Test("over sound, only when both texts were measured to be somebody's here", arguments: [
        (MeasuredVoice.room, .room, true), (.silence, .room, true), (.room, .partly, false), (.partly, .room, false), (.room, .loudspeaker, false),
        (.room, nil, false), (nil, .room, false),
    ] as [(MeasuredVoice?, MeasuredVoice?, Bool)])
    func notUnderstoodOverSound(first: MeasuredVoice?, second: MeasuredVoice?, asksAgain: Bool) async {
        bench.isChosen = true
        (bench.measured.value, bench.saidBy.value) = (first, second)
        bench.answer.value = "Versalhes, malvada."
        await bench.turnOn()
        await hears(setAside("Versalhes Malaba.", sound: true))
        #expect(bench.opened.map(\.isNotUnderstood) == (asksAgain ? [true] : []) && bench.held == 1 && bench.ended == (asksAgain ? 0 : 1))
        await bench.turnOff()
    }

    @Test("the name only in the sound: the pill that is there stays too, and none comes for it", arguments: [
        ("Versalhes, malvada.", true), ("Versailles fica na França.", false),
    ])
    func notUnderstoodByTheSound(second: String, asksAgain: Bool) async {
        bench.isChosen = true
        bench.answer.value = second
        await bench.turnOn()
        for hadThePill in [true, false] {
            var heard = call("Vê Sales, abri um", request: "Vê Sales, abri um", forTheOther: true)
            heard.written = "Vê Sales, um"
            heard.wasTakenBack = hadThePill
            await hears(heard)
            #expect(bench.opened.map(\.isNotUnderstood) == (asksAgain ? [true] : []))
        }
        #expect(bench.opened.allSatisfy { $0.request == nil && $0.origin == .openMicrophone && !$0.mayHoldTheName })
        await bench.turnOff()
    }

    @Test("with no answer in time, or another voice chosen, it goes away as before", arguments: [(true, true), (true, false), (false, false)])
    func noSecondText(isChosen: Bool, isLate: Bool) async {
        bench.isChosen = isChosen
        if isLate { (bench.answer.value, bench.takes.value) = ("Versalhes, malvada.", .seconds(5)) }
        await bench.turnOn()
        controller.mentioned(setAside("Versalhes Malaba."))
        if isLate {
            await pollWhile { bench.reads.value == 0 || bench.clock.pending(atLeast: .milliseconds(600)) < 2 }
            #expect(bench.held == 1 && bench.ended == 0)
            bench.clock.advance(by: .milliseconds(750))
        }
        await pollWhile { bench.ended < bench.held }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(bench.opened.isEmpty && bench.held == (isChosen ? 1 : 0) && bench.ended == bench.held)
        bench.clock.advance(by: .seconds(5))
        await bench.turnOff()
    }

    /// The pill on screen belongs to the call that came meanwhile.
    @Test func anotherCallMeanwhileHasThePill() async {
        bench.isChosen = true
        (bench.answer.value, bench.takes.value) = ("Versalhes, malvada.", .milliseconds(300))
        await bench.turnOn()
        controller.mentioned(setAside("Versalhes Malaba."))
        await pollWhile { bench.reads.value == 0 || bench.clock.pending(atLeast: .milliseconds(250)) < 2 }
        controller.calling(call("Versailles, abre", request: "abre"))
        bench.clock.advance(by: .milliseconds(350))
        try? await Task.sleep(for: .milliseconds(60))
        #expect(bench.shown == ["abre"] && bench.opened.isEmpty && bench.ended == 0)
        await bench.turnOff()
    }

    /// Some words with no name are at the model meanwhile (`WordsInDoubt`), and it takes them while the call is read again. Whoever
    /// called goes first, also when the first recognizer wrote the request wrong.
    @Test("words in doubt do not take the place of a call that is still being read again")
    func aCallBeingReadAgainGoesFirst() async {
        bench.isChosen = true
        (bench.answer.value, bench.takes.value) = ("Versailles, nova aba.", .milliseconds(400))
        await bench.turnOn()
        // As in the application, what opens takes the microphone.
        controller.open = { [unowned bench] in
            bench.opened.append($0)
            bench.controller.requestStarted(opensMicrophone: false)
            return true
        }
        controller.mentioned(setAside("Versalhes Malaba."))
        await pollWhile { bench.reads.value == 0 || bench.clock.pending(atLeast: .milliseconds(350)) < 2 }
        #expect(bench.held == 1 && bench.opened.isEmpty, "the pill waits for the other recognizer")
        let taken = Locked<Bool?>(nil)
        Task { [controller] in
            let nobodyCalls = await controller.nobodyCalls()
            if nobodyCalls { controller.wordsInDoubtTaken() }
            taken.value = nobodyCalls
        }
        for _ in 0..<100 {
            bench.clock.advance(by: .milliseconds(20))
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(taken.value == false, "somebody calls")
        #expect(bench.opened.map(\.request) == ["nova aba."])
        await bench.turnOff()
    }

    /// Words of a voice that calls nobody do not hide the call.
    @Test("nor do they as the wait ends, with somebody else talking on")
    func aCallBeingReadAgainAsTheWaitEnds() async throws {
        bench.isChosen = true
        (bench.answer.value, bench.takes.value) = ("Versailles, nova aba.", .milliseconds(650))
        await bench.turnOn()
        // With the window open every voice is followed to its end, and not only one that says the name.
        var isOpen = false
        controller.windowChanged = { isOpen = $0 != nil }
        controller.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 60, preferredLanguages: ["pt-BR"]))
        await controller.settleForTesting()
        controller.requestStarted(opensMicrophone: false)
        controller.requestEnded(madeRequest: true)
        await pollWhile {
            bench.clock.advance(by: .milliseconds(20))
            return !isOpen
        }
        let voice = try await bench.speak(), start = bench.clock.now, taken = Locked<Bool?>(nil)
        Task { [controller] in taken.value = await controller.nobodyCalls() }
        var isReadAgain = false, said = "foi lá na cozinha"
        for _ in 0..<200 where taken.value == nil {
            said += " e"
            voice.hear(said, isFinal: false)
            bench.say()
            if !isReadAgain, bench.clock.now - start > .milliseconds(600) {
                isReadAgain = true
                controller.mentioned(setAside("Versalhes Malaba."))
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(isReadAgain && taken.value == false)
        await bench.turnOff()
    }

    @Test("read again and no call after all, it holds the words in doubt only until then")
    func aTalkBeingReadAgain() async {
        bench.isChosen = true
        (bench.answer.value, bench.takes.value) = ("Versailles fica na França.", .milliseconds(400))
        await bench.turnOn()
        controller.mentioned(setAside("Versalhes Malaba."))
        await pollWhile { bench.reads.value == 0 || bench.clock.pending(atLeast: .milliseconds(350)) < 2 }
        let taken = Locked<Bool?>(nil), start = bench.clock.now, waited = Locked<Duration?>(nil)
        Task { [controller, clock = bench.clock] in
            taken.value = await controller.nobodyCalls()
            waited.value = clock.now - start
        }
        for _ in 0..<100 where waited.value == nil {
            bench.clock.advance(by: .milliseconds(20))
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(taken.value == true && bench.opened.isEmpty)
        #expect(waited.value.map { $0 >= .milliseconds(300) && $0 < .seconds(1) } == true)
        await bench.turnOff()
    }

    /// The person closed it, or something else opened.
    @Test func aPillTheAppDoesNotGiveGoesAway() async {
        (bench.isChosen, bench.accepts) = (true, false)
        bench.answer.value = "Versalhes, malvada."
        await bench.turnOn()
        await hears(setAside("Versalhes Malaba."))
        #expect(bench.opened.count == 1 && bench.held == 1 && bench.ended == 1)
        await bench.turnOff()
    }

    @Test func inTheTestOfAjustesNothingIsDone() async {
        await bench.turnOn()
        bench.status.isTesting = true
        await controller.called(call("Nessa abre o Safari", request: "abre o Safari"))
        #expect(bench.opened.isEmpty)
        #expect(bench.status.hearing != .setAside("abre o Safari", .nameNotRecognized))
        await bench.turnOff()
    }

    // MARK: The end of the name

    @Test("with the real grammar: the end of the name goes, and the same word of an order stays", arguments: [
        ("sai, que horas são em Tóquio.", "que horas são em Tóquio."), ("sai do YouTube", "sai do YouTube"), ("sai da conta", "sai da conta"),
        ("vai pra próxima aba", "vai pra próxima aba"), ("sigh, what time is it in Tokyo", "what time is it in Tokyo"), ("say, next song", "next song"),
    ])
    func theEndOfTheName(text: String, request: String) {
        let fast = wakeFastPath(applications: InstalledAppsCatalog(initialApps: []))
        let words = text.split(separator: " ").count
        let asked = NameInTheSound.request(
            in: text, score: 0.98, wordTimes: (0...words).map { 2_400_000_000 + UInt64($0) * 300_000_000 }, voiceBegan: 2_000_000_000,
            actsAtOnce: { HeardVoice.actsAtOnce($0, calledByName: true, fastPath: fast, locale: "pt-BR") })
        #expect(asked == request)
    }

    @Test("the name in two words or three: its end goes with it, and the first word of an order stays", arguments: [
        ("Ver sai, que horas são em Tóquio.", "que horas são em Tóquio."), ("Versa e sai, que horas são em Tóquio.", "que horas são em Tóquio."),
        ("Vê se sai, que horas são em Tóquio.", "que horas são em Tóquio."), ("For sales, que horas são em Tóquio.", "que horas são em Tóquio."),
        ("Ver sai, what time is it in Tokyo", "what time is it in Tokyo"), ("Versa e sai, what time is it in Tokyo", "what time is it in Tokyo"),
        ("Vê se sai, what time is it in Tokyo", "what time is it in Tokyo"), ("For sales, what time is it in Tokyo", "what time is it in Tokyo"),
        ("Ver sai que horas são em Tóquio?", "que horas são em Tóquio?"), ("For sales, scroll up", "scroll up"), ("Ver sair tela cheia.", "tela cheia."),
        // The word is of the order.
        ("Nessa sai da conta", "sai da conta"), ("Nessa vai para a segunda aba", "vai para a segunda aba"),
        // Without its verb this one asks for the opposite.
        ("Verside sai da tela cheia.", "sai da tela cheia."), ("Ver sai, sai da tela cheia", "sai da tela cheia"),
        ("Nessa vai para o meio.", "vai para o meio."), ("Vê sai, vai para o meio.", "vai para o meio."),
        ("Nessa vai no site da Apple", nil), ("Versus say hello in French", nil), ("Versus sign in with Google", "sign in with Google"),
        // It is not closed, and one word that is no command asks for nothing.
        ("Ver sai, não fecha o Safari", "sai, não fecha o Safari"), ("Presales me.", nil), ("Presales mute.", "mute."), ("Nessa quero", nil),
    ] as [(String, String?)], ["pt-BR", "en-US"])
    func theEndOfALongerName(said: (text: String, request: String?), locale: String) {
        let fast = wakeFastPath(applications: InstalledAppsCatalog(initialApps: []))
        let words = said.text.split(separator: " ").count
        for wordTimes in [nil, (0...words).map { 2_050_000_000 + UInt64($0) * 400_000_000 }] {
            let asked = NameInTheSound.request(in: said.text, score: 0.98, wordTimes: wordTimes, voiceBegan: 2_000_000_000,
                                               actsAtOnce: { HeardVoice.actsAtOnce($0, calledByName: true, fastPath: fast, locale: locale) })
            #expect(asked == said.request)
        }
    }

    // MARK: What it may do

    @Test("its request asks as any other said without the name", arguments: [false, true])
    func authority(overSound: Bool) async throws {
        var heard: Transcript?
        let voice = HeardVoice(request: "manda um oi pra Ana", origin: call("", request: "").origin, locale: "pt-BR", soundWhileSaid: overSound,
                               isJudgedRequest: true, measured: overSound ? .room : nil)
        try await voice.startListening(locale: "pt-BR", format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
        await voice.stopListening()
        for await event in voice.events { if case .transcript(let transcript) = event { heard = transcript } }
        let transcript = try #require(heard)
        #expect(transcript.speaker(soundPlaying: false) == .anyone)
        #expect(transcript.isDeliberate, "it was judged already: nobody takes it for talk")
    }
}
