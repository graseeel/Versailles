import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// What the Voice page shows while testing whether the app hears its name.
struct WindowsWakeTestSnapshot: Equatable, Sendable {
    var isTesting = false
    var canTest = false
    var test = WakeVoiceTest()
    var unavailability: WakeUnavailability?

    /// The Mac asks its spelling dictionary whether a word is ordinary. Windows has no
    /// equivalent shared dictionary, so only the app's own spoken vocabulary counts here.
    /// A proper name outside it may still be offered as another way to call the app.
    static func isCommonWord(_ word: String) -> Bool {
        let normalized = TextNormalizer.normalize(word)
        return WakeLexicon.standard.leadIns.contains(normalized)
            || WakeLexicon.standard.greetings.contains(normalized)
    }
}

/// The listening for the name, connected to the same session, microphone tail and pill as a request.
/// Off by default: nothing is made until `applyWake(_:)` turns it on.
extension WindowsSessionAssembly {
    /// Starts or stops the listening when the person changes the switch or one of its phrases.
    func applyWake(_ settings: WakeSettings) {
        Task { @MainActor in self.applyWakeNow(settings) }
    }

    @MainActor
    func applyWakeNow(_ settings: WakeSettings) {
        let wake = wakeOnMain
        if wake.controller == nil { connectWake(wake) }
        // Whoever turns the listening for the name off is done talking: the next request does not go on with the last one.
        if wake.chosen.isActive, !settings.isActive { recentRequest.conversation.forget() }
        wake.apply(settings)
    }

    func stopWake() {
        Task { @MainActor in self.wakeOnMain.shutdown() }
    }

    func listenForTheNameForTest() {
        applyWake(WakeSettings.load().listeningForThisRun())
    }

    /// The request of the person, told to the only one who waits for the next sentence.
    func makeRequestUnderWay() -> RequestUnderWay {
        RequestUnderWay(.init(
            started: { [weak self] in await self?.wakeOnMain.requestStarted(opensMicrophone: $0) },
            ended: { [weak self] in await self?.wakeOnMain.requestEnded(goesOn: $0) },
            isConversing: { [weak self] in self?.isConversing == true },
            isAtRest: { [weak self] in
                guard let session = self?.currentSession() else { return true }
                guard self?.isMidRequest != true else { return false }
                return await session.state == .idle
            }))
    }

    /// The person closed what listens after a request.
    @MainActor
    func endTheWindow() { wakeOnMain.endWindow() }

    /// The stop of the pill shown as soon as the name is heard: it goes, and that call opens nothing.
    @MainActor
    func closeEarlyCall() {
        guard wakeOnMain.earlyCall.isShown else { return }
        wakeOnMain.earlyCall.closed()
        uiHost?.overlayHide()
    }

    /// The voice test of the setup has the microphone for itself.
    @MainActor
    func voiceTestListens(_ listens: Bool) async {
        let wake = wakeOnMain
        if listens { wake.requestStarted(opensMicrophone: true) } else { await wake.requestEnded(goesOn: false) }
    }

    @MainActor
    func wakeStateForTest() -> (idle: Bool, problem: String?, busy: Bool, observing: Bool) {
        let wake = wakeOnMain
        return (wake.controller?.isIdle ?? true, wake.status.unavailability?.rawValue,
                wake.controller?.requestRunning ?? false, presenceForWake.isObserving)
    }

    /// V61: the voice data for a failure report. No device name and no word that was said.
    @MainActor
    func voiceForFailureReport() async -> FailureReportVoice? {
        guard let controller = wakeOnMain.controller else { return nil }
        var report = await controller.report()
        #if os(Windows)
        // The shared controller has no CoreAudio branch: Windows fills only the kind and format, never the device name.
        let microphone = MicrophoneInUse.current()
        report = FailureReportVoice(
            appleModel: nil, recognizerFailures: report.recognizerFailures,
            noise: report.noise.map(Float.init), minimum: report.minimum.map(Float.init),
            loudestVoice: report.loudestVoice.map(Float.init), microphone: microphone?.kind,
            sampleRate: microphone?.sampleRate, channels: microphone?.channels)
        #endif
        return report
    }

    @MainActor
    func setWakeTesting(_ testing: Bool) {
        let wake = wakeOnMain
        if testing, wake.controller == nil { applyWakeNow(WakeSettings.load()) }
        wake.setTesting(testing)
        updateWakeTest(wake)
    }

    /// The shortcut was pressed in the test of the name: it opens nothing, and the page says it is not needed.
    func shortcutInTheNameTest() {
        Task { @MainActor in _ = self.wakeOnMain.status.takesTheShortcut() }
    }

    @MainActor
    func wakeTestSnapshot() -> WindowsWakeTestSnapshot {
        let wake = wakeOnMain
        updateWakeTest(wake)
        let settings = WakeSettings.load()
        return WindowsWakeTestSnapshot(
            isTesting: wake.status.isTesting,
            canTest: settings.isActive && wake.status.unavailability == nil && wake.status.downloadProgress == nil,
            test: wake.voiceTest,
            unavailability: wake.status.unavailability
        )
    }

    @MainActor
    func acceptWakeTestForm(_ form: String) {
        var settings = WakeSettings.load()
        settings.setPhrases(settings.phrases + [form])
        settings.save()
        applyWakeNow(settings)
        wakeOnMain.voiceTest.settingsChanged(settings, isCommonWord: WindowsWakeTestSnapshot.isCommonWord)
    }

    @MainActor
    private func updateWakeTest(_ wake: WindowsWakeState) {
        wake.tellTheTest(.load(), isCommonWord: WindowsWakeTestSnapshot.isCommonWord)
        if let started = wake.testStarted {
            let elapsed = started.duration(to: ContinuousClock.now)
            if elapsed >= WakeVoiceTest.patience { wake.voiceTest.patienceEnded() }
            if elapsed >= WakeVoiceTest.limit { wake.setTesting(false) }
        }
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

    /// The controller for the recorded test, which adds its report timeline around the app's callbacks.
    @MainActor
    var wakeOnMainForTest: WindowsWakeState { wakeOnMain }

    @MainActor
    private var wakeOnMain: WindowsWakeState {
        if let storedWake { return storedWake }
        let made = WindowsWakeState()
        storedWake = made
        return made
    }

    @MainActor
    private func connectWake(_ wake: WindowsWakeState) {
        let clock = stateLock.withLock { test.wakeClock } ?? ContinuousWakeClock()
        let controller = WakeController(status: wake.status, environment: .init(
            makeAudio: { [weak self] in
                if let room = self?.voice.microphone as? AgentTestAudioInput {
                    return WindowsWakeAudioSource(room: room.room, tail: self?.tail)
                }
                return WindowsWakeAudioSource(tail: self?.tail)
            },
            makeRecognizer: { [weak self] in
                // A scripted one too: what it asks of the internet for a request, it never asks here.
                let test = self.flatMap { assembly in assembly.stateLock.withLock { assembly.test.recognizer } }
                let local: (any OnDeviceSpeechRecognizing)? = if let test { (test as? WindowsParakeetProvider)?.onlyHere } else { self?.onDeviceSpeechToText() }
                let chosen: any OnDeviceSpeechRecognizing = local ?? MissingOnDeviceSpeech()
                VoiceInTheRoom.compareWords(with: chosen, from: .wake)
                return WindowsWakeRecognizer(provider: chosen)
            },
            unavailability: { [weak self] locale in
                // The words come from the test, and need no model.
                if self?.stateLock.withLock({ self?.test.recognizer }) != nil { return nil }
                return await WindowsWakeRecognizer.unavailability(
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
            soundPlaying: { [playback = stateLock.withLock { test.playback }] in
                await playback?.isAnySoundPlaying() ?? CoreAudioPlaybackProbe.anotherProcessIsAudible()
            },
            isOrder: { [weak self] (words: String) in
                guard let self else { return false }
                if self.recentRequest.isAnswered(byName: words) { return true }
                let fastPath = self.stateLock.withLock({ self.fastPath })
                guard let fastPath else { return false }
                return fastPath.isAnOrderHeardWrong(words)
            },
            actsAtOnce: { [weak self] (words: String) in
                guard let self, let fastPath = self.stateLock.withLock({ self.fastPath }) else { return false }
                return HeardVoice.actsAtOnce(words, calledByName: true, fastPath: fastPath,
                                             locale: WakeSettings.recognizerLocale())
            },
            nameSound: SoundOfTheName.inTheApp(),
            clock: clock,
            closesMicrophoneFirst: UserDefaults.standard.bool(forKey: WakeController.closesMicrophoneFirstKey),
            tail: tail,
            knownVoiceLevel: { MicrophoneVoiceMemory().level }),
            presence: presenceForWake)

        controller.open = { [weak self, weak wake] (call: WakeActivation) in
            // Closed while it was being said: the person said no.
            if wake?.earlyCall.refuses(call) == true { return false }
            Task { @MainActor in await self?.openWakeCall(call) }
            return true
        }
        controller.callBegan = { [weak self] in self?.personCalled() }
        controller.callHeard = { [weak self, weak wake] (request: String?) in
            if wake?.earlyCall.shows() == true { self?.showEarlyCall(request) }
        }
        controller.callLevel = { [weak self] level in self?.uiHost?.setAudioLevel(level) }
        controller.callEnded = { [weak self, weak wake] in
            wake?.earlyCall.ended()
            self?.uiHost?.overlayHide()
        }
        controller.callHeld = { [weak self, weak wake] in
            if wake?.earlyCall.shows() == true { self?.uiHost?.overlayShow(stateCode: 1) }
        }
        wake.testChanged = { [weak self] on in self?.stateLock.withLock { self?.voiceState.testsTheName = on } }
        wake.hearsHere = { [weak self] in self?.hearsHere == true }
        wake.tellHow = { [weak self] in
            if let session = self?.currentSession() { await self?.tellHowToSpeakAgain(session) }
        }
        let pill = OpenWindowPill(status: wake.status, name: { WakeSettings.load().phrases.first },
                                  voice: { [weak self] in self?.uiHost?.setAudioLevel(Float($0)) }) { [weak self] shown in
            guard let shown else { self?.uiOverlay?.hideOpenMicrophone(); return }
            self?.uiOverlay?.showOpenMicrophone(remaining: shown.remaining, total: shown.total, face: shown.face)
        }
        wake.connect(controller) { [weak self, weak wake] until in
            pill.windowChanged(until: until, total: WakeSettings.load().followUpSeconds)
            if until == nil, let ends = wake?.windowEnds, ends <= clock.now { self?.recentRequest.forgetLine() }
            wake?.windowEnds = until
        }
        controller.isForTheAssistant = { [weak self] (request: String, playing: Bool?) in
            guard let self, let fastPath = self.stateLock.withLock({ self.fastPath }) else { return false }
            return self.recentRequest.accepts { line in
                HeardVoice.isForTheAssistant(request, fastPath: fastPath, locale: WakeSettings.recognizerLocale(),
                                             soundPlaying: playing, lastActionLine: line,
                                             conversation: self.recentRequest.conversation,
                                             question: self.recentRequest.question())
            }
        }
        controller.measure = { call in await VoiceInTheRoom.measure(inTheWindow: call) }
        controller.measureBySound = { call in VoiceInTheRoom.measureBySound(inTheWindow: call) }
        controller.personLeft = { [weak self] in
            self?.recentRequest.conversation.forget()
            Task { await self?.leaveConversation() }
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
    }

    @MainActor
    public func refreshWake() {
        wakeOnMain.controller?.refresh()
    }

    @MainActor
    func wakeRequestIsTyped() {
        wakeOnMain.controller?.requestIsTyped()
    }

    @MainActor
    func wakeRequestMicrophoneNotNeeded() {
        wakeOnMain.controller?.requestMicrophoneNotNeeded()
    }

    @MainActor
    func openWakeCall(_ call: WakeActivation) async -> Bool {
        await ensureSession()
        let requests = requests, isRunning = await requests.isRunning
        guard let session = currentSession(), await session.state == .idle, !isRunning, !wakeOnMain.isLate(call) else {
            // A request that runs brings the listening back at its own end.
            if !isRunning { wakeOnMain.controller?.requestEnded(madeRequest: false) }
            return false
        }
        if let request = call.request?.trimmingCharacters(in: .whitespacesAndNewlines), !request.isEmpty {
            await requests.begins(opensMicrophone: true)
            let now = Date()
            var transcript = Transcript(
                id: UUID(), text: request, isFinal: true, locale: Self.speechLocale(),
                startedAt: now, updatedAt: now, providerID: "windows-wake",
                origin: call.origin, soundWhileSaid: call.soundWhileSaid,
                isJudgedRequest: call.isJudgedRequest, wordTimes: call.wordTimes)
            transcript.measured = call.measured
            transcript.goesOn = call.goesOn
            uiHost?.hideInvocation()
            await session.runTurn(transcript: transcript)
            // "Para" ends "Which one?" too, and the window, with nothing running to stop.
            let stops = StopPhrases.stopsTheAssistant(request)
            if stops { await session.dropWhichOne() }
            await requests.cameBack(goesOn: !stops)
            return true
        }
        await requests.begins(opensMicrophone: true)
        uiHost?.showInvocation(focusVoice: true)
        if let called = stateLock.withLock({ voiceState.called }) { await called.expectVoice(like: call.voiceLevel) }
        await stateLock.withLock { voiceState.called }?.press(origin: .wakePhrase) {
            await session.beginListening(locale: Self.speechLocale())
        }
        await requests.cameBack(goesOn: false)
        return true
    }

    private func showEarlyCall(_ request: String?) {
        uiHost?.overlayShow(
            stateCode: 1,
            detail: request?.isEmpty == false ? request : appText("Pode falar", "You can speak"))
    }
}
