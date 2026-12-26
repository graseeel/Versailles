import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// Stand-in `SpeechToTextProvider` used when no transcription provider is
/// configured: the pipeline builds and text turns work, while `startListening`
/// fails with the named `VoiceProblem` instead of trapping or saying something generic.
public struct UnavailableSpeechToTextProvider: SpeechToTextProvider {
    public let id = ProviderID(rawValue: "windows-unavailable-stt")
    public let kind: ProviderKind = .speechToText
    public let displayName = appText("Reconhecimento de voz indisponível", "Speech recognition unavailable")
    public let capabilities: Set<Capability> = [.speechToText]

    public init() {}

    public func supportedLocales() async -> [String] { [] }

    public func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        throw VoiceProblem.noVoiceChosen
    }
}

// The voice: what hears, what speaks, and when the microphone opens and closes.
extension WindowsSessionAssembly {
    /// The microphone, the speakers and the sound of the computer, one of each for every session.
    struct VoicePorts {
        /// The device, or the recording of a test (`WindowsAgentTest`): then no device is ever opened.
        let microphone: any AudioInput
        let tail: MicrophoneTail
        let listening: SharedMicrophone
        let speakers = WindowsAudioOutput()
        let assistantSpeakers: AssistantSpeakers
        /// Lowers the sound of the computer while the person speaks, and gives it back.
        let volume = ListeningVolume()
        let models: WindowsVoiceModels

        init(microphone: any AudioInput, models: WindowsVoiceModels) {
            (self.microphone, self.models) = (microphone, models)
            // A recording is always there, and comes with no delay.
            let device = microphone as? WindowsAudioInput
            tail = MicrophoneTail(
                now: { WindowsAudioInput.hostTimeNanos() },
                latency: { device?.latency ?? .zero },
                soundPlaying: { await CoreAudioPlaybackProbe().isAnySoundPlaying() }
            )
            // A recording goes on as it came, like the Mac's: the filter takes out what this computer plays, and a
            // recording has none of it. Who spoke is still told by what plays meanwhile (`hearsARecording` below).
            let throughTheFilter: any AudioInput = device != nil
                ? WindowsFilteredMicrophone(microphone, readsAReply: { [tail] in tail.isHearingTheAssistant }) : microphone
            listening = SharedMicrophone(throughTheFilter, tail: tail, mayOpen: { device?.isThere ?? true })
            assistantSpeakers = AssistantSpeakers(speakers, tail: tail)
            if device == nil { VoiceInTheRoom.hearsARecording(true) }
        }
    }

    /// What the voice keeps from one session to the next. Under `stateLock`.
    struct VoiceState {
        var called: CalledVoiceIO?
        /// There is a recognizer for what the person says.
        var canListen: Bool
        var speechToText: (any SpeechToTextProvider)?
        var parakeet: WindowsParakeet?
        /// V27: the other local model, only while two different ones are installed.
        var secondParakeet: WindowsParakeet?
        var silentMode = SilentReplies.isOn()
        /// Goes on listening after a request, while there is a session.
        var following: Task<Void, Never>?
        /// Forwards events from an accepted judged session's bus onto `eventBus`.
        var forwarding: Task<Void, Never>?
        /// What the session last said it was doing.
        var session = AgentState.idle
        /// What was said holding the shortcut is over and not yet text.
        var waitsForWords = false
        /// Active spoken-test pipeline on step 6 of the setup.
        var spokenTestCapture: SpokenTestCapture?
        /// Bumped on every spoken-test start, finish and cancel so an in-flight start cannot outlive a cancel.
        var spokenTestGeneration: UInt64 = 0
        /// Active microphone level preview capture in Voice settings or step 3 of the setup.
        var microphoneTestCapture: MicrophoneTestCapture?
        /// Bumped on every microphone-test start and stop so an in-flight start cannot outlive a stop.
        var microphoneTestGeneration: UInt64 = 0
        /// Reads `CalledVoiceIO` for the session. The Mac panel does this, so the coordinator starts with `monitorVoice: false`.
        var hearing: Task<Void, Never>?
        /// The recognizer is on this computer, and knows the person's language: it may hear what nobody asked to be heard.
        var hearsHere = false
        /// The request of the person that runs, whatever the session.
        var requests: RequestUnderWay?
        var conversation: OpenConversation?
        /// "Sim", "não" and "para" are understood on this computer.
        var hearsAnswers = false
        /// "Testar se ele me ouve" runs, for the thread of the keys.
        var testsTheName = false
        /// The keys that open the bar, as they are written.
        var shortcut: String?
        /// Whoever counts how long the microphone waits.
        var hearsForTheBar: (@Sendable (VoiceEvent) -> Void)?
        /// Whoever closes what waits for a request when the person clicks in another app.
        var clickedElsewhere: (@Sendable () -> Void)?
        /// Ends the answer being said, before the session that asked goes.
        var settlesTheAnswer: (@Sendable () async -> Void)?

        /// The person may call before the first session is ready, which tells it for sure.
        init(models: WindowsVoiceModels, configurationStore: ConfigurationStore) {
            canListen = models.inUse != nil
                || (try? configurationStore.load()).flatMap(WindowsProviderForm.speech)?.enabled == true
        }
    }

    public var microphone: any AudioInput { voice.microphone }
    public var listening: SharedMicrophone { voice.listening }
    public var tail: MicrophoneTail { voice.tail }
    public var speakers: WindowsAudioOutput { voice.speakers }
    var voiceModels: WindowsVoiceModels { voice.models }

    // MARK: - In a session

    func connectVoice(to dependencies: inout SessionCoordinator.Dependencies) {
        let test = stateLock.withLock { self.test }
        dependencies.mediaPlayback = test.playback ?? CoreAudioPlaybackProbe()
        dependencies.voiceFailureMessage = { [weak self] error in
            guard let self else { return nil }
            guard let trouble = self.voiceTrouble(for: error) else {
                // The recognizer of this computer failed while it waited, and no other one takes its place then.
                let called = self.stateLock.withLock { self.voiceState.called }
                return called?.hearsAnybody == true ? Self.howToSpeakAgain() : nil
            }
            self.lastVoiceTrouble.keep(trouble)
            return trouble.why
        }
        dependencies.measureVoice = { words, times in
            if let measured = test.measured { return measured }
            return await VoiceInTheRoom.measure(words, at: times)
        }
        // The same microphone as the request, only for "para", the answer to a question, and a long scroll.
        // Recognition stays on this computer: a cloud recognizer cannot serve `StopOnlyListener`. As on the Mac,
        // it opens only when the person already allowed the real microphone; a recording is always there.
        let realMicrophone = microphone is WindowsAudioInput
        let recognizer = answersRecognizer()
        stateLock.withLock { voiceState.hearsAnswers = recognizer != nil }
        if let recognizer {
            dependencies.stopListener = StopOnlyListener(
                audioInput: listening.commands, recognizer: recognizer,
                mayOpenMicrophone: { !realMicrophone || !WindowsPermissionsProvider.isMicrophoneConsentDenied() },
                names: { WakePhraseDetector(settings: .load()) }, diagnostics: { WindowsTrace.log($0) },
                hostTime: { WindowsAudioInput.hostTimeNanos() }, onCommand: { [tail] in tail.begin() })
        }
        // PORT: `mayTakeWordsInDoubt` is passed per judged session in `WindowsSessionAssembly+Wake.swift`.
    }

    /// The same `VoiceTrouble` Settings already keeps: why the voice failed, in the words of the pill.
    public func voiceTrouble(for error: any Error, preferredLanguages: [String] = Locale.preferredLanguages) -> VoiceTrouble? {
        guard let why = describeVoiceFailure(error, preferredLanguages: preferredLanguages) else { return nil }
        return VoiceTrouble(why, isTheMicrophone: Self.isMicrophoneFailure(error))
    }

    /// Plain-language failure message for voice and microphone errors (replaces generic "Listening was interrupted.").
    public func describeVoiceFailure(_ error: any Error, preferredLanguages: [String] = Locale.preferredLanguages) -> String? {
        if let micError = error as? WindowsMicrophoneError {
            return micError.userMessage(preferredLanguages: preferredLanguages)
        }
        if let problem = error as? VoiceProblem {
            return problem.message(preferredLanguages: preferredLanguages, on: .windows)
        }
        if let versailles = error as? VersaillesError {
            switch versailles {
            case .permissionDenied(.microphone):
                return VoiceProblem.permissionMissing(.microphone).message(preferredLanguages: preferredLanguages, on: .windows)
            case let .system(operation, code) where operation == "audio.input" || operation == "audio.input.start":
                if code == WindowsAudioInput.noSoundErrorCode {
                    return WindowsMicrophoneError.noSound.userMessage(preferredLanguages: preferredLanguages)
                }
                let circumstances = MicrophoneCircumstances.current(
                    errorCode: code,
                    permissionsDenied: WindowsPermissionsProvider.isMicrophoneConsentDenied()
                )
                return circumstances.message(preferredLanguages: preferredLanguages, on: .windows)
            default:
                return nil
            }
        }
        return nil
    }

    private static func isMicrophoneFailure(_ error: any Error) -> Bool {
        if error is WindowsMicrophoneError { return true }
        if let problem = error as? VoiceProblem, case .permissionMissing(.microphone) = problem { return true }
        if let versailles = error as? VersaillesError {
            switch versailles {
            case .permissionDenied(.microphone): return true
            case let .system(operation, _) where operation == "audio.input" || operation == "audio.input.start":
                return true
            default: return false
            }
        }
        return false
    }

    func connectVoice(to configuration: inout SessionCoordinatorConfiguration) {
        configuration.defaultLocale = Self.speechLocale()
        stateLock.withLock {
            configuration.silentMode = voiceState.silentMode || test.silent
            // The microphone of a question opens by itself. With nobody on this computer to hear it, the question stays written.
            configuration.reopenListeningOnAsk = voiceState.hearsHere
            configuration.answerShortcut = voiceState.hearsAnswers ? voiceState.shortcut : nil
        }
    }

    func makeVoice(registry: ProviderRegistry, voiceMemory: MicrophoneVoiceMemory? = nil, install: Bool = true) async -> CalledVoiceIO {
        let test = stateLock.withLock { self.test }
        let elsewhere = await registry.speechToTextProvider()
        let local = localSpeechToText(reserve: elsewhere)
        let speechToText = test.recognizer ?? local?.request ?? (test.hearsOnThisComputer ? nil : elsewhere) ?? UnavailableSpeechToTextProvider()
        if install { VoiceInTheRoom.compareWords(with: speechToText) }
        // For the test as for the app: whoever may ask the internet hears only the request.
        let onlyHere: (any OnDeviceSpeechRecognizing)? = test.recognizer == nil ? local?.waiting : (test.recognizer as? WindowsParakeetProvider)?.onlyHere
        let here = WindowsParakeetProvider.knows(Self.speechLocale()) ? onlyHere : nil
        let chosenVoice = await registry.textToSpeechProvider()
        let textToSpeech = test.textToSpeech ?? chosenVoice ?? WindowsTextToSpeechProvider()
        let memory = voiceMemory ?? MicrophoneVoiceMemory()
        let called = CalledVoiceIO(VoicePipeline(dependencies: .init(
            audioInput: listening.requests,
            speechToText: OnlyTheRequestLeaves(asked: speechToText, waiting: here),
            textToSpeech: textToSpeech,
            audioOutput: voice.assistantSpeakers,
            hostTime: { WindowsAudioInput.hostTimeNanos() },
            releasedAt: { [tail] in tail.releasedAt },
            voiceHeard: { [weak self] level in
                // A recording says nothing of the microphone of this computer.
                guard self?.voice.microphone is AgentTestAudioInput == false else { return }
                memory.learn(level)
            }
        )), soundPlaying: { CoreAudioPlaybackProbe.anotherProcessIsAudible() != false },
            isRequest: { [weak self, accessibility] words, soundPlaying in
                if self?.isForTheConversation(words, soundPlaying: soundPlaying) == true { return true }
                // As the Mac's open window: what that rule refused may be written on something to click in front.
                guard !soundPlaying else { return false }
                return await Self.answers(before: { try? await Task.sleep(for: .milliseconds(250)) }) {
                    await NamedInFront.isNamed(words, by: accessibility)
                }
            },
            isForeign: { HeardLanguage.isForeign($0) }, measure: { heard in
                guard let times = heard.wordTimes, !times.isEmpty else { return nil }
                if let measured = test.measured { return measured }
                return await VoiceInTheRoom.measure(heard.text, at: times)
            },
            isItsTargetHere: { [weak self] words, measured in
                await self?.isItsTargetHere(words, measured: measured) ?? false
            },
            wordsCount: { [uiHost] in uiHost?.invocationGivesWay() ?? true }, heard: test.heard,
            soundHint: { [weak self] words in
                guard let self, let fastPath = self.stateLock.withLock({ self.fastPath }) else { return nil }
                return WindowsSoundHint.text(for: words, fastPath: fastPath, locale: Self.speechLocale(),
                                             shortcut: WindowsSoundHint.shortcutName(), lastActionLine: self.recentRequest.line())
            }, showSoundHint: { [weak self] hint in
                _ = self?.uiOverlay?.showNotice("", hint)
            })
        if install {
            stateLock.withLock {
                voiceState.called = called
                voiceState.canListen = !(speechToText is UnavailableSpeechToTextProvider)
                voiceState.hearsHere = here != nil
                voiceState.speechToText = speechToText is UnavailableSpeechToTextProvider ? nil : speechToText
            }
        }
        return called
    }

    /// Starts loading the chosen recognizer while the person presses the shortcut and speaks.
    func prepareVoiceForListening() async {
        var speech = stateLock.withLock { voiceState.speechToText }
        if speech == nil {
            let test = stateLock.withLock { self.test }
            let elsewhere = await buildRegistry().speechToTextProvider()
            speech = test.recognizer ?? localSpeechToText(reserve: elsewhere)?.request ?? (test.hearsOnThisComputer ? nil : elsewhere)
            if let speech { stateLock.withLock { voiceState.speechToText = speech } }
        }
        await (speech as? any SpeechPrewarming)?.prepareForListening(locale: Self.speechLocale())
    }

    /// The model chosen for this computer, in front of the recognizer from Settings if there is one. With none in use,
    /// it leaves the memory.
    /// `waiting` is the same with nobody outside this computer, for what the person did not ask to be heard.
    private func localSpeechToText(reserve: (any SpeechToTextProvider)?) -> (request: any SpeechToTextProvider, waiting: any OnDeviceSpeechRecognizing)? {
        let onlyHere = stateLock.withLock { test.hearsOnThisComputer }
        guard let model = voiceModels.inUse, let engine = localEngine() else { return nil }
        let first = WindowsParakeetProvider(inference: engine, reserve: onlyHere ? nil : reserve), installed = voiceModels.models.filter(voiceModels.isInstalled)
        func pair(_ first: any SpeechToTextProvider) -> any SpeechToTextProvider {
            WindowsSecondHearing.provider(first: first, firstModel: model, installed: installed,
                fastPath: { [weak self] in self?.stateLock.withLock { self?.fastPath } },
                recentLine: { [weak self] in self?.recentRequest.line() },
                makeEngine: { [weak self] in self?.localEngine(for: $0) })
        }
        return (pair(first), WindowsSecondHearing.OnlyHere(first.onlyHere, pair: pair))
    }

    /// Local-only recognizer for wake listening, "pare" and open conversation (V22b): never sends audio to the internet.
    func onDeviceSpeechToText(forWake: Bool = false) -> (any OnDeviceSpeechRecognizing)? {
        localEngine().map {
            forWake ? WindowsWakeRecognizer.onDeviceProvider(inference: $0) : WindowsOnDeviceParakeetProvider(inference: $0)
        }
    }

    /// Who understands "sim", "não" and "para", whoever hears the requests. Nobody rather than somebody on the internet.
    private func answersRecognizer() -> (any OnDeviceSpeechRecognizing)? {
        stateLock.withLock { test.stopRecognizer } ?? onDeviceSpeechToText()
    }

    /// Applies a change to "Keep voice always ready" to the loaded engine immediately.
    func voiceResidencyChanged() {
        let engines = stateLock.withLock { (voiceState.parakeet, voiceState.secondParakeet) }
        engines.0?.residencyChanged()
        engines.1?.residencyChanged()
    }

    /// The model in use; a test with a recording hears with any that is installed.
    private func localEngine() -> WindowsParakeet? {
        let onlyHere = stateLock.withLock { test.hearsOnThisComputer }
        let model = voiceModels.inUse ?? (onlyHere ? voiceModels.models.first(where: voiceModels.isInstalled) : nil)
        guard let model else {
            stateLock.withLock { voiceState.parakeet = nil }
            return nil
        }
        return localEngine(for: model, second: false)
    }

    /// One engine for each model folder. The second is kept apart so changing the chosen model never loads the wrong pair.
    func localEngine(for model: WindowsVoiceModel, second: Bool = true) -> WindowsParakeet? {
        guard let folder = voiceModels.folder(of: model) else { return nil }
        return stateLock.withLock { () -> WindowsParakeet in
            let cached = second ? voiceState.secondParakeet : voiceState.parakeet
            let engine = cached.flatMap { $0.folder == folder && !$0.didFailToLoad ? $0 : nil }
                ?? WindowsParakeet(folder: folder,
                                   verify: { WindowsVoiceModels.hasValidFiles(of: model, in: folder) },
                                   onLoadFailed: { [weak self] in
                                       guard let self else { return }
                                       Task { await self.voiceModels.markDamaged(folder: folder) }
                                   })
            if second { voiceState.secondParakeet = engine } else { voiceState.parakeet = engine }
            return engine
        }
    }

    /// Goes on listening after each request of `coordinator`, for what the person says next.
    /// `afterForwardingFrom`: starts forwarding an accepted judged session's bus onto `eventBus` only after subscribing here,
    /// so every subscriber (including `follow`) sees each event once and in order.
    func follow(_ coordinator: SessionCoordinator, afterForwardingFrom source: AsyncStream<AgentEvent>? = nil) async {
        voice.volume.recover()
        let events = await eventBus.subscribe()
        guard currentSession() == nil || currentSession() === coordinator else { return }
        let (before, beforeForwarding, called) = stateLock.withLock { (voiceState.following, voiceState.forwarding, voiceState.called) }
        before?.cancel()
        beforeForwarding?.cancel()
        noteSession(.stateChanged(.idle))
        let requests = requests
        let conversation = called.map { openConversation(over: $0, coordinator, requests) }
        if let called, let conversation { await actBeforeTheEnd(of: coordinator, over: called, conversation, requests) }
        let log = stateLock.withLock { test.log } ?? { WindowsTrace.log($0) }
        let following = Task { [weak self] in
            for await event in events {
                if let line = WindowsTrace.line(of: event) { log(line) }
                self?.noteSession(event)
                // Between the parts of a sentence it rests and listens again, and the request goes on. Its end is told apart.
                if case let .stateChanged(state) = event, [.idle, .listening].contains(state), called?.isMidRequest == true { continue }
                // In this order: whether the conversation goes on is known by then.
                await conversation?.handle(event)
                await requests.handle(event)
            }
            await conversation?.end()
            called?.live = nil
        }
        let forwarding = source.map { source in
            Task { [eventBus] in
                for await event in source {
                    guard !Task.isCancelled else { break }
                    await eventBus.publish(event)
                }
            }
        }
        stateLock.withLock {
            voiceState.following = following
            voiceState.forwarding = forwarding
            voiceState.conversation = conversation
        }
    }

    /// The coordinator does not read the request microphone (`monitorVoice: false`), so the answer microphone can open.
    func hear(_ coordinator: SessionCoordinator) {
        let (before, called) = stateLock.withLock { (voiceState.hearing, voiceState.called) }
        before?.cancel()
        guard let called else { return }
        called.answers(.init(pending: { await coordinator.pendingQuestion }, isAnswer: { await coordinator.isAnswer($0) }))
        let hearing = Task { [weak self] in
            for await event in called.events {
                if case let .transcript(words) = event, words.isFinal, called.isConversing, StopPhrases.endsTheConversation(words.text) {
                    await self?.endConversation(by: .voice)
                } else if case let .transcript(words) = event, words.isFinal, called.wasTaken(words) {
                    // It ran while it was said (`WindowsLiveSpeech`).
                } else if case let .transcript(words) = event, words.isFinal, let question = called.question(of: words) {
                    // The question may be gone when they get here: an answer is then nobody's, and no request.
                    await coordinator.handleAnswer(words, to: question)
                } else if case let .transcript(words) = event, words.isFinal, called.wasOverAReply(words), StopPhrases.stopsTheAssistant(words.text) {
                    // Said to the voice that was reading, and not to the music that plays.
                    await coordinator.interrupt(source: .voice, keepsMicrophone: called.isConversing && self?.hearsHere == true)
                } else if case let .transcript(words) = event, words.isFinal, StopPhrases.stopsTheAssistant(words.text),
                          await self?.isBetweenRequests(coordinator) == true {
                    // Nothing runs, so there is nothing to stop, and the conversation listens on.
                } else {
                    await coordinator.handleVoiceEvent(event)
                }
                if case let .transcript(words) = event, words.isFinal { await called.live?.handedOver() }
                // "Para" ends "Which one?" too, with nothing running to stop.
                if case let .transcript(words) = event, words.isFinal, StopPhrases.stopsTheAssistant(words.text) { await coordinator.dropWhichOne() }
                self?.stateLock.withLock { self?.voiceState.hearsForTheBar }?(event)
            }
        }
        stateLock.withLock { voiceState.hearing = hearing }
    }

    /// No session any more: nobody listens on, and the sound of the computer comes back.
    func stopFollowing() {
        let (following, forwarding, hearing) = stateLock.withLock { (voiceState.following, voiceState.forwarding, voiceState.hearing) }
        following?.cancel()
        forwarding?.cancel()
        hearing?.cancel()
        voice.volume.giveBackBeforeQuitting()
    }

    private func openConversation(over called: CalledVoiceIO, _ coordinator: SessionCoordinator, _ requests: RequestUnderWay) -> OpenConversation {
        OpenConversation(
            voice: called,
            session: .init(listen: { [uiOverlay] in
                await Self.listenInOpenWindow(uiOverlay, seconds: WakeSettings.load().followUpSeconds) {
                    await coordinator.listenAgain()
                }
            }, close: { await coordinator.endListening() },
            hearsHere: { [weak self] in self?.hearsHere == true },
            tellHow: { [weak self] in await self?.tellHowToSpeakAgain(coordinator) }, over: { await requests.conversationEnded() }),
            window: { WakeSettings.load().listeningDuration },
            volume: { [volume = voice.volume] in
                // The person still talks.
                guard !called.isMidRequest else { return }
                guard $0, let wait = called.lowersTheSound else { return volume.listeningEnded() }
                volume.listeningBegan(after: wait)
            })
    }

    /// The open microphone has its own pill with the time left, as on the Mac. It is up before the session listens, so
    /// no pill of listening comes first.
    static func listenInOpenWindow(_ overlay: WindowsOverlay?, seconds: Int, listen: () async -> Bool) async -> Bool {
        overlay?.showOpenMicrophone(remaining: seconds, total: seconds, ofTheSession: true)
        if await listen() { return true }
        overlay?.hideOpenMicrophone()
        return false
    }

    /// The person closed the open microphone: it goes quietly, and the next request does not go on with the last.
    public func endOpenWindow() async {
        recentRequest.forget()
        await leaveConversation()
    }

    /// The person ends it, by word or by key. As on the Mac, what runs stops with it.
    func endConversation(by source: InterruptSource) async {
        await endOpenWindow()
        await stateLock.withLock { voiceState.called }?.live?.leave()
        await currentSession()?.interrupt(source: source)
    }

    /// "Ativar escuta" waits for the next request.
    private func isBetweenRequests(_ coordinator: SessionCoordinator) async -> Bool {
        guard isConversing, await stateLock.withLock({ voiceState.conversation })?.goesOn == true else { return false }
        return await coordinator.state == .listening
    }

    /// The recognizer on this computer knows the person's language: it may hear what nobody asked to be heard.
    /// A model found to be damaged no longer does.
    var hearsHere: Bool {
        let (hears, isTest) = stateLock.withLock { (voiceState.hearsHere, test.recognizer != nil) }
        return hears && (isTest || voiceModels.inUse != nil)
    }
    var requests: RequestUnderWay {
        stateLock.withLock {
            if let requests = voiceState.requests { return requests }
            let requests = makeRequestUnderWay()
            voiceState.requests = requests
            return requests
        }
    }

    /// Not over an answer, a question or an error: they say by themselves what to do now.
    func tellHowToSpeakAgain(_ coordinator: SessionCoordinator) async {
        guard await coordinator.state == .idle, uiOverlay?.hasAnAnswer != true else { return }
        await overlay.show(state: .interrupted, detail: Self.howToSpeakAgain())
    }

    /// The microphone does not stay open, or could not: what the pill says then.
    static func howToSpeakAgain(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let shortcut = WindowsSoundHint.shortcutName(preferredLanguages: preferredLanguages)
        return appText("Para falar de novo, use \(shortcut).", "To speak again, use \(shortcut).", preferredLanguages: preferredLanguages)
    }

    /// Whether words heard after the request, in the microphone still open, are for the assistant: the Mac's own rule,
    /// given what was just said, answered and asked back.
    func isForTheConversation(_ words: String, soundPlaying: Bool) -> Bool {
        guard let fastPath = stateLock.withLock({ fastPath }) else { return false }
        return recentRequest.accepts { [recentRequest] line in
            HeardVoice.isForTheConversation(words, fastPath: fastPath, locale: Self.speechLocale(), soundPlaying: soundPlaying,
                                            names: WakePhraseDetector(settings: .load()), lastActionLine: line,
                                            conversation: recentRequest.conversation, question: recentRequest.question())
        }
    }

    /// What `ask` answers, or no when `limit` ends first: the words said next wait behind it.
    static func answers(before limit: @escaping @Sendable () async -> Void, _ ask: @escaping @Sendable () async -> Bool) async -> Bool {
        let (answers, answer) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let asking = Task { answer.yield(await ask()) }
        let waiting = Task { await limit(); answer.finish() }
        defer { asking.cancel(); waiting.cancel() }
        return await answers.first { _ in true } ?? false
    }

    /// The language of recognition and of the voice, from Windows itself: Foundation answers `en-001` here whatever
    /// the person's language, and Portuguese speech would be recognized as English.
    static func speechLocale() -> String {
        var format = [WCHAR](repeating: 0, count: Int(LOCALE_NAME_MAX_LENGTH)), region = format
        _ = GetUserDefaultLocaleName(&format, Int32(format.count))
        _ = GetUserDefaultGeoName(&region, Int32(region.count))
        func text(_ name: [WCHAR]) -> String { String(decoding: name.prefix { $0 != 0 }, as: UTF16.self) }
        return SpeechLanguage.current().locale(preferredLanguages: personLanguages() + [text(format)], region: text(region))
    }

    // MARK: - What the app asks

    /// "Ativar escuta": listens, and goes on listening after each request until it is told otherwise.
    public func startListening() async {
        await requests.begins(opensMicrophone: true)
        await listen(conversation: true)
    }

    /// Starts a voice listening turn, of a request that began.
    private func listen(held: Bool = false, conversation: Bool = false) async {
        await ensureSession()
        if let trouble = await whyItCannotHear() {
            // The shortcut and the bar may have opened it ahead.
            await listening.closeIfUnused()
            await requests.cameBack(goesOn: false)
            return say(trouble)
        }
        lastVoiceTrouble.forget()
        await stateLock.withLock { voiceState.called }?.press(held: held, conversation: conversation) {
            await currentSession()?.beginListening(locale: nil)
        }
        await requests.cameBack(goesOn: false)
    }

    /// Words of the person that are a request already, said with the shortcut.
    func run(_ said: Transcript) async {
        await requests.begins(opensMicrophone: true)
        await currentSession()?.runTurn(transcript: said)
        await requests.cameBack(goesOn: true)
    }

    /// There is a recognizer for what the person says.
    public var hearsSpeech: Bool { stateLock.withLock { voiceState.canListen } }

    /// A reply is being read aloud, or a question.
    var isSpeaking: Bool { stateLock.withLock { voiceState.called }?.isSpeaking ?? false }

    /// The bar opened to speak or type: listens at once, unless a request is under way. A reply read aloud gives way. False: nothing is
    /// listening.
    @discardableResult
    public func listenForTheBar(held: Bool = false) async -> Bool {
        // Now, and not when the session is ready: the person speaks with the key.
        await requests.begins(opensMicrophone: true)
        // A held shortcut already opened it on key down. A plain invocation may still be waiting for the first session.
        let opening = !held && hearsSpeech ? Task { await listening.openAhead(WindowsHoldToTalk.inputOfARequest) } : nil
        await ensureSession()
        // Only what listens: a request under way keeps its conversation.
        if await currentSession()?.state == .listening { await endListening() }
        let state = await currentSession()?.state, isReadingAloud = await currentSession()?.isReadingAloud ?? false
        guard state?.isResting == true || isReadingAloud, hearsSpeech else {
            await opening?.value
            await listening.closeIfUnused()
            await requests.cameBack(goesOn: false)
            return false
        }
        await listen(held: held)
        return await currentSession()?.state == .listening
    }

    /// A part of a sentence ran, and the person may still be saying the rest.
    var isMidRequest: Bool { stateLock.withLock { voiceState.called }?.isMidRequest ?? false }

    /// What the microphone of the request was last opened for.
    var listensFor: CalledVoiceIO.Reason { stateLock.withLock { voiceState.called }?.listensFor ?? .conversation }
    func whenClickedElsewhere(_ clicked: @escaping @Sendable () -> Void) { stateLock.withLock { voiceState.clickedElsewhere = clicked } }
    func hearsForTheBar(_ heard: @escaping @Sendable (VoiceEvent) -> Void) { stateLock.withLock { voiceState.hearsForTheBar = heard } }

    // MARK: - An answer with the shortcut held

    /// A question may be answered by voice with the shortcut held.
    var hearsAnswers: Bool { stateLock.withLock { voiceState.hearsAnswers } }

    var testsTheName: Bool { stateLock.withLock { voiceState.testsTheName } }

    /// Another shortcut is in force: a question asked from now on teaches that one.
    func shortcutIs(_ name: String) {
        let changed = stateLock.withLock { () -> Bool in
            defer { voiceState.shortcut = name }
            return voiceState.shortcut != name
        }
        if changed, currentSession() != nil { sessionPartsChanged() }
    }

    /// The microphone of an answer, beside a session whose own may be closed. A yes never leaves this computer to be understood.
    @MainActor func makeAnswerVoice() async throws -> any InvocationVoiceControlling {
        guard let recognizer = answersRecognizer() else { throw VersaillesError.unsupported("no recognizer on this computer") }
        return await InvocationVoiceAdapter(pipeline: VoicePipeline(dependencies: .init(
            audioInput: listening.requests, speechToText: recognizer, hostTime: { WindowsAudioInput.hostTimeNanos() },
            releasedAt: { [tail] in tail.releasedAt })))
    }

    func settlesTheAnswer(_ settle: @escaping @Sendable () async -> Void) { stateLock.withLock { voiceState.settlesTheAnswer = settle } }
    /// The words of an answer that came too late are still handed over; any other goes with the session.
    func answerSettles() async { await stateLock.withLock { voiceState.settlesTheAnswer }?() }

    /// The person speaks now, or in `delay` if they still hold the shortcut then. With a recording for a microphone nobody does.
    func lowerTheSound(after delay: Duration) {
        guard microphone is WindowsAudioInput else { return }
        voice.volume.listeningBegan(after: delay)
    }
    func soundMayComeBack() { voice.volume.listeningEnded() }

    /// The release ends a held request through the same recognizer as the press.
    public func finishHeldUtterance() async {
        waitForWords()
        await stateLock.withLock { voiceState.called }?.finishUtterance()
    }

    /// The shortcut came up: what was said with it is still to become words, if anything listened.
    func waitForWords() { stateLock.withLock { voiceState.waitsForWords = voiceState.session == .listening } }

    /// The request held is still becoming words: another press must not take its microphone.
    var isWaitingForWords: Bool { stateLock.withLock { voiceState.waitsForWords } }

    /// What the session is doing: it went on, to the request or away from it.
    func noteSession(_ event: AgentEvent) {
        guard case let .stateChanged(state) = event else { return }
        stateLock.withLock {
            voiceState.session = state
            if state != .listening { voiceState.waitsForWords = false }
        }
    }

    /// The person types instead, or closed the bar: the microphone closes, and nothing is told to be interrupted.
    public func endListening() async {
        // Before the session is asked: with a part of a sentence running it does not listen, and would once the part is done.
        let called = stateLock.withLock { voiceState.called }
        called?.endConversation()
        guard let session = currentSession() else { return }
        let state = await session.state
        if state == .listening {
            await session.endListening()
        } else if state == .interrupted || state == .idle, let called, called.isOpen {
            await called.stopListening()
        }
    }

    /// The bar closed, by hand or by itself: what runs of a sentence still being said stops too, as on the Mac.
    func closeTheRequest() async {
        await endListening()
        await stateLock.withLock { voiceState.called }?.live?.leave()
    }

    /// The microphone closes by itself, and the pill says why when there is something to say. Not over what came meanwhile.
    func closeUnused(_ why: String?) async {
        await closeTheRequest()
        guard let why, await currentSession()?.state == .idle else { return }
        await overlay.show(state: .interrupted, detail: why)
    }

    /// The conversation goes on after the request: the microphone opens again, or is about to.
    var isConversing: Bool { stateLock.withLock { voiceState.called }?.isConversing ?? false }

    /// The person leaves: what listens closes, and nothing opens again.
    func leaveConversation() async {
        stateLock.withLock { voiceState.called }?.endConversation()
        await endListening()
        await endTheWindow()
    }

    /// Stops voice listening (and any active turn) back to idle.
    public func stopListening() async {
        await currentSession()?.interrupt(source: .ui)
    }

    /// Listening when idle/thinking, stopped when listening.
    public func toggleListening() async {
        if await currentSession()?.state == .listening {
            await stopListening()
        } else {
            await requests.begins(opensMicrophone: true)
            await listen()
        }
    }

    /// For the session there is and the ones built after it.
    func setSilentMode(_ on: Bool) async {
        stateLock.withLock { voiceState.silentMode = on }
        await currentSession()?.setSilentMode(on)
    }
}
