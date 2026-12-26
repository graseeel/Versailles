import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

/// The one piece that runs a sentence before its end, whoever hears it: the panel of the Mac or the session's voice on Windows.
@Suite("Speech that runs before its end", .timeLimit(.minutes(2)))
@MainActor
struct InvocationLiveSpeechTests {
    /// What reaches the session, in order.
    private actor Session: InvocationTurnCoordinating {
        private(set) var turns: [String] = []
        private(set) var stops: [String] = []
        nonisolated let held = AsyncStream<Void>.makeStream()
        private var holdsNext: Bool
        private var running: CheckedContinuation<Void, Never>?

        init(holdingTheFirst: Bool) { holdsNext = holdingTheFirst }

        func runTurn(transcript: Transcript) async {
            turns.append(transcript.text)
            guard holdsNext else { return }
            holdsNext = false
            await withCheckedContinuation {
                running = $0
                held.continuation.yield()
            }
        }

        func interrupt() async { stop("closed") }
        func interruptKeepingMicrophone(source: InterruptSource) async { stop("open:\(source.rawValue)") }

        private func stop(_ how: String) {
            stops.append(how)
            letGo()
        }

        func letGo() {
            running?.resume()
            running = nil
        }

        func reached(_ count: Int) async { await waitWhile(every: .milliseconds(1)) { turns.count < count } }
    }

    /// Time that only the test moves.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private let origin = ContinuousClock.now
        private var elapsed = Duration.zero
        private var sleeping: [UUID: (wake: Duration, end: AsyncStream<Void>.Continuation)] = [:]

        var time: SpeechTime {
            SpeechTime(now: { [self] in lock.withLock { origin + elapsed } }, sleep: { [self] in try await sleep($0) })
        }

        private func sleep(_ duration: Duration) async throws {
            let id = UUID(), (ended, end) = AsyncStream<Void>.makeStream()
            lock.withLock { sleeping[id] = (elapsed + duration, end) }
            for await _ in ended { return }
            lock.withLock { sleeping[id] = nil }
            throw CancellationError()
        }

        func pass(_ duration: Duration) {
            let due = lock.withLock {
                elapsed += duration
                let due = sleeping.filter { $0.value.wake <= elapsed }
                due.keys.forEach { sleeping[$0] = nil }
                return due.values.map(\.end)
            }
            due.forEach { $0.yield() }
        }
    }

    private final class Host: InvocationLiveSpeechHost {
        var actsOnPartials = true
        var isConversing = false
        var finalCharacters = 0
        private(set) var corrections: [String] = []
        private(set) var isDone = false
        func isRequestOverSound(_ transcript: Transcript) -> Bool { false }
        func show(_ detail: String) {}
        func makeWay(early: Bool) async {}
        func turnEnded() {}
        func clauseIgnored() {}
        func clauseEnded(_ request: LiveSpeechRequest) {}
        func stopSaid() {}
        func nothingLeftToRun() { isDone = true }
        func corrected(_ detail: String) { corrections.append(detail) }
        func queueEnded() async {}
    }

    @MainActor
    private struct Bench {
        let session: Session
        let host = Host()
        let clock = Clock()
        let live: InvocationLiveSpeech

        init(holdingTheFirst: Bool = false) {
            session = Session(holdingTheFirst: holdingTheFirst)
            live = InvocationLiveSpeech(coordinator: session, speechTime: clock.time, frontmostLimit: .zero, frontmostApplication: { "com.example.Notes" })
            live.host = host
            let catalog = InstalledAppsCatalog(initialApps: [InstalledApp(displayName: "Notas", bundleID: "com.example.Notes", path: "/Notas")])
            live.configure((FastPathEngine(appResolver: catalog), { ["Notas"] }, nil))
        }

        /// `pause`: the recognizer heard the person stop for a moment.
        func say(_ text: String, final: Bool = false, pause: Bool = true, over sound: ConversationSound? = nil) {
            var words = Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: Date(), updatedAt: Date(),
                                   providerID: "teste", endsSegment: !final && pause)
            words.conversation = sound
            live.hear(words)
        }

        /// Everything that was to run ran.
        func settle() async { await live.queueTask?.value }
    }

    @Test func aDiscardedTurnCannotActForTheNextUtterance() async throws {
        let bench = Bench(holdingTheFirst: true)
        bench.say("abre as notas, rola")
        _ = await bench.session.held.stream.first { @Sendable _ in true }
        let first = try #require(bench.live.queueTask)
        bench.live.reset()
        bench.live.startOver()
        bench.live.configure(try #require(bench.live.grammar))
        await bench.session.letGo()
        await first.value
        #expect(!bench.live.hadEarlyAction)
        #expect(!bench.live.isTurnRunning)
    }

    @Test func aDiscardedTurnCanStillBeStoppedUntilItEnds() async throws {
        let bench = Bench(holdingTheFirst: true)
        bench.say("abre as notas, rola")
        _ = await bench.session.held.stream.first { @Sendable _ in true }
        let first = try #require(bench.live.queueTask)
        bench.live.reset()
        #expect(bench.live.isTurnRunning)
        await bench.session.letGo()
        await first.value
        #expect(!bench.live.isTurnRunning)
    }

    @Test func twoOrdersRunBeforeTheFinalWhichBringsOnlyTheRest() async {
        let bench = Bench()
        bench.say("Abre as notas cria uma nova nota e preencha")
        await bench.session.reached(2)
        #expect(await bench.session.turns == ["Abre as notas", "cria uma nova nota"])
        bench.say("Abre as notas, cria uma nova nota e preencha uma lista de compras com pão.", final: true)
        await bench.settle()
        #expect(await bench.session.turns.last == "e preencha uma lista de compras com pão.")
        #expect(await bench.session.turns.count == 3)
    }

    @Test func aStopDropsWhatDidNotStart() async {
        let bench = Bench(holdingTheFirst: true)
        bench.say("take me to X, rola pra baixo, rola")
        await bench.session.reached(1)
        bench.say("take me to X, rola pra baixo, para, rola pra cima, rola")
        await bench.session.reached(2)
        await bench.settle()
        #expect(await bench.session.turns == ["take me to X", "rola pra cima"])
        #expect(await bench.session.stops == ["open:voice"])
    }

    @Test func aFinalThatChangesWhatRanDropsWhatWaits() async {
        let bench = Bench(holdingTheFirst: true)
        bench.say("take me to X, rola pra baixo, take me to Y, rola")
        await bench.session.reached(1)
        bench.say("Take me to the news site, rola pra baixo, take me to Y.", final: true)
        await bench.session.letGo()
        await bench.settle()
        #expect(await bench.session.turns == ["take me to X"])
        #expect(bench.host.corrections.count == 1)
    }

    @Test func whatClosesOrDeletesWaitsForTheWholeSentence() async {
        let bench = Bench()
        bench.say("fecha a janela, abre as notas, rola")
        await bench.settle()
        #expect(await bench.session.turns.isEmpty)
        bench.say("Fecha a janela, abre as notas, rola para baixo.", final: true)
        await bench.settle()
        #expect(await bench.session.turns == ["Fecha a janela, abre as notas, rola para baixo."])
    }

    @Test("with no key held, only this computer's own commands run early, and none over sound")
    func aConversationIsMoreCareful() async {
        for (words, sound, ran) in [("take me to X, rola", ConversationSound.silence, 0), ("abre as notas, rola", .silence, 1), ("abre as notas, rola", .playing, 0)] {
            let bench = Bench()
            bench.host.isConversing = true
            bench.say(words, over: sound)
            await bench.settle()
            #expect(await bench.session.turns.count == ran, "\(words) \(sound)")
        }
    }

    @Test func theWordsMustStopChangingFirst() async {
        let bench = Bench()
        bench.say("abre as notas, rola", pause: false)
        #expect(bench.live.queueTask == nil)
        await waitWhile(every: .milliseconds(1)) {
            bench.clock.pass(.milliseconds(100))
            return bench.live.queueTask == nil && !bench.live.hadEarlyAction
        }
        await bench.settle()
        #expect(await bench.session.turns == ["abre as notas"])
    }
}
