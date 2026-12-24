import CWinNative
import Foundation
import WinSDK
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
    public let displayName = "Reconhecimento de voz indisponível"
    public let capabilities: Set<Capability> = [.speechToText]

    public init() {}

    public func supportedLocales() async -> [String] { [] }

    public func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        throw VersaillesError.unsupported("Nenhum provedor de speech-to-text está configurado")
    }
}

/// Event-driven wait for an application the turn opened to come to the front.
/// Polls the Win32 foreground window; no fixed sleeps beyond the 50 ms tick.
public struct WindowsFrontApplicationWaiter: FrontApplicationWaiting {
    public init() {}

    public func waitUntilFront(_ app: AppRef, timeout: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while true {
            if foregroundWindowSummary()?.pid == app.pid { return true }
            if clock.now >= deadline { return false }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}

/// One stderr line per diagnostic (planner calls, blocked steps, interrupts).
/// Ids, times and tags only — never the person's words nor the screen.
enum WindowsTrace {
    static func log(_ line: String) {
        // A GUI launch has no stderr: `write(_:)` traps there, the throwing form only fails.
        try? FileHandle.standardError.write(contentsOf: Data("[versailles] \(line)\n".utf8))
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
        case let .steps(steps, _, .local) where steps.isEmpty
            && engine.fastPath.evaluate(transcript: transcript, sessionOpen: context.sessionOpen, snapshot: snapshot,
                                        lastActionLine: context.history.last?.redactedLine).intent != nil:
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

/// Thread-safe box for the secure-field rectangles the screen source masks.
final class SecureFieldRectCache: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Rect] = []

    var rects: [Rect] {
        lock.withLock { storage }
    }

    func update(_ newRects: [Rect]) {
        lock.withLock { storage = newRects }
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
    /// `UserDefaults` key for the invocation hotkey (`"modifiers,vk"` decimal).
    public static let hotkeyDefaultsKey = "Versailles.hotkey"

    private let includeConsoleHostsAsOwn: Bool
    private let secrets: any SecretStore
    private let configurationStore: ConfigurationStore
    private let secureRects = SecureFieldRectCache()
    /// Lowers the sound of the computer while the person speaks, and gives it back.
    private let listeningVolume = ListeningVolume()
    private var listeningTask: Task<Void, Never>?
    /// Serializes session creation/teardown; held across `await` on purpose so
    /// two concurrent `ensureSession` callers cannot build two coordinators.
    private let sessionLock = NSLock()
    private let stateLock = NSLock()
    private var session: SessionCoordinator?
    private var secureRectsTask: Task<Void, Never>?
    private var silentMode: Bool
    private var calledVoice: CalledVoiceIO?
    private var canListen = false
    private var parakeet: WindowsParakeet?
    private let voiceModels = WindowsVoiceModels()
    private var fastPath: FastPathEngine?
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
        catalog = InstalledAppsCatalog(initialApps: applications.installedApplications())
        self.secrets = secrets ?? ChainedSecretStore(
            primary: WindowsCredentialStore(),
            fallback: EnvironmentSecretStore()
        )
        var observation = ScreenObserverConfiguration()
        // As in the Mac app: the first notification is often only the start of a change.
        observation.notificationsEndWait = false
        screenObserver = ScreenObserver(accessibilityReader: accessibility, screenSource: screen, configuration: observation)
        screen.secureRectsProvider = { [secureRects] in secureRects.rects + passwordManagerRects() }
    }

    // MARK: - Session lifecycle

    /// Builds a fresh coordinator (providers, router, voice) and starts it.
    /// No-op while a session is alive.
    public func start() async {
        await ensureSession()
    }

    /// Stops the active session (terminal for that coordinator) and the
    /// secure-field refresh loop. The assembly can `start()` again.
    public func stop() async {
        let current = sessionLock.withLock { () -> SessionCoordinator? in
            let current = session
            session = nil
            return current
        }
        secureRectsTask?.cancel()
        secureRectsTask = nil
        secureRects.update([])
        listeningTask?.cancel()
        listeningVolume.giveBackBeforeQuitting()
        if let current {
            await current.stop()
        }
    }

    /// Reloads `ProvidersConfiguration` and rebuilds the running session so
    /// provider/key changes apply without restarting the app.
    public func reloadConfiguration() async {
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
        if sessionLock.withLock({ session != nil }) { return }
        // Build outside the lock (makeSession awaits providers); the claim
        // below is atomic so a racing caller drops its duplicate instead of
        // starting a second coordinator.
        let coordinator = await makeSession()
        let claimed = sessionLock.withLock { () -> Bool in
            if session != nil { return false }
            session = coordinator
            return true
        }
        guard claimed else { return }
        listeningVolume.recover()
        let events = await eventBus.subscribe()
        listeningTask?.cancel()
        let conversation = stateLock.withLock { calledVoice }.map { openConversation(over: $0, coordinator) }
        listeningTask = Task {
            for await event in events { await conversation?.handle(event) }
            await conversation?.end()
        }
        await coordinator.start(monitorVoice: true)
        startSecureRectsRefresh()
    }

    private func openConversation(over voice: CalledVoiceIO, _ coordinator: SessionCoordinator) -> OpenConversation {
        OpenConversation(
            voice: voice,
            session: .init(listen: { [uiHost] in
                guard await coordinator.listenAgain() else { return false }
                uiHost?.overlayShow(stateCode: WindowsOverlay.stateCode(for: .listening), detail: "Pode continuar a falar")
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
        let registry = await buildRegistry()
        let router = await makeRouter(registry: registry)
        let executor = ActionExecutor(
            input: input,
            applications: applications,
            accessibility: accessibility,
            eventBus: eventBus,
            configuration: ActionExecutorConfiguration(interruptOnMouseMove: false),
            applicationResolver: catalog,
            textInserter: textInserter,
            pointerGuide: pointerGuide,
            style: { ActionStyle.load() },
            logSink: StderrLogSink()
        )
        let speechToText = onThisComputer(await registry.speechToTextProvider()) ?? UnavailableSpeechToTextProvider()
        let textToSpeech = await registry.textToSpeechProvider() ?? WindowsSapiTextToSpeechProvider()
        let voice = CalledVoiceIO(VoicePipeline(dependencies: .init(
            audioInput: listening.requests,
            speechToText: speechToText,
            textToSpeech: textToSpeech,
            audioOutput: assistantSpeakers
        )), soundPlaying: { CoreAudioPlaybackProbe.anotherProcessIsAudible() != false },
            isRequest: { [weak self, accessibility] words, soundPlaying in
                if self?.isForTheConversation(words, soundPlaying: soundPlaying) == true { return true }
                // As the Mac's open window: what that rule refused may be written on something to click in front.
                guard !soundPlaying else { return false }
                return await Self.answers(before: { try? await Task.sleep(for: .milliseconds(250)) }) {
                    await NamedInFront.isNamed(words, by: accessibility)
                }
            },
            wordsCount: { [uiHost] in uiHost?.invocationGivesWay() ?? true })
        stateLock.withLock { (calledVoice, canListen) = (voice, !(speechToText is UnavailableSpeechToTextProvider)) }
        let gate = SafetyStepGate(
            ownProcessIdentity: agentIdentity(),
            preferencesStore: UserDefaultsConfirmationPreferencesStore()
        )
        return SessionCoordinator(
            dependencies: .init(
                router: router,
                gate: gate,
                executor: executor,
                observer: screenObserver,
                voice: voice,
                overlay: overlay,
                journal: journal,
                eventBus: eventBus,
                userActivity: filteredActivity(),
                gateContextEnrichmentProvider: SessionGateEnrichment(),
                diagnostics: { WindowsTrace.log($0) },
                frontWaiter: WindowsFrontApplicationWaiter(),
                mediaPlayback: CoreAudioPlaybackProbe(),
                recentRequest: recentRequest
            ),
            configuration: sessionConfiguration(),
            applicationResolver: catalog
        )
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

    /// The model chosen for this computer, in front of the recognizer from Settings if there is one. With none in use,
    /// it leaves the memory.
    private func onThisComputer(_ reserve: (any SpeechToTextProvider)?) -> (any SpeechToTextProvider)? {
        guard let model = voiceModels.inUse, let folder = voiceModels.folder(of: model) else {
            stateLock.withLock { parakeet = nil }
            return reserve
        }
        let engine = stateLock.withLock { () -> WindowsParakeet in
            let engine = parakeet.flatMap { $0.folder == folder ? $0 : nil } ?? WindowsParakeet(folder: folder)
            parakeet = engine
            return engine
        }
        return WindowsParakeetProvider(hear: { try await engine.words(in: $0) }, reserve: reserve)
    }

    private func makeRouter(registry: ProviderRegistry) async -> any TurnRouter {
        var fastPathConfig = FastPathConfig.default
        // Windows aliases: spoken pt-BR/en names -> exe names the installed-app
        // catalog also lists as alternate names.
        fastPathConfig.appAliases["calculadora"] = "calc.exe"
        fastPathConfig.appAliases["calculator"] = "calc.exe"
        fastPathConfig.appAliases["bloco de notas"] = "notepad.exe"
        fastPathConfig.appAliases["notepad"] = "notepad.exe"
        fastPathConfig.systemFolders = WindowsApplicationController.systemFolders
        // "abre o X": a short name that is no installed app opens the site the browsers' history knows by it.
        let sites = BrowserHistorySites.shared
        sites.setupFinished()
        let resolver = DefaultBrowserApplicationResolver(
            base: catalog, defaultBrowser: WindowsApplicationController.defaultBrowser,
            knownSite: { sites.site(named: $0) }, firstKnownSitesArrived: { await sites.firstIndexArrived() },
            isRunning: WindowsApplicationController.isRunning)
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
            plannerPromptBuilder: PlannerPromptBuilder(configuration: PlannerPromptConfiguration(isWindows: true)),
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
        engine.onOrdinalGiveUp = { report in WindowsTrace.log(report.logLine) }
        engine.onStageText = { stage, text in ShortcutTrace.transcripts.record(stage, text) }
        return WindowsInvokedRouter(engine: engine, agent: agentIdentity())
    }

    func sessionConfiguration() -> SessionCoordinatorConfiguration {
        // Only moving the mouse does not stop it: a click, a key and Esc twice still do.
        SessionCoordinatorConfiguration(interruptOnMouseMove: false, defaultLocale: Self.speechLocale(), silentMode: silentMode)
    }

    /// The language of recognition and of the voice, from Windows itself: Foundation answers `en-001` here whatever
    /// the person's language, and Portuguese speech would be recognized as English.
    static func speechLocale() -> String {
        var name = [WCHAR](repeating: 0, count: Int(LOCALE_NAME_MAX_LENGTH))
        _ = GetUserDefaultLocaleName(&name, Int32(name.count))
        return SpeechLanguage.current().locale(preferredLanguages: [String(decodingCString: name, as: UTF16.self)])
    }

    private func agentIdentity() -> AgentProcessIdentity {
        var names: Set<String> = ["Versailles", "versailles", "versailles-win", "VersaillesWinApp"]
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

    private func startSecureRectsRefresh() {
        secureRectsTask?.cancel()
        secureRectsTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let rects = await self.accessibility.secureFieldRects(in: nil)
                self.secureRects.update(rects)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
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
            locale: "pt-BR",
            startedAt: now,
            updatedAt: now,
            providerID: FastPathEngine.typedProviderID
        )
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
        uiHost?.overlayShow(stateCode: WindowsOverlay.stateCode(for: .error), detail: "Baixe uma voz em Configurações › Voz neste computador")
        try? await Task.sleep(for: .seconds(6))
        if await currentSession()?.state == .idle { uiHost?.overlayHide() }
    }

    /// An item of the voice menu in Settings.
    public func performVoiceMenu(_ text: String) async {
        guard let command = WindowsVoiceModels.Command(text) else { return }
        await voiceModels.perform(command)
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

    /// The bar opened to speak or type: listens at once, unless a request is under way.
    public func listenForTheBar() async {
        await ensureSession()
        // Still open from the last request: this is a new one.
        await endListening()
        guard let state = await currentSession()?.state, [.idle, .interrupted, .error].contains(state) else { return }
        await startListening()
    }

    /// The person types instead, or closed the bar: the microphone closes, and nothing is told to be interrupted.
    public func endListening() async {
        guard let session = currentSession(), await session.state == .listening else { return }
        stateLock.withLock { calledVoice }?.endConversation()
        await session.endListening()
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

    /// Current silent-mode flag (settings window toggle).
    public var isSilentMode: Bool {
        stateLock.withLock { silentMode }
    }

    /// For the session there is and the ones built after it.
    func setSilentMode(_ on: Bool) async {
        stateLock.withLock { silentMode = on }
        await currentSession()?.setSilentMode(on)
    }

    /// The settings window serializes flat string/bool keys; this reads a
    /// string whether the JSON carried a string or a bool/number.
    private static func stringValue(_ object: [String: Any], _ key: String) -> String {
        switch object[key] {
        case let value as String: return value
        case let value as NSNumber: return value.stringValue
        case let value as Bool: return value ? "true" : "false"
        default: return ""
        }
    }

    /// The settings window's label of the person's own Claude plan, used through their Claude Code.
    private static let claudeSubscriptionLabel = "Claude (assinatura)"
    private static let openRouterLabel = "OpenRouter"
    private static let openCodeLabel = "OpenCode"
    private static let openCodeGoLabel = "OpenCode (Plano Go)"

    private static func sharedKeyService(forProviderLabel label: String) -> SharedKeyService? {
        switch label {
        case "QuebraGalho", "QuebraGalho (Anthropic)": return .quebraGalho
        case openCodeLabel, openCodeGoLabel: return .openCode
        default: return nil
        }
    }

    private static func boolValue(_ object: [String: Any], _ key: String) -> Bool {
        switch object[key] {
        case let value as Bool: return value
        case let value as String: return ["true", "1", "yes"].contains(value.lowercased())
        case let value as NSNumber: return value.boolValue
        default: return false
        }
    }

    // MARK: - Settings window support

    /// Flat JSON describing the current configuration for
    /// `WindowsUIHost.showSettings`.
    public func settingsStateJSON() async -> String {
        await voiceModels.connect(changed: { [weak self] in self?.sessionPartsChanged() ?? Task {} },
                                  show: { [uiHost] in uiHost?.settingsSetVoice(status: $0, menu: $1) })
        await voiceModels.refresh()
        let configuration = (try? configurationStore.load()) ?? ProvidersConfiguration()
        let primary = configuration.providers.first { $0.enabled && $0.effectiveKind == .generator }
            ?? configuration.providers.first { $0.enabled }
        let speech = configuration.providers.first {
            $0.enabled && $0.type == .openAISpeech && $0.effectiveKind == .speechToText
        }
        // The settings window speaks preset labels, not raw provider types;
        // a fresh install (no primary yet) defaults to QuebraGalho.
        var providerType = "QuebraGalho"
        var baseURL = "https://api.quebragalho.dev/v1"
        var model = "muse-ember-1.1"
        var hasApiKey = false
        var shareForDecision = false
        if let primary {
            if primary.openCodePlan == .go {
                providerType = Self.openCodeGoLabel
            } else if primary.openCodePlan == .balance {
                providerType = Self.openCodeLabel
            } else if primary.id.rawValue == "quebragalho"
                || (primary.type == .openAICompatible && primary.baseURL?.host?.lowercased() == "api.quebragalho.dev") {
                providerType = "QuebraGalho"
            } else if primary.id.rawValue == "quebragalho-anthropic"
                || (primary.type == .anthropic && primary.baseURL?.host?.lowercased() == "api.quebragalho.dev") {
                providerType = "QuebraGalho (Anthropic)"
            } else if primary.type == .claudeCodeSubscription {
                providerType = Self.claudeSubscriptionLabel
            } else if primary.baseURL?.host?.lowercased() == "openrouter.ai",
                      primary.secretRef.map({ $0.name == Self.secretRefName(forProviderLabel: Self.openRouterLabel) }) ?? true {
                // A key saved before this preset existed lives under the generic type and stays there.
                providerType = Self.openRouterLabel
            } else {
                providerType = primary.type.rawValue
            }
            baseURL = primary.baseURL?.absoluteString ?? ""
            model = primary.model
            if let ref = primary.secretRef {
                hasApiKey = (try? await secrets.secret(for: ref)) != nil
            }
            if let service = Self.sharedKeyService(forProviderLabel: providerType) {
                shareForDecision = configuration.providers.contains {
                    $0.enabled && $0.sharedKeyService == service && $0.functionGroup == .decision
                }
            }
        } else {
            // Onboarding: reflect whether the QuebraGalho credential already
            // exists (Credential Manager or VERSAILLES_QUEBRAGALO_API_KEY).
            hasApiKey = (try? await secrets.secret(for: SecretRef(name: "provider.quebragalho.apiKey"))) != nil
        }
        var object: [String: Any] = [
            "providerType": providerType,
            "baseURL": baseURL,
            "model": model,
            "hasApiKey": hasApiKey,
            "shareForDecision": shareForDecision,
            "sttEnabled": speech != nil,
            "sttModel": speech?.model ?? "",
            "personalWords": PersonalWords.load().words.joined(separator: ", "),
            "silentMode": silentMode,
            "useBrowserHistory": PrivacySettings.isUsingBrowserHistory(),
            "lowersSound": ListeningVolume.rule()(),
        ]
        let hardware = await WindowsHardwareProfileProvider().current()
        let memoryGB = hardware.physicalMemoryBytes / 1_000_000_000
        let osVersion = "\(hardware.osVersion.major).\(hardware.osVersion.minor).\(hardware.osVersion.patch)"
        object["hardwareSummary"] = "\(hardware.chip) - \(hardware.architecture) - \(memoryGB) GB - \(hardware.osName) \(osVersion)"
        object["permissionsSummary"] = await permissionsSummary()
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let json = String(data: data, encoding: .utf8) else { return "{}" }
        return json
    }

    private func permissionsSummary() async -> String {
        let provider = WindowsPermissionsProvider()
        var parts: [String] = []
        for permission in Permission.allCases {
            let status = await provider.status(permission)
            parts.append("\(permission.rawValue): \(status.rawValue)")
        }
        return parts.joined(separator: ", ")
    }

    /// Applies the settings window's saved JSON: silent mode, the primary
    /// provider entry (type/base URL/model/API key) and the optional
    /// speech-to-text entry. Then reloads the running session.
    public func applySettings(json: String) async {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if Self.boolValue(object, "silentMode") != isSilentMode {
            let value = Self.boolValue(object, "silentMode")
            UserDefaults.standard.set(value, forKey: Self.silentModeDefaultsKey)
            await setSilentMode(value)
        }
        // Both are read again at every use, so they apply at once.
        if object["useBrowserHistory"] != nil {
            PrivacySettings(useBrowserHistory: Self.boolValue(object, "useBrowserHistory")).save()
        }
        if object["lowersSound"] != nil {
            UserDefaults.standard.set(Self.boolValue(object, "lowersSound"), forKey: ListeningVolume.enabledKey)
        }
        if object["personalWords"] != nil {
            let rawWords = Self.stringValue(object, "personalWords")
            let entries = rawWords.split(whereSeparator: { $0 == "," || $0.isNewline }).map(String.init)
            PersonalWords(entries).save()
        }
        var configuration = (try? configurationStore.load()) ?? ProvidersConfiguration()
        let model = Self.stringValue(object, "model").trimmingCharacters(in: .whitespacesAndNewlines)
        // Without the person's yes to the risk nothing about the provider changes.
        let label = Self.stringValue(object, "providerType")
        if label == Self.claudeSubscriptionLabel, !acceptsClaudeRisk() {
            uiHost?.settingsSetTestResult(message: ClaudeCodeError.riskNotAccepted.message(), ok: false)
            return
        }
        if !model.isEmpty {
            let ref = SecretRef(name: Self.secretRefName(forProviderLabel: label))
            let apiKey = Self.stringValue(object, "apiKey").trimmingCharacters(in: .whitespacesAndNewlines)
            if !apiKey.isEmpty {
                try? await secrets.setSecret(Secret(apiKey), for: ref)
            }
            // An empty password field keeps whatever credential already
            // exists: saved in Credential Manager or provided by the
            // environment (e.g. VERSAILLES_QUEBRAGALO_API_KEY).
            let storedKey = (try? await secrets.secret(for: ref)) != nil
            let hasKey = !apiKey.isEmpty || Self.boolValue(object, "hasApiKey") || storedKey
            if let (provider, _) = buildConfiguredProvider(from: object, hasKey: hasKey) {
                // Replace whichever managed generator entry was active so
                // switching presets in Settings never leaves two primaries.
                configuration.providers.removeAll {
                    ["primary", "quebragalho", "quebragalho-anthropic", "opencode"].contains($0.id.rawValue)
                        || $0.type == .claudeCodeSubscription
                }
                configuration.providers.append(provider)
                // Shared-key decision entry: only updated when the JSON carries `shareForDecision`.
                if object["shareForDecision"] != nil {
                    configuration.providers.removeAll {
                        ["quebragalho-decision", "opencode-decision"].contains($0.id.rawValue)
                    }
                    if Self.boolValue(object, "shareForDecision"),
                       let service = Self.sharedKeyService(forProviderLabel: label) {
                        let plan: OpenCodePlan? = label == Self.openCodeGoLabel ? .go
                            : label == Self.openCodeLabel ? .balance : nil
                        var decisionEntry = configuration.entry(
                            turningOn: .decision,
                            of: service,
                            workingKey: hasKey ? ref : nil,
                            plan: plan
                        )
                        // When QuebraGalho (Anthropic) holds its own key ref, keep the paired decision entry on that ref.
                        decisionEntry.secretRef = hasKey ? ref : nil
                        configuration.providers.append(decisionEntry)
                    }
                }
            }
        }
        // Speech-to-text: enabled with a model reuses the primary credential.
        let sttEnabled = Self.boolValue(object, "sttEnabled")
        // Left empty, it is the name the field shows in gray: dropping the switch in silence looked like a broken microphone.
        let typedModel = Self.stringValue(object, "sttModel").trimmingCharacters(in: .whitespacesAndNewlines)
        let sttModel = typedModel.isEmpty ? "whisper-1" : typedModel
        // The Claude plan has no address and no key to lend to speech: a recognizer already set up stays as it is.
        let keepsSpeech = label == Self.claudeSubscriptionLabel && sttEnabled
        if !keepsSpeech {
            configuration.providers.removeAll { $0.type == .openAISpeech && $0.effectiveKind == .speechToText }
        }
        if sttEnabled, !keepsSpeech {
            let refName = Self.secretRefName(forProviderLabel: Self.stringValue(object, "providerType"))
            let sttStoredKey = (try? await secrets.secret(for: SecretRef(name: refName))) != nil
            let hasKey = !Self.stringValue(object, "apiKey").isEmpty
                || Self.boolValue(object, "hasApiKey") || sttStoredKey
            configuration.providers.append(ConfiguredProvider(
                id: ProviderID(rawValue: "primary-stt"),
                type: .openAISpeech,
                capabilities: [.speechToText, .audioInput],
                priority: 1,
                enabled: true,
                baseURL: URL(string: Self.stringValue(object, "baseURL")),
                model: sttModel,
                secretRef: hasKey ? SecretRef(name: refName) : nil
            ))
        }
        try? configurationStore.save(configuration)
        await reloadConfiguration()
    }

    /// Tests the provider described by the settings JSON without saving it,
    /// then reports the pt-BR result back to the settings window. A key typed
    /// into the (unsaved) password field is overlaid for this request only.
    public func testConnection(json: String) async {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if Self.stringValue(object, "providerType") == Self.claudeSubscriptionLabel, !acceptsClaudeRisk() {
            uiHost?.settingsSetTestResult(message: ClaudeCodeError.riskNotAccepted.message(), ok: false)
            return
        }
        let ref = SecretRef(name: Self.secretRefName(forProviderLabel: Self.stringValue(object, "providerType")))
        let apiKey = Self.stringValue(object, "apiKey").trimmingCharacters(in: .whitespacesAndNewlines)
        let storedKey = (try? await secrets.secret(for: ref)) != nil
        let hasKey = !apiKey.isEmpty || storedKey
        guard let (entry, _) = buildConfiguredProvider(from: object, hasKey: hasKey) else { return }
        let draft = apiKey.isEmpty ? nil : (ref, Secret(apiKey))
        let store = DraftSecretStore(draft: draft, fallback: secrets)
        let tester = ProviderConnectionTester(secretStore: store, transport: URLSessionTransport())
        let report = await tester.test(entry)
        uiHost?.settingsSetTestResult(message: report.messagePtBR, ok: report.isSuccess)
    }

    /// The person's yes to using their Claude plan here, asked once, with the notice the Mac app shows. "No" is the default.
    private func acceptsClaudeRisk() -> Bool {
        let consent = ClaudeCodeRiskConsent()
        if consent.isAccepted { return true }
        let text = ClaudeCodeRiskNotice.body() + "\n\n" + ClaudeCodeRiskNotice.acceptButton() + "?"
        let answer = MessageBoxW(nil, wideString(text), wideString(ClaudeCodeRiskNotice.title()),
                                 UINT(MB_YESNO) | UINT(MB_ICONWARNING) | UINT(MB_DEFBUTTON2) | UINT(MB_SETFOREGROUND) | UINT(MB_TOPMOST))
        guard answer == IDYES else { return false }
        consent.accept()
        return true
    }

    /// Secret reference for the provider selected in the settings window.
    /// QuebraGalho presets use the canonical preset refs (also mapped by
    /// `EnvironmentSecretStore`); other types keep the legacy
    /// `provider.<type>.apikey` naming so previously saved keys stay reachable.
    private static func secretRefName(forProviderLabel label: String) -> String {
        switch label {
        case "QuebraGalho": return "provider.quebragalho.apiKey"
        case "QuebraGalho (Anthropic)": return "provider.quebragalho-anthropic.apiKey"
        case openCodeLabel, openCodeGoLabel: return "provider.opencode.apiKey"
        case openRouterLabel: return "provider.openrouter.apiKey"
        default:
            let type = ConfiguredProviderType(rawValue: label) ?? .openAICompatible
            return "provider.\(type.rawValue.lowercased()).apikey"
        }
    }

    /// Builds the generator provider described by the settings JSON, plus the
    /// secret reference its API key lives under. Returns nil when the model
    /// field is empty. `hasKey` reports that a credential already exists (a
    /// just-saved typed key, a stored one, or an env-provided one), keeping
    /// `secretRef` attached; without it the entry stays keyless.
    private func buildConfiguredProvider(from object: [String: Any], hasKey: Bool) -> (ConfiguredProvider, SecretRef)? {
        let label = Self.stringValue(object, "providerType")
        let model = Self.stringValue(object, "model").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return nil }
        let baseURLText = Self.stringValue(object, "baseURL").trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedBaseURL = baseURLText.isEmpty ? nil : URL(string: baseURLText)
        let ref = SecretRef(name: Self.secretRefName(forProviderLabel: label))

        switch label {
        case "QuebraGalho":
            var provider = ConfiguredProvider.quebraGalho(model: model, priority: 85, enabled: true)
            if let parsedBaseURL, parsedBaseURL.scheme != nil { provider.baseURL = parsedBaseURL }
            provider.secretRef = hasKey ? ref : nil
            return (provider, ref)
        case "QuebraGalho (Anthropic)":
            var provider = ConfiguredProvider.quebraGalhoAnthropic(model: model, priority: 84, enabled: true)
            if let parsedBaseURL, parsedBaseURL.scheme != nil { provider.baseURL = parsedBaseURL }
            provider.secretRef = hasKey ? ref : nil
            return (provider, ref)
        case Self.openCodeLabel, Self.openCodeGoLabel:
            let plan: OpenCodePlan = label == Self.openCodeGoLabel ? .go : .balance
            var provider = ConfiguredProvider.openCode(model: model, priority: 85).paid(by: plan).fitted()
            provider.secretRef = hasKey ? ref : nil
            return (provider, ref)
        case Self.claudeSubscriptionLabel:
            return (.claudeCodeSubscription(model: model, priority: 85), ref)
        default:
            let providerType = ConfiguredProviderType(rawValue: label) ?? .openAICompatible
            let provider = ConfiguredProvider(
                id: ProviderID(rawValue: "primary"),
                type: providerType,
                capabilities: Self.capabilities(for: providerType),
                priority: 0,
                enabled: true,
                baseURL: parsedBaseURL,
                model: model,
                secretRef: hasKey ? ref : nil
            )
            return (provider, ref)
        }
    }

    /// Read-through store that serves one unsaved draft key for its ref and
    /// delegates everything else to the real secret store.
    private struct DraftSecretStore: SecretStore {
        let draft: (ref: SecretRef, secret: Secret)?
        let fallback: any SecretStore

        func secret(for ref: SecretRef) async throws -> Secret? {
            if let draft, draft.ref == ref { return draft.secret }
            return try await fallback.secret(for: ref)
        }

        func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
            try await fallback.setSecret(secret, for: ref)
        }

        func removeSecret(for ref: SecretRef) async throws {
            try await fallback.removeSecret(for: ref)
        }
    }

    private static func capabilities(for type: ConfiguredProviderType) -> Set<Capability> {
        switch type {
        case .jev, .geminiDecision:
            return [.decisionChoice, .decisionNoul]
        case .openAISpeech:
            return [.speechToText, .audioInput]
        default:
            return [.textInput, .imageInput, .textGeneration, .streamingOutput]
        }
    }
}
