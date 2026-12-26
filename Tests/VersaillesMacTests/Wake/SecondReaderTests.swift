import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

@Suite("Wake: a sentence heard again by the chosen recognizer", .serialized, .timeLimit(.minutes(3)))
@MainActor
struct SecondReaderTests {
    @MainActor private final class Bench {
        let clock = SteppedClock(), audio = ScriptedWakeAudio(), recognizer = ScriptedWakeRecognizer(), session = ScriptedPresence()
        let reads = Locked<[[AudioChunk]]>([]), prepared = Locked(0), answers = Locked<String?>(nil)
        /// Who said what the second one read.
        let saidBy = Locked<MeasuredVoice?>(nil), measured = Locked<[String]>([])
        /// How long the second one takes to read, on the clock.
        let takes = Locked<Duration>(.zero)
        /// The recognizer answers only when told to.
        let holds = Locked(false), gate = AsyncStream<Void>.makeStream()
        var opened: [WakeActivation] = [], shown: [String?] = [], ended = 0, isChosen = true
        let playing = Locked<Bool?>(false)
        private(set) lazy var controller: WakeController = {
            let controller = WakeController(status: WakeStatusModel(), environment: .init(
                makeAudio: { [audio] in audio }, makeRecognizer: { [recognizer] in recognizer }, unavailability: { _ in nil },
                requestMicrophoneOpened: {}, assistantIsSpeaking: { false }, soundPlaying: { [playing] in playing.value },
                clock: clock), presence: session.presence)
            let fast = wakeFastPath(applications: InstalledAppsCatalog(initialApps: [
                InstalledApp(displayName: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
                InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app"),
            ]))
            controller.isForTheAssistant = { HeardVoice.isForTheAssistant($0, fastPath: fast, locale: "pt-BR", soundPlaying: $1) }
            controller.passesWhenNobodyCanTell = { HeardVoice.opensOrClosesByName($0, fastPath: fast, locale: "pt-BR") }
            controller.hearsCallsAgain = { [unowned self] in isChosen }
            controller.secondReader = SecondReader(
                prepare: { [prepared] in prepared.update { $0 += 1 } },
                read: { [reads, answers, holds, gate, takes, clock] sound in
                    reads.update { $0.append(sound) }
                    try? await Task.sleep(for: .milliseconds(5))
                    if holds.value { for await _ in gate.stream { break } }
                    if takes.value > .zero { try? await clock.sleep(for: takes.value) }
                    return answers.value.map { .init(text: $0, wordTimes: [1, 2]) }
                },
                measure: { [saidBy, measured] reading in
                    measured.update { $0.append(reading.text) }
                    return saidBy.value
                },
                actsAtOnce: { HeardVoice.actsAtOnce($0, calledByName: $1, fastPath: fast, locale: "pt-BR") })
            controller.open = { [unowned self] in opened.append($0); return true }
            controller.callHeard = { [unowned self] in shown.append($0) }
            controller.callEnded = { [unowned self] in ended += 1 }
            return controller
        }()

        func turnOn() async {
            controller.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 120,
                                          preferredLanguages: ["pt-BR"]))
            await controller.settleForTesting()
        }
        func turnOff() async {
            gate.continuation.finish()
            controller.shutdown()
            await controller.settleForTesting()
        }
        /// Speaks until there is a recognizer for it.
        nonisolated func speak() async throws -> ScriptedWakeRecognizer.Session {
            let listener = await controller.listenerForTesting
            let before = recognizer.sessions.value.count
            await waitWhile {
                guard recognizer.sessions.value.count == before else { return false }
                if await listener?.state != .recognizing {
                    audio.say(level: 0.3)
                    clock.advance(by: .milliseconds(20))
                }
                return true
            }
            let session = recognizer.sessions.value.dropFirst(before).first
            if session == nil { await turnOff() }
            return try #require(session, "The voice did not start a new recognition session")
        }
    }

    private let bench = Bench()
    private var controller: WakeController { bench.controller }

    private func sentence(_ written: String, name: String? = "Versailles", request: String?, sound: Bool? = false) -> WakeActivation {
        var call = WakeActivation(source: name == nil ? .followUp : .wakePhrase, phrase: name, request: request, soundWhileSaid: sound)
        call.written = written
        call.wordTimes = [1, 2, 3]
        call.sound = [AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16), data: Data(count: 640), hostTimeNanos: 1)]
        return call
    }

    // MARK: By name

    @Test("a command done at once, and a stop, wait for nobody", arguments: ["abre o Safari", "pare"])
    func rightTheFirstTime(request: String) async {
        await bench.turnOn()
        await controller.called(sentence("Versailles, \(request)", request: request, sound: true))
        #expect(bench.opened.map(\.request) == [request] && bench.reads.value.isEmpty)
        #expect(bench.opened.first?.sound == nil, "the sound goes no further")
        await bench.turnOff()
    }

    @Test func wrongAndThenRight() async {
        bench.answers.value = "Versalhes, abre o Safari."
        await bench.turnOn()
        await controller.called(sentence("Versailles, abre um app", request: "abre um app"))
        #expect(bench.opened.map(\.request) == ["abre o Safari."], "one request, never both")
        #expect(bench.opened.first?.origin == .wakePhrase)
        #expect(bench.opened.first?.wordTimes == nil, "the times are of the other words")
        #expect(bench.reads.value.count == 1)
        await bench.turnOff()
    }

    @Test func throughTheListening() async throws {
        bench.answers.value = "Versailles, abre o Safari."
        await bench.turnOn()
        let session = try await bench.speak()
        session.hear("Versailles, abre um", isFinal: false)
        await waitWhile { bench.shown.isEmpty }
        session.hear("Versailles, abre um app")
        await waitWhile { bench.opened.isEmpty }
        #expect(bench.opened.map(\.request) == ["abre o Safari."])
        #expect(bench.ended == 0, "the pill stays while it is heard again")
        await bench.turnOff()
    }

    @Test("nothing better was heard: as today", arguments: [nil, "", "Versailles é um app.", "Versailles."])
    func bothWrong(second: String?) async {
        bench.answers.value = second
        await bench.turnOn()
        await controller.called(sentence("Versailles, abre um app", request: "abre um app"))
        #expect(bench.opened.map(\.request) == ["abre um app"])
        await controller.called(sentence("Versalhes", request: nil))
        #expect(bench.opened.map(\.request) == ["abre um app", nil], "the name alone opens the pill")
        await bench.turnOff()
    }

    @Test func anotherVoiceChosenChangesNothing() async {
        bench.isChosen = false
        bench.answers.value = "Versailles, abre o Safari."
        await bench.turnOn()
        await controller.called(sentence("Versailles, abre um app", request: "abre um app"))
        controller.calling(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: nil, soundWhileSaid: false))
        controller.mentioned(sentence("Versailles abriu", request: "abriu"))
        controller.mentioned(unnamed("Nessa abre o Safari"))
        #expect(bench.opened.map(\.request) == ["abre um app"] && bench.reads.value.isEmpty && bench.prepared.value == 0)
        await bench.turnOff()
    }

    // MARK: Set aside as talk about the name

    @Test("through the listening: talk about the name opens nothing, and a request in it does", arguments: [
        ("Versailles, abre a página.", ["abre a página."] as [String?]), ("Versailles recebeu dez milhões de visitantes.", []),
    ])
    func aMention(second: String, asked: [String?]) async throws {
        bench.answers.value = second
        await bench.turnOn()
        let session = try await bench.speak()
        session.hear("Versailles", isFinal: false)
        await waitWhile { bench.shown.isEmpty }
        #expect(bench.prepared.value <= 1)
        await waitWhile { bench.prepared.value == 0 }
        session.hear("Versailles recebeu a página", isFinal: false)
        await waitWhile { bench.ended == 0 }
        #expect(bench.reads.value.isEmpty, "the sentence is not over")
        session.hear("Versailles recebeu a página")
        await waitWhile { bench.reads.value.isEmpty || bench.opened.count < asked.count }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(bench.opened.map(\.request) == asked)
        #expect(bench.shown.count == 1 && bench.ended == 1, "the pill does not come and go")
        #expect(try #require(bench.reads.value.first).count > 1, "from the start of the voice")
        await bench.turnOff()
    }

    // MARK: No name written

    private func unnamed(_ written: String, sound: Bool? = false) -> WakeActivation {
        var call = sentence(written, name: nil, request: written, sound: sound)
        call.source = .wakePhrase
        call.mayHoldTheName = true
        return call
    }

    @Test("no name written, through the listening: only the name read by the second one opens the app", arguments: [
        ("Versailles, abre o Safari.", ["abre o Safari."]), ("Nessa abre o Safari.", []), ("Abre o Safari.", []), ("Versailles.", []),
    ])
    func theNameWrittenAsSomethingElse(second: String, asked: [String]) async throws {
        bench.answers.value = second
        await bench.turnOn()
        let session = try await bench.speak()
        session.hear("Nessa abre", isFinal: false)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(bench.prepared.value == 0 && bench.reads.value.isEmpty, "nothing is loaded before the end")
        session.hear("Nessa abre o Safari")
        await waitWhile { bench.reads.value.isEmpty || bench.opened.count < asked.count }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(bench.opened.map(\.request) == asked)
        #expect(bench.opened.allSatisfy { $0.phrase == "Versailles" && $0.origin == .wakePhrase && $0.sound == nil && !$0.mayHoldTheName })
        #expect(bench.shown.isEmpty && bench.ended == 0)
        await bench.turnOff()
    }

    @Test("talk is not read", arguments: ["a gente vai jantar", "cria uma nova aba", "Nessa abre a porta do carro"])
    func talkIsNotRead(written: String) async {
        bench.answers.value = "Versailles, abre o Safari."
        await bench.turnOn()
        controller.mentioned(unnamed(written))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(bench.reads.value.isEmpty && bench.opened.isEmpty)
        await bench.turnOff()
    }

    /// The typing field is open, and the name calls.
    private func openTheTypingField() async {
        controller.requestStarted(opensMicrophone: false)
        controller.requestIsTyped()
        await waitWhile {
            bench.clock.advance(by: .milliseconds(20))
            return controller.requestRunning
        }
    }

    /// The typing field closes a moment later, and its end is not the one of the request.
    @Test func heardWithTheTypingFieldOpenItKeepsTheAppUntilTheRequestStarts() async {
        bench.answers.value = "Versailles, abre o Safari."
        await bench.turnOn()
        await openTheTypingField()
        controller.mentioned(unnamed("Nessa abre o Safari"))
        await waitWhile { bench.opened.isEmpty }
        controller.requestEnded(madeRequest: false)
        #expect(bench.opened.count == 1 && controller.requestRunning)
        controller.callGivenUp()
        #expect(!controller.requestRunning)
        await bench.turnOff()
    }

    /// Closed by the person as the name is said, or while the words are still judged: the listening its end would bring back is the
    /// one that heard the call.
    @Test(arguments: [true, false]) func theEndOfTheFieldIsNotTheOneOfTheCallBeingJudged(isFirst: Bool) async {
        bench.takes.value = .milliseconds(650)
        await bench.turnOn()
        await openTheTypingField()
        if isFirst {
            controller.requestEnded(madeRequest: false)
            await waitWhile { bench.clock.pending(atLeast: .milliseconds(350)) == 0 }
        }
        async let call: Void = controller.called(sentence("Versailles, abre um app", request: "abre um app"))
        await waitWhile { bench.reads.value.isEmpty }
        if !isFirst { controller.requestEnded(madeRequest: false) }
        await waitWhile {
            bench.clock.advance(by: .milliseconds(20))
            return bench.opened.isEmpty
        }
        await call
        #expect(bench.opened.count == 1 && controller.requestRunning)
        await bench.turnOff()
    }

    @Test("over sound: what this Mac said is not read, and a name in it is no call", arguments: [
        (MeasuredVoice.loudspeaker, nil, 0, false), (.room, .loudspeaker, 1, false), (.room, nil, 1, false), (.room, .room, 1, true), (nil, nil, 1, false), (nil, .room, 1, true),
        (.partly, .room, 1, true), (.mixed, .room, 1, true), (.mixed, .partly, 1, true),
    ] as [(MeasuredVoice?, MeasuredVoice?, Int, Bool)])
    func whoSaidTheName(first: MeasuredVoice?, second: MeasuredVoice?, reads: Int, opens: Bool) async {
        bench.answers.value = "Versailles, abre o Safari."
        bench.saidBy.value = second
        var measured: [String?] = []
        controller.measure = { measured.append($0.request); return first }
        await bench.turnOn()
        controller.mentioned(unnamed("Nessa abre o Safari", sound: true))
        for _ in 0..<20 where bench.opened.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(measured == ["Nessa abre o Safari"] && bench.reads.value.count == reads && bench.opened.count == (opens ? 1 : 0))
        #expect(bench.opened.allSatisfy { $0.measured == (first == .mixed ? .mixed : second) }, "with this Mac heard in it once, the second text is no surer")
        await bench.turnOff()
    }

    @Test func tooLateForThisOneAndReadyForTheNext() async {
        bench.answers.value = "Versailles, abre o Safari."
        bench.takes.value = .seconds(2)
        await bench.turnOn()
        controller.mentioned(unnamed("Nessa abre o Safari"))
        // The reading, and the limit: the only sleeps that end between 1.4 and 2.1 s from now.
        func between() -> Int { bench.clock.pending(atLeast: .milliseconds(1_400)) - bench.clock.pending(atLeast: .milliseconds(2_100)) }
        await waitWhile { between() < 2 }
        #expect(between() == 2)
        bench.clock.advance(by: .milliseconds(1_550))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(bench.opened.isEmpty)
        bench.takes.value = .zero
        controller.mentioned(unnamed("Nessa abre o Safari"))
        await waitWhile { bench.opened.isEmpty }
        bench.clock.advance(by: .milliseconds(500))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(bench.opened.count == 1, "nobody opens the app long after")
        #expect(bench.reads.value.count == 2)
        await bench.turnOff()
    }

    /// A reading that is over is counted a few turns of the main actor later, which a busy process makes long.
    private func readingCounts() async { try? await Task.sleep(for: .milliseconds(200)) }

    @Test("three read too late, by a model still loading: with the name the next one is read, without it the count rests", arguments: [
        ("Versailles, abre o Safari.", 4), ("Nessa abre o Safari.", 3),
    ])
    func readTooLate(second: String, reads: Int) async {
        bench.answers.value = second
        bench.takes.value = .seconds(3)
        await bench.turnOn()
        for count in 1...3 {
            controller.mentioned(unnamed("Nessa abre o Safari"))
            await waitWhile { bench.reads.value.count < count || bench.clock.pending(atLeast: .milliseconds(2_900)) == 0 }
            bench.clock.advance(by: .milliseconds(1_600))
            try? await Task.sleep(for: .milliseconds(50))
            bench.clock.advance(by: .milliseconds(1_500))
            await readingCounts()
        }
        #expect(bench.opened.isEmpty)
        bench.takes.value = .zero
        bench.answers.value = "Versailles, abre o Safari."
        controller.mentioned(unnamed("Nessa abre o Safari"))
        await waitWhile { reads == 4 && bench.opened.isEmpty }
        await readingCounts()
        #expect(bench.reads.value.count == reads && bench.opened.count == reads - 3)
        await bench.turnOff()
    }

    @Test func aVideoThatSaysTheNameIsReadThreeTimes() async {
        bench.answers.value = "Versailles, abre o Safari."
        bench.saidBy.value = .loudspeaker
        controller.measure = { _ in nil }
        await bench.turnOn()
        for count in 1...5 {
            controller.mentioned(unnamed("Nessa abre o Safari", sound: true))
            await waitWhile { count <= 3 && bench.measured.value.count < count }
            await readingCounts()
        }
        #expect(bench.reads.value.count == 3 && bench.opened.isEmpty)
        await bench.turnOff()
    }

    @Test func aTelevisionDoesNotKeepTheModel() async {
        bench.answers.value = "Nessa abre o Safari."
        await bench.turnOn()
        for count in 1...3 {
            controller.mentioned(unnamed("Nessa abre o Safari"))
            await waitWhile { bench.reads.value.count < count }
            await readingCounts()
        }
        bench.answers.value = "Versailles, abre o Safari."
        controller.mentioned(unnamed("Nessa abre o Safari"))
        await readingCounts()
        #expect(bench.reads.value.count == 3 && bench.opened.isEmpty)
        bench.clock.advance(by: .seconds(61))
        controller.mentioned(unnamed("Nessa abre o Safari"))
        await waitWhile { bench.opened.isEmpty }
        await bench.turnOff()
    }

    // MARK: The open window

    @Test("in the open window", arguments: [
        ("a data anterior", "Aba anterior.", "Aba anterior." as String?), ("a gente vai jantar", "A gente vai jantar?", nil),
        ("fecha a porta", "Fecha a porta.", nil), ("a data anterior", "Versailles é lindo.", nil),
    ])
    func theWindow(first: String, second: String, asked: String?) async {
        bench.answers.value = second
        await bench.turnOn()
        await controller.called(sentence(first, name: nil, request: first))
        #expect(bench.opened.map(\.request) == (asked.map { [$0] } ?? []))
        #expect(bench.opened.allSatisfy { $0.origin == .openMicrophone && $0.isJudgedRequest })
        #expect(bench.reads.value.count == 1)
        await bench.turnOff()
    }

    @Test("what this Mac said by the first words is nobody's, whatever the second one reads", arguments: [nil, "Versailles"])
    func theLoudspeaker(name: String?) async {
        bench.answers.value = "Versailles, abre o Notas."
        var measured: [String?] = []
        controller.measure = { measured.append($0.request); return .loudspeaker }
        await bench.turnOn()
        await controller.called(sentence("abriu um app", name: name, request: "abriu um app", sound: true))
        controller.mentioned(sentence("Versailles recebeu", request: "recebeu", sound: true))
        await waitWhile { measured.count < 2 }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(measured == ["abriu um app", "recebeu"])
        #expect(bench.opened.isEmpty)
        await bench.turnOff()
    }

    @Test("the first one misheard a video, so its words are not the video's; the second one read it right", arguments: [
        nil, "Versailles",
    ], [false, true])
    func theVideoReadRight(name: String?, isMention: Bool) async {
        bench.answers.value = "Versailles, abre o Notas."
        bench.saidBy.value = .loudspeaker
        controller.measure = { _ in .room }
        await bench.turnOn()
        var call = sentence("Versailles abriu um app", name: name, request: "abriu um app", sound: true)
        call.isMention = isMention
        if isMention { controller.mentioned(call) } else { await controller.called(call) }
        for _ in 0..<100 where bench.measured.value.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(bench.measured.value == ["Versailles, abre o Notas."] && bench.opened.isEmpty)
        #expect(!controller.requestRunning)
        await bench.turnOff()
    }

    @Test("the new words go with who said them", arguments: [nil, "Versailles"], [MeasuredVoice.room, .partly])
    func whoSaidTheNewWords(name: String?, second: MeasuredVoice) async {
        bench.answers.value = "Abre o Notas."
        bench.saidBy.value = second
        controller.measure = { _ in second == .room ? .partly : .room }
        await bench.turnOn()
        await controller.called(sentence((name.map { $0 + ", " } ?? "") + "abre um app", name: name, request: "abre um app", sound: true))
        if name == nil, second == .partly {
            // In the window, words of a video ask nothing: the first ones stand, with who said them.
            #expect(bench.opened.map(\.request) == ["abre um app"] && bench.opened.map(\.measured) == [.room])
        } else {
            #expect(bench.opened.map(\.request) == ["Abre o Notas."] && bench.opened.map(\.measured) == [second])
            #expect(bench.opened.map(\.isJudgedRequest) == [name == nil])
        }
        await bench.turnOff()
    }

    @Test func newWordsNobodyCouldMeasureDoNotStand() async {
        bench.answers.value = "Versailles, abre o Notas."
        controller.measure = { _ in .room }
        await bench.turnOn()
        await controller.called(sentence("Versailles, abre um app", request: "abre um app", sound: true))
        #expect(bench.measured.value.count == 1)
        #expect(bench.opened.map(\.request) == ["abre um app"] && bench.opened.map(\.measured) == [.room])
        await bench.turnOff()
    }

    @Test("the name alone opens the pill whoever says it; a request this Mac said does not", arguments: [
        ("Versailles.", true), ("Versailles, apaga tudo.", false),
    ])
    func theNameAloneOverAVideo(second: String, opens: Bool) async {
        bench.answers.value = second
        bench.saidBy.value = .loudspeaker
        controller.measure = { _ in .partly }
        await bench.turnOn()
        await controller.called(sentence("Versailles", request: nil, sound: true))
        #expect(bench.opened.map(\.request) == (opens ? [nil] : []))
        await bench.turnOff()
    }

    @Test("over sound it is read while who spoke is measured", arguments: [nil, "Versailles"], [300, 600])
    func readWhileMeasured(name: String?, measuring: Int) async {
        let clock = bench.clock
        bench.answers.value = "Abre o Notas."
        bench.saidBy.value = .room
        bench.takes.value = .milliseconds(450)
        controller.measure = { _ in try? await clock.sleep(for: .milliseconds(measuring)); return .room }
        await bench.turnOn()
        let written = (name.map { $0 + ", " } ?? "") + "abre um app"
        let call = Task { await controller.called(sentence(written, name: name, request: "abre um app", sound: true)) }
        // Both wait at the same time.
        await waitWhile { clock.pending(atLeast: .milliseconds(250)) < 2 }
        clock.advance(by: .milliseconds(max(measuring, 450)))
        await call.value
        #expect(bench.opened.map(\.request) == ["Abre o Notas."])
        await bench.turnOff()
    }

    @Test func overSoundItIsWaitedForASecondAtMost() async {
        bench.holds.value = true
        controller.measure = { _ in .room }
        await bench.turnOn()
        let call = Task { await controller.called(sentence("Versailles, abre um app", request: "abre um app", sound: true)) }
        await waitWhile { bench.clock.pending(atLeast: .milliseconds(900)) == 0 }
        bench.clock.advance(by: .milliseconds(950))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(bench.opened.isEmpty)
        bench.clock.advance(by: .milliseconds(60))
        await call.value
        #expect(bench.opened.map(\.request) == ["abre um app"] && bench.opened.map(\.measured) == [.room])
        await bench.turnOff()
    }

    @Test("over sound, when nobody can tell who spoke, the new words go by the same rules", arguments: [
        ("Abre o Notas.", true), ("Pausa a música.", true), ("Fecha a janela.", false), ("Manda oi pra Ana.", false),
    ])
    func nobodyCanTell(second: String, opens: Bool) async {
        bench.answers.value = second
        await bench.turnOn()
        await controller.called(sentence("a nota", name: nil, request: "a nota", sound: true))
        #expect(bench.reads.value.count == 1 && bench.opened.map(\.request) == (opens ? [second] : []))
        #expect(bench.opened.allSatisfy { !$0.isJudgedRequest && $0.measured == nil })
        await bench.turnOff()
    }

    // MARK: Time

    @Test("no answer in time, and the late one is thrown away", arguments: ["Versailles, abre o Safari.", nil])
    func late(second: String?) async {
        bench.holds.value = true
        bench.answers.value = second
        await bench.turnOn()
        let call = Task { await controller.called(sentence("Versailles, abre um app", request: "abre um app")) }
        await waitWhile { bench.reads.value.isEmpty || bench.clock.pending(atLeast: .milliseconds(650)) == 0 }
        bench.clock.advance(by: .milliseconds(650))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(bench.opened.isEmpty)
        bench.clock.advance(by: .milliseconds(60))
        await call.value
        #expect(bench.opened.map(\.request) == ["abre um app"])
        bench.gate.continuation.finish()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(bench.opened.count == 1)
        await bench.turnOff()
    }

    @Test("a shortcut pressed meanwhile wins", arguments: [true, false])
    func theShortcut(mention: Bool) async {
        bench.holds.value = true
        bench.answers.value = "Versailles, abre o Safari."
        await bench.turnOn()
        let call = Task {
            if mention { controller.mentioned(sentence("Versailles abriu", request: "abriu")) }
            else { await controller.called(sentence("Versailles, abre um app", request: "abre um app")) }
        }
        await waitWhile { bench.reads.value.isEmpty }
        controller.requestStarted(opensMicrophone: false)
        bench.gate.continuation.finish()
        await call.value
        try? await Task.sleep(for: .milliseconds(20))
        #expect(bench.opened.isEmpty)
        #expect(controller.requestRunning, "the shortcut's request goes on")
        await bench.turnOff()
    }

    @Test func aSentenceTooLongToKeepIsAsToday() async {
        bench.answers.value = "Versailles, abre o Safari."
        await bench.turnOn()
        var long = sentence("Versailles, abre um app", request: "abre um app")
        long.sound = nil
        await controller.called(long)
        #expect(bench.opened.map(\.request) == ["abre um app"] && bench.reads.value.isEmpty)
        await bench.turnOff()
    }

    // MARK: Getting ready

    @Test func atRestNothingIsLoadedAndAnOpenWindowKeepsIt() async {
        await bench.turnOn()
        #expect(bench.prepared.value == 0 && bench.clock.pending() == 0)
        controller.requestStarted(opensMicrophone: false)
        controller.requestEnded(madeRequest: true)
        await waitWhile { bench.clock.pending(atLeast: .milliseconds(350)) == 0 }
        bench.clock.advance(by: .milliseconds(400))
        await waitWhile { bench.prepared.value < 1 || bench.clock.pending(atLeast: SecondReader.keepingInterval) == 0 }
        bench.clock.advance(by: SecondReader.keepingInterval)
        await waitWhile { bench.prepared.value < 2 }
        controller.endWindow()
        await controller.settleForTesting()
        await waitWhile { bench.clock.pending(atLeast: .seconds(1)) > 0 }
        #expect(bench.prepared.value == 2)
        await bench.turnOff()
    }
}
