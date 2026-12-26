// PORT: an older form of `VersaillesWindows/WindowsSessionAssembly.swift`, until Linux has what that one asks of the system.
import CWinNative
import Foundation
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
///
/// Here it is put together, started and stopped. What each part connects is in a file of its own: `LinuxScreenSession`,
/// `LinuxVoiceSession`, `LinuxWake`, `LinuxPresence` and `LinuxProviderSession`.
public final class WindowsSessionAssembly: @unchecked Sendable {
    /// In the place of the screen of this computer and of the hands on it. What asks is always the real gate.
    struct TestHooks: Sendable {
        var observer: (any Observer)?
        var executor: (any StepExecutor)?
    }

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
    let assistantSpeakers: AssistantSpeakers
    /// The overlay the coordinator drives (native pill or a custom one).
    public let overlay: any Overlay
    /// The native overlay when one is in use: own-point filtering for user
    /// activity and `handleAction` routing for UI callbacks. Nil with a
    /// custom non-native overlay (there are then no own windows to filter).
    public let uiOverlay: WindowsOverlay?
    public let pointerGuide: WindowsPointerGuide
    public let uiHost: WindowsUIHost?
    public let journal = ActionJournal()
    let pointerTrail = PointerTrail()
    public let recentRequest = RecentRequest()
    public let eventBus = EventBus()
    public let catalog: InstalledAppsCatalog
    public let screenObserver: ScreenObserver

    /// `UserDefaults` key mirroring the settings window's silent-mode toggle.
    public static let silentModeDefaultsKey = "Versailles.silentMode"

    private let includeConsoleHostsAsOwn: Bool
    let secrets: any SecretStore
    let configurationStore: ConfigurationStore
    let transport: any HTTPTransport
    /// What the voice, and what tells whether the person is there, keep between sessions: a new thing to keep goes in them.
    let voiceSession = LinuxVoiceSession()
    let presence = LinuxPresence()
    /// The app leaves it empty.
    var test = TestHooks()
    /// Lowers the sound of the computer while the person speaks, and gives it back.
    let listeningVolume = ListeningVolume()
    private var listeningTask: Task<Void, Never>?
    private let sessionLock = NSLock()
    let stateLock = NSLock()
    private var session: SessionCoordinator?
    /// The session being put together: whoever needs one meanwhile waits for it.
    private var building: Task<Void, Never>?
    var silentMode: Bool
    var calledVoice: CalledVoiceIO?
    var canListen = false
    var parakeet: WindowsParakeet?
    var stopListener: StopOnlyListener?
    /// Listens for the name between requests. Nil with nothing on the screen to show it.
    private(set) var names: NameListening?
    /// Another folder in the tests that start it: the person's model would take seconds to load, and be cut in the middle.
    var voiceModels = WindowsVoiceModels()
    let answerVoices: WindowsVoiceModels? = WindowsVoiceModels(models: [.answers], key: WindowsVoiceModels.answerChoiceKey)
    var answerVoice: LinuxAnswerVoice?
    var fastPath: FastPathEngine?
    var readingApplications: Task<Void, Never>?
    var lastReading: ContinuousClock.Instant?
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
    ///   - transport: what asks the providers.
    public init(
        uiHost: WindowsUIHost? = nil,
        includeConsoleHostsAsOwn: Bool = true,
        overlay: (any Overlay)? = nil,
        pointerGuide: WindowsPointerGuide? = nil,
        secrets: (any SecretStore)? = nil,
        transport: any HTTPTransport = URLSessionTransport(),
        configurationStore: ConfigurationStore = ConfigurationStore()
    ) {
        self.uiHost = uiHost
        self.includeConsoleHostsAsOwn = includeConsoleHostsAsOwn
        self.configurationStore = configurationStore
        self.transport = transport
        self.silentMode = UserDefaults.standard.bool(forKey: Self.silentModeDefaultsKey)
        // The person may call before the first session is ready, which tells it for sure.
        canListen = voiceModels.inUse != nil || !Self.isLocalOnly(beside: configurationStore)
            && (try? configurationStore.load()).flatMap(WindowsProviderForm.speech)?.enabled == true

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
        names = listenForTheName(showingOn: uiHost)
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

    func ensureSession() async {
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
        listeningTask = follow(coordinator, events)
        await coordinator.start(monitorVoice: true)
        sessionLock.withLock { (session, building) = (coordinator, nil) }
        await names?.apply()
    }

    func currentSession() -> SessionCoordinator? {
        sessionLock.withLock { session }
    }

    private func makeSession() async -> SessionCoordinator {
        // The first request may be for an app of the Store.
        await stateLock.withLock { readingApplications }?.value
        let registry = await buildRegistry()
        let router = await makeRouter(registry: registry)
        let hooks = test
        let (voice, stopListener) = await makeVoice(over: registry)
        let gate = SafetyStepGate(
            ownProcessIdentity: agentIdentity(),
            preferencesStore: UserDefaultsConfirmationPreferencesStore(),
            diagnostics: { WindowsTrace.log($0) },
            readAround: { [accessibility] in await accessibility.surroundings(of: $0) }
        )
        var dependencies = SessionCoordinator.Dependencies(
            router: router,
            gate: gate,
            executor: hooks.executor ?? makeExecutor(),
            observer: hooks.observer ?? screenObserver,
            voice: voice,
            overlay: HumanOverlay(base: overlay),
            journal: journal,
            eventBus: eventBus,
            userActivity: filteredActivity(),
            diagnostics: { WindowsTrace.log($0) },
            stopListener: stopListener,
            recentRequest: recentRequest
        )
        connectScreen(to: &dependencies)
        connectVoice(to: &dependencies)
        connectPresence(to: &dependencies)
        return SessionCoordinator(dependencies: dependencies, configuration: sessionConfiguration(), applicationResolver: resolver)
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
        if isLocalMode { engine.missingDecision = .localMode }
        connectScreen(to: &engine, over: resolver)
        engine.onScreenIntent = { report in WindowsTrace.log(report.logLine) }
        engine.onOrdinalGiveUp = { report in WindowsTrace.log(report.logLine) }
        engine.onStageText = { stage, text in ShortcutTrace.transcripts.record(stage, text) }
        return WindowsInvokedRouter(engine: engine, agent: agentIdentity())
    }

    func sessionConfiguration() -> SessionCoordinatorConfiguration {
        // Only moving the mouse does not stop it: a click, a key and Esc twice still do.
        var configuration = SessionCoordinatorConfiguration(interruptOnMouseMove: false, defaultLocale: Self.speechLocale(), silentMode: silentMode)
        connectVoice(to: &configuration)
        return configuration
    }

    private static let promptConfiguration = PlannerPromptConfiguration(isLinux: true)

    /// The language of recognition and of the voice. Many people in Brazil have the system in English, and only the dates
    /// and the money are from there: that says what they speak.
    static func speechLocale(in environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        let formats = ["LC_TIME", "LC_MONETARY", "LC_NUMERIC"].compactMap { environment[$0] }
        return SpeechLanguage.current().locale(preferredLanguages: Locale.languages(in: environment) + formats, region: "")
    }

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

    /// Immediately interrupts the active turn or listening state.
    public func interrupt() async {
        await currentSession()?.interrupt(source: .ui)
    }

    /// For the session there is and the ones built after it.
    func setSilentMode(_ on: Bool) async {
        stateLock.withLock { silentMode = on }
        await currentSession()?.setSilentMode(on)
    }
}
