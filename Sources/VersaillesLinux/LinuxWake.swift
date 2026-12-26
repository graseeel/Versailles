import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

// Called by the name.
extension WindowsSessionAssembly {
    /// Between requests. It shows itself, so it needs somewhere to.
    func listenForTheName(showingOn uiHost: WindowsUIHost) -> NameListening {
        let tail = tail
        return NameListening(app: .init(
            recognizer: { [weak self] in
                guard self?.parakeetInUse() != nil else { return nil }
                // Whichever is in use when somebody speaks.
                return SpeechProviderWakeRecognizer(provider: WindowsParakeetProvider(hear: { [weak self] in
                    guard let engine = self?.parakeetInUse() else { throw VersaillesError.providerUnavailable("No voice model") }
                    return try await engine.read($0)
                }, reserve: nil), isOnDevice: true)
            },
            microphone: { NameMicrophone(tail: tail) },
            soundPlaying: { CoreAudioPlaybackProbe.anotherProcessIsAudible() },
            whoSaid: { [weak self] in await self?.whoSaid([$0.phrase, $0.request].compactMap { $0 }.joined(separator: " "), at: $0.wordTimes) },
            isOrder: { [weak self, recentRequest] in
                recentRequest.isAnswered(byName: $0) || self?.stateLock.withLock { self?.fastPath }?.isAnOrderHeardWrong($0) == true
            },
            nameSound: SoundOfTheName.inTheApp(),
            actsAtOnce: { [weak self] in
                guard let self, let local = stateLock.withLock({ self.fastPath }) else { return false }
                return HeardVoice.actsAtOnce($0, calledByName: true, fastPath: local, locale: WakeSettings.recognizerLocale())
            },
            show: { [weak self] in
                // A browser builds its page only when asked: by the end of the sentence it is there.
                self?.personCalled()
                uiHost.overlayShow(stateCode: WindowsOverlay.stateCode(for: .listening), detail: $0)
            },
            level: { uiHost.setAudioLevel($0) },
            hide: { [weak self] in Task { if await self?.currentSession()?.state == .idle { uiHost.overlayHide() } } },
            open: { [weak self] in await self?.called($0) ?? false },
            isResting: { [weak self] in await self?.isResting() ?? true },
            requestMicrophoneOpened: { [microphone] in for await _ in microphone.level { return } }), tail: tail)
    }

    /// Somebody said the name. With a request it is done, and otherwise listened to. False: something else goes on.
    func called(_ call: WakeActivation) async -> Bool {
        await ensureSession()
        guard call.phrase != nil || call.isByTheSound, let session = currentSession(), let voice = stateLock.withLock({ calledVoice }) else { return false }
        guard await isResting() else { return false }
        guard let request = call.request, !request.isEmpty else {
            voice.press(by: call.origin)
            // They went on talking and none of it was written: the microphone of the request hears it again. Not with a name that
            // was written as something else, which would be part of the request.
            if call.isUnfinished, !call.isByTheSound, tail.offersACall { tail.hearTheCallAgain() }
            await session.beginListening(locale: nil)
            return true
        }
        voice.converse()
        let now = Date()
        var transcript = Transcript(id: UUID(), text: request, isFinal: true, locale: Self.speechLocale(), startedAt: now, updatedAt: now,
                                    providerID: "windows-parakeet", origin: call.origin, soundWhileSaid: call.soundWhileSaid,
                                    isJudgedRequest: call.isByTheSound)
        transcript.wordTimes = call.wordTimes
        transcript.measured = call.measured
        await session.runTurn(transcript: transcript)
        return true
    }

    func isResting() async -> Bool {
        guard let session = currentSession() else { return true }
        let state = await session.state, isReadingAloud = await session.isReadingAloud
        return [.idle, .interrupted, .error].contains(state) || isReadingAloud
    }

    /// "Manter a voz sempre pronta" or "Acionar pela voz" changed.
    func voiceSettingsChanged() async {
        if let parakeet = parakeetInUse() {
            if VoiceModelResidency.keepVoiceModelLoaded() || WakeSettings.load().isActive { parakeet.prepare() } else { parakeet.mayLeave() }
        }
        await names?.apply()
    }
}
