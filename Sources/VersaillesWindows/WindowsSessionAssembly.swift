import CWinNative
import Foundation
#if os(Windows)
import WinSDK
#endif
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// Reads through `primary` first and falls back to `secondary` when the
/// primary has no value. Writes always go to `primary`; removes hit both so
/// a stale fallback copy cannot resurrect a deleted secret.
public struct ChainedSecretStore: SecretStore {
    private let primary: any SecretStore
    private let fallback: any SecretStore

    public init(primary: any SecretStore, fallback: any SecretStore) {
        self.primary = primary
        self.fallback = fallback
    }

    public func secret(for ref: SecretRef) async throws -> Secret? {
        if let secret = try await primary.secret(for: ref) {
            return secret
        }
        return try await fallback.secret(for: ref)
    }

    public func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
        try await primary.setSecret(secret, for: ref)
    }

    public func removeSecret(for ref: SecretRef) async throws {
        try await primary.removeSecret(for: ref)
        // EnvironmentSecretStore is read-only and throws `.unsupported`;
        // a missing env entry is already the desired end state there.
        try? await fallback.removeSecret(for: ref)
    }
}

/// Stand-in `SpeechToTextProvider` used when no transcription provider is
/// configured: the pipeline builds and text turns work, while `startListening`
/// fails with a clear `.unsupported` error instead of trapping.
public struct UnavailableSpeechToTextProvider: SpeechToTextProvider {
    public let id = ProviderID(rawValue: "windows-unavailable-stt")
    public let kind: ProviderKind = .speechToText
    public let displayName = appText("Reconhecimento de voz indisponível", "Speech recognition unavailable")
    public let capabilities: Set<Capability> = [.speechToText]

    public init() {}

    public func supportedLocales() async -> [String] { [] }

    public func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        throw VersaillesError.unsupported(appText("Nenhum reconhecimento de voz está configurado", "No speech recognition is set up"))
    }
}

#if os(Windows)
/// Event-driven wait for an application the turn opened to come to the front.
/// Polls the Win32 foreground window; no fixed sleeps beyond the 50 ms tick.
public struct WindowsFrontApplicationWaiter: FrontApplicationWaiting {
    public init() {}

    public func waitUntilFront(_ app: AppRef, timeout: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while true {
            if foregroundWindowSummary()?.pid == app.pid { return true }
            if clock.now >= deadline || Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}
#endif

/// One stderr line per diagnostic (planner calls, blocked steps, interrupts).
/// Ids, times and tags only — never the person's words nor the screen.
enum WindowsTrace {
    static func log(_ line: String) {
        // A GUI launch has no stderr: `write(_:)` traps there, the throwing form only fails.
        try? FileHandle.standardError.write(contentsOf: Data("[versailles] \(line)\n".utf8))
    }
}

/// The names a step may open: the installed programs, and the person's folders, which the grammar gives names of ours.
struct CatalogAndFolders: FastPathApplicationResolving {
    let catalog: any FastPathApplicationResolving

    func resolveApplication(named name: String) -> FastPathApplication? { catalog.resolveApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        WindowsApplicationController.systemFolders.values.contains(name)
            ? FastPathApplication(displayName: name, bundleID: name) : catalog.resolveExactApplication(named: name)
    }
}

/// The `TurnRouter` port over `TurnRouterEngine`, mirroring the macOS
/// `InvokedRouter`: the outbound snapshot is pruned of our own UI and stripped
/// of secure/hidden values before it can reach a provider, and a FastPath
/// "set aside" still produces the spoken explanation instead of silence.
struct WindowsInvokedRouter: TurnRouter, DirectTextWriting, EarlyRoundPlanning, ScreenlessRouting {
    let engine: TurnRouterEngine
    let agent: AgentProcessIdentity

    /// Keep the original observation available to the safety gate. Only the
    /// outbound tree is pruned, including descendants whose owner was not
    /// populated.
    func externalSnapshot(_ source: AccessibilitySnapshot?,
                          metadata: ObservationMetadata? = nil) -> AccessibilitySnapshot? {
        let identity = agent
        guard var snapshot = source, !identity.matches(snapshot.app) else { return nil }
        var removed = Set(snapshot.elements.filter { identity.matches($0.app) }.map(\.id))
        if !removed.isEmpty {
            var children: [ElementID: [ElementID]] = [:]
            for element in snapshot.elements {
                if let parent = element.parent { children[parent, default: []].append(element.id) }
            }
            var pending = Array(removed)
            while let parent = pending.popLast() {
                for child in children[parent, default: []] where removed.insert(child).inserted {
                    pending.append(child)
                }
            }
            snapshot.elements.removeAll { removed.contains($0.id) }
            if let focus = snapshot.focusedElement, removed.contains(focus) { snapshot.focusedElement = nil }
        }
        var secureIDs: Set<ElementID> = []
        if let metadata {
            secureIDs.formUnion(metadata.secureElementIDs)
            secureIDs.formUnion(metadata.hiddenValueElementIDs)
            if metadata.focusedElementIsSecure,
               let focusedID = metadata.focusedElement?.id ?? snapshot.focusedElement {
                secureIDs.insert(focusedID)
            }
        }
        for index in snapshot.elements.indices {
            let element = snapshot.elements[index]
            if secureIDs.contains(element.id) || SurfaceClassifier.isSecureTextField(element) {
                snapshot.elements[index].value = nil
                snapshot.elements[index].placeholder = nil
                snapshot.elements[index].help = nil
            }
        }
        return snapshot
    }

    func warmUp() async {
        async let grammar: Void? = engine.jevOnly?.prewarm()
        async let decision: Void? = engine.decisionProvider?.warmUp()
        async let writing: Void? = engine.generator?.warmUp()
        _ = await (grammar, decision, writing)
    }

    func screenNeed(_ transcript: Transcript, context: RoutingContext) -> ScreenNeed {
        transcript.isFinal ? engine.screenNeed(transcript, context: context) : .wholeScreen
    }

    func settles(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool {
        engine.settles(transcript, on: snapshot, context: context)
    }

    func needsNoModel(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool {
        engine.needsNoModel(transcript, on: snapshot, context: context)
    }

    /// Direct writing uses the planner's own split and text model, fallback and limits included.
    private var writer: DirectTextWriter {
        DirectTextWriter(fastPath: engine.fastPath, generator: engine.generator,
                         limits: engine.textModelWait, onCall: engine.onPlannerCall)
    }

    func directWritingInstruction(for transcript: Transcript, snapshot: AccessibilitySnapshot?) -> String? {
        writer.directWritingInstruction(for: transcript, snapshot: nil)
    }

    func directWritingPlan(for transcript: Transcript, snapshot: AccessibilitySnapshot?) -> DirectWritePlan? {
        writer.directWritingPlan(for: transcript, snapshot: nil)
    }

    func directTextStream(instruction: String, locale: String) -> AsyncThrowingStream<String, Error>? {
        writer.directTextStream(instruction: instruction, locale: locale)
    }

    func directTextStream(instruction: String, locale: String, hasTitle: Bool) -> AsyncThrowingStream<String, Error>? {
        writer.directTextStream(instruction: instruction, locale: locale, hasTitle: hasTitle)
    }

    func directTextStream(instruction: String, rewriting text: String, goingOn: Bool, locale: String) -> AsyncThrowingStream<String, Error>? {
        writer.directTextStream(instruction: instruction, rewriting: text, goingOn: goingOn, locale: locale)
    }

    func directTextStream(instruction: String, revising text: String, isAgain: Bool, locale: String) -> AsyncThrowingStream<String, Error>? {
        writer.directTextStream(instruction: instruction, revising: text, isAgain: isAgain, locale: locale)
    }

    func cancelSpeculation() async {
        await engine.cancelSpeculation()
    }

    func earlyRound(transcript: Transcript, context: RoutingContext) async -> EarlyPlannerRound? {
        var outbound = context
        outbound.snapshot = externalSnapshot(context.snapshot, metadata: context.observationMetadata)
        return await engine.earlyRound(transcript: transcript, context: outbound)
    }

    func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute? {
        var outbound = context
        outbound.snapshot = externalSnapshot(context.snapshot, metadata: context.observationMetadata)
        return await engine.speculate(transcript: transcript, context: outbound)
    }

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        try await route(transcript: transcript, context: context, preparedRoute: nil)
    }

    func route(transcript: Transcript, context: RoutingContext, preparedRoute: PreparedRoute?) async throws -> TurnRoute {
        guard transcript.isFinal else { return .ignore }
        let snapshot = externalSnapshot(context.snapshot, metadata: context.observationMetadata)
        switch try await engine.route(transcript: transcript, snapshot: snapshot,
            screenImage: context.screenImage, context: RouterSessionContext(context),
            speculated: preparedRoute) {
        // A menu item already did it: there is nothing to run and nothing to explain.
        case let .steps(steps, metrics, .local) where steps.isEmpty
            && (metrics.pressedMenuItem || engine.fastPath.evaluate(
                transcript: transcript, sessionOpen: context.sessionOpen, snapshot: snapshot,
                lastActionLine: context.history.last?.redactedLine).intent != nil):
            return .local(steps: [], spokenReply: nil)
        case let .steps(steps, _, .local) where steps.isEmpty:
            return .local(steps: [], spokenReply: setAsideReply(transcript, context: context, snapshot: snapshot))
        case let .steps(steps, _, .local):
            let searched = steps.count == 1 && steps[0].rationale == SearchSites.browserSearchRationale
            return .local(steps: steps, spokenReply: searched ? SpokenMessages.searchedInBrowser() : nil)
        case let .steps(steps, _, .decision): return .decision(steps: steps)
        case let .planned(stream, _): return .planner(stream: stream)
        case let .unableToDecide(message, _): return .local(steps: [], spokenReply: message)
        // The person invoked the assistant on purpose: a request set aside is
        // answered, never met with silence.
        case .ignored: return .local(steps: [], spokenReply: setAsideReply(transcript, context: context, snapshot: snapshot))
        case let .continuous(request, _): return .continuous(request)
        case .steps: return .ignore
        }
    }

    /// Why the FastPath set the request aside, in the person's words, and one
    /// log line with the reason tag and the word count (never the words).
    func setAsideReply(_ transcript: Transcript, context: RoutingContext,
                       snapshot: AccessibilitySnapshot?) -> String? {
        let fast = engine.fastPath.evaluate(transcript: transcript, sessionOpen: context.sessionOpen,
                                            snapshot: snapshot, lastActionLine: context.history.last?.redactedLine)
        let words = TextNormalizer.words(TextNormalizer.normalize(transcript.text)).count
        WindowsTrace.log("router: set aside reason=\(fast.reason?.rawValue ?? "none") words=\(words) "
            + "input=\(transcript.providerID == FastPathEngine.typedProviderID ? "typed" : "voice")")
        if fast.stop { return nil }
        switch fast.reason {
        case .incompleteUtterance:
            return SpokenMessages.notARequest(.incomplete)
        case .trivialFragment:
            return SpokenMessages.notARequest(.nothingHeard)
        case .notAddressed where words <= 2:
            return SpokenMessages.notARequest(.nothingHeard)
        default:
            return SpokenMessages.notARequest(.notACommand)
        }
    }

    func continuePlanner(transcript: Transcript, context: RoutingContext) async throws
        -> AsyncThrowingStream<PlannedStep, Error>? {
        var outbound = context
        outbound.snapshot = externalSnapshot(context.snapshot, metadata: context.observationMetadata)
        return try await engine.continuePlanner(transcript: transcript, context: outbound)
    }
}

/// Wires the full `VersaillesRuntime` pipeline on Windows: screen observer,
/// safety gate, executor, voice pipeline, router and session coordinator.
///
/// `SessionCoordinator` is single-use, so `reloadConfiguration()` stops the
/// current one and builds a fresh pipeline from the saved provider
/// configuration; `start()` after `stop()` does the same.
public final class WindowsSessionAssembly: @unchecked Sendable {
    // MARK: - Platform ports (public so the app shell and CLI can reach them)

    public let screen: WindowsScreenSource
    public let accessibility: WindowsAccessibilityReader
    public let input: WindowsInputDriver
    public let applications: WindowsApplicationController
    public let textInserter: WindowsTextInserter
    public let microphone: WindowsAudioInput
    public let listening: SharedMicrophone
    public let tail: MicrophoneTail
    public let speakers: WindowsAudioOutput
    private let assistantSpeakers: AssistantSpeakers
    /// The overlay the coordinator drives (native pill or a custom one).
    public let overlay: any Overlay
    /// The native overlay when one is in use: own-point filtering for user
    /// activity and `handleAction` routing for UI callbacks. Nil with a
    /// custom non-native overlay (there are then no own windows to filter).
    public let uiOverlay: WindowsOverlay?
    public let pointerGuide: WindowsPointerGuide
    public let uiHost: WindowsUIHost?
    public let journal = ActionJournal()
    public let recentRequest = RecentRequest()
    public let eventBus = EventBus()
    public let catalog: InstalledAppsCatalog
    public let screenObserver: ScreenObserver

    /// `UserDefaults` key mirroring the settings window's silent-mode toggle.
    public static let silentModeDefaultsKey = "Versailles.silentMode"

    private let includeConsoleHostsAsOwn: Bool
    let secrets: any SecretStore
    let configurationStore: ConfigurationStore
    /// Lowers the sound of the computer while the person speaks, and gives it back.
    private let listeningVolume = ListeningVolume()
    private var listeningTask: Task<Void, Never>?
    private let sessionLock = NSLock()
    private let stateLock = NSLock()
    private var session: SessionCoordinator?
    /// The session being put together: whoever needs one meanwhile waits for it.
    private var building: Task<Void, Never>?
    private var silentMode: Bool
    private var calledVoice: CalledVoiceIO?
    private var canListen = false
    private var parakeet: WindowsParakeet?
    private var stopListener: StopOnlyListener?
    /// Listens for the name between requests. Nil with nothing on the screen to show it.
    private(set) var names: NameListening?
    /// Another folder in the tests that start it: the person's model would take seconds to load, and be cut in the middle.
    var voiceModels = WindowsVoiceModels()
    #if os(Linux)
    let answerVoices: WindowsVoiceModels? = WindowsVoiceModels(models: [.answers], key: WindowsVoiceModels.answerChoiceKey)
    private var answerVoice: LinuxAnswerVoice?
    #else
    /// Windows has good voices of its own.
    let answerVoices: WindowsVoiceModels? = nil
    #endif
    private var fastPath: FastPathEngine?
    private var readingApplications: Task<Void, Never>?
    private var lastReading: ContinuousClock.Instant?
    private var rebuilding: Task<Void, Never>?
    private var needsRebuild = false

    /// - Parameters:
    ///   - uiHost: native shell; when nil the overlay is effectively headless.
    ///   - includeConsoleHostsAsOwn: `true` for console-hosted runs (CLI) so
    ///     the terminal window counts as our own UI; `false` for the desktop
    ///     app so a user's terminal is never treated as Versailles.
    ///   - overlay: the session-facing overlay; a `WindowsOverlay` also
    ///     becomes `uiOverlay` (own-point filtering). Default builds one
    ///     around `uiHost`.
    ///   - pointerGuide: injectable for tests; default builds it around
    ///     `uiHost`.
    ///   - secrets: defaults to Credential Manager chained over env vars.
    public init(
        uiHost: WindowsUIHost? = nil,
        includeConsoleHostsAsOwn: Bool = true,
        overlay: (any Overlay)? = nil,
        pointerGuide: WindowsPointerGuide? = nil,
        secrets: (any SecretStore)? = nil,
        configurationStore: ConfigurationStore = ConfigurationStore()
    ) {
        self.uiHost = uiHost
        self.includeConsoleHostsAsOwn = includeConsoleHostsAsOwn
        self.configurationStore = configurationStore
        self.silentMode = UserDefaults.standard.bool(forKey: Self.silentModeDefaultsKey)
        // The person may call before the first session is ready, which tells it for sure.
        canListen = voiceModels.inUse != nil
            || (try? configurationStore.load()).flatMap(WindowsProviderForm.speech)?.enabled == true

        screen = WindowsScreenSource()
        accessibility = WindowsAccessibilityReader(includeConsoleHostsAsOwn: includeConsoleHostsAsOwn)
        input = WindowsInputDriver(beforeVolumeKey: { [listeningVolume] in await listeningVolume.giveBackNow() })
        applications = WindowsApplicationController()
        textInserter = WindowsTextInserter(reader: accessibility)
        microphone = WindowsAudioInput()
        let tail = MicrophoneTail(
            now: { UInt64(Date().timeIntervalSince1970 * 1_000_000_000) },
            soundPlaying: { await CoreAudioPlaybackProbe().isAnySoundPlaying() }
        )
        self.tail = tail
        listening = SharedMicrophone(microphone, tail: tail, mayOpen: { versailles_win_has_microphone() != 0 })
        speakers = WindowsAudioOutput()
        assistantSpeakers = AssistantSpeakers(speakers, tail: tail)
        if let overlay {
            self.overlay = overlay
            self.uiOverlay = overlay as? WindowsOverlay
        } else {
            let native = WindowsOverlay(host: uiHost)
            self.overlay = native
            self.uiOverlay = native
        }
        self.pointerGuide = pointerGuide ?? WindowsPointerGuide(host: uiHost)
        catalog = InstalledAppsCatalog(initialApps: applications.installedApplications(), aliases: WindowsApplicationController.aliases)
        self.secrets = secrets ?? ChainedSecretStore(
            primary: WindowsCredentialStore(),
            fallback: EnvironmentSecretStore()
        )
        var observation = ScreenObserverConfiguration()
        // As in the Mac app: the first notification is often only the start of a change.
        observation.notificationsEndWait = false
        screenObserver = ScreenObserver(accessibilityReader: accessibility, screenSource: screen, configuration: observation)
        catalog.setMissHandler { [weak self] in self?.readApplications() }
        readApplications()
        guard let uiHost else { return }
        names = NameListening(app: .init(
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

    /// Which programs there are, with the apps of the Store: over half a second, so it is done on the side. At the start, and
    /// again when a name is not found, for what was installed meanwhile: at most every 5 s, as on the Mac.
    private func readApplications() {
        stateLock.withLock {
            if let last = lastReading, .now - last < .seconds(5) { return }
            lastReading = .now
            readingApplications = Task.detached(priority: .utility) { [catalog, applications] in
                catalog.replaceApps(applications.readAgain())
            }
        }
    }

    // MARK: - Session lifecycle

    /// Builds a fresh coordinator (providers, router, voice) and starts it.
    /// No-op while a session is alive.
    public func start() async {
        await ensureSession()
    }

    /// Stops the active session (terminal for that coordinator).
    /// The assembly can `start()` again.
    public func stop() async {
        let current = sessionLock.withLock { () -> SessionCoordinator? in
            let current = session
            session = nil
            return current
        }
        listeningTask?.cancel()
        await names?.stop()
        listeningVolume.giveBackBeforeQuitting()
        if let current {
            await current.stop()
        }
    }

    /// Reloads `ProvidersConfiguration` and rebuilds the running session so
    /// provider/key changes apply without restarting the app.
    public func reloadConfiguration() async {
        // The one being built may have read the settings from before.
        await sessionLock.withLock { building }?.value
        let current = sessionLock.withLock { () -> SessionCoordinator? in
            let current = session
            session = nil
            return current
        }
        guard let current else { return }
        await current.stop()
        await ensureSession()
    }

    private func ensureSession() async {
        let building = sessionLock.withLock { () -> Task<Void, Never>? in
            if building == nil, session == nil { building = Task { await buildSession() } }
            return building
        }
        await building?.value
    }

    private func buildSession() async {
        let coordinator = await makeSession()
        listeningVolume.recover()
        let events = await eventBus.subscribe()
        listeningTask?.cancel()
        let conversation = stateLock.withLock { calledVoice }.map { openConversation(over: $0, coordinator) }
        listeningTask = Task {
            for await event in events {
                await conversation?.handle(event)
                if case let .stateChanged(state) = event {
                    if state != .idle { prepareAnswer() }
                    await names?.changed(to: state)
                }
            }
            await conversation?.end()
        }
        await coordinator.start(monitorVoice: true)
        sessionLock.withLock { (session, building) = (coordinator, nil) }
        await names?.apply()
    }

    private func openConversation(over voice: CalledVoiceIO, _ coordinator: SessionCoordinator) -> OpenConversation {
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

    private func currentSession() -> SessionCoordinator? {
        sessionLock.withLock { session }
    }

    private func makeSession() async -> SessionCoordinator {
        // The first request may be for an app of the Store.
        await stateLock.withLock { readingApplications }?.value
        let registry = await buildRegistry()
        let router = await makeRouter(registry: registry)
        let executor = ActionExecutor(
            input: input,
            applications: applications,
            accessibility: accessibility,
            eventBus: eventBus,
            configuration: ActionExecutorConfiguration(interruptOnMouseMove: false),
            applicationResolver: CatalogAndFolders(catalog: catalog),
            textInserter: textInserter,
            pointerGuide: pointerGuide,
            style: { ActionStyle.load() },
            logSink: StderrLogSink()
        )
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
        let gate = SafetyStepGate(
            ownProcessIdentity: agentIdentity(),
            preferencesStore: UserDefaultsConfirmationPreferencesStore(),
            diagnostics: { WindowsTrace.log($0) },
            readAround: { [accessibility] in await accessibility.surroundings(of: $0) }
        )
        var dependencies = SessionCoordinator.Dependencies(
            router: router,
            gate: gate,
            executor: executor,
            observer: screenObserver,
            voice: voice,
            overlay: HumanOverlay(base: overlay),
            journal: journal,
            eventBus: eventBus,
            userActivity: filteredActivity(),
            gateContextEnrichmentProvider: SessionGateEnrichment(
                readAddress: { [accessibility] in await accessibility.address(of: $0) },
                readAgain: { [accessibility] in await StepReread.of($0, on: $1, with: accessibility) }),
            diagnostics: { WindowsTrace.log($0) },
            frontWaiter: WindowsFrontApplicationWaiter(),
            stopListener: stopListener,
            mediaPlayback: CoreAudioPlaybackProbe(),
            recentRequest: recentRequest
        )
        dependencies.measureVoice = { [weak self] in await self?.whoSaid($0, at: $1) }
        #if os(Linux)
        dependencies.newItemMenuProbe = LinuxNewItemProbe()
        dependencies.openApplications = LinuxOpenApplications()
        dependencies.clipboardChanges = { GnomeShell().copies() }
        #else
        dependencies.clipboardChanges = { Int(GetClipboardSequenceNumber()) }
        #endif
        return SessionCoordinator(dependencies: dependencies, configuration: sessionConfiguration(), applicationResolver: resolver)
    }

    private func buildRegistry() async -> ProviderRegistry {
        let factory = ProviderFactory(secretStore: secrets, transport: URLSessionTransport())
        var configuration = (try? configurationStore.load()) ?? ProvidersConfiguration()
        // Pass the user's personal words to OpenAI-compatible STT via `prompt` without mutating saved config or logging them.
        let words = PersonalWords.load().words
        if !words.isEmpty {
            let hint = words.joined(separator: ", ")
            for index in configuration.providers.indices
                where configuration.providers[index].type == .openAISpeech
                && configuration.providers[index].effectiveKind == .speechToText
                && (configuration.providers[index].options["prompt"]?.isEmpty ?? true) {
                configuration.providers[index].options["prompt"] = hint
            }
        }
        let result = await factory.build(configuration: configuration)
        for issue in result.issues {
            WindowsTrace.log("provider \(issue.providerID.rawValue): \(issue.kind.rawValue) \(issue.message)")
        }
        return result.registry
    }

    /// For the test in Settings: five seconds of the microphone, kept only until they are read.
    func hearMicrophone() async -> (level: Float, words: String?)? {
        let microphone = WindowsAudioInput()
        let end = Task {
            try? await Task.sleep(for: .seconds(5))
            await microphone.stop()
        }
        defer { end.cancel() }
        var heard: [AudioChunk] = []
        do {
            for try await chunk in try await microphone.start(AudioInputConfiguration(voiceProcessing: false)) { heard.append(chunk) }
        } catch {
            return nil
        }
        guard let loudest = heard.map({ ChunkRMSLevel.level(of: $0) }).max() else { return nil }
        let words = try? await parakeetInUse()?.words(in: heard)
        return (loudest, words.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// The model chosen for this computer. With none in use, it leaves the memory.
    private func parakeetInUse() -> WindowsParakeet? {
        let folder = voiceModels.inUse.flatMap(voiceModels.folder(of:))
        return stateLock.withLock {
            if parakeet?.folder != folder { parakeet = folder.map { WindowsParakeet(folder: $0) } }
            return parakeet
        }
    }

    /// The Mac's own rule for an order heard over sound that nobody can tell who gave.
    private func hasItsTarget(_ words: String, measured: MeasuredVoice) async -> Bool {
        guard let fastPath = stateLock.withLock({ fastPath }) else { return false }
        return await HeardVoice.hasItsTarget(words, measured: measured, on: TargetHere(applications: resolver, reader: accessibility),
                                             fastPath: fastPath, locale: Self.speechLocale())
    }

    /// What played is read by the reader of the microphone: a video in another language becomes the same wrong words only when the
    /// same one hears both.
    private func whoSaid(_ words: String, at times: [UInt64]?) async -> MeasuredVoice? {
        await NativeMicrophone.whoSaid(words, at: times, read: parakeetInUse().map {
            ParakeetReader(hear: $0.read, reserve: nil, locale: Self.speechLocale()).readWhatPlayed
        })
    }

    /// Says the answers when no provider does.
    private func systemVoice() -> any TextToSpeechProvider {
        #if os(Linux)
        let folder = answerVoices.flatMap { voices in voices.inUse.flatMap(voices.folder(of:)) }
        let natural = stateLock.withLock {
            if answerVoice?.folder != folder { answerVoice = folder.map { LinuxAnswerVoice(folder: $0) } }
            return answerVoice
        }
        if let natural { return natural }
        #endif
        return WindowsSapiTextToSpeechProvider()
    }

    /// A request began, and its answer may be spoken.
    private func prepareAnswer() {
        #if os(Linux)
        stateLock.withLock { silentMode ? nil : answerVoice }?.prepare(Self.speechLocale())
        #endif
    }

    /// The installed applications, with what only the system knows of them.
    private var resolver: DefaultBrowserApplicationResolver {
        let sites = BrowserHistorySites.shared
        return DefaultBrowserApplicationResolver(
            base: catalog, defaultBrowser: WindowsApplicationController.defaultBrowser,
            knownSite: { sites.site(named: $0) }, firstKnownSitesArrived: { await sites.firstIndexArrived() },
            isRunning: WindowsApplicationController.isRunning,
            frontBundleID: WindowsApplicationController.frontBundleID, defaultMail: WindowsApplicationController.defaultMail)
    }

    private func makeRouter(registry: ProviderRegistry) async -> any TurnRouter {
        var fastPathConfig = FastPathConfig.default
        fastPathConfig.systemFolders = WindowsApplicationController.systemFolders
        // "abre o X": a short name that is no installed app opens the site the browsers' history knows by it.
        BrowserHistorySites.shared.setupFinished()
        let resolver = resolver
        let fastPath = FastPathEngine(config: fastPathConfig, appResolver: resolver)
        stateLock.withLock { self.fastPath = fastPath }

        let decision = await registry.decisionProvider(requiring: [.decisionChoice, .decisionNoul])
        let generators = await registry.generatorProviders(requiring: [.textGeneration, .streamingOutput])
        let generator = GeneratorFallback.make(generators)
        // Internal switch, off by default: with no text model the Jev steps
        // the request over options built from the screen.
        let jevOnly = decision.flatMap { provider -> JevOnlyPlanner? in
            guard JevOnlySettings.isEnabled() else { return nil }
            return JevOnlyPlanner(decision: provider, fastPath: fastPath, onMetrics: { metrics in
                let ms = { (d: Duration?) in d.map { Int(Double($0.components.seconds) * 1000 + Double($0.components.attoseconds) / 1e15) } ?? -1 }
                let outcome = metrics.kind == .failed ? "error" : "ok"
                let imageFields = metrics.decisionDuration == nil ? "" : " hasImage=false imageBytes=0 outcome=\(outcome)"
                WindowsTrace.log("jevonly: kind=\(metrics.kind.rawValue) clause=\(metrics.clauseIndex + 1)/\(metrics.clauseCount) "
                    + "options=\(metrics.optionCount) build_ms=\(ms(metrics.buildDuration)) "
                    + "decision_ms=\(ms(metrics.decisionDuration)) total_ms=\(ms(metrics.totalDuration))\(imageFields)")
            })
        }
        WindowsTrace.log("router: decision=\(decision?.id.rawValue ?? "none") "
            + "planner=[\(generators.map(\.id.rawValue).joined(separator: ", "))] jevonly=\(jevOnly != nil)")
        var engine = TurnRouterEngine(
            fastPath: fastPath,
            decisionProvider: decision,
            generator: generator,
            plannerPromptBuilder: PlannerPromptBuilder(configuration: Self.promptConfiguration),
            planParser: StreamingPlanParser(configuration: StreamingPlanParserConfiguration(isWindows: true)),
            jevOnly: jevOnly
        )
        engine.onPlannerCall = { report in WindowsTrace.log(report.logLine) }
        engine.onDecisionCall = { report in WindowsTrace.log(report.logLine) }
        engine.onSpeculation = { event in WindowsTrace.log(event.logLine) }
        // The planner is told which of the apps named in the request exist here and whether they are open.
        engine.citedApplications = CitedApplicationFinder(
            applications: resolver, openBundleIDs: { WindowsApplicationController.openIdentities() })
        engine.onScreenIntent = { report in WindowsTrace.log(report.logLine) }
        #if os(Linux)
        engine.menuCommand = LinuxWindowCommand()
        #endif
        engine.onOrdinalGiveUp = { report in WindowsTrace.log(report.logLine) }
        engine.onStageText = { stage, text in ShortcutTrace.transcripts.record(stage, text) }
        return WindowsInvokedRouter(engine: engine, agent: agentIdentity())
    }

    func sessionConfiguration() -> SessionCoordinatorConfiguration {
        // Only moving the mouse does not stop it: a click, a key and Esc twice still do.
        SessionCoordinatorConfiguration(interruptOnMouseMove: false, defaultLocale: Self.speechLocale(), silentMode: silentMode)
    }

    #if os(Windows)
    private static let promptConfiguration = PlannerPromptConfiguration(isWindows: true)

    /// The language of recognition and of the voice, from Windows itself: Foundation answers `en-001` here whatever
    /// the person's language, and Portuguese speech would be recognized as English.
    static func speechLocale() -> String {
        var format = [WCHAR](repeating: 0, count: Int(LOCALE_NAME_MAX_LENGTH)), region = format
        _ = GetUserDefaultLocaleName(&format, Int32(format.count))
        _ = GetUserDefaultGeoName(&region, Int32(region.count))
        func text(_ name: [WCHAR]) -> String { String(decoding: name.prefix { $0 != 0 }, as: UTF16.self) }
        return SpeechLanguage.current().locale(preferredLanguages: personLanguages() + [text(format)], region: text(region))
    }
    #else
    private static let promptConfiguration = PlannerPromptConfiguration(isLinux: true)

    /// The language of recognition and of the voice. Many people in Brazil have the system in English, and only the dates
    /// and the money are from there: that says what they speak.
    static func speechLocale(in environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        let formats = ["LC_TIME", "LC_MONETARY", "LC_NUMERIC"].compactMap { environment[$0] }
        return SpeechLanguage.current().locale(preferredLanguages: Locale.languages(in: environment) + formats, region: "")
    }
    #endif

    private func agentIdentity() -> AgentProcessIdentity {
        var names: Set<String> = ["Versailles", "versailles", "versailles-win", "VersaillesWinApp", "versailles-linux", "VersaillesLinuxApp"]
        if includeConsoleHostsAsOwn {
            names.formUnion(["WindowsTerminal", "Windows Terminal", "conhost", "OpenConsole",
                             "pwsh", "powershell", "cmd", "Command Prompt"])
        }
        return AgentProcessIdentity(
            pids: accessibility.ownProcessIDs,
            bundleIDPrefixes: ["dev.versailles"],
            processNames: names.sorted()
        )
    }

    /// Real user input for the interrupt detector, minus clicks that land on
    /// our own overlay windows (pill, confirmation card, invocation bar).
    private func filteredActivity() -> AsyncStream<UserInputEvent> {
        let withPoint = input.userActivityWithPoint
        let overlay = self.uiOverlay
        return AsyncStream { continuation in
            let task = Task {
                for await (event, point) in withPoint {
                    if let point, overlay?.isOwnPoint(point) == true { continue }
                    continuation.yield(event)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - High-level API

    /// Runs one finalized text turn to completion (typed into the invocation
    /// bar path uses `FastPathEngine.typedProviderID` so it is always
    /// addressed to the assistant).
    public func submitText(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await ensureSession()
        guard let session = currentSession() else { return }
        let now = Date()
        let transcript = Transcript(
            id: UUID(),
            text: trimmed,
            isFinal: true,
            locale: Self.speechLocale(),
            startedAt: now,
            updatedAt: now,
            providerID: FastPathEngine.typedProviderID
        )
        // The screen is read as the bar opens, and the bar takes the keyboard: that reading has no field in focus, and "corrige o
        // texto" would find none. On the Mac the panel leaves the focus where it is.
        await screenObserver.forgetReading()
        await session.runTurn(transcript: transcript)
    }

    /// Starts a voice listening turn.
    public func startListening() async {
        await ensureSession()
        guard hearsSpeech else { return await sayThereIsNoVoice() }
        stateLock.withLock { calledVoice }?.press()
        await currentSession()?.beginListening(locale: nil)
    }

    /// Before the microphone: with nothing to understand it, opening it would only end in "couldn't start listening".
    private func sayThereIsNoVoice() async {
        uiHost?.overlayShow(stateCode: WindowsOverlay.stateCode(for: .error),
                            detail: appText("Baixe uma voz em Configurações › Voz", "Download a voice in Settings › Voice"))
        try? await Task.sleep(for: .seconds(6))
        if await currentSession()?.state == .idle { uiHost?.overlayHide() }
    }

    /// Provider, voice, language or words changed: the session is built again, once the request under way ends. Changes that
    /// come while it waits are in the same building.
    @discardableResult
    func sessionPartsChanged() -> Task<Void, Never> {
        stateLock.withLock {
            needsRebuild = true
            if let rebuilding { return rebuilding }
            let task = Task {
                repeat {
                    while let state = await currentSession()?.state, ![.idle, .interrupted, .error].contains(state) {
                        try? await Task.sleep(for: .milliseconds(300))
                    }
                    stateLock.withLock { needsRebuild = false }
                    await reloadConfiguration()
                } while stateLock.withLock {
                    if !needsRebuild { rebuilding = nil }
                    return needsRebuild
                }
            }
            rebuilding = task
            return task
        }
    }

    /// There is a recognizer for what the person says.
    public var hearsSpeech: Bool { stateLock.withLock { canListen } }

    /// The bar opened. A browser has its page to read only some time after it is asked: asked now, it is there by the time the
    /// person ends the phrase.
    public func personCalled() {
        DispatchQueue.global(qos: .utility).async { _ = hiddenRects() }
    }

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

    /// "Manter a voz sempre pronta" or "Acionar pela voz" changed.
    func voiceSettingsChanged() async {
        if let parakeet = parakeetInUse() {
            if VoiceModelResidency.keepVoiceModelLoaded() || WakeSettings.load().isActive { parakeet.prepare() } else { parakeet.mayLeave() }
        }
        await names?.apply()
    }

    /// Somebody said the name. With a request it is done, and otherwise listened to. False: something else goes on.
    private func called(_ call: WakeActivation) async -> Bool {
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

    private func isResting() async -> Bool {
        guard let session = currentSession() else { return true }
        let state = await session.state, isReadingAloud = await session.isReadingAloud
        return [.idle, .interrupted, .error].contains(state) || isReadingAloud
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
            await startListening()
        }
    }

    /// Immediately interrupts the active turn or listening state.
    public func interrupt() async {
        await currentSession()?.interrupt(source: .ui)
    }

    /// True when the saved configuration has at least one enabled provider.
    public func hasEnabledProviders() async -> Bool {
        let configuration = (try? configurationStore.load()) ?? ProvidersConfiguration()
        return configuration.providers.contains { $0.enabled }
    }

    /// For the session there is and the ones built after it.
    func setSilentMode(_ on: Bool) async {
        stateLock.withLock { silentMode = on }
        await currentSession()?.setSilentMode(on)
    }
}
