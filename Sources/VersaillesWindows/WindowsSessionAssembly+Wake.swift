import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// What the Voice page shows of the listening for the name: its test, and what keeps it from running.
struct WindowsWakeTestSnapshot: Equatable, Sendable {
    var isTesting = false
    var canTest = false
    var test = WakeVoiceTest()
    var unavailability: WakeUnavailability?
    var downloadProgress: Double?
    var downloadProblem: WakeDownloadProblem?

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
            started: { [weak self] opensMicrophone in
                if opensMicrophone {
                    await self?.stopMicrophoneTest(forRequest: true)
                    await self?.cancelSpokenTestListening(forRequest: true)
                }
                await self?.wakeOnMain.requestStarted(opensMicrophone: opensMicrophone)
            },
            ended: { [weak self] in await self?.wakeOnMain.requestEnded(goesOn: $0, wasStopped: $1) },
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
        // A request that began meanwhile has the microphone, and tells of its own end.
        guard await !requests.isRunning else { return }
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
            unavailability: wake.status.unavailability,
            downloadProgress: wake.status.downloadProgress,
            downloadProblem: wake.status.downloadProblem
        )
    }

    /// "Tentar de novo" on the Voice page.
    @MainActor
    func retryWake() { wakeOnMain.status.tryAgain() }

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
                let local: (any OnDeviceSpeechRecognizing)? = if let test { (test as? WindowsParakeetProvider)?.onlyHere } else { self?.onDeviceSpeechToText(forWake: true) }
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
            requestAtAPause: { [weak self] in
                guard let self, let fastPath = self.stateLock.withLock({ self.fastPath }) else { return nil }
                return RequestAtAPause(fastPath: fastPath, applicationNames: { [catalog = self.catalog] in catalog.snapshot().map(\.displayName) },
                                       locale: WakeSettings.recognizerLocale())
            },
            clock: clock,
            closesMicrophoneFirst: UserDefaults.standard.bool(forKey: WakeController.closesMicrophoneFirstKey),
            tail: tail,
            knownVoiceLevel: { MicrophoneVoiceMemory().level }),
            presence: presenceForWake)

        controller.open = { [weak self, weak wake] (call: WakeActivation) in
            // Closed while it was being said: the person said no.
            if wake?.earlyCall.refuses(call) == true { return false }
            if call.goesOn == .perhaps {
                guard let self, let wake, let ticket = wake.inDoubt.begin() else { return false }
                Task { @MainActor in await self.judgeWordsInDoubt(call, ticket: ticket, wake: wake) }
                return true
            }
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
        wake.keyWatchingChanged = { [weak self] on in self?.input.setKeyWatching(on) }
        wake.hearsHere = { [weak self] in self?.hearsHere == true }
        wake.tellHow = { [weak self] in
            if let session = self?.currentSession() { await self?.tellHowToSpeakAgain(session) }
        }
        wake.tellNotListening = { [weak self, weak wake] in
            guard let self, let wake else { return }
            Task { @MainActor in
                guard await self.wakeIsAtRest(),
                      let reason = wake.notListening.reason(wake.status.unavailability, isSolvingItself: wake.status.downloadProgress != nil),
                      self.uiOverlay?.showNotice(WakeSettingsText.notListeningTitle(), WakeSettingsText.notListeningDetail(reason)) == true else { return }
                wake.notListening.wasSaid(reason)
            }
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
            if StopPhrases.endsTheConversation(request) { return true }
            guard let self, let fastPath = self.stateLock.withLock({ self.fastPath }) else { return false }
            return self.recentRequest.accepts { line in
                HeardVoice.isForTheAssistant(request, fastPath: fastPath, locale: WakeSettings.recognizerLocale(),
                                             soundPlaying: playing, lastActionLine: line,
                                             conversation: self.recentRequest.conversation,
                                             question: self.recentRequest.question())
            }
        }
        controller.mayGoOn = { [weak self] (request: String) in
            guard let self, self.hasTextModel else { return false }
            return self.recentRequest.conversation.mayGoOn(request, locale: WakeSettings.recognizerLocale())
        }
        controller.takenBack = { [weak wake] in wake?.inDoubt.takeBack() == true }
        let measuredForTest = stateLock.withLock { self.test.measured }
        controller.measure = { call in
            if let measuredForTest { return measuredForTest }
            return await VoiceInTheRoom.measure(inTheWindow: call)
        }
        controller.measureBySound = { call in
            measuredForTest ?? VoiceInTheRoom.measureBySound(inTheWindow: call)
        }
        controller.personLeft = { [weak self, weak wake] in
            wake?.inDoubt.leave()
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
        controller.isItsTargetHere = { [weak self] (request: String, measured: MeasuredVoice?) in
            await self?.isItsTargetHere(request, measured: measured) ?? false
        }
        controller.hearsCallsAgain = { [weak self] in self?.onDeviceSpeechToText() != nil }
        controller.transcripts = ShortcutTrace.transcripts
        controller.secondReader = makeSecondReader()
    }

    /// Whether what an order heard over sound is about exists here.
    func isItsTargetHere(_ request: String, measured: MeasuredVoice?) async -> Bool {
        guard let fastPath = stateLock.withLock({ self.fastPath }) else { return false }
        let target = TargetHere(applications: namedApplications(), reader: accessibility, tabs: WindowsOpenTabs(reader: accessibility),
                                secondsSinceLastKey: { [weak input] in input?.secondsSinceLastKey })
        return await HeardVoice.hasItsTarget(request, measured: measured, on: target,
                                             fastPath: fastPath, locale: WakeSettings.recognizerLocale())
    }

    @MainActor
    func makeSecondReader() -> SecondReader? {
        guard let other = WindowsSecondHearing.otherModel(
            installed: voiceModels.models.filter(voiceModels.isInstalled),
            inUse: voiceModels.inUse
        ) else { return nil }
        return SecondReader(
            prepare: { [weak self] in await self?.localEngine(for: other)?.prepareForListening() },
            read: { [weak self] sound in await self?.readAgainForWake(sound, with: other) },
            measure: { [weak self] reading in await self?.measureAgainForWake(reading, with: other) },
            actsAtOnce: { [weak self] request, calledByName in
                guard let self, let fastPath = self.stateLock.withLock({ self.fastPath }) else { return false }
                return self.recentRequest.accepts { line in
                    HeardVoice.actsAtOnce(request, calledByName: calledByName, fastPath: fastPath,
                                          locale: WakeSettings.recognizerLocale(), lastActionLine: line)
                }
            })
    }

    private func readAgainForWake(_ sound: [AudioChunk], with model: WindowsVoiceModel) async -> SecondReader.Reading? {
        guard let engine = localEngine(for: model) else { return nil }
        return await WindowsOnDeviceParakeetProvider(inference: engine).read(sound)
    }

    private func measureAgainForWake(_ reading: SecondReader.Reading, with model: WindowsVoiceModel) async -> MeasuredVoice? {
        guard let engine = localEngine(for: model) else { return nil }
        let provider = WindowsOnDeviceParakeetProvider(inference: engine)
        return await MusicFilter.shared.whoSaid(reading.text, at: reading.wordTimes, from: .wake, comparingWith: .parakeet(provider))
    }

    private func makeUnwrittenCall(_ call: WakeActivation) -> UnwrittenCall {
        let isOrder: @Sendable (String) -> Bool = { [weak self] words in
            guard let self else { return false }
            if self.recentRequest.isAnswered(byName: words) { return true }
            return self.stateLock.withLock { self.fastPath }?.isAnOrderHeardWrong(words) ?? false
        }
        let actsAtOnce: @Sendable (String) -> Bool = { [weak self] words in
            guard let self, let fastPath = self.stateLock.withLock({ self.fastPath }) else { return false }
            return HeardVoice.actsAtOnce(words, calledByName: true, fastPath: fastPath, locale: WakeSettings.recognizerLocale())
        }
        var withoutTheName: (@Sendable (Transcript) -> String?)?
        if call.isByTheSound {
            let score = call.nameScore
            let voiceBegan = call.voiceBegan
            withoutTheName = { (said: Transcript) in
                NameInTheSound.request(in: said.text, score: score, wordTimes: said.wordTimes,
                                       voiceBegan: voiceBegan, actsAtOnce: actsAtOnce)
            }
        }
        return UnwrittenCall(names: WakePhraseDetector(settings: .load(), isOrder: isOrder),
                             isInTheSound: { [tail] in tail.gaveTheCall },
                             requestWithoutTheName: withoutTheName)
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
    func judgeWordsInDoubt(_ call: WakeActivation, ticket: WordsInDoubt.Ticket, wake: WindowsWakeState) async {
        guard let request = call.request?.trimmingCharacters(in: .whitespacesAndNewlines), !request.isEmpty,
              !wake.isLate(call), !(await requests.isRunning),
              await (currentSession()?.state ?? .idle) == .idle else {
            wake.inDoubt.end(ticket)
            return
        }
        await wake.inDoubt.gone()
        let judgedEvents = EventBus()
        let built = await makeJudgedSession(events: judgedEvents) { [weak wake] in
            guard let wake else { return false }
            return await wake.inDoubt.take(ticket) { await wake.controller?.nobodyCalls() == true }
        }
        let current = built.coordinator
        let stream = await judgedEvents.subscribe()
        await current.start(monitorVoice: false)
        let isWanted = wake.inDoubt.judge(ticket, taken: { [weak self, weak wake] in
            guard let self else { return }
            let previous = self.installJudgedSession(current, called: built.called, fastPath: built.fastPath)
            if let previous { Task { await previous.stop(quietly: true) } }
            Task { await self.follow(current, afterForwardingFrom: stream) }
            self.hear(current)
            wake?.controller?.wordsInDoubtTaken()
        }, stop: { await current.stop(quietly: true) })
        guard isWanted else { return }
        let now = Date()
        var transcript = Transcript(
            id: UUID(), text: request, isFinal: true, locale: Self.speechLocale(),
            startedAt: now, updatedAt: now, providerID: "windows-wake",
            origin: call.origin, soundWhileSaid: call.soundWhileSaid,
            isJudgedRequest: call.isJudgedRequest, wordTimes: call.wordTimes)
        transcript.measured = call.measured
        transcript.goesOn = call.goesOn
        await current.runTurn(transcript: transcript)
        guard currentSession() === current else {
            wake.inDoubt.end(ticket)
            return
        }
        if await requests.isRunning {
            await requests.cameBack(goesOn: true)
        } else {
            await wake.requestEnded(goesOn: true)
        }
    }

    @MainActor
    func openWakeCall(_ call: WakeActivation) async -> Bool {
        if call.goesOn == .perhaps {
            let wake = wakeOnMain
            guard let ticket = wake.inDoubt.begin() else { return false }
            let previous = currentSession()
            await judgeWordsInDoubt(call, ticket: ticket, wake: wake)
            return currentSession() !== previous
        }
        await ensureSession()
        let requests = requests, isRunning = await requests.isRunning
        guard let session = currentSession(), await session.state == .idle, !isRunning, !wakeOnMain.isLate(call) else {
            // A request that runs brings the listening back at its own end.
            if !isRunning { wakeOnMain.controller?.requestEnded(madeRequest: false) }
            return false
        }
        if let uiHost, !uiHost.invocationGivesWay() {
            wakeOnMain.controller?.callGivenUp()
            return false
        }
        if let request = call.request?.trimmingCharacters(in: .whitespacesAndNewlines), !request.isEmpty {
            if StopPhrases.endsTheConversation(request) {
                recentRequest.forget()
                await session.dropWhichOne()
                uiHost?.hideInvocation()
                await wakeOnMain.endWindowAfterRequest()
                return true
            }
            await requests.begins(opensMicrophone: true)
            let now = Date()
            var transcript = Transcript(
                id: UUID(), text: request, isFinal: true, locale: Self.speechLocale(),
                startedAt: now, updatedAt: now, providerID: "windows-wake",
                origin: call.origin, soundWhileSaid: call.soundWhileSaid,
                isJudgedRequest: call.isJudgedRequest, wordTimes: call.wordTimes)
            transcript.measured = call.measured
            transcript.goesOn = call.goesOn
            transcript.continuesLastAction = call.continuesLastAction
            uiHost?.hideInvocation()
            await session.runTurn(transcript: transcript)
            let hasOpened = await session.lastTurnDid.hasOpened
            wakeOnMain.controller?.lastRequestOpened = hasOpened
            // "Para" ends "Which one?" too. With nothing running to stop, the window goes on.
            let stops = StopPhrases.stopsTheAssistant(request)
            if stops {
                await session.dropWhichOne()
                wakeOnMain.nothingToStop()
            }
            await requests.cameBack(goesOn: !stops)
            return true
        }
        await requests.begins(opensMicrophone: true)
        uiHost?.showInvocation(focusVoice: true)
        if call.isNotUnderstood {
            uiHost?.overlayShow(stateCode: 1, detail: appText("Não entendi o pedido. Repita só o pedido.",
                                                               "I didn't catch that. Just say the request again."))
        }
        let isByTheSound = call.isByTheSound
        let origin: RequestOrigin = isByTheSound ? .openMicrophone : .wakePhrase
        let unfinished = call.isUnfinished ? makeUnwrittenCall(call) : nil
        if let called = stateLock.withLock({ voiceState.called }) { await called.expectVoice(like: call.voiceLevel) }
        await stateLock.withLock { voiceState.called }?.press(origin: origin, isJudged: isByTheSound, unfinishedCall: unfinished) {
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
