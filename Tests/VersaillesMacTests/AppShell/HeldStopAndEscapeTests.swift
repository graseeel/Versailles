import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

/// What stops or rewrites a held request reaches the turn already running, and the clauses waiting behind it never
/// start: a stop said in the middle ("para"), Escape while held, a final that rewrites a clause already run. A clause
/// the session ignored is said, never closed as done.
@Suite("AppShell stop, Escape and corrections while held", .timeLimit(.minutes(5)))
@MainActor
struct HeldStopAndEscapeTests {
    private actor Voice: InvocationVoiceControlling {
        nonisolated let events: AsyncStream<VoiceEvent>
        private let continuation: AsyncStream<VoiceEvent>.Continuation
        nonisolated let errors = AsyncStream<VersaillesError> { _ in }
        nonisolated let level = AsyncStream<Float> { _ in }

        init() { (events, continuation) = AsyncStream.makeStream(of: VoiceEvent.self) }
        func startListening(locale: String, format: AudioFormat) async throws {}
        func stopListening() async {}
        nonisolated func emit(_ event: VoiceEvent) { continuation.yield(event) }
    }

    /// Records every start, end and interruption in one ordered log. The first turn, when `holdFirst`, runs until
    /// the test releases it or an interruption reaches it, as a real turn does.
    private actor Coordinator: InvocationTurnCoordinating {
        private(set) var log: [String] = []
        private var gate: CheckedContinuation<Void, Never>?
        private var holdFirst: Bool
        private let ignored: Set<String>
        private var waiters: [(predicate: @Sendable ([String]) -> Bool, continuation: CheckedContinuation<Void, Never>)] = []

        init(holdFirst: Bool, ignored: Set<String> = []) {
            self.holdFirst = holdFirst
            self.ignored = ignored
        }

        func runTurn(transcript: Transcript) async {
            record("start:\(transcript.text)")
            if holdFirst {
                holdFirst = false
                await withCheckedContinuation { gate = $0 }
            }
            record("end:\(transcript.text)")
        }

        func runClauseTurn(transcript: Transcript) async -> InvocationClauseEnding {
            await runTurn(transcript: transcript)
            return ignored.contains(transcript.text) ? .ignored : .handled
        }

        func interrupt() async { await interrupt(source: .escapeKey) }

        func interrupt(source: InterruptSource) async {
            record("interrupt:\(source.rawValue)")
            gate?.resume()
            gate = nil
        }

        func interruptKeepingMicrophone(source: InterruptSource) async {
            record("interrupt-held:\(source.rawValue)")
            gate?.resume()
            gate = nil
        }

        func release() {
            gate?.resume()
            gate = nil
        }

        var isWaiting: Bool { gate != nil }
        var started: [String] { log.filter { $0.hasPrefix("start:") }.map { String($0.dropFirst(6)) } }
        var interruptions: [String] { log.filter { $0.hasPrefix("interrupt") } }

        /// Returns once the log satisfies `predicate`: an event, never a timer.
        func wait(until predicate: @escaping @Sendable ([String]) -> Bool) async {
            if predicate(log) { return }
            await withCheckedContinuation { waiters.append((predicate, $0)) }
        }

        private func record(_ entry: String) {
            log.append(entry)
            var kept: [(predicate: @Sendable ([String]) -> Bool, continuation: CheckedContinuation<Void, Never>)] = []
            for waiter in waiters {
                if waiter.predicate(log) { waiter.continuation.resume() } else { kept.append(waiter) }
            }
            waiters = kept
        }
    }

    /// What the panel says aloud and when it hides, delivered as events.
    @MainActor
    private final class Screen {
        var announcements: [String] = []
        var dismissals = 0
        private var waiters: [(predicate: () -> Bool, continuation: CheckedContinuation<Void, Never>)] = []

        func announced(_ text: String) {
            announcements.append(text)
            settle()
        }

        func dismissed() {
            dismissals += 1
            settle()
        }

        func wait(until predicate: @escaping () -> Bool) async {
            if predicate() { return }
            await withCheckedContinuation { waiters.append((predicate, $0)) }
        }

        private func settle() {
            var kept: [(predicate: () -> Bool, continuation: CheckedContinuation<Void, Never>)] = []
            for waiter in waiters {
                if waiter.predicate() { waiter.continuation.resume() } else { kept.append(waiter) }
            }
            waiters = kept
        }
    }

    private struct Fixture {
        let controller: InvocationPanelController
        let model: InvocationPanelModel
        let voice: Voice
        let coordinator: Coordinator
        let screen: Screen
    }

    private func fixture(holdFirst: Bool = true, ignored: Set<String> = [], withNotes: Bool = false) -> Fixture {
        let model = InvocationPanelModel()
        let voice = Voice(), coordinator = Coordinator(holdFirst: holdFirst, ignored: ignored), screen = Screen()
        let controller = InvocationPanelController(
            model: model, voice: voice, coordinator: coordinator,
            // Nothing here may end on a timer: the error stays until the test closes the panel.
            idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .seconds(600), voiceLimit: .seconds(600),
            audioLimit: .seconds(600), watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: { screen.dismissed() }, announce: { screen.announced($0) },
            // The app a new note needs never comes to the front, and nobody waits for it.
            frontmostApplication: { "com.apple.Safari" }, frontmostLimit: .zero)
        let notes = InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app")
        let catalog = InstalledAppsCatalog(initialApps: withNotes ? [notes] : [])
        controller.configureLiveSpeech(fastPath: RoutingServices(registry: ProviderRegistry(), applications: catalog).fastPath,
                                       applicationNames: { withNotes ? ["Notas"] : [] })
        return Fixture(controller: controller, model: model, voice: voice, coordinator: coordinator, screen: screen)
    }

    private func transcript(_ text: String, final: Bool, pause: Bool = false) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: "test", endsSegment: pause)
    }

    /// Lets every task the panel may have started run as far as it can, so a wrong start would show.
    private func settle() async {
        for _ in 0..<50 { await Task.yield() }
    }

    // MARK: - A bare pause held

    /// Only the session knows whether "pausa" was for the assistant or for a player, so it gets the word.
    @Test(arguments: ["pausa", "para", "pare"])
    func aBarePauseHeldReachesTheSession(word: String) async {
        let f = fixture(holdFirst: false)
        f.controller.open(hold: true)
        f.voice.emit(.transcript(transcript(word, final: false)))
        f.controller.endHold(.talk)
        f.voice.emit(.transcript(transcript(word, final: true)))
        f.voice.emit(.endpointReached)
        await f.screen.wait { f.screen.dismissals > 0 }
        await settle()
        #expect(await f.coordinator.started == [word])
        await f.controller.shutdown()
    }

    // MARK: - 3b. A stop said in the middle

    @Test func aStopSaidWhileATurnRunsInterruptsItAtOnceAndDropsTheClausesBeforeIt() async {
        let f = fixture()
        f.controller.open(hold: true)
        f.voice.emit(.transcript(transcript("take me to X, rola pra baixo, rola", final: false)))
        await f.coordinator.wait { $0.contains("start:take me to X") }
        f.voice.emit(.transcript(transcript("take me to X, rola pra baixo, para, rola pra cima, rola", final: false)))
        await f.coordinator.wait { $0.contains("end:take me to X") }
        await f.coordinator.wait { $0.contains("start:rola pra cima") }
        await settle()
        let log = await f.coordinator.log
        // The stop reached the running turn before anything else started, from the voice, keeping the microphone
        // the person is still talking into.
        #expect(Array(log.prefix(3)) == ["start:take me to X", "interrupt-held:voice", "end:take me to X"])
        // The scroll said before the stop never ran; the one said after it is a new request.
        #expect(await f.coordinator.started == ["take me to X", "rola pra cima"])
        #expect(!(await f.coordinator.started).contains { $0.hasPrefix("para") }, "the stop is never sent as a turn")
        #expect(f.controller.isHolding)
        await f.controller.shutdown()
    }

    /// "Pode cancelar" is a request only when nothing was asked before it. Behind the turn running it would get to a session
    /// with nothing left to stop, and a model would look for something to cancel.
    @Test(arguments: ["pode cancelar", "você pode cancelar", "chega de rolar", "can you cancel", "enough scrolling"], [false, true])
    func whatGivesUpTheRequestInterruptsIt(words: String, isReleased: Bool) async {
        let f = fixture()
        f.controller.open(hold: true)
        f.voice.emit(.transcript(transcript("take me to X, rola pra baixo, rola", final: false)))
        await f.coordinator.wait { $0.contains("start:take me to X") }
        if isReleased { f.controller.endHold(.talk) }
        f.voice.emit(.transcript(transcript("take me to X, rola pra baixo, \(words)", final: isReleased, pause: !isReleased)))
        if isReleased { f.voice.emit(.endpointReached) }
        await f.coordinator.wait { $0.contains("end:take me to X") }
        if isReleased { await f.screen.wait { f.screen.dismissals > 0 } }
        await settle()
        #expect(await f.coordinator.interruptions == [isReleased ? "interrupt:voice" : "interrupt-held:voice"])
        #expect(await f.coordinator.started == ["take me to X"], "neither the clause waiting nor the stop is a turn")
        await f.controller.shutdown()
    }

    /// A thing that is named is what to cancel: the request before it ends, and this one comes next, whole.
    @Test func cancellingAThingInterruptsNothing() async {
        let f = fixture()
        f.controller.open(hold: true)
        f.voice.emit(.transcript(transcript("take me to X, rola", final: false)))
        await f.coordinator.wait { $0.contains("start:take me to X") }
        f.controller.endHold(.talk)
        f.voice.emit(.transcript(transcript("take me to X e cancela a reunião das três", final: true)))
        f.voice.emit(.endpointReached)
        await settle()
        #expect(await f.coordinator.interruptions.isEmpty)
        await f.coordinator.release()
        await f.coordinator.wait { $0.count >= 4 }
        #expect(await f.coordinator.started == ["take me to X", "e cancela a reunião das três"])
        f.controller.escapePressed()
        await f.controller.shutdown()
    }

    @Test func aStopWithNothingRunningIsHarmlessAndTheRequestGoesOn() async {
        let f = fixture(holdFirst: false)
        f.controller.open(hold: true)
        f.voice.emit(.transcript(transcript("rola pra baixo, rola", final: false)))
        await f.coordinator.wait { $0.contains("end:rola pra baixo") }
        f.voice.emit(.transcript(transcript("rola pra baixo, para, rola pra cima, rola", final: false)))
        await f.coordinator.wait { $0.contains("end:rola pra cima") }
        await settle()
        #expect(await f.coordinator.started == ["rola pra baixo", "rola pra cima"])
        #expect(await f.coordinator.interruptions == ["interrupt-held:voice"])
        await f.controller.shutdown()
    }

    @Test func clausesSaidBeforeTheStopInTheSamePartialNeverStart() async {
        let f = fixture(holdFirst: false)
        f.controller.open(hold: true)
        f.voice.emit(.transcript(transcript("rola pra baixo, para, rola pra cima, rola", final: false)))
        await f.coordinator.wait { $0.contains("end:rola pra cima") }
        await settle()
        #expect(await f.coordinator.started == ["rola pra cima"])
        await f.controller.shutdown()
    }

    // MARK: - 1. Escape while held

    @Test func escapeWhileHeldInterruptsTheTurnRunningAndNothingQueuedStarts() async {
        let f = fixture()
        f.controller.open(hold: true)
        f.voice.emit(.transcript(transcript("take me to X, rola pra baixo, rola pra cima, rola", final: false)))
        await f.coordinator.wait { $0.contains("start:take me to X") }
        f.controller.escapePressed()
        #expect(!f.controller.isActive, "Escape closes the panel")
        await f.coordinator.wait { $0.contains("end:take me to X") }
        await settle()
        #expect(await f.coordinator.interruptions == ["interrupt:escapeKey"])
        #expect(await f.coordinator.started == ["take me to X"], "nothing queued behind the turn starts")
        await f.controller.shutdown()
    }

    @Test func aTapOnTheShortcutWhileHeldInterruptsTheTurnRunningAndOpensTheTypingField() async {
        let f = fixture()
        f.controller.open(hold: true)
        f.voice.emit(.transcript(transcript("take me to X, rola pra baixo, rola pra cima, rola", final: false)))
        await f.coordinator.wait { $0.contains("start:take me to X") }
        f.controller.endHold(.tap)
        #expect(f.controller.isActive, "a tap keeps the panel, as the typing field")
        #expect(!f.controller.isHolding)
        await f.coordinator.wait { $0.contains("end:take me to X") }
        await settle()
        #expect(await f.coordinator.interruptions == ["interrupt:shortcut"])
        #expect(await f.coordinator.started == ["take me to X"], "nothing queued behind the turn starts")
        await f.controller.shutdown()
    }

    @Test func aTapAfterTheLastClauseRanInterruptsNothing() async {
        let f = fixture(holdFirst: false)
        f.controller.open(hold: true)
        f.voice.emit(.transcript(transcript("rola pra baixo, rola", final: false)))
        await f.coordinator.wait { $0.contains("end:rola pra baixo") }
        await settle()
        f.controller.endHold(.tap)
        await settle()
        #expect(f.controller.isActive)
        #expect(await f.coordinator.interruptions.isEmpty, "a turn that already ended is never interrupted")
        await f.controller.shutdown()
    }

    @Test func closingAfterTheLastClauseRanInterruptsNothing() async {
        let f = fixture(holdFirst: false)
        f.controller.open(hold: true)
        f.voice.emit(.transcript(transcript("rola pra baixo, rola pra cima, rola", final: false)))
        await f.coordinator.wait { $0.contains("end:rola pra cima") }
        f.controller.endHold(.talk)
        f.voice.emit(.transcript(transcript("Rola pra baixo, rola pra cima.", final: true)))
        f.voice.emit(.endpointReached)
        await f.screen.wait { f.screen.dismissals > 0 }
        await settle()
        #expect(!f.controller.isActive)
        #expect(await f.coordinator.interruptions.isEmpty, "a turn that already ended is never interrupted")
        await f.controller.shutdown()
    }

    // MARK: - 4b. A clause the session ignored

    @Test func aClauseTheSessionIgnoredIsSaidInsteadOfClosingAsDone() async {
        let f = fixture(holdFirst: false, ignored: ["take me to X"])
        f.controller.open(hold: true)
        f.voice.emit(.transcript(transcript("take me to X, rola pra baixo, rola", final: false)))
        await f.coordinator.wait { $0.contains("end:rola pra baixo") }
        f.controller.endHold(.talk)
        let opening = f.screen.announcements.count
        f.voice.emit(.transcript(transcript("Take me to X, rola pra baixo.", final: true)))
        f.voice.emit(.endpointReached)
        await f.screen.wait { f.screen.announcements.count > opening || f.screen.dismissals > 0 }
        let said = f.screen.announcements.dropFirst(opening).joined(separator: " | ")
        #expect(said.contains(appText("Não entendi", "I didn't understand")), "said: \(said)")
        #expect(!said.contains(appText("concluído", "finished")))
        #expect(f.model.phase == .failed, "the pill shows it instead of vanishing")
        #expect(f.screen.dismissals == 0)
        f.controller.escapePressed()
        await f.controller.shutdown()
    }

    /// Voice test of 21/12/2026, 15h25: the opening was set aside and "cria uma nova nota" ran alone in the browser.
    @Test func whatDependsOnAnIgnoredClauseGoesWithItToTheFinalTurn() async {
        let f = fixture(holdFirst: false, ignored: ["take me to X"])
        f.controller.open(hold: true)
        f.voice.emit(.transcript(transcript("take me to X, cria uma nota, rola", final: false)))
        await f.coordinator.wait { $0.contains("end:take me to X") }
        await settle()
        f.controller.endHold(.talk)
        f.voice.emit(.transcript(transcript("Take me to X, cria uma nota.", final: true)))
        f.voice.emit(.endpointReached)
        await f.coordinator.wait { $0.contains("end:Take me to X, cria uma nota.") }
        #expect(await f.coordinator.started == ["take me to X", "Take me to X, cria uma nota."])
        f.controller.escapePressed()
        await f.controller.shutdown()
    }

    /// The same with the final already cut: only the rest was left for it.
    @Test func aFinalThatDependsOnAnIgnoredClauseIsReadWhole() async {
        let f = fixture(ignored: ["take me to X"])
        f.controller.open(hold: true)
        f.voice.emit(.transcript(transcript("take me to X, cria", final: false)))
        await f.coordinator.wait { $0.contains("start:take me to X") }
        f.controller.endHold(.talk)
        f.voice.emit(.transcript(transcript("Take me to X, cria uma nota.", final: true)))
        f.voice.emit(.endpointReached)
        await settle()
        await f.coordinator.release()
        await f.coordinator.wait { $0.contains("end:Take me to X, cria uma nota.") }
        #expect(await f.coordinator.started == ["take me to X", "Take me to X, cria uma nota."])
        f.controller.escapePressed()
        await f.controller.shutdown()
    }

    @Test func clausesThatAllRanStillCloseQuietly() async {
        let f = fixture(holdFirst: false)
        f.controller.open(hold: true)
        f.voice.emit(.transcript(transcript("take me to X, rola pra baixo, rola", final: false)))
        await f.coordinator.wait { $0.contains("end:rola pra baixo") }
        f.controller.endHold(.talk)
        let opening = f.screen.announcements.count
        f.voice.emit(.transcript(transcript("Take me to X, rola pra baixo.", final: true)))
        f.voice.emit(.endpointReached)
        await f.screen.wait { f.screen.dismissals > 0 }
        #expect(f.screen.announcements.count == opening, "nothing more is said: \(f.screen.announcements)")
        await f.controller.shutdown()
    }

    // MARK: - 6. A final that rewrites a clause already run

    @Test func aCorrectionDropsTheQueuedClausesBeforeTheyRun() async {
        let f = fixture()
        f.controller.open(hold: true)
        f.voice.emit(.transcript(transcript("take me to X, rola pra baixo, take me to Y, rola", final: false)))
        await f.coordinator.wait { $0.contains("start:take me to X") }
        f.controller.endHold(.talk)
        let opening = f.screen.announcements.count
        f.voice.emit(.transcript(transcript("Take me to the news site, rola pra baixo, take me to Y.", final: true)))
        f.voice.emit(.endpointReached)
        await settle()
        await f.coordinator.release()
        await f.screen.wait { f.screen.announcements.count > opening }
        await settle()
        #expect(await f.coordinator.started == ["take me to X"], "the clauses behind the rewritten one never ran")
        #expect(f.model.phase == .failed)
        f.controller.escapePressed()
        await f.controller.shutdown()
    }

    @Test func aClauseThatCouldNotRunTakesTheTurnsQueuedAfterItToTheFinal() async {
        let f = fixture(holdFirst: false, withNotes: true)
        f.controller.open(hold: true)
        f.voice.emit(.transcript(transcript("abre as notas, crie uma nova nota, take me to X, rola", final: false)))
        await f.coordinator.wait { $0.contains("end:abre as notas") }
        await settle()
        // The new note waited for Notes in front and gave up: it and every clause after it go to the final turn,
        // so the turn queued behind it must not also run now.
        #expect(await f.coordinator.started == ["abre as notas"])
        await f.controller.shutdown()
    }
}
