import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesMac

/// The chosen recognizer with Apple's behind it, from the microphone to the turn that runs.
@Suite("AppShell second hearing of the shortcut", .timeLimit(.minutes(5)))
@MainActor
struct HeldSecondHearingTests {
    nonisolated private static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

    private final class Microphone: AudioInput, @unchecked Sendable {
        private let open = Locked<AsyncThrowingStream<AudioChunk, Error>.Continuation?>(nil)
        private let at = Locked<UInt64>(1_000_000_000)
        let starts = Locked(0)
        let level = AsyncStream<Float> { _ in }

        func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
            let (stream, continuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
            open.value = continuation
            starts.update { $0 += 1 }
            return stream
        }
        /// 10 ms chunks.
        func hear(loud: Bool, _ count: Int) {
            for _ in 0..<count {
                let sample = (loud ? Int16(12_000) : 0).littleEndian
                let data = withUnsafeBytes(of: sample) { Data($0) }
                let now = at.update { now in defer { now += 10_000_000 }; return now }
                open.value?.yield(AudioChunk(format: format, data: Data((0..<160).flatMap { _ in data }), hostTimeNanos: now))
            }
        }
        func fail() { open.value?.finish(throwing: VersaillesError.providerUnavailable("the device is gone")) }
        func stop() async { open.update { $0?.finish(); $0 = nil } }
    }

    /// Writes what the test tells it to.
    private final class Ear: SpeechToTextProvider, @unchecked Sendable {
        final class Session: SpeechToTextSession, @unchecked Sendable {
            let transcripts: AsyncThrowingStream<Transcript, Error>
            private let out: AsyncThrowingStream<Transcript, Error>.Continuation
            private let writes: Locked<String?>
            let chunks = Locked(0), ends = Locked(0), closed = Locked(false)
            let marksPauses = true

            init(writes: Locked<String?>) {
                self.writes = writes
                (transcripts, out) = AsyncThrowingStream.makeStream()
            }
            func append(_ chunk: AudioChunk) async throws { chunks.update { $0 += 1 } }
            func finishInput() async throws {
                if let text = writes.value { say(text, final: true) }
                ends.update { $0 += 1 }
            }
            func cancel() async { closed.value = true; out.finish() }
            func say(_ text: String, final: Bool, pause: Bool = false) {
                let now = Date()
                out.yield(Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now,
                                     providerID: "test", endsSegment: pause))
            }
        }
        let id = ProviderID(rawValue: "test"), kind = ProviderKind.speechToText, displayName = "Test", capabilities: Set<Capability> = [.speechToText]
        /// The final of each utterance; nil for one that does not come by itself.
        let writes = Locked<String?>(nil)
        let sessions = Locked<[Session]>([])
        func supportedLocales() async -> [String] { ["pt-BR"] }
        func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
            let session = Session(writes: writes)
            sessions.update { $0.append(session) }
            return session
        }
        var session: Session? { sessions.value.last }
    }

    private actor Coordinator: InvocationTurnCoordinating {
        private(set) var turns: [String] = []
        private let asking: Bool
        init(asking: Bool) { self.asking = asking }
        var isAsking: Bool { get async { asking } }
        func runTurn(transcript: Transcript) async { turns.append(transcript.text) }
        func interrupt() async {}
    }

    private enum Second { case there, missing, broken, opensLate }

    /// The microphone opened for a call by name: whether something plays, and whether the call is in what it hears.
    private struct Call { var sound = false, isHeardAgain = false }

    @MainActor private final class Bench {
        let microphone = Microphone(), chosen = Ear(), apple = Ear(), clock = SteppedClock()
        let opening = AsyncStream<Void>.makeStream()
        let outcomes = Locked<[BackedSpeechToText.Outcome]>([])
        /// What the pill showed when it gave the screen back for the request to run.
        let shown = Locked<[String]>([])
        let coordinator: Coordinator, model = InvocationPanelModel(), panel: InvocationPanelController

        /// `conversing`: the microphone is open with no key held, and that is whether something plays.
        init(chosen first: String?, apple second: String?, _ there: Second = .there, asking: Bool = false, conversing sound: Bool? = nil,
             called: Call? = nil) async {
            chosen.writes.value = first
            apple.writes.value = second
            coordinator = Coordinator(asking: asking)
            // As in the app, only the recognizer keeps it.
            let hearing = HeldSecondHearing()
            let fast = RoutingServices(registry: ProviderRegistry(), applications: InstalledAppsCatalog(initialApps: [])).fastPath
            let names = WakePhraseDetector(settings: WakeSettings(phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
            let call = called?.isHeardAgain == true ? UnwrittenCall(names: names, isInTheSound: { true }) : nil
            let listener = hearing.behind(chosen, second: { [apple, stream = opening.stream] locale, format in
                switch there {
                case .there: break
                case .missing: return nil
                case .broken: throw VersaillesError.providerUnavailable("no")
                case .opensLate: for await _ in stream { break }
                }
                return try await apple.makeSession(locale: locale, format: format)
            }, fastPath: fast, line: { nil }, call: call, clock: clock, decided: { [outcomes] outcome in outcomes.update { $0.append(outcome) } })
            let pipeline = VoicePipeline(dependencies: .init(audioInput: microphone, speechToText: listener))
            let voice = CalledVoice(await InvocationVoiceAdapter(pipeline: pipeline), origin: called == nil ? .shortcut : .wakePhrase,
                                    soundPlaying: called.map { let plays = $0.sound; return { @Sendable in plays } }, call: call)
            hearing.follow(voice)
            panel = InvocationPanelController(
                model: model, voice: voice, coordinator: coordinator,
                idleTimeout: UnexercisedClocks.idleTimeout, audioLimit: .seconds(7_000), watchdogSleep: UnexercisedClocks.watchdogSleep,
                present: {}, dismiss: {}, announce: { _ in }, releaseFocus: { [shown, model] in shown.update { [heard = model.heard] in $0.append(heard) } }, frontmostApplication: { "com.apple.Safari" })
            if called == nil { panel.configureLiveSpeech(fastPath: fast) }
            if let sound {
                panel.configureConversation(window: .seconds(7_000), soundPlaying: { sound }, isRequest: { _, _ in true })
            }
            hearing.panel = panel
        }

        func turns(_ count: Int) async -> [String] {
            await waitWhile { await coordinator.turns.count < count }
            return await coordinator.turns
        }
        func open(hold: Bool = true) async {
            panel.open(hold: hold)
            await waitWhile { !panel.microphoneListeningForTesting || chosen.session == nil }
        }
        /// Speaks with the keys down and lets them go.
        func speak() async {
            microphone.hear(loud: true, 20)
            await waitWhile { chosen.session?.chunks.value != 20 }
            panel.endHold(.talk)
        }
        /// Until the patience with the other one sleeps, told by being the short sleep: the limit of `finishInput` lasts longer
        /// and may come first. Moved before that, the clock would leave the patience counting from later, and it would never run out.
        func waitForTheWait(utterance: Int = 1) async {
            await waitWhile {
                clock.pending() == clock.pending(atLeast: BackedSpeechToText.limit + .milliseconds(1))
                    || apple.session?.ends.value != utterance
            }
        }
        func close() async { await panel.shutdown() }
    }

    // MARK: Whose words stand

    /// The other one never answers here and the clock never moves: any wait would last for ever.
    @Test func aClearRequestWaitsForNobody() async {
        let bench = await Bench(chosen: "Nova aba.", apple: nil)
        await bench.open()
        await bench.speak()
        #expect(await bench.turns(1) == ["Nova aba."])
        #expect(bench.outcomes.value.map(\.stood) == [.first] && bench.outcomes.value.first?.waited == .zero)
        await bench.close()
    }

    @Test func theOtherOneHeardAnOrder() async {
        let bench = await Bench(chosen: "Now będzie.", apple: "Nova janela.")
        await bench.open()
        await bench.speak()
        #expect(await bench.turns(1) == ["Nova janela."])
        #expect(bench.shown.value == ["Nova janela."], "the pill shows the words that stood")
        #expect(bench.outcomes.value.map(\.stood) == [.second])
        await bench.close()
    }

    @Test func neitherIsAnOrder() async {
        let bench = await Bench(chosen: "Me explica esse gráfico.", apple: "Me explique esse gráfico.")
        await bench.open()
        await bench.speak()
        #expect(await bench.turns(1) == ["Me explica esse gráfico."])
        #expect(bench.outcomes.value.first?.second == "Me explique esse gráfico.")
        await bench.close()
    }

    @Test func theOtherOneIsLate() async {
        let bench = await Bench(chosen: "Me explica esse gráfico.", apple: nil)
        await bench.open()
        await bench.speak()
        await bench.waitForTheWait()
        bench.clock.advance(by: BackedSpeechToText.limit - .milliseconds(1))
        #expect(await bench.coordinator.turns.isEmpty)
        bench.clock.advance(by: .milliseconds(1))
        #expect(await bench.turns(1) == ["Me explica esse gráfico."])
        bench.apple.session?.say("Nova janela.", final: true)
        for _ in 0..<50 { await Task.yield() }
        #expect(await bench.coordinator.turns.count == 1, "what comes later is thrown away")
        await bench.close()
    }

    @Test("without the model, or with one that does not open, nothing is waited for", arguments: [false, true])
    func noOtherOne(isBroken: Bool) async {
        let bench = await Bench(chosen: "Me explica esse gráfico.", apple: "Nova janela.", isBroken ? .broken : .missing)
        await bench.open()
        await bench.speak()
        #expect(await bench.turns(1) == ["Me explica esse gráfico."])
        #expect(bench.apple.sessions.value.isEmpty)
        #expect(bench.outcomes.value.first?.secondSound == .zero)
        await bench.close()
    }

    @Test func aQuestionOnTheScreen() async {
        let bench = await Bench(chosen: "Now będzie.", apple: "Nova janela.", asking: true)
        await bench.open()
        await bench.speak()
        await waitWhile { bench.outcomes.value.isEmpty }
        #expect(bench.outcomes.value.map(\.stood) == [.first])
        #expect(await !bench.coordinator.turns.contains("Nova janela."))
        await bench.close()
    }

    @Test func anOrderThatClosesWhenAnotherThingWasAsked() async {
        let bench = await Bench(chosen: "Resume essa página.", apple: "Fecha a janela.")
        await bench.open()
        await bench.speak()
        #expect(await bench.turns(1) == ["Resume essa página."])
        #expect(bench.outcomes.value.first?.second == "Fecha a janela.")
        await bench.close()
    }

    @Test func whatAPartialDidIsNotDoneAgainNorUndone() async {
        let bench = await Bench(chosen: "Now będzie.", apple: "Nova janela.")
        await bench.open()
        bench.chosen.session?.say("Rola para baixo.", final: false, pause: true)
        // The pipeline hands the partial over with the next sound, and one chunk may go by before the partial gets there:
        // the sound goes on, as that of a real microphone.
        await waitWhile {
            guard await bench.coordinator.turns.isEmpty else { return false }
            bench.microphone.hear(loud: true, 1)
            return true
        }
        #expect(await bench.turns(1) == ["Rola para baixo"])
        bench.panel.endHold(.talk)
        await waitWhile { bench.outcomes.value.isEmpty }
        #expect(bench.outcomes.value.map(\.stood) == [.first])
        #expect(await !bench.coordinator.turns.contains("Nova janela."))
        await bench.close()
    }

    // MARK: One microphone, and both close

    @Test func oneMicrophoneForBoth() async {
        let bench = await Bench(chosen: "Now będzie.", apple: "Nova janela.", .opensLate)
        await bench.open()
        bench.microphone.hear(loud: true, 20)
        await waitWhile { bench.chosen.session?.chunks.value != 20 }
        #expect(bench.apple.session == nil, "the first one waits for no opening")
        bench.opening.continuation.yield()
        await waitWhile { bench.apple.session?.chunks.value != 20 }
        bench.panel.endHold(.talk)
        #expect(await bench.turns(1) == ["Nova janela."])
        #expect(bench.microphone.starts.value == 1)
        #expect(bench.outcomes.value.first?.secondSound == .milliseconds(200))
        await waitWhile { bench.apple.session?.closed.value != true }
        await bench.close()
    }

    private enum End: CaseIterable { case tap, escape, device, nothingSaid, pressedAgain }

    @Test("however it ends, the other one closes too", arguments: End.allCases)
    private func bothClose(end: End) async {
        let bench = await Bench(chosen: end == .nothingSaid ? nil : "Now będzie.", apple: nil)
        await bench.open()
        await waitWhile { bench.apple.session == nil }
        switch end {
        case .tap: bench.panel.endHold(.tap)
        case .escape: bench.panel.cancel()
        case .device: bench.microphone.fail()
        case .nothingSaid: bench.panel.endHold(.talk)
        case .pressedAgain:
            await bench.speak()
            await bench.waitForTheWait()
            #expect(bench.panel.isWaitingForWords, "a press now opens nothing and cancels nothing")
            bench.panel.pressedWhileWaiting()
            bench.panel.cancel()
        }
        await waitWhile { bench.apple.session?.closed.value != true || bench.chosen.session?.closed.value != true }
        #expect(await bench.coordinator.turns.isEmpty)
        await bench.close()
    }

    @Test func closedWhileTheOtherOneWasOpening() async {
        let bench = await Bench(chosen: "Now będzie.", apple: nil, .opensLate)
        await bench.open()
        bench.panel.cancel()
        await waitWhile { bench.chosen.session?.closed.value != true }
        bench.opening.continuation.yield()
        await waitWhile { bench.apple.session?.closed.value != true }
        await bench.close()
    }

    // MARK: The microphone open with no key held

    /// Speech and the silence that ends it.
    private func say(_ bench: Bench, utterance: Int) async {
        bench.microphone.hear(loud: true, 60)
        bench.microphone.hear(loud: false, 300)
        await waitWhile { (bench.chosen.session?.ends.value ?? 0) < utterance }
    }

    @Test func eachSentenceHasItsOwnSecondHearing() async throws {
        let bench = await Bench(chosen: "Now będzie.", apple: "Nova janela.", conversing: false)
        await bench.open(hold: false)
        await say(bench, utterance: 1)
        #expect(await bench.turns(1) == ["Nova janela."])
        // The request ended, and left nothing of its own to the next sentence.
        await waitWhile { !bench.model.heard.isEmpty }
        await say(bench, utterance: 2)
        #expect(await bench.turns(2).last == "Nova janela.")
        try #require(bench.outcomes.value.map(\.stood) == [.second, .second])
        await waitWhile { !bench.model.heard.isEmpty }
        // The silence that is left of the sentences before is not time these words stood still.
        await waitWhile { bench.chosen.session?.chunks.value != 2 * (60 + 300) }
        // As the recognizer does while the person talks: a partial first, that asks nothing.
        bench.chosen.session?.say("Now bę", final: false)
        await waitWhile {
            guard bench.model.heard.isEmpty else { return false }
            bench.microphone.hear(loud: true, 1)
            return true
        }
        await say(bench, utterance: 3)
        #expect(await bench.turns(3).last == "Nova janela.")
        try #require(bench.outcomes.value.map(\.stood) == [.second, .second, .second])
        await waitWhile { !bench.model.heard.isEmpty }
        bench.chosen.writes.value = "Me explica esse gráfico."
        bench.apple.writes.value = nil
        await say(bench, utterance: 4)
        await bench.waitForTheWait(utterance: 4)
        #expect(await bench.coordinator.turns.count == 3, "the other one is waited for")
        bench.clock.advance(by: BackedSpeechToText.limit)
        #expect(await bench.turns(4).last == "Me explica esse gráfico.", "the words of the sentence before are not of this one")
        #expect(bench.outcomes.value.last?.stood == .first && bench.outcomes.value.last?.second == nil)
        #expect(bench.microphone.starts.value == 1)
        await bench.close()
    }

    @Test func whatAPartialDidInAConversationStands() async {
        let bench = await Bench(chosen: "Now będzie.", apple: "Nova janela.", conversing: false)
        await bench.open(hold: false)
        bench.chosen.session?.say("Rola para baixo.", final: false, pause: true)
        await waitWhile {
            guard bench.model.heard.isEmpty, await bench.coordinator.turns.isEmpty else { return false }
            bench.microphone.hear(loud: true, 1)
            return true
        }
        #expect(await bench.turns(1) == ["Rola para baixo"])
        // Over sound the pause ends the sentence, and with no silence after it nothing ends a second one.
        await waitWhile {
            guard bench.outcomes.value.isEmpty else { return false }
            bench.microphone.hear(loud: true, 1)
            return true
        }
        #expect(bench.outcomes.value.map(\.stood) == [.first])
        #expect(await !bench.coordinator.turns.contains("Nova janela."))
        #expect(await bench.coordinator.turns.count { $0.hasPrefix("Rola para baixo") } == 1)
        await bench.close()
    }

    /// Who spoke is told by comparing with what the chosen recognizer makes of what plays.
    @Test func overSoundTheChosenOneIsAlone() async {
        let bench = await Bench(chosen: "Now będzie.", apple: "Nova janela.", conversing: true)
        await bench.open(hold: false)
        await say(bench, utterance: 1)
        await waitWhile { bench.outcomes.value.isEmpty }
        #expect(bench.outcomes.value.map(\.stood) == [.first] && bench.outcomes.value.first?.second == nil)
        await bench.close()
    }

    // MARK: After a call that was only the name

    @Test("the other one helps whoever calls by name, as with the shortcut", arguments: [
        (HeldSecondHearing.Opening.shortcut, true), (.call, true), (.practice, false),
    ])
    func whenItHelps(opening: HeldSecondHearing.Opening, helps: Bool) {
        #expect(HeldSecondHearing.helps(.parakeetLocal, in: opening) == helps)
        #expect(!HeldSecondHearing.helps(.appleSpeech, in: opening))
    }

    @Test("the request said after the name", arguments: [
        ("Now będzie.", "Nova janela.", "Nova janela."), ("Resume essa página.", "Fecha a janela.", "Resume essa página."),
        ("Me passa o sal.", "Fecha a janela.", "Me passa o sal."),
    ])
    func theRequestAfterTheName(chosen: String, apple: String, stands: String) async {
        let bench = await Bench(chosen: chosen, apple: apple, called: Call())
        await bench.open(hold: false)
        await say(bench, utterance: 1)
        #expect(await bench.turns(1) == [stands])
        #expect(bench.microphone.starts.value == 1)
        await waitWhile { bench.apple.session?.closed.value != true }
        await bench.close()
    }

    /// Nobody held a key: what a video says must not pass for somebody's.
    @Test func overSoundTheRequestAfterTheNameHasOneHearing() async {
        let bench = await Bench(chosen: "Now będzie.", apple: "Nova janela.", called: Call(sound: true))
        await bench.open(hold: false)
        await say(bench, utterance: 1)
        #expect(await bench.turns(1) == ["Now będzie."])
        #expect(bench.outcomes.value.map(\.stood) == [.first] && bench.outcomes.value.first?.second == nil)
        await bench.close()
    }

    @Test("the call is in the sound: the name is no word of either", arguments: [
        ("Versailles, now będzie.", "Versalhes, nova janela.", "nova janela."), ("Versailles.", "Versailles, nova janela.", "nova janela."),
        ("Versailles, fecha genial.", "Versalhes, fecha a janela.", "fecha a janela."),
        // Without the name nobody would read the request.
        ("Versailles, fecha genial.", "Fecha a janela.", "fecha genial."),
        // A clear request waits for nobody, with the name too.
        ("Versailles, nova aba.", "Versailles, nova janela.", "nova aba."),
    ])
    func theNameIsHeardAgain(chosen: String, apple: String, stands: String) async {
        let bench = await Bench(chosen: chosen, apple: apple, called: Call(isHeardAgain: true))
        await bench.open(hold: false)
        await say(bench, utterance: 1)
        #expect(await bench.turns(1) == [stands])
        await bench.close()
    }

    @Test("what closes is never the other one's alone", arguments: ["Versailles.", "Versailles c'est bien."])
    func onlyTheNameWasHeard(chosen: String) async {
        let bench = await Bench(chosen: chosen, apple: "Versailles, fecha a janela.", called: Call(isHeardAgain: true))
        await bench.open(hold: false)
        await say(bench, utterance: 1)
        await waitWhile { bench.outcomes.value.isEmpty }
        #expect(bench.outcomes.value.map(\.stood) == [.first])
        await bench.close()
        #expect(await bench.coordinator.turns.isEmpty)
    }
}
