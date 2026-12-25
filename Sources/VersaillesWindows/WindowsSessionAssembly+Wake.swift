import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// The listening for the name, connected to the same session, microphone tail and pill as a request.
/// Off by default: nothing is made until `applyWake(_:)` turns it on.
extension WindowsSessionAssembly {
    /// Starts or stops the listening when the person changes the switch or one of its phrases.
    func applyWake(_ settings: WakeSettings) {
        Task { @MainActor in
            self.applyWakeNow(settings)
            // "Keep listening after a request" is one of them: turned off, a microphone it left open closes now.
            await self.followUpChanged()
        }
    }

    @MainActor
    func applyWakeNow(_ settings: WakeSettings) {
        let wake = wakeOnMain
        if wake.controller == nil { wake.controller = makeWakeController(status: wake.status) }
        wake.status.settingsChanged(settings)
    }

    func stopWake() {
        Task { @MainActor in
            self.wakeOnMain.controller?.shutdown()
            self.wakeOnMain.watching?.cancel()
        }
    }

    func listenForTheNameForTest() {
        applyWake(WakeSettings.load().listeningForThisRun())
    }

    /// Done when it returns, and before the microphone opens: what is heard before this moment is taken for somebody else's.
    @MainActor
    func wakeRequestStarted(opensMicrophone: Bool) {
        wakeOnMain.controller?.requestStarted(opensMicrophone: opensMicrophone)
    }

    @MainActor
    func wakeStateForTest() -> (idle: Bool, problem: String?, busy: Bool, observing: Bool) {
        let wake = wakeOnMain
        return (wake.controller?.isIdle ?? true, wake.status.unavailability?.rawValue,
                wake.controller?.requestRunning ?? false, presenceForWake.isObserving)
    }

    @MainActor
    func wakeListeningProblem() -> String? {
        let settings = WakeSettings.load()
        if settings.phrases.isEmpty { return "no name to be called by in this app's settings" }
        if let reason = wakeOnMain.status.unavailability {
            return "the listening for the name cannot run: \(reason.rawValue)"
        }
        return nil
    }

    @MainActor
    func wakeIsAtRest() async -> Bool {
        guard !isConversing else { return false }
        if let session = currentSession(), await session.state != .idle { return false }
        return await wakeOnMain.controller?.isBusy != true
    }

    @MainActor
    fileprivate var wakeOnMain: WindowsWakeState {
        if let storedWake { return storedWake }
        let made = WindowsWakeState()
        storedWake = made
        return made
    }

    @MainActor
    private func makeWakeController(status: WakeStatusModel) -> WakeController {
        let controller = WakeController(status: status, environment: .init(
            makeAudio: { [weak self] in
                if let room = self?.voice.microphone as? AgentTestAudioInput {
                    return WindowsWakeAudioSource(room: room.room, tail: self?.tail)
                }
                return WindowsWakeAudioSource(tail: self?.tail)
            },
            makeRecognizer: { [weak self] in
                if let self, let test = self.stateLock.withLock({ self.test.recognizer }) {
                    return WindowsWakeRecognizer(provider: LocalSpeechForTest(base: test))
                }
                if let local = self?.onDeviceSpeechToText() {
                    return WindowsWakeRecognizer(provider: local)
                }
                return WindowsWakeRecognizer(provider: MissingOnDeviceSpeech())
            },
            unavailability: { [weak self] locale in
                await WindowsWakeRecognizer.unavailability(
                    locale: locale,
                    models: self?.voiceModels ?? WindowsVoiceModels(),
                    mayOpenMicrophone: { WindowsPermissionsProvider.microphoneMayOpen() },
                    opensMicrophone: self?.voice.microphone is AgentTestAudioInput == false)
            },
            requestMicrophoneOpened: { [weak self] in
                guard let microphone = self?.microphone else { return }
                for await _ in microphone.level { return }
            },
            assistantIsSpeaking: { [weak self] in await self?.speakers.isPlaying ?? false },
            soundPlaying: { CoreAudioPlaybackProbe.anotherProcessIsAudible() },
            isOrder: { [weak self] (words: String) in
                guard let self else { return false }
                let fastPath = self.stateLock.withLock({ self.fastPath })
                guard let fastPath else { return false }
                return fastPath.isAnOrderHeardWrong(words)
            },
            nameSound: SoundOfTheName.inTheApp(),
            tail: tail,
            knownVoiceLevel: { MicrophoneVoiceMemory().level }),
            presence: presenceForWake)

        controller.open = { [weak self] (call: WakeActivation) in
            Task { @MainActor in await self?.openWakeCall(call) }
            return true
        }
        controller.callHeard = { [weak self] request in self?.showEarlyCall(request) }
        controller.callLevel = { [weak self] level in self?.uiHost?.setAudioLevel(level) }
        controller.callEnded = { [weak self] in self?.uiHost?.overlayHide() }
        controller.callHeld = { [weak self] in self?.uiHost?.overlayShow(stateCode: 1) }
        controller.windowChanged = { [weak self] (until: ContinuousClock.Instant?) in
            guard let self else { return }
            if until == nil { self.uiHost?.overlayHide() }
            else { self.uiHost?.overlayShow(stateCode: 1, detail: appText("Pode continuar a falar", "You can keep talking")) }
        }
        controller.isForTheAssistant = { [weak self] (request: String, playing: Bool?) in
            self?.isForTheConversation(request, soundPlaying: playing ?? true) ?? false
        }
        controller.passesWhenNobodyCanTell = { [weak self] (request: String) in
            guard let self else { return false }
            let fastPath = self.stateLock.withLock({ self.fastPath })
            guard let fastPath else { return false }
            return HeardVoice.opensOrClosesByName(request, fastPath: fastPath, locale: WakeSettings.recognizerLocale())
        }
        controller.isNamedInFront = { [weak self] (request: String) in
            guard let reader = self?.accessibility else { return false }
            return await NamedInFront.isNamed(request, by: reader)
        }
        controller.hearsCallsAgain = { [weak self] in self?.onDeviceSpeechToText() != nil }
        return controller
    }

    @MainActor
    func openWakeCall(_ call: WakeActivation) async -> Bool {
        await ensureSession()
        guard let session = currentSession(), await session.state == .idle else {
            wakeOnMain.controller?.requestEnded(madeRequest: false)
            return false
        }
        if let request = call.request?.trimmingCharacters(in: .whitespacesAndNewlines), !request.isEmpty {
            wakeOnMain.controller?.requestStarted(opensMicrophone: true)
            let now = Date()
            var transcript = Transcript(
                id: UUID(), text: request, isFinal: true, locale: Self.speechLocale(),
                startedAt: now, updatedAt: now, providerID: "windows-wake",
                origin: call.origin, soundWhileSaid: call.soundWhileSaid,
                isJudgedRequest: call.isJudgedRequest, wordTimes: call.wordTimes)
            transcript.measured = call.measured
            transcript.goesOn = call.goesOn
            watchWakeTurn(session: session)
            uiHost?.hideInvocation()
            await session.runTurn(transcript: transcript)
            return true
        }
        wakeOnMain.controller?.requestStarted(opensMicrophone: true)
        uiHost?.showInvocation(focusVoice: true)
        watchWakeTurn(session: session)
        await session.beginListening(locale: Self.speechLocale())
        return true
    }

    func watchWakeTurn(session: SessionCoordinator?) {
        guard let session else { return }
        Task { @MainActor in
            self.wakeOnMain.watching?.cancel()
            self.wakeOnMain.watching = Task {
                for await event in await session.subscribeTiming() {
                    guard event.stage == .turnFinished else { continue }
                    await MainActor.run {
                        self.wakeOnMain.controller?.requestEnded(madeRequest: true)
                    }
                    break
                }
            }
        }
    }

    private func showEarlyCall(_ request: String?) {
        uiHost?.overlayShow(
            stateCode: 1,
            detail: request?.isEmpty == false ? request : appText("Pode falar", "You can speak"))
    }
}

/// A scripted recognizer of an agent test, explicitly local: it has no internet reserve in this path.
struct LocalSpeechForTest: OnDeviceSpeechRecognizing {
    let base: any SpeechToTextProvider
    var id: ProviderID { base.id }
    var kind: ProviderKind { base.kind }
    var displayName: String { base.displayName }
    var capabilities: Set<Capability> { base.capabilities }

    func supportedLocales() async -> [String] { await base.supportedLocales() }
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        try await base.makeSession(locale: locale, format: format)
    }
}

@MainActor
final class WindowsWakeState {
    let status = WakeStatusModel()
    var controller: WakeController?
    var watching: Task<Void, Never>?
}
