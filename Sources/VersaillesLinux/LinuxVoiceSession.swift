import CWinNative
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// What the voice keeps between sessions.
final class LinuxVoiceSession: Sendable {
    let hold = LinuxHoldToTalk()
    let invocation = LinuxInvocation()
    let liveSpeech = LinuxLiveSpeech()
}

// The voice of the session: what hears and says the answers, and what the person does with them.
extension WindowsSessionAssembly {
    // MARK: - In a session

    func connectVoice(to dependencies: inout SessionCoordinator.Dependencies) {
        dependencies.measureVoice = { [weak self] in await self?.whoSaid($0, at: $1) }
        dependencies.voiceFailureMessage = { LinuxSpeech.whyItFailed($0) }
    }

    /// What the voice decides of a session besides its ports.
    func connectVoice(to configuration: inout SessionCoordinatorConfiguration) {}

    /// The voice of one session, and what listens beside it while a request runs.
    func makeVoice(over registry: ProviderRegistry) async -> (voice: CalledVoiceIO, stopListener: StopOnlyListener?) {
        let reserve = await registry.speechToTextProvider(), parakeet = parakeetInUse()
        let speechToText = parakeet.map { WindowsParakeetProvider(hear: $0.read, reserve: reserve, prepare: $0.prepare) } ?? reserve ?? UnavailableSpeechToTextProvider()
        let textToSpeech = await registry.textToSpeechProvider() ?? systemVoice()
        let voice = CalledVoiceIO(VoicePipeline(dependencies: .init(
            audioInput: listening.requests,
            speechToText: speechToText,
            textToSpeech: textToSpeech,
            audioOutput: assistantSpeakers,
            hostTime: { WindowsAudioInput.nowNanos() },
            releasedAt: { [tail] in tail.releasedAt }
        )), soundPlaying: { CoreAudioPlaybackProbe.anotherProcessIsAudible() != false },
            isRequest: { [weak self, accessibility] words, soundPlaying in
                if self?.isForTheConversation(words, soundPlaying: soundPlaying) == true { return true }
                // As the Mac's open window: what that rule refused may be written on something to click in front.
                guard !soundPlaying else { return false }
                return await Self.answers(before: { try? await Task.sleep(for: .milliseconds(250)) }) {
                    await NamedInFront.isNamed(words, by: accessibility)
                }
            },
            measure: { [weak self] in await self?.whoSaid($0.text, at: $0.wordTimes) },
            isItsTargetHere: { [weak self] in await self?.hasItsTarget($0, measured: $1) == true },
            wordsCount: { [uiHost] in uiHost?.invocationGivesWay() ?? true })
        // While a request runs, the same microphone hears only what stops it, and over a question its answer. Only with a
        // recognizer on this computer: nobody asked for that sound to go anywhere.
        let stopListener = parakeet.map { engine in
            StopOnlyListener(
                audioInput: listening.commands, recognizer: ParakeetSentences(hear: engine.read),
                mayOpenMicrophone: { versailles_win_has_microphone() != 0 },
                names: { WakePhraseDetector(settings: .load()) }, diagnostics: { WindowsTrace.log($0) },
                hostTime: { WindowsAudioInput.nowNanos() }, onCommand: { [tail] in tail.begin() })
        }
        stateLock.withLock {
            (calledVoice, canListen, self.stopListener) = (voice, !(speechToText is UnavailableSpeechToTextProvider), stopListener)
        }
        return (voice, stopListener)
    }

    /// What the voice does as the session goes from one state to another, until it ends.
    func follow(_ coordinator: SessionCoordinator, _ events: AsyncStream<AgentEvent>) -> Task<Void, Never> {
        let conversation = stateLock.withLock { calledVoice }.map { openConversation(over: $0, coordinator) }
        return Task {
            for await event in events {
                await conversation?.handle(event)
                if case let .stateChanged(state) = event {
                    if state != .idle { prepareAnswer() }
                    await names?.changed(to: state)
                }
            }
            await conversation?.end()
        }
    }

    // MARK: - What the person does

    /// What the person did with the voice, the bar and the keys. The rest of `WindowsUIAction` is not of the voice.
    public func heard(_ action: WindowsUIAction) {
        switch action {
        case .hotkeyPressed:
            let listens = hearsSpeech
            uiHost?.showInvocation(focusVoice: listens)
            if listens { Task { await listenForTheBar() } }
        case let .shortcut(phase, at): voiceSession.hold.keys(phase, at: at)
        case .invocationOpened: personCalled()
        case .invocationListeningStopped: Task { await endListening() }
        case .invocationTextSubmitted(let text): Task { await submitText(text) }
        case .invocationVoiceToggle: Task { await toggleListening() }
        case .stopRequested: Task { await interrupt() }
        case .personLeft: Task { await personLeft() }
        case .personReturned: Task { await personReturned() }
        default: break
        }
    }

    /// Starts a voice listening turn.
    public func startListening() async {
        await ensureSession()
        guard hearsSpeech else { return await sayThereIsNoVoice() }
        stateLock.withLock { calledVoice }?.press()
        await currentSession()?.beginListening(locale: nil)
    }

    /// Before the microphone: with nothing to understand it, opening it would only end in "couldn't start listening".
    func sayThereIsNoVoice() async {
        uiHost?.overlayShow(stateCode: WindowsOverlay.stateCode(for: .error),
                            detail: appText("Baixe uma voz em Configurações › Voz", "Download a voice in Settings › Voice"))
        try? await Task.sleep(for: .seconds(6))
        if await currentSession()?.state == .idle { uiHost?.overlayHide() }
    }

    /// There is a recognizer for what the person says.
    public var hearsSpeech: Bool { stateLock.withLock { canListen } }

    /// The bar opened to speak or type: listens at once, unless a request is under way. A reply read aloud gives way.
    public func listenForTheBar() async {
        await ensureSession()
        // Still open from the last request: this is a new one.
        await endListening()
        guard let session = currentSession() else { return }
        let state = await session.state, isReadingAloud = await session.isReadingAloud
        if [.idle, .interrupted, .error].contains(state) || isReadingAloud { await startListening() }
    }

    /// The person types instead, or closed the bar: the microphone closes, and nothing is told to be interrupted.
    public func endListening() async {
        guard let session = currentSession(), await session.state == .listening else { return }
        stateLock.withLock { calledVoice }?.endConversation()
        await session.endListening()
    }

    /// The screen locked. Nothing is heard behind it, where nothing shows that the microphone is open, and a question left
    /// there is not for whoever comes next to answer.
    public func personLeft() async {
        recentRequest.conversation.forget()
        stateLock.withLock { calledVoice }?.endConversation()
        await names?.personLeft()
        await stateLock.withLock { stopListener }?.close()
        if await currentSession()?.hasPendingConfirmation == true { await interrupt() } else { await endListening() }
    }

    /// The person is back, and what is shown is seen.
    public func personReturned() async { await names?.personReturned() }

    /// Stops voice listening (and any active turn) back to idle.
    public func stopListening() async {
        await currentSession()?.interrupt(source: .ui)
    }

    /// Listening when idle/thinking, stopped when listening.
    public func toggleListening() async {
        if await currentSession()?.state == .listening {
            await stopListening()
        } else {
            await startListening()
        }
    }

    // MARK: - Who said it, and to whom

    func openConversation(over voice: CalledVoiceIO, _ coordinator: SessionCoordinator) -> OpenConversation {
        OpenConversation(
            voice: voice,
            session: .init(listen: { [uiHost] in
                guard await coordinator.listenAgain() else { return false }
                uiHost?.overlayShow(stateCode: WindowsOverlay.stateCode(for: .listening), detail: appText("Pode continuar a falar", "You can keep talking"))
                return true
            }, close: { await coordinator.endListening() }),
            window: {
                let settings = WakeSettings.load()
                return settings.followUpEnabled ? settings.listeningDuration : nil
            },
            volume: { [listeningVolume] in $0 ? listeningVolume.listeningBegan() : listeningVolume.listeningEnded() })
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

    /// The Mac's own rule for an order heard over sound that nobody can tell who gave.
    func hasItsTarget(_ words: String, measured: MeasuredVoice) async -> Bool {
        guard let fastPath = stateLock.withLock({ fastPath }) else { return false }
        return await HeardVoice.hasItsTarget(words, measured: measured, on: TargetHere(applications: resolver, reader: accessibility),
                                             fastPath: fastPath, locale: Self.speechLocale())
    }

    /// What played is read by the reader of the microphone: a video in another language becomes the same wrong words only when the
    /// same one hears both.
    func whoSaid(_ words: String, at times: [UInt64]?) async -> MeasuredVoice? {
        await NativeMicrophone.whoSaid(words, at: times, read: parakeetInUse().map {
            ParakeetReader(hear: $0.read, reserve: nil, locale: Self.speechLocale()).readWhatPlayed
        })
    }

    // MARK: - What hears and what speaks

    /// The model chosen for this computer. With none in use, it leaves the memory.
    func parakeetInUse() -> WindowsParakeet? {
        let folder = voiceModels.inUse.flatMap(voiceModels.folder(of:))
        return stateLock.withLock {
            if parakeet?.folder != folder { parakeet = folder.map { WindowsParakeet(folder: $0) } }
            return parakeet
        }
    }

    /// Says the answers when no provider does.
    func systemVoice() -> any TextToSpeechProvider {
        let folder = answerVoices.flatMap { voices in voices.inUse.flatMap(voices.folder(of:)) }
        let natural = stateLock.withLock {
            if answerVoice?.folder != folder { answerVoice = folder.map { LinuxAnswerVoice(folder: $0) } }
            return answerVoice
        }
        if let natural { return natural }
        return WindowsSapiTextToSpeechProvider()
    }

    /// A request began, and its answer may be spoken.
    func prepareAnswer() {
        stateLock.withLock { silentMode ? nil : answerVoice }?.prepare(Self.speechLocale())
    }
}
