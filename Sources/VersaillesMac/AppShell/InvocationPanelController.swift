import AppKit
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

public protocol InvocationVoiceControlling: Sendable {
    var events: AsyncStream<VoiceEvent> { get }
    var errors: AsyncStream<VersaillesError> { get }
    var level: AsyncStream<Float> { get }
    func startListening(locale: String, format: AudioFormat) async throws
    func stopListening() async
    /// The microphone and the recognizer are really running. `VoicePipeline.start` can return without
    /// error and without listening (a stop crossed it), so the panel checks.
    var isListeningNow: Bool { get async }
    /// Hold to talk: a pause does not end the utterance; `finishUtterance()` does. Set before `startListening`.
    func setManualEndpointing(_ manual: Bool) async
    /// Ends the utterance now (the shortcut was released): the final transcript and `endpointReached` follow.
    func finishUtterance() async
}

public extension InvocationVoiceControlling {
    var isListeningNow: Bool { get async { true } }
    func setManualEndpointing(_ manual: Bool) async {}
    func finishUtterance() async {}
}

public struct InvocationVoiceAdapter: InvocationVoiceControlling {
    let pipeline: VoicePipeline
    public let events: AsyncStream<VoiceEvent>
    public let errors: AsyncStream<VersaillesError>
    public let level: AsyncStream<Float>

    @MainActor
    public init(pipeline: VoicePipeline) async {
        self.pipeline = pipeline
        events = await pipeline.events
        errors = await pipeline.errors
        level = await pipeline.level
    }

    public func startListening(locale: String, format: AudioFormat) async throws {
        try await pipeline.start(locale: locale, format: format)
    }

    public func stopListening() async {
        await pipeline.stop()
    }

    public var isListeningNow: Bool {
        get async { await pipeline.isListeningNow }
    }

    public func setManualEndpointing(_ manual: Bool) async {
        await pipeline.setManualEndpointing(manual)
    }

    public func finishUtterance() async {
        await pipeline.finishUtterance()
    }
}

public protocol InvocationTurnCoordinating: Sendable {
    func runTurn(transcript: Transcript) async
    /// The final turn after live speech: `createdItemApplication` is the app in which a new note, window or
    /// tab was already created while the person spoke (nil when none was).
    func runTurn(transcript: Transcript, createdItemApplication: AppRef?) async
    func interrupt() async
    /// A partial of the speech still being held, for speculation only; never executes anything.
    func speculate(partial: Transcript) async
}

extension InvocationTurnCoordinating {
    public func speculate(partial: Transcript) async {}

    public func runTurn(transcript: Transcript, createdItemApplication: AppRef?) async {
        await runTurn(transcript: transcript)
    }
}

public struct InvocationCoordinatorAdapter: InvocationTurnCoordinating {
    let session: SessionCoordinator

    public init(session: SessionCoordinator) { self.session = session }

    public func runTurn(transcript: Transcript) async {
        await session.runTurn(transcript: transcript)
    }

    public func runTurn(transcript: Transcript, createdItemApplication: AppRef?) async {
        await session.runTurn(transcript: transcript, createdItemApplication: createdItemApplication)
    }

    public func interrupt() async {
        await session.interrupt(source: .escapeKey)
    }

    public func speculate(partial: Transcript) async {
        await session.speculate(partial: partial)
    }
}

@MainActor
public final class InvocationPanelController {
    private let model: InvocationPanelModel
    private let voice: any InvocationVoiceControlling
    private let coordinator: any InvocationTurnCoordinating
    private let idleTimeout: Duration
    private let failureHold: Duration
    private let present: () -> Void
    private let dismiss: () -> Void
    private let announce: (String) -> Void
    private let onFailure: (String) -> Void
    /// Runs before a submitted request starts its turn: the panel gives the screen back to the app that was in
    /// front, so the session never sees (or acts on) Versailles' own window.
    private let releaseFocus: @MainActor () async -> Void
    /// Shows the pill for a held shortcut without taking the keyboard from the app in front: the person is talking.
    private let presentForVoice: (() -> Void)?
    /// The pill became the typing field: it takes the keyboard, with the caret in the field.
    private let focusForTyping: () -> Void

    private var session: InvocationSession?
    private var idleTimer: Task<Void, Never>?
    private var voiceTask: Task<Void, Never>?
    private var levelTask: Task<Void, Never>?
    private var errorTask: Task<Void, Never>?
    private var submissionTask: Task<Void, Never>?
    private var microphoneTask: Task<Void, Never>?
    private var finalVoiceTranscript: Transcript?
    private var isOpen = false
    /// Showing an error before closing. Only Escape, the shortcut or the hold's end act now.
    private var failureTask: Task<Void, Never>?
    /// Speech started but no endpoint (and so no transcript) came back in time.
    private var voiceWatchdog: Task<Void, Never>?
    private let voiceLimit: Duration
    /// Opening the microphone (permission, voice processing, engine) must return within this.
    private let microphoneLimit: Duration
    /// With the microphone open, the first audio level must arrive within this.
    private let audioLimit: Duration
    /// How the two microphone watchdogs wait. Real time in the app; a test passes its own gate so the outcome
    /// never depends on how loaded the machine is.
    private let watchdogSleep: @Sendable (Duration) async throws -> Void
    private var heardAudio = false
    private var audioWatchdog: Task<Void, Never>?
    private var lastLoggedState: InvocationState?
    /// Held to talk: the shortcut's keys are still down. Typing is ignored and a pause does not end the speech.
    private var holding = false
    /// The hold ended as talk; the speech is being finished and sent.
    private var holdReleased = false
    /// The release came before the microphone was open: finish as soon as it is.
    private var finishWhenListening = false
    private var microphoneListening = false
    private var liveSpeech: LiveSpeechCoordinator?
    private var liveSpeechStabilityTask: Task<Void, Never>?
    /// Held partials on their way to the session for speculation, newest only, one at a time (`feedSpeculation`).
    private var speculationFeed: AsyncStream<Transcript>.Continuation?
    private var liveSpeechQueueTask: Task<Void, Never>?
    private var liveSpeechQueue: [LiveSpeechRequest] = []
    private var liveSpeechHadEarlyAction = false
    private var liveSpeechNeedsFinalTurn = false
    private var liveSpeechEndpointPending = false
    private var liveSpeechFinalHandled = false
    /// The app in which this utterance's own new note/window/tab ran while the person spoke.
    private var liveSpeechCreatedItem: AppRef?
    /// The session reported an error during the early clause running now (the pill shows it instead of what was done).
    private var liveSpeechActionFailed = false
    /// Why the listening ended was written for this opening.
    private var listeningEndLogged = false
    /// The app in front right now (bundle identifier). A new note/window/tab said while holding runs only
    /// once the app this request opened is the one in front.
    private let frontmostApplication: @MainActor () -> String?
    /// How long a new note/window/tab waits for that app to come to the front before going to the final turn.
    private let frontmostLimit: Duration

    public var isActive: Bool { isOpen }
    /// Open in hold mode with the keys still down.
    public var isHolding: Bool { isOpen && holding }
    /// The pill shows an error and closes by itself shortly.
    public var isShowingFailure: Bool { failureTask != nil }
    var hasIdleTimer: Bool { idleTimer != nil }
    /// The first audio level reached the panel (read by tests to know the level stream was consumed).
    var heardAudioForTesting: Bool { heardAudio }
    /// `startListening` returned and the audio watchdog is armed (read by tests).
    var microphoneListeningForTesting: Bool { microphoneListening }
    /// The task that releases the focus and runs the turn of the last submission.
    var submissionTaskForTesting: Task<Void, Never>? { submissionTask }

    public init(
        model: InvocationPanelModel,
        voice: any InvocationVoiceControlling,
        coordinator: any InvocationTurnCoordinating,
        idleTimeout: Duration = InvocationConfiguration.defaultIdleTimeout,
        failureHold: Duration = .seconds(3),
        voiceLimit: Duration = .seconds(45),
        microphoneLimit: Duration = .seconds(6),
        audioLimit: Duration = .seconds(3),
        watchdogSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        present: @escaping () -> Void,
        dismiss: @escaping () -> Void,
        announce: @escaping (String) -> Void,
        onFailure: @escaping (String) -> Void = { _ in },
        releaseFocus: @escaping @MainActor () async -> Void = {},
        presentForVoice: (() -> Void)? = nil,
        focusForTyping: @escaping () -> Void = {},
        frontmostApplication: @escaping @MainActor () -> String? = {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        },
        frontmostLimit: Duration = .seconds(2)
    ) {
        self.model = model
        self.voice = voice
        self.coordinator = coordinator
        self.idleTimeout = idleTimeout
        self.failureHold = failureHold
        self.voiceLimit = voiceLimit
        self.microphoneLimit = microphoneLimit
        self.audioLimit = audioLimit
        self.watchdogSleep = watchdogSleep
        self.present = present
        self.dismiss = dismiss
        self.announce = announce
        self.onFailure = onFailure
        self.releaseFocus = releaseFocus
        self.presentForVoice = presentForVoice
        self.focusForTyping = focusForTyping
        self.frontmostApplication = frontmostApplication
        self.frontmostLimit = frontmostLimit
        model.configure(
            draftChanged: { [weak self] in self?.textChanged($0) },
            submit: { [weak self] in self?.handle(.submitPressed) },
            cancel: { [weak self] in self?.cancel() })
    }

    /// Supplies the same local grammar and installed-app catalog used by the session router.
    /// `applicationNames` (local only, never logged) lets "abre as notas" run as soon as the name is stable.
    public func configureLiveSpeech(fastPath: FastPathEngine, applicationNames: (@Sendable () -> [String])? = nil) {
        liveSpeech = LiveSpeechCoordinator(fastPath: fastPath, applicationNames: applicationNames)
    }

    /// `hold`: opened by pressing the shortcut, which is still down. The microphone opens now and listens until
    /// `endHold`; nothing typed counts meanwhile (a dictation app pasting into the field must not stop the
    /// microphone, as Sotto did on 20/12/2026).
    public func open(
        mode: InvocationMode = .unified,
        voiceSkippedInOnboarding: Bool = false,
        hold: Bool = false
    ) {
        guard !isOpen else { return }
        isOpen = true
        holding = hold && !voiceSkippedInOnboarding && mode != .textOnly
        holdReleased = false
        finishWhenListening = false
        microphoneListening = false
        finalVoiceTranscript = nil
        liveSpeechHadEarlyAction = false
        liveSpeechNeedsFinalTurn = false
        liveSpeechEndpointPending = false
        liveSpeechFinalHandled = false
        liveSpeechCreatedItem = nil
        liveSpeechActionFailed = false
        listeningEndLogged = false
        model.resetComposer()
        let mode = holding ? InvocationMode.voiceOnly : mode
        model.update(phase: .ready, mode: mode, announcement: nil, audioLevel: 0)
        var invocation = InvocationSession(configuration: .init(
            mode: mode, voiceSkippedInOnboarding: voiceSkippedInOnboarding,
            idleTimeout: idleTimeout))
        let effects = invocation.start()
        // Keys down means talking: listening from the first instant, with no idle timeout while held.
        if holding { _ = invocation.handle(.userSpeechStarted) }
        execute(effects, synchronizeState: false)
        session = invocation
        ShortcutTrace.log("panel opened voice=\(!voiceSkippedInOnboarding && mode != .textOnly) hold=\(holding)")
        if holding, let presentForVoice { presentForVoice() } else { present() }
        subscribeToVoice()
        synchronize()
    }

    /// The held shortcut came up. A tap turns the pill into the typing field and throws the audio away; a
    /// longer hold ends the speech and sends it.
    public func endHold(_ release: ShortcutHold.Release) {
        guard isOpen, holding, failureTask == nil else { return }
        holding = false
        switch release {
        case .tap:
            logListeningEnd("tap")
            ShortcutTrace.log("hold ended as a tap: typing, audio discarded")
            finalVoiceTranscript = nil
            resetLiveSpeech()
            stopMicrophone()
            var typing = InvocationSession(configuration: .init(mode: .textOnly, idleTimeout: idleTimeout))
            let effects = typing.start()
            session = typing
            execute(effects)
            // 20/12/2026: the field showed but the keys went elsewhere (a beep) until a click.
            focusForTyping()
        case .talk:
            logListeningEnd("release")
            holdReleased = true
            stopSpeculationFeed()
            liveSpeechStabilityTask?.cancel()
            liveSpeechStabilityTask = nil
            if liveSpeechHadEarlyAction { liveSpeechNeedsFinalTurn = true }
            liveSpeechEndpointPending = false
            synchronize()
            if microphoneListening {
                ShortcutTrace.log("hold ended as talk: finishing the speech")
                Task { [voice] in await voice.finishUtterance() }
            } else {
                // Released while the microphone was still opening (voice processing takes about a second).
                ShortcutTrace.log("hold ended as talk before the microphone opened; finishing once it does")
                finishWhenListening = true
            }
        }
    }

    public func shortcutPressed() {
        guard isOpen else { return }
        if failureTask != nil { close(); return }
        logListeningEnd("shortcut")
        handle(.shortcutPressed)
    }

    public func prepareVoice() async {
        if let concrete = coordinator as? InvocationCoordinatorAdapter {
            await concrete.session.start(monitorVoice: false)
        }
    }

    public func keyPressed() {
        handle(.keyPressed)
    }

    public func cancel() {
        if failureTask != nil { close(); return }
        logListeningEnd("cancelled")
        handle(.escapePressed)
    }

    /// Handles the Escape key: dismisses an open `@` app list without closing the panel;
    /// otherwise closes the panel as usual.
    public func escapePressed() {
        if failureTask != nil { close(); return }
        if model.handleEscape() {
            handle(.keyPressed)
            return
        }
        logListeningEnd("escape")
        handle(.escapePressed)
    }

    public func shutdown() async {
        guard isOpen else { return }
        close()
        microphoneTask?.cancel()
        await voice.stopListening()
        liveSpeechQueueTask?.cancel()
        await liveSpeechQueueTask?.value
        await submissionTask?.value
    }

    private func textChanged(_ text: String) {
        handle(.textChanged(text))
    }

    private func handle(_ event: InvocationEvent) {
        guard failureTask == nil, var invocation = session else { return }
        let effects = invocation.handle(event)
        session = invocation
        execute(effects)
    }

    private func execute(_ effects: [InvocationEffect], synchronizeState: Bool = true) {
        for effect in effects {
            switch effect {
            case .openMicrophone:
                startMicrophone()
            case .closeMicrophone:
                stopMicrophone()
            case .discardAudio:
                finalVoiceTranscript = nil
            case let .submitText(text):
                submit(
                    makeTranscript(
                        text,
                        providerID: "keyboard",
                        mentionedApplications: model.mentionedApplications
                    ),
                    kind: .text
                )
            case .submitVoice:
                if liveSpeechFinalHandled {
                    if model.phase == .listening, liveSpeechHadEarlyAction { close() }
                } else if let finalVoiceTranscript {
                    submit(finalVoiceTranscript, kind: .voice)
                } else {
                    // The recognizer closed the utterance without text: say so instead of vanishing.
                    ShortcutTrace.log("voice endpoint without a final transcript")
                    fail("Não entendi o pedido. Tente de novo.")
                }
            case .cancelSubmission:
                submissionTask?.cancel()
                Task { [coordinator] in await coordinator.interrupt() }
            case let .announce(text):
                model.update(phase: model.phase, mode: model.mode, announcement: text, audioLevel: 0)
                announce(text)
            case .closePanel:
                close()
            }
        }
        if synchronizeState { synchronize() }
    }

    private func startMicrophone() {
        heardAudio = false
        microphoneListening = false
        let began = ContinuousClock.now
        let manualEndpointing = holding
        ShortcutTrace.log("microphone starting")
        microphoneTask = Task { [weak self, voice, microphoneLimit, audioLimit, watchdogSleep] in
            // `startListening` runs the audio engine setup on a background queue and cannot be cancelled.
            // If it never returns, the pill says so instead of waiting in "Pronto" with no microphone.
            let watchdog = Task { [weak self] in
                do { try await watchdogSleep(microphoneLimit) } catch { return }
                ShortcutTrace.log("microphone start did not return within \(microphoneLimit)", level: .error)
                self?.fail("O microfone não respondeu. Tente de novo.")
            }
            defer { watchdog.cancel() }
            await voice.setManualEndpointing(manualEndpointing)
            do {
                try await voice.startListening(
                    locale: "pt-BR",
                    format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
            } catch is CancellationError {
                return
            } catch where Task.isCancelled {
                // Stopped while opening (a tap on the shortcut): not a failure to show.
                return
            } catch {
                ShortcutTrace.log("microphone start failed: \(ShortcutTrace.describe(error))", level: .error)
                self?.fail("Não foi possível abrir o microfone.")
                return
            }
            guard let self, !Task.isCancelled, isOpen, failureTask == nil else {
                await voice.stopListening()
                return
            }
            let elapsed = ContinuousClock.now - began
            guard await voice.isListeningNow else {
                ShortcutTrace.log("microphone start returned without listening", level: .error)
                fail("O microfone não abriu. Tente de novo.")
                return
            }
            ShortcutTrace.log("microphone started in \(elapsed)")
            microphoneListening = true
            if finishWhenListening {
                finishWhenListening = false
                ShortcutTrace.log("finishing the speech released while the microphone opened")
                await voice.finishUtterance()
                return
            }
            audioWatchdog?.cancel()
            audioWatchdog = Task { [weak self] in
                do { try await watchdogSleep(audioLimit) } catch { return }
                guard let self, isOpen, !heardAudio, !holdReleased, microphoneTask != nil else { return }
                ShortcutTrace.log("no audio level within \(audioLimit) of the microphone opening", level: .error)
                fail("O microfone não está mandando som. Confira a entrada de áudio.")
            }
        }
    }

    private func stopMicrophone() {
        microphoneTask?.cancel()
        microphoneTask = nil
        microphoneListening = false
        finishWhenListening = false
        audioWatchdog?.cancel()
        audioWatchdog = nil
        voiceTask?.cancel()
        levelTask?.cancel()
        errorTask?.cancel()
        voiceTask = nil
        levelTask = nil
        errorTask = nil
        model.update(phase: model.phase, mode: model.mode, announcement: model.announcement, audioLevel: 0)
        Task { [voice] in await voice.stopListening() }
    }

    private func subscribeToVoice() {
        voiceTask = Task { [weak self, voice] in
            for await event in voice.events {
                guard !Task.isCancelled else { break }
                self?.handleVoiceEvent(event)
                if let concrete = self?.coordinator as? InvocationCoordinatorAdapter {
                    if case let .transcript(transcript) = event, transcript.isFinal { continue }
                    await concrete.session.handleVoiceEvent(event)
                }
            }
        }
        levelTask = Task { [weak self, voice] in
            for await level in voice.level {
                guard !Task.isCancelled else { break }
                if let self, !heardAudio {
                    heardAudio = true
                    ShortcutTrace.log("first audio level received")
                }
                guard let self, case .listening = model.phase else { continue }
                model.update(phase: model.phase, mode: model.mode,
                             announcement: model.announcement,
                             audioLevel: min(max(Double(level), 0), 1))
            }
        }
        errorTask = Task { [weak self, voice] in
            for await error in voice.errors {
                guard !Task.isCancelled else { break }
                ShortcutTrace.log("listening error: \(ShortcutTrace.describe(error))", level: .error)
                self?.fail("A escuta foi interrompida por um erro.")
            }
        }
    }

    private func handleVoiceEvent(_ event: VoiceEvent) {
        guard isOpen else { return }
        switch event {
        case let .transcript(transcript):
            // An empty final (released without speaking) is no request: "Não entendi" instead of an empty turn.
            if transcript.isFinal, !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                finalVoiceTranscript = transcript
            }
            handleLiveTranscript(transcript)
        case .userSpeechStarted:
            handle(.userSpeechStarted)
        case .endpointReached:
            // Held to talk, only the release ends the speech.
            guard !holding else { return }
            if liveSpeechHadEarlyAction, liveSpeechQueueTask != nil {
                // The final arrived, but earlier queued turns still own the session. Finish after them.
                liveSpeechEndpointPending = true
                return
            }
            if liveSpeechHadEarlyAction || liveSpeechFinalHandled || liveSpeechQueueTask != nil { return }
            logListeningEnd("endpoint")
            handle(.endpointReached)
        case .bargeInDetected, .speechStarted, .speechFinished:
            break
        }
    }

    private func handleLiveTranscript(_ transcript: Transcript) {
        guard holding || transcript.isFinal, liveSpeech != nil else { return }
        // Sizes and kinds only: never what the person said.
        if !transcript.isFinal { ShortcutTrace.log("live: partial chars=\(transcript.text.count) stable=false", level: .debug) }
        let requests = liveSpeech?.ingest(transcript) ?? []
        if transcript.isFinal { logFinal(requests, finalCharacters: transcript.text.count) }
        enqueueLiveRequests(requests)
        if !transcript.isFinal, holding {
            // The planner can start on these words while the key is still held; nothing runs before release.
            feedSpeculation(transcript)
            liveSpeechStabilityTask?.cancel()
            let characters = transcript.text.count
            liveSpeechStabilityTask = Task { [weak self] in
                try? await Task.sleep(for: LiveSpeechSegmenter.stabilityDelay)
                guard !Task.isCancelled, let self, holding else { return }
                ShortcutTrace.log("live: partial chars=\(characters) stable=true")
                enqueueLiveRequests(liveSpeech?.poll() ?? [])
                // Still nothing new: a pause. A creation said last ("crie uma nova nota") may run now.
                try? await Task.sleep(for: LiveSpeechSegmenter.pauseDelay - LiveSpeechSegmenter.stabilityDelay)
                guard !Task.isCancelled, holding else { return }
                enqueueLiveRequests(liveSpeech?.poll() ?? [])
            }
        }
    }

    private func logFinal(_ requests: [LiveSpeechRequest], finalCharacters: Int) {
        for request in requests {
            switch request.kind {
            case let .finalTurn(transcript):
                ShortcutTrace.log("live: final dedup skipped=\(request.skippedClauses) remaining-chars=\(transcript.text.count)")
            case .finalHandled:
                ShortcutTrace.log("live: final dedup skipped=\(request.skippedClauses) remaining-chars=0")
            case .corrected:
                ShortcutTrace.log("live: final corrected an executed clause skipped=0 final-chars=\(finalCharacters)", level: .warning)
            case .immediate, .deferred:
                break
            }
        }
    }

    /// A new note/window/tab goes only to the app this request opened. Waits for it to come to the front.
    private func applicationIsInFront(for request: LiveSpeechRequest) async -> Bool {
        guard request.requiresFrontmostApplication else { return true }
        guard let bundleID = request.application?.bundleID else { return false }
        let deadline = ContinuousClock.now.advanced(by: frontmostLimit)
        while frontmostApplication() != bundleID {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    private func enqueueLiveRequests(_ requests: [LiveSpeechRequest]) {
        guard !requests.isEmpty else { return }
        for request in requests {
            switch request.kind {
            case .immediate, .deferred: ShortcutTrace.log("live: clause ready kind=\(request.clause.rawValue)")
            default: break
            }
        }
        liveSpeechQueue.append(contentsOf: requests)
        guard liveSpeechQueueTask == nil else { return }
        liveSpeechQueueTask = Task { [weak self] in
            guard let self else { return }
            while !liveSpeechQueue.isEmpty, !Task.isCancelled {
                let request = liveSpeechQueue.removeFirst()
                switch request.kind {
                case .finalHandled:
                    liveSpeechFinalHandled = true
                    if isOpen { close() }
                case let .immediate(transcript), let .finalTurn(transcript):
                    if case .finalTurn = request.kind { liveSpeechFinalHandled = true }
                    model.update(phase: model.phase, mode: model.mode, announcement: request.detail, audioLevel: model.audioLevel)
                    if liveSpeechHadEarlyAction { liveSpeechNeedsFinalTurn = true }
                    // Held, the pill only shows: it never took the keyboard, so it stays, listening, while the early
                    // clause runs (field feedback, 20/12/2026: it vanished at every action). The final turn, after the
                    // release, gives the screen back as before.
                    let keepsThePill: Bool = if case .immediate = request.kind { holding } else { false }
                    if !keepsThePill { await releaseFocus() }
                    guard !Task.isCancelled else { break }
                    if case .immediate = request.kind {
                        guard await applicationIsInFront(for: request) else {
                            // The app never came to the front: this and every early clause after it wait for
                            // the release, in order, with the normal turn.
                            ShortcutTrace.log("live: not dispatched action=\(request.clause.rawValue) reason=app-not-in-front", level: .warning)
                            let replacement = liveSpeech?.revoke(request)
                            liveSpeechQueue.removeAll { if case .immediate = $0.kind { true } else { false } }
                            if let replacement {
                                // The release came while waiting: the final was cut as if this clause had run.
                                liveSpeechQueue.removeAll {
                                    switch $0.kind {
                                    case .finalTurn, .finalHandled, .corrected: true
                                    case .immediate, .deferred: false
                                    }
                                }
                                logFinal(replacement, finalCharacters: finalVoiceTranscript?.text.count ?? 0)
                                liveSpeechQueue.append(contentsOf: replacement)
                            }
                            liveSpeechNeedsFinalTurn = true
                            continue
                        }
                        guard !Task.isCancelled else { break }
                        ShortcutTrace.log("live: dispatched action=\(request.clause.rawValue) app=\(request.application?.displayName ?? "-")")
                    }
                    liveSpeechActionFailed = false
                    if case .finalTurn = request.kind, let created = liveSpeechCreatedItem {
                        // The session may write straight into the note this utterance created (the direct-writing
                        // direct writing), once it checks the app is still in front with an empty field.
                        ShortcutTrace.log("live: final turn created-item app=\(created.name)")
                        await coordinator.runTurn(transcript: transcript, createdItemApplication: created)
                    } else {
                        await coordinator.runTurn(transcript: transcript)
                    }
                    if case .immediate = request.kind, holding, isOpen, failureTask == nil, !liveSpeechActionFailed {
                        // What was done, as a short line in the listening pill. Never "Pronto": the person still talks.
                        model.update(phase: model.phase, mode: model.mode, announcement: Self.doneDetail(for: request),
                                     audioLevel: model.audioLevel)
                    }
                    if case .immediate = request.kind {
                        switch request.clause {
                        case .newNote, .newWindow, .newTab, .newItem:
                            liveSpeechCreatedItem = request.application.map {
                                AppRef(bundleID: $0.bundleID, name: $0.displayName, pid: 0)
                            }
                        case .open, .search, .other:
                            liveSpeechCreatedItem = nil
                        }
                    }
                    liveSpeechHadEarlyAction = true
                    if !liveSpeechQueue.isEmpty { liveSpeechNeedsFinalTurn = true }
                case let .deferred(text):
                    liveSpeechNeedsFinalTurn = true
                    model.update(phase: model.phase, mode: model.mode, announcement: request.detail, audioLevel: model.audioLevel)
                    ShortcutTrace.log("live: deferred until release kind=\(request.clause.rawValue) chars=\(text.count)")
                case .corrected:
                    liveSpeechFinalHandled = true
                    liveSpeechHadEarlyAction = false
                    liveSpeechCreatedItem = nil
                    liveSpeechNeedsFinalTurn = false
                    liveSpeechQueue.removeAll()
                    finalVoiceTranscript = nil
                    fail(request.detail)
                    ShortcutTrace.log("live speech final corrected an executed clause", level: .warning)
                }
            }
            liveSpeechQueueTask = nil
            guard !Task.isCancelled, isOpen, !holding, holdReleased else { return }
            if liveSpeechFinalHandled {
                if model.phase == .listening || model.phase == .submitting { close() }
                return
            }
            if liveSpeechEndpointPending {
                liveSpeechEndpointPending = false
                handle(.endpointReached)
            } else if liveSpeechNeedsFinalTurn, finalVoiceTranscript != nil {
                liveSpeechNeedsFinalTurn = false
                handle(.endpointReached)
            }
        }
    }

    /// Hands a held partial to the session for speculation.
    ///
    /// - One queue, one partial at a time and in order: a later partial never lands before an earlier one, and
    ///   while one is handled only the newest waits (older ones would only start a draft to cancel it).
    /// - Nothing once a clause ran or was handed over to run: the final turn then carries only the rest of the
    ///   request, which a draft over the whole partial can never match, so the draft would be paid in vain.
    private func feedSpeculation(_ transcript: Transcript) {
        if liveSpeechHadEarlyAction || (liveSpeech?.actedCount ?? 0) > 0 {
            stopSpeculationFeed()
            return
        }
        if speculationFeed == nil {
            let (partials, feed) = AsyncStream<Transcript>.makeStream(bufferingPolicy: .bufferingNewest(1))
            speculationFeed = feed
            Task { [coordinator] in
                for await partial in partials { await coordinator.speculate(partial: partial) }
            }
        }
        speculationFeed?.yield(transcript)
    }

    /// Ends the queue; the partial being handled, if any, still finishes. A draft left behind is dropped by the
    /// next routing in the session, which never takes it for another text.
    private func stopSpeculationFeed() {
        speculationFeed?.finish()
        speculationFeed = nil
    }

    private func resetLiveSpeech() {
        stopSpeculationFeed()
        liveSpeech = nil
        liveSpeechStabilityTask?.cancel()
        liveSpeechStabilityTask = nil
        liveSpeechQueueTask?.cancel()
        liveSpeechQueueTask = nil
        liveSpeechQueue.removeAll()
        liveSpeechHadEarlyAction = false
        liveSpeechNeedsFinalTurn = false
        liveSpeechEndpointPending = false
        liveSpeechFinalHandled = false
        liveSpeechCreatedItem = nil
    }

    private func makeTranscript(
        _ text: String,
        providerID: String,
        mentionedApplications: [MentionedApplication] = []
    ) -> Transcript {
        let now = Date()
        return Transcript(
            id: UUID(),
            text: text,
            isFinal: true,
            locale: "pt-BR",
            startedAt: now,
            updatedAt: now,
            providerID: providerID,
            mentionedApplications: mentionedApplications
        )
    }

    private func submit(_ transcript: Transcript, kind: InvocationInputKind) {
        finalVoiceTranscript = nil
        resetLiveSpeech()
        stopMicrophone()
        submissionTask = Task { [weak self, coordinator, releaseFocus] in
            await releaseFocus()
            guard !Task.isCancelled else { return }
            await coordinator.runTurn(transcript: transcript)
            guard !Task.isCancelled else { return }
            self?.handle(.submissionFinished)
        }
        model.update(phase: .submitting, mode: model.mode,
                     announcement: model.announcement, audioLevel: 0)
        _ = kind
    }

    private func synchronize() {
        guard failureTask == nil, let invocation = session else { return }
        if invocation.state != lastLoggedState {
            lastLoggedState = invocation.state
            ShortcutTrace.log("panel state=\(String(describing: invocation.state))")
        }
        // While held, the person decides how long to talk; the limit counts from the release.
        armVoiceWatchdog(invocation.state == .voice && !holding)
        if case .closed = invocation.state { return }
        let phase: InvocationPanelModel.Phase = switch invocation.state {
        case .idle, .ready: .ready
        case .voice: .listening
        case .text: .typing
        case .submitting: .submitting
        case .closed: .hidden
        }
        model.update(phase: phase, mode: invocation.configuration.mode,
                     announcement: model.announcement, audioLevel: model.audioLevel)
        rescheduleTimer()
    }

    /// Parakeet transcribes the whole utterance when it ends, loading the model first when it was unloaded
    /// (cold: up to ~18 s). Past `voiceLimit` the pill says so instead of listening forever.
    private func armVoiceWatchdog(_ listening: Bool) {
        guard listening else {
            voiceWatchdog?.cancel()
            voiceWatchdog = nil
            return
        }
        guard voiceWatchdog == nil else { return }
        voiceWatchdog = Task { [weak self, voiceLimit] in
            do { try await Task.sleep(for: voiceLimit) } catch { return }
            ShortcutTrace.log("voice watchdog: no end of speech or transcript in time", level: .error)
            self?.fail("A transcrição não respondeu. Tente de novo.")
        }
    }

    private func rescheduleTimer() {
        idleTimer?.cancel()
        idleTimer = nil
        guard isOpen, let remaining = session?.remainingTimeout else { return }
        idleTimer = Task { [weak self] in
            do { try await Task.sleep(for: remaining) } catch { return }
            guard let self, var invocation = session else { return }
            let wasListening = invocation.state == .ready && invocation.configuration.mode != .textOnly
                && !invocation.configuration.voiceSkippedInOnboarding
            let effects = invocation.checkTimeout()
            session = invocation
            guard wasListening, invocation.state == .closed(.timedOut) else {
                execute(effects)
                return
            }
            // Nothing was heard: say so in the pill instead of vanishing.
            logListeningEnd("timeout")
            ShortcutTrace.log("panel timed out without speech")
            // `fail` stops the microphone and closes after showing the message.
            execute(effects.filter { $0 != .closePanel && $0 != .closeMicrophone }, synchronizeState: false)
            fail("Não ouvi nenhum pedido. Segure o atalho e fale de novo.")
        }
    }

    private func close() {
        guard isOpen else { return }
        logListeningEnd("closed")
        isOpen = false
        holding = false
        holdReleased = false
        finishWhenListening = false
        failureTask?.cancel()
        failureTask = nil
        voiceWatchdog?.cancel()
        voiceWatchdog = nil
        lastLoggedState = nil
        ShortcutTrace.log("panel closed state=\(session.map { String(describing: $0.state) } ?? "none")")
        idleTimer?.cancel()
        idleTimer = nil
        voiceTask?.cancel()
        levelTask?.cancel()
        errorTask?.cancel()
        voiceTask = nil
        levelTask = nil
        errorTask = nil
        finalVoiceTranscript = nil
        resetLiveSpeech()
        model.resetComposer()
        model.update(phase: .hidden, mode: model.mode, announcement: nil, audioLevel: 0)
        dismiss()
    }

    /// The session's own states while the person still holds the shortcut (`HeldSpeechOverlay`). True when the panel
    /// takes the state: the listening pill stays the only pill, without "Agindo" or "Pronto" next to it. An error or an
    /// interruption is written in it as information; the hold goes on, and only the release ends it. A confirmation
    /// is never taken: it must be seen.
    public func absorbSessionState(_ state: AgentState, detail: String?) -> Bool {
        guard isOpen, holding, failureTask == nil else { return false }
        switch state {
        case .awaitingConfirmation:
            return false
        case .error, .interrupted:
            liveSpeechActionFailed = true
            if let detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                model.update(phase: model.phase, mode: model.mode, announcement: detail, audioLevel: model.audioLevel)
            }
            ShortcutTrace.log("live: session state=\(state.rawValue) shown in the held pill")
            return true
        case .idle, .listening, .thinking, .acting:
            return true
        }
    }

    /// What an early clause did, for the listening pill: short, and never "Pronto", since the person still talks.
    static func doneDetail(for request: LiveSpeechRequest) -> String {
        LiveSpeechRequest.doneSummary(clause: request.clause, application: request.application) ?? request.detail
    }

    /// Why this opening's listening ended, once. Fixed words only, never what was said.
    private func logListeningEnd(_ reason: String) {
        guard isOpen, !listeningEndLogged, let session, session.configuration.mode != .textOnly else { return }
        listeningEndLogged = true
        ShortcutTrace.log("listening ended reason=\(reason)")
    }

    /// Writes the error in the pill for `failureHold`, then closes. The panel never vanishes without saying why.
    private func fail(_ message: String) {
        guard isOpen, failureTask == nil else { return }
        logListeningEnd("failure")
        ShortcutTrace.log("panel failed; showing the error")
        resetLiveSpeech()
        stopMicrophone()
        submissionTask?.cancel()
        idleTimer?.cancel()
        idleTimer = nil
        voiceWatchdog?.cancel()
        voiceWatchdog = nil
        model.update(phase: .failed, mode: model.mode, announcement: message, audioLevel: 0)
        announce(message)
        onFailure(message)
        failureTask = Task { [weak self, failureHold] in
            try? await Task.sleep(for: failureHold)
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }
}

/// The session's pill while the shortcut is held: the listening pill stays the only one, and the session's states
/// reach it through `InvocationPanelController.absorbSessionState` (field feedback, 20/12/2026: "o correto seria manter até eu
/// soltar o dedo"). What the panel does not take goes on to the session's own pill, as before; a confirmation, a
/// highlight, the pointer and hiding always do.
public struct HeldSpeechOverlay: Overlay {
    private let base: any Overlay
    private let absorb: @MainActor @Sendable (AgentState, String?) -> Bool

    public init(base: any Overlay, absorb: @escaping @MainActor @Sendable (AgentState, String?) -> Bool) {
        self.base = base
        self.absorb = absorb
    }

    public func show(state: AgentState, detail: String?) async {
        if await absorb(state, detail) { return }
        await base.show(state: state, detail: detail)
    }

    public func highlight(_ rect: Rect, style: HighlightStyle) async {
        await base.highlight(rect, style: style)
    }

    public func showPointerIntent(at point: Point) async {
        await base.showPointerIntent(at: point)
    }

    public func requestConfirmation(_ request: ConfirmationRequest) async -> Bool {
        await base.requestConfirmation(request)
    }

    public func hide() async {
        await base.hide()
    }
}
