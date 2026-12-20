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
}

public protocol InvocationTurnCoordinating: Sendable {
    func runTurn(transcript: Transcript) async
    func interrupt() async
}

public struct InvocationCoordinatorAdapter: InvocationTurnCoordinating {
    let session: SessionCoordinator

    public init(session: SessionCoordinator) { self.session = session }

    public func runTurn(transcript: Transcript) async {
        await session.runTurn(transcript: transcript)
    }

    public func interrupt() async {
        await session.interrupt(source: .escapeKey)
    }
}

@MainActor
public final class InvocationPanelController {
    private let model: InvocationPanelModel
    private let voice: any InvocationVoiceControlling
    private let coordinator: any InvocationTurnCoordinating
    private let idleTimeout: Duration
    private let present: () -> Void
    private let dismiss: () -> Void
    private let announce: (String) -> Void
    private let onFailure: (String) -> Void

    private var session: InvocationSession?
    private var idleTimer: Task<Void, Never>?
    private var voiceTask: Task<Void, Never>?
    private var levelTask: Task<Void, Never>?
    private var errorTask: Task<Void, Never>?
    private var submissionTask: Task<Void, Never>?
    private var microphoneTask: Task<Void, Never>?
    private var finalVoiceTranscript: Transcript?
    private var isOpen = false

    public var isActive: Bool { isOpen }
    var hasIdleTimer: Bool { idleTimer != nil }

    public init(
        model: InvocationPanelModel,
        voice: any InvocationVoiceControlling,
        coordinator: any InvocationTurnCoordinating,
        idleTimeout: Duration = InvocationConfiguration.defaultIdleTimeout,
        present: @escaping () -> Void,
        dismiss: @escaping () -> Void,
        announce: @escaping (String) -> Void,
        onFailure: @escaping (String) -> Void = { _ in }
    ) {
        self.model = model
        self.voice = voice
        self.coordinator = coordinator
        self.idleTimeout = idleTimeout
        self.present = present
        self.dismiss = dismiss
        self.announce = announce
        self.onFailure = onFailure
        model.configure(
            draftChanged: { [weak self] in self?.textChanged($0) },
            submit: { [weak self] in self?.handle(.submitPressed) },
            cancel: { [weak self] in self?.cancel() })
    }

    public func open(
        mode: InvocationMode = .unified,
        voiceSkippedInOnboarding: Bool = false
    ) {
        guard !isOpen else { return }
        isOpen = true
        finalVoiceTranscript = nil
        model.draft = ""
        model.update(phase: .ready, mode: mode, announcement: nil, audioLevel: 0)
        var invocation = InvocationSession(configuration: .init(
            mode: mode, voiceSkippedInOnboarding: voiceSkippedInOnboarding,
            idleTimeout: idleTimeout))
        execute(invocation.start(), synchronizeState: false)
        session = invocation
        present()
        subscribeToVoice()
        synchronize()
    }

    public func shortcutPressed() {
        guard isOpen else { return }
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
        handle(.escapePressed)
    }

    public func shutdown() async {
        guard isOpen else { return }
        close()
        microphoneTask?.cancel()
        await voice.stopListening()
        await submissionTask?.value
    }

    private func textChanged(_ text: String) {
        handle(.textChanged(text))
    }

    private func handle(_ event: InvocationEvent) {
        guard var invocation = session else { return }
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
                submit(makeTranscript(text, providerID: "keyboard"), kind: .text)
            case .submitVoice:
                if let finalVoiceTranscript {
                    submit(finalVoiceTranscript, kind: .voice)
                } else {
                    finishSubmission()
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
        microphoneTask = Task { [weak self, voice] in
            do {
                try await voice.startListening(
                    locale: "pt-BR",
                    format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
            } catch is CancellationError {
            } catch {
                await MainActor.run { [weak self] in self?.fail("Não foi possível abrir o microfone.") }
            }
            guard let self, !Task.isCancelled, isOpen else {
                await voice.stopListening()
                return
            }
        }
    }

    private func stopMicrophone() {
        microphoneTask?.cancel()
        microphoneTask = nil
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
                guard let self, case .listening = model.phase else { continue }
                model.update(phase: model.phase, mode: model.mode,
                             announcement: model.announcement,
                             audioLevel: min(max(Double(level), 0), 1))
            }
        }
        errorTask = Task { [weak self, voice] in
            for await _ in voice.errors {
                guard !Task.isCancelled else { break }
                self?.fail("A escuta foi interrompida por um erro.")
            }
        }
    }

    private func handleVoiceEvent(_ event: VoiceEvent) {
        guard isOpen else { return }
        switch event {
        case let .transcript(transcript):
            if transcript.isFinal { finalVoiceTranscript = transcript }
        case .userSpeechStarted:
            handle(.userSpeechStarted)
        case .endpointReached:
            handle(.endpointReached)
        case .bargeInDetected, .speechStarted, .speechFinished:
            break
        }
    }

    private func makeTranscript(_ text: String, providerID: String) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: providerID)
    }

    private func submit(_ transcript: Transcript, kind: InvocationInputKind) {
        finalVoiceTranscript = nil
        stopMicrophone()
        submissionTask = Task { [weak self, coordinator] in
            await coordinator.runTurn(transcript: transcript)
            guard !Task.isCancelled else { return }
            self?.handle(.submissionFinished)
        }
        model.update(phase: .submitting, mode: model.mode,
                     announcement: model.announcement, audioLevel: 0)
        _ = kind
    }

    private func finishSubmission() {
        handle(.submissionFinished)
    }

    private func synchronize() {
        guard let invocation = session else { return }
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

    private func rescheduleTimer() {
        idleTimer?.cancel()
        idleTimer = nil
        guard isOpen, let remaining = session?.remainingTimeout else { return }
        idleTimer = Task { [weak self] in
            do { try await Task.sleep(for: remaining) } catch { return }
            guard let self, var invocation = session else { return }
            let effects = invocation.checkTimeout()
            session = invocation
            execute(effects)
        }
    }

    private func close() {
        guard isOpen else { return }
        isOpen = false
        idleTimer?.cancel()
        idleTimer = nil
        voiceTask?.cancel()
        levelTask?.cancel()
        errorTask?.cancel()
        voiceTask = nil
        levelTask = nil
        errorTask = nil
        finalVoiceTranscript = nil
        model.update(phase: .hidden, mode: model.mode, announcement: nil, audioLevel: 0)
        dismiss()
    }

    private func fail(_ message: String) {
        guard isOpen else { return }
        stopMicrophone()
        close()
        onFailure(message)
    }
}
