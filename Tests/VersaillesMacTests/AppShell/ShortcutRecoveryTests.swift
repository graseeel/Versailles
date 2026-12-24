import AppKit
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

/// The Fn + Control shortcut stopped answering after the pill flashed open and closed (20/12/2026).
/// These tests pin the cause and the guarantees of the fix.
@Suite("Shortcut recovery", .timeLimit(.minutes(5))) @MainActor
struct ShortcutRecoveryTests {
    // MARK: - Cause

    /// The app awaited a watcher that ends only on a published `idle` or `error`. A panel closed before any
    /// turn (an error, Escape, a voice endpoint without text) leaves the session `idle`, so `stop()` publishes
    /// nothing, the watcher never ends, and the "preparing" flag that gates the shortcut never resets.
    @Test func aSessionThatNeverLeftIdlePublishesNothingWhenStopped() async throws {
        let events = EventBus()
        let stream = await events.subscribe()
        let session = await makeSession(events: events)
        let model = InvocationPanelModel()
        let controller = InvocationPanelController(
            model: model, voice: RecoveryVoiceFake(), coordinator: InvocationCoordinatorAdapter(session: session),
            idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .milliseconds(1),
            watchdogSleep: UnexercisedClocks.watchdogSleep, present: {}, dismiss: {}, announce: { _ in })
        await controller.prepareVoice()
        controller.open()
        controller.cancel()
        await session.stop()
        #expect(await session.state == .idle)

        let watcher = Task { () -> AgentState? in
            for await event in stream {
                if case let .stateChanged(state) = event, state == .idle || state == .error { return state }
            }
            return nil
        }
        let ended = await finishes(watcher, within: .milliseconds(300))
        watcher.cancel()
        #expect(!ended, "the old preparation awaited this watcher, so the shortcut stayed blocked")
    }

    /// The modifier chord itself recovers: a lost release does not block the next tap.
    @Test func aLostReleaseDoesNotBlockTheNextTap() {
        let fn: UInt16 = 0x3F, control: UInt16 = 0x3B
        var chord = ModifierChord(target: [.function, .control])
        #expect(chord.update(flags: [.function], keyCode: fn) == .none)
        #expect(chord.update(flags: [.function, .control], keyCode: control) == .pressed)
        // Both releases are lost (tap off). The next tap starts from a stale "held" set.
        let tap: [(UInt16, NSEvent.ModifierFlags)] = [(fn, [.function]), (control, [.function, .control]),
                                                      (fn, [.control]), (control, [])]
        let first = tap.map { chord.update(flags: $0.1, keyCode: $0.0) }
        let second = tap.map { chord.update(flags: $0.1, keyCode: $0.0) }
        #expect(first == [.cancelled, .pressed, .none, .fired])
        #expect(second == [.none, .pressed, .none, .fired])
        // What the monitor does when macOS reports the tap was off: start over from the real flags.
        var reset = ModifierChord(target: [.function, .control], held: [])
        #expect(tap.map { reset.update(flags: $0.1, keyCode: $0.0) } == [.none, .pressed, .none, .fired])
        #expect(!reset.isHolding)
    }

    // MARK: - Gate

    @Test func theGateRefusesASecondPreparationAndReleasesOnFinish() throws {
        let gate = InvocationGate()
        let first = try #require(gate.begin())
        #expect(gate.isPreparing)
        #expect(gate.begin() == nil)
        gate.finish(first)
        #expect(!gate.isPreparing)
        let second = try #require(gate.begin())
        #expect(gate.isCurrent(second))
        #expect(!gate.isCurrent(first))
        gate.finish(second)
    }

    @Test func aHungPreparationStopsBlockingAfterTheDeadline() throws {
        var now = ContinuousClock.now
        let gate = InvocationGate(deadline: .seconds(30), now: { now })
        let hung = try #require(gate.begin())
        now = now.advanced(by: .seconds(29))
        #expect(gate.begin() == nil)
        now = now.advanced(by: .seconds(2))
        #expect(!gate.isPreparing)
        let fresh = try #require(gate.begin())
        // The hung one ends late: its result is stale and it cannot release the new one.
        #expect(!gate.isCurrent(hung))
        gate.finish(hung)
        #expect(gate.isCurrent(fresh))
        #expect(gate.isPreparing)
    }

    // MARK: - Errors are written in the pill

    @Test func aMicrophoneFailureIsWrittenInThePillThenCloses() async {
        let model = InvocationPanelModel()
        var dismissed = 0
        // The error stays until the test ends its hold, however slow the machine is.
        let hold = WatchdogClock()
        var reported: String?
        let controller = InvocationPanelController(
            model: model, voice: RecoveryFailingVoice(), coordinator: RecoveryCoordinatorFake(),
            idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .milliseconds(80),
            failureSleep: { _ in try await hold.wait() },
            watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: { dismissed += 1 }, announce: { _ in }, onFailure: { reported = $0 })
        controller.open()
        await waitUntil { model.phase == .failed }
        #expect(model.phase == .failed)
        #expect(model.announcement == appText("Não foi possível abrir o microfone.", "Couldn't open the microphone."))
        #expect(reported == appText("Não foi possível abrir o microfone.", "Couldn't open the microphone."))
        #expect(controller.isActive)
        #expect(controller.isShowingFailure)
        #expect(!controller.hasIdleTimer)
        await hold.expireAll()
        await waitUntil { model.phase == .hidden }
        #expect(model.phase == .hidden)
        #expect(!controller.isActive)
        #expect(dismissed == 1)
    }

    @Test func theShortcutTurnsAShownErrorIntoTheTypingField() async {
        let model = InvocationPanelModel()
        var dismissed = 0
        // The error stays until the test ends its hold, however slow the machine is.
        let hold = WatchdogClock()
        var focused = 0
        let controller = InvocationPanelController(
            model: model, voice: RecoveryFailingVoice(), coordinator: RecoveryCoordinatorFake(),
            idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .milliseconds(80),
            failureSleep: { _ in try await hold.wait() },
            watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: { dismissed += 1 }, announce: { _ in },
            focusForTyping: { focused += 1 })
        controller.open(hold: true)
        await waitUntil { model.phase == .failed }
        controller.shortcutPressed()
        #expect(model.phase == .typing)
        #expect(model.mode == .textOnly)
        // What a tap while held says (`endHold(.tap)`), not the error.
        #expect(model.announcement == InvocationConfiguration.Announcements.textOnlyReady)
        #expect(controller.isActive)
        #expect(!controller.isShowingFailure)
        #expect(focused == 1)
        // The error's own close (after `failureHold`) does not come later.
        await hold.expireAll()
        for _ in 0..<200 { await Task.yield() }
        #expect(model.phase == .typing)
        #expect(dismissed == 0)
        controller.cancel()
        #expect(model.phase == .hidden)
        #expect(dismissed == 1)
    }

    @Test func theShortcutClosesAShownErrorWhenTheSessionBehindItStopped() async {
        let model = InvocationPanelModel()
        var dismissed = 0
        var focused = 0
        let controller = InvocationPanelController(
            model: model, voice: RecoveryFailingVoice(), coordinator: RecoveryCoordinatorFake(),
            idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .seconds(30),
            watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: { dismissed += 1 }, announce: { _ in },
            focusForTyping: { focused += 1 })
        controller.open(hold: true)
        await waitUntil { model.phase == .failed }
        controller.sessionStopped()
        controller.shortcutPressed()
        #expect(model.phase == .hidden)
        #expect(!controller.isActive)
        #expect(dismissed == 1)
        #expect(focused == 0)
        // Reopening works, the error is gone, and a new opening forgets the stopped session.
        controller.open(voiceSkippedInOnboarding: true)
        #expect(model.phase == .typing)
        #expect(model.announcement != appText("Não foi possível abrir o microfone.", "Couldn't open the microphone."))
        controller.cancel()
    }

    @Test func aVoiceEndpointWithoutTextSaysSoInsteadOfVanishing() async {
        let model = InvocationPanelModel()
        let voice = RecoveryVoiceFake()
        let coordinator = RecoveryCoordinatorFake()
        let controller = InvocationPanelController(
            model: model, voice: voice, coordinator: coordinator,
            idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .seconds(30),
            watchdogSleep: UnexercisedClocks.watchdogSleep, present: {}, dismiss: {}, announce: { _ in })
        controller.open()
        voice.emit(.userSpeechStarted)
        await waitUntil { model.phase == .listening }
        voice.emit(.endpointReached)
        await waitUntil { model.phase == .failed }
        #expect(model.phase == .failed)
        #expect(model.announcement == appText("Não entendi o pedido. Tente de novo.", "I didn't understand the request. Try again."))
        #expect(await coordinator.turns == 0)
        // Late voice events cannot reopen anything while the error shows.
        voice.emit(.userSpeechStarted)
        await settle()
        #expect(model.phase == .failed)
        controller.cancel()
        #expect(model.phase == .hidden)
    }

    /// The report of 20/12 15:40: the pill opened, no speech was detected, it closed after the idle timeout
    /// and nothing opened again. Now the pill says why, and closes by itself.
    @Test func aTimeoutWithoutSpeechIsWrittenInThePill() async {
        let model = InvocationPanelModel()
        var dismissed = 0
        let hold = WatchdogClock()
        let controller = InvocationPanelController(
            model: model, voice: RecoveryVoiceFake(), coordinator: RecoveryCoordinatorFake(),
            idleTimeout: .milliseconds(5), failureHold: .milliseconds(60),
            failureSleep: { _ in try await hold.wait() },
            watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: { dismissed += 1 }, announce: { _ in })
        controller.open()
        await waitUntil { model.phase == .failed }
        #expect(model.announcement == appText("Não ouvi nenhum pedido. Segure o atalho e fale de novo.", "I didn't hear a request. Hold the shortcut and speak again."))
        await hold.expireAll()
        await waitUntil { model.phase == .hidden }
        #expect(model.phase == .hidden)
        #expect(dismissed == 1)
        #expect(!controller.isActive)
    }

    @Test func aTypedDraftTimesOutQuietly() async {
        let model = InvocationPanelModel()
        let controller = InvocationPanelController(
            model: model, voice: RecoveryVoiceFake(), coordinator: RecoveryCoordinatorFake(),
            idleTimeout: .milliseconds(5), present: {}, dismiss: {}, announce: { _ in })
        controller.open(voiceSkippedInOnboarding: true)
        await waitUntil { model.phase == .hidden }
        #expect(model.phase == .hidden)
    }

    /// Speech started, but the end of speech (and Parakeet's transcript, computed then) never came back.
    @Test func speechWithoutAnEndOrTranscriptHitsTheVoiceLimit() async {
        let model = InvocationPanelModel()
        let voice = RecoveryVoiceFake()
        let controller = InvocationPanelController(
            model: model, voice: voice, coordinator: RecoveryCoordinatorFake(),
            idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .seconds(30), voiceLimit: .milliseconds(30),
            watchdogSleep: UnexercisedClocks.watchdogSleep, present: {}, dismiss: {}, announce: { _ in })
        controller.open()
        voice.emit(.userSpeechStarted)
        await waitUntil { model.phase == .failed }
        #expect(model.phase == .failed)
        #expect(model.announcement == appText("A transcrição não respondeu. Tente de novo.", "Transcription didn't respond. Try again."))
        controller.shortcutPressed()
        #expect(model.phase == .typing)
        controller.cancel()
        #expect(model.phase == .hidden)
    }

    // MARK: - The microphone never opens (20/12, Apple voice and Parakeet: no microphone indicator)

    @Test func aMicrophoneStartThatNeverReturnsIsWrittenInThePill() async {
        let model = InvocationPanelModel()
        let clock = WatchdogClock()
        let controller = InvocationPanelController(
            model: model, voice: RecoveryMicrophoneFake(behavior: .hang), coordinator: RecoveryCoordinatorFake(),
            idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .seconds(30), microphoneLimit: .milliseconds(30),
            watchdogSleep: { _ in try await clock.wait() },
            present: {}, dismiss: {}, announce: { _ in })
        controller.open()
        // The start hangs; the limit runs out now, however slow the machine is.
        await clock.expireAll()
        await waitUntil { model.phase == .failed }
        #expect(model.announcement == appText("O microfone não respondeu. Tente de novo.", "The microphone didn't respond. Try again."))
        controller.shortcutPressed()
        #expect(model.phase == .typing)
        controller.cancel()
        #expect(model.phase == .hidden)
    }

    @Test func aMicrophoneStartThatReturnsWithoutListeningIsWrittenInThePill() async {
        let model = InvocationPanelModel()
        let controller = InvocationPanelController(
            model: model, voice: RecoveryMicrophoneFake(behavior: .silentNoop), coordinator: RecoveryCoordinatorFake(),
            idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .seconds(30),
            watchdogSleep: UnexercisedClocks.watchdogSleep, present: {}, dismiss: {}, announce: { _ in })
        controller.open()
        await waitUntil { model.phase == .failed }
        #expect(model.announcement == appText("O microfone não abriu. Tente de novo.", "The microphone didn't open. Try again."))
        controller.cancel()
        #expect(model.phase == .hidden)
    }

    @Test func aMicrophoneWithoutSoundIsWrittenInThePill() async {
        let model = InvocationPanelModel()
        let clock = WatchdogClock()
        let controller = InvocationPanelController(
            model: model, voice: RecoveryMicrophoneFake(behavior: .noAudio), coordinator: RecoveryCoordinatorFake(),
            idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .seconds(30), audioLimit: .milliseconds(30),
            watchdogSleep: { _ in try await clock.wait() },
            present: {}, dismiss: {}, announce: { _ in })
        controller.open()
        // Only once the microphone is open (its own watchdog is then cancelled) does the audio limit run out.
        await waitUntil { controller.microphoneListeningForTesting }
        await clock.expireAll()
        await waitUntil { model.phase == .failed }
        #expect(model.announcement == appText("O microfone não está mandando som. Confira a entrada de áudio.", "No sound is coming from the microphone. Check the audio input."))
        controller.cancel()
    }

    @Test func aWorkingMicrophoneRaisesNoAlarm() async {
        let model = InvocationPanelModel()
        let voice = RecoveryMicrophoneFake(behavior: .working)
        // The watchdogs wait on this clock, not on real time: the limits pass only when the test lets them.
        let clock = WatchdogClock()
        let controller = InvocationPanelController(
            model: model, voice: voice, coordinator: RecoveryCoordinatorFake(),
            idleTimeout: UnexercisedClocks.idleTimeout, microphoneLimit: .milliseconds(40), audioLimit: .milliseconds(40),
            watchdogSleep: { _ in try await clock.wait() },
            present: {}, dismiss: {}, announce: { _ in })
        controller.open()
        // The microphone start has returned and the first sound reached the panel (ceiling: `signalWaitLimit`,
        // never reached when it works). Only then do the limits run out, as they would after a normal start.
        await waitUntil { controller.microphoneListeningForTesting && controller.heardAudioForTesting }
        #expect(controller.microphoneListeningForTesting && controller.heardAudioForTesting)
        // Now every limit has run out. The sound was heard, so there must be no alarm.
        await clock.expireAll()
        for _ in 0..<200 { await Task.yield() }
        #expect(model.phase == .ready, "announcement: \(model.announcement ?? "nil")")
        controller.cancel()
    }

    @Test func aFailureWithoutAPanelIsShownAndCleared() {
        let model = InvocationPanelModel()
        model.showFailure("Confira as permissões para usar este recurso.")
        #expect(model.phase == .failed)
        #expect(model.announcement == "Confira as permissões para usar este recurso.")
        model.clearFailure()
        #expect(model.phase == .hidden)
        #expect(model.announcement == nil)
    }

    // MARK: - Helpers

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    /// Ends when the condition holds; only the suite's time limit ends a wait for what never comes.
    private func waitUntil(_ condition: () -> Bool) async {
        await waitWhile(every: .milliseconds(2)) { !condition() }
    }

    private func finishes<T: Sendable>(_ task: Task<T, Never>, within limit: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { _ = await task.value; return true }
            group.addTask { try? await Task.sleep(for: limit); return false }
            let first = await group.next() ?? false
            task.cancel()
            group.cancelAll()
            return first
        }
    }

    private func makeSession(events: EventBus) async -> SessionCoordinator {
        let pipeline = VoicePipeline(dependencies: .init(
            audioInput: FakeAudioInput(), speechToText: FakeSpeechToText()))
        return SessionCoordinator(dependencies: .init(
            router: await RoutingServices(registry: ProviderRegistry()).makeRouter(),
            gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: ActionExecutor(
                input: FakeInputDriver(), applications: FakeApplicationController(),
                accessibility: FakeAccessibilityReader()),
            observer: RecoveryObserverFake(), voice: pipeline, overlay: FakeOverlay(),
            journal: ActionJournal(), eventBus: events))
    }
}

private actor RecoveryVoiceFake: InvocationVoiceControlling {
    nonisolated let events: AsyncStream<VoiceEvent>
    private let continuation: AsyncStream<VoiceEvent>.Continuation
    nonisolated let errors = AsyncStream<VersaillesError> { _ in }
    nonisolated let level = AsyncStream<Float> { _ in }

    init() {
        (events, continuation) = AsyncStream.makeStream(of: VoiceEvent.self)
    }

    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}
    nonisolated func emit(_ event: VoiceEvent) { continuation.yield(event) }
}

private actor RecoveryFailingVoice: InvocationVoiceControlling {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    nonisolated let errors = AsyncStream<VersaillesError> { _ in }
    nonisolated let level = AsyncStream<Float> { _ in }
    func startListening(locale: String, format: AudioFormat) async throws {
        throw VersaillesError.providerUnavailable("microphone")
    }
    func stopListening() async {}
}

private actor RecoveryCoordinatorFake: InvocationTurnCoordinating {
    private(set) var turns = 0
    func runTurn(transcript: Transcript) async { turns += 1 }
    func interrupt() async {}
}

private struct RecoveryObserverFake: Observer {
    func currentObservation() async throws -> ObservationUpdate {
        ObservationUpdate(snapshot: AccessibilitySnapshot(
            app: AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1),
            elements: [], capturedAt: Date()))
    }

    func reobserve(after action: Action) async throws -> ObservationUpdate {
        try await currentObservation()
    }
}

/// A clock that only moves when the test says so: every `wait()` ends (normally) at `expireAll()`, or throws
/// `CancellationError` when its task is cancelled. A cancellation reaches this actor through a separate task,
/// which a busy machine can run after `expireAll()`; the waiter's task, though, is already marked cancelled,
/// so a wait that `expireAll()` ends for a cancelled task still throws.
private actor WatchdogClock {
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var cancelled: Set<UUID> = []
    private var expired = false

    func wait() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if expired {
                    continuation.resume()
                } else if cancelled.remove(id) != nil || Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
        try Task.checkCancellation()
    }

    private func cancel(_ id: UUID) {
        if let waiter = waiters.removeValue(forKey: id) {
            waiter.resume(throwing: CancellationError())
        } else {
            cancelled.insert(id)
        }
    }

    func expireAll() {
        expired = true
        let pending = waiters
        waiters = [:]
        for waiter in pending.values { waiter.resume() }
    }
}

private actor RecoveryMicrophoneFake: InvocationVoiceControlling {
    enum Behavior { case hang, silentNoop, noAudio, working }
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    nonisolated let errors = AsyncStream<VersaillesError> { _ in }
    nonisolated let level: AsyncStream<Float>
    private let levelContinuation: AsyncStream<Float>.Continuation
    private let behavior: Behavior

    init(behavior: Behavior) {
        self.behavior = behavior
        (level, levelContinuation) = AsyncStream.makeStream(of: Float.self)
    }

    func startListening(locale: String, format: AudioFormat) async throws {
        switch behavior {
        case .hang: try? await Task.sleep(for: .seconds(60))
        case .working: levelContinuation.yield(0.2)
        case .silentNoop, .noAudio: break
        }
    }

    func stopListening() async {}

    var isListeningNow: Bool { behavior != .silentNoop }
}
