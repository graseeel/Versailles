import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// Wires the full `VersaillesRuntime` pipeline on Windows: screen observer,
/// safety gate, executor, voice pipeline, router and session coordinator.
///
/// `SessionCoordinator` is single-use, so `reloadConfiguration()` stops the
/// current one and builds a fresh pipeline from the saved provider
/// configuration; `start()` after `stop()` does the same.
///
/// Here it is put together, started, stopped and built again. The ports of each part, what it keeps and where it is
/// connected are in a file of its own: `+Voice`, `+Screen`, `+Providers` and `+Router`.
public final class WindowsSessionAssembly: @unchecked Sendable {
    // MARK: - Platform ports (public so the app shell and CLI can reach them)

    public let screen: WindowsScreenSource
    public let accessibility: WindowsAccessibilityReader
    public let input: WindowsInputDriver
    public let applications: WindowsApplicationController
    public let textInserter: WindowsTextInserter
    /// The overlay the coordinator drives (native pill or a custom one).
    public let overlay: any Overlay
    /// The native overlay when one is in use: own-point filtering for user
    /// activity and `handleAction` routing for UI callbacks. Nil with a
    /// custom non-native overlay (there are then no own windows to filter).
    public let uiOverlay: WindowsOverlay?
    public let pointerGuide: WindowsPointerGuide
    public let uiHost: WindowsUIHost?
    /// What the browsers remember of the sites the person goes to; it reads nothing until the welcome is over.
    let historySites: BrowserHistorySites
    public let journal = ActionJournal()
    public let recentRequest = RecentRequest()
    public let eventBus = EventBus()
    public let catalog: InstalledAppsCatalog
    public let installedApplicationsMonitor: WindowsInstalledApplicationsMonitor
    public let screenObserver: ScreenObserver
    /// The detailed observer, as the Mac assembly exposes it: who has the generations and the raw facts.
    public var detailedObserver: any DetailedObserver { screenObserver }
    public let failureLog: FailureLogStore

    /// Why the voice did not work the last time, for Settings to say it again.
    public let lastVoiceTrouble = LastVoiceTrouble()

    let voice: VoicePorts
    let secrets: any SecretStore
    /// One for every session: a connection already open is used again.
    let transport: any HTTPTransport
    let configurationStore: ConfigurationStore
    let includeConsoleHostsAsOwn: Bool

    private let sessionLock = NSLock()
    private var session: SessionCoordinator?
    /// The session being put together: whoever needs one meanwhile waits for it.
    private var building: Task<Void, Never>?

    /// Guards what is below.
    let stateLock = NSLock()
    var voiceState: VoiceState
    var screenState = ScreenState()
    /// The grammar of the session there is.
    var fastPath: FastPathEngine?
    var test = TestHooks()
    private var rebuilding: Task<Void, Never>?
    private var needsRebuild = false
    var storedWake: WindowsWakeState?
    private let makePresence: @MainActor @Sendable () -> SessionPresence
    @MainActor private var activePresence: SessionPresence?
    /// Its own, as on the Mac: each one tells a single listener, and turning the name off would blind the session to the lock.
    @MainActor private(set) lazy var presenceForWake = makePresence()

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
    ///   - transport: what asks the providers; injectable for tests.
    ///   - microphone: the device, or what a test plays in its place.
    ///   - voicesFolder: where the voice models are; injectable for tests, which must not depend on what is installed.
    ///   - presence: factory for session presence observation; injectable for tests.
    public init(
        uiHost: WindowsUIHost? = nil,
        includeConsoleHostsAsOwn: Bool = true,
        overlay: (any Overlay)? = nil,
        pointerGuide: WindowsPointerGuide? = nil,
        secrets: (any SecretStore)? = nil,
        transport: any HTTPTransport = URLSessionTransport(),
        configurationStore: ConfigurationStore = ConfigurationStore(),
        microphone: any AudioInput = WindowsAudioInput(),
        voicesFolder: URL? = nil,
        failureLog: FailureLogStore? = nil,
        presence: (@MainActor @Sendable () -> SessionPresence)? = nil,
        historySites: BrowserHistorySites = .shared
    ) {
        self.historySites = historySites
        self.uiHost = uiHost
        self.includeConsoleHostsAsOwn = includeConsoleHostsAsOwn
        self.transport = transport
        self.configurationStore = configurationStore
        self.failureLog = failureLog ?? FailureLogStore(
            directoryURL: FailureLogStore.defaultDirectory(),
            appVersion: WindowsSettings.installedVersion() ?? "dev",
            isEnabled: UserDefaults.standard.bool(forKey: FailureLogStore.defaultsKey)
        )
        self.makePresence = presence ?? { [uiHost] in SessionPresence(host: uiHost) }

        let voice = VoicePorts(microphone: microphone, models: voicesFolder.map { WindowsVoiceModels(root: $0) } ?? WindowsVoiceModels())
        self.voice = voice
        voiceState = VoiceState(models: voice.models, configurationStore: configurationStore)
        screen = WindowsScreenSource()
        accessibility = WindowsAccessibilityReader(includeConsoleHostsAsOwn: includeConsoleHostsAsOwn)
        input = WindowsInputDriver(beforeVolumeKey: { [volume = voice.volume] in await volume.giveBackNow() })
        applications = WindowsApplicationController()
        textInserter = WindowsTextInserter(reader: accessibility)
        if let overlay {
            self.overlay = overlay
            self.uiOverlay = overlay as? WindowsOverlay
        } else {
            let native = WindowsOverlay(host: uiHost)
            self.overlay = HumanOverlay(base: native)
            self.uiOverlay = native
        }
        self.pointerGuide = pointerGuide ?? WindowsPointerGuide(host: uiHost)
        catalog = InstalledAppsCatalog(initialApps: applications.installedApplications(), aliases: WindowsApplicationController.aliases)
        installedApplicationsMonitor = WindowsInstalledApplicationsMonitor(catalog: catalog, read: applications.readAgain)
        // What `@` offers in the bar.
        let offered = catalog
        uiHost?.offerMentions { offered.snapshot() }
        self.secrets = secrets ?? ChainedSecretStore(
            primary: WindowsCredentialStore(),
            fallback: EnvironmentSecretStore()
        )
        // Its own windows are its own by the program as well: the ones of another copy of it, or of the terminal it runs in.
        var observation = ScreenObserverConfiguration(
            ownProcessID: ProcessInfo.processInfo.processIdentifier,
            ownBundleIdentifiers: Set(accessibility.ownProcessIDs.compactMap { processAppRef(pid: $0).bundleID }))
        // As in the Mac app: the first notification is often only the start of a change.
        observation.notificationsEndWait = false
        screenObserver = ScreenObserver(accessibilityReader: accessibility, screenSource: screen, configuration: observation)
        catalog.setMissHandler { [weak self] in self?.readApplications() }
        readApplications()
    }

    // MARK: - Session lifecycle

    /// Builds a fresh coordinator (providers, router, voice) and starts it.
    /// No-op while a session is alive.
    public func start() async {
        await ensureSession()
        await MainActor.run { [self] in
            if storedWake == nil { applyWakeNow(WakeSettings.load()) }
        }
    }

    /// Stops the active session (terminal for that coordinator).
    /// The assembly can `start()` again.
    public func stop() async {
        let current = sessionLock.withLock { () -> SessionCoordinator? in
            let current = session
            session = nil
            return current
        }
        await stopPresence()
        stopFollowing()
        await cancelSpokenTestListening()
        await stopMicrophoneTest()
        await requests.leave()
        stopWake()
        if let current {
            await answerSettles()
            await current.stop()
        }
    }

    @MainActor
    private func ensurePresenceStarted() -> SessionPresence {
        if let existing = activePresence {
            if !existing.isObserving {
                existing.start { [weak self] present in
                    if !present { self?.personBecameAbsent() }
                }
            }
            return existing
        }
        let presence = makePresence()
        activePresence = presence
        presence.start { [weak self] present in
            if !present { self?.personBecameAbsent() }
        }
        return presence
    }

    @MainActor
    private func stopPresence() {
        activePresence?.stop()
    }

    /// Re-checks with Windows right before acting: a lock whose message has not arrived yet still blocks actions.
    public func confirmSessionPresent() async -> Bool {
        await MainActor.run {
            ensurePresenceStarted().confirmPresent()
        }
    }

    /// Nobody is at the computer any more: forget the conversation, close the microphone, and stop any active action.
    private func personBecameAbsent() {
        recentRequest.conversation.forget()
        Task { [weak self] in
            guard let self else { return }
            await self.handlePersonLeft()
        }
    }

    /// Closes listening and interrupts any running action when the session locks, sleeps, or switches user.
    /// Screen readings still ask `ScreenOutOfReach` whether the screen can be seen.
    public func handlePersonLeft() async {
        recentRequest.conversation.forget()
        await stopMicrophoneTest()
        await voice.microphone.stop()
        await listening.closeIfUnused()
        await currentSession()?.interrupt(source: .safety)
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
        await answerSettles()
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
        await MainActor.run { _ = ensurePresenceStarted() }
        let coordinator = await makeSession()
        await follow(coordinator)
        hear(coordinator)
        await watchForTest(coordinator)
        // As on the Mac: the panel (here, `hear`) reads the request microphone, so a question can open its own.
        await coordinator.start(monitorVoice: false)
        sessionLock.withLock { (session, building) = (coordinator, nil) }
    }

    func currentSession() -> SessionCoordinator? {
        sessionLock.withLock { session }
    }

    func makeSession() async -> SessionCoordinator {
        await buildCoordinator(events: eventBus, install: true).coordinator
    }

    func makeJudgedSession(
        events: EventBus,
        mayTakeWordsInDoubt: @escaping @Sendable () async -> Bool
    ) async -> (coordinator: SessionCoordinator, called: CalledVoiceIO, fastPath: FastPathEngine?) {
        await buildCoordinator(events: events, mayTakeWordsInDoubt: mayTakeWordsInDoubt, install: false)
    }

    func installJudgedSession(_ current: SessionCoordinator, called: CalledVoiceIO, fastPath: FastPathEngine?) -> SessionCoordinator? {
        let previous = sessionLock.withLock { () -> SessionCoordinator? in
            let previous = session
            session = current
            return previous
        }
        stateLock.withLock {
            voiceState.called = called
            if let fastPath { self.fastPath = fastPath }
        }
        return previous
    }

    private func buildCoordinator(
        events: EventBus,
        mayTakeWordsInDoubt: (@Sendable () async -> Bool)? = nil,
        install: Bool
    ) async -> (coordinator: SessionCoordinator, called: CalledVoiceIO, fastPath: FastPathEngine?) {
        // The first request may be for an app of the Store.
        await stateLock.withLock { screenState.readingApplications }?.value
        let registry = await buildRegistry()
        let hooks = stateLock.withLock { test }
        let router: any TurnRouter
        let keptFastPath: FastPathEngine?
        if let hooked = hooks.router {
            router = hooked
            keptFastPath = nil
        } else {
            let made = await makeRouterWithFastPath(registry: hooks.registry ?? registry, keepFastPath: install)
            router = made.router
            keptFastPath = made.fastPath
        }
        let executor: any StepExecutor = hooks.executor ?? makeExecutor()
        let called = await makeVoice(registry: registry, install: install)
        var dependencies = SessionCoordinator.Dependencies(
            router: router,
            gate: makeGate(),
            executor: executor,
            observer: hooks.observer ?? detailedObserver,
            voice: called,
            overlay: overlayWhileSpeaking(),
            journal: journal,
            eventBus: events,
            userActivity: filteredActivity(),
            diagnostics: { WindowsTrace.log($0) },
            recentRequest: recentRequest,
            mayTakeWordsInDoubt: mayTakeWordsInDoubt,
            confirmPresent: { [weak self] in await self?.confirmSessionPresent() ?? true },
            keepsMicrophoneOnVoiceStop: { [weak self, weak called] in called?.isConversing == true && self?.hearsHere == true }
        )
        connectScreen(to: &dependencies)
        connectVoice(to: &dependencies)
        let coordinator = SessionCoordinator(
            dependencies: dependencies, configuration: sessionConfiguration(), applicationResolver: namedApplications(),
            system: .windows
        )
        return (coordinator, called, keptFastPath)
    }

    func sessionConfiguration() -> SessionCoordinatorConfiguration {
        // Only moving the mouse does not stop it: a click, a key and Esc twice still do.
        var configuration = SessionCoordinatorConfiguration(interruptOnMouseMove: false)
        connectVoice(to: &configuration)
        return configuration
    }

    /// Provider, voice, language or words changed: the session is built again, once the request under way ends. Changes that
    /// come while it waits are in the same building.
    @discardableResult
    func sessionPartsChanged() -> Task<Void, Never> {
        lastVoiceTrouble.forget()
        return stateLock.withLock {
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

    // MARK: - High-level API

    /// Runs one finalized text turn to completion (typed into the invocation
    /// bar path uses `FastPathEngine.typedProviderID` so it is always
    /// addressed to the assistant).
    public func submitText(_ text: String, mentioning apps: [MentionedApplication] = []) async {
        guard let (transcript, session) = await typed(text, mentioning: apps) else { return }
        await requests.begins(opensMicrophone: false)
        await session.runTurn(transcript: transcript)
        await requests.cameBack(goesOn: true)
    }

    func typed(_ text: String, mentioning apps: [MentionedApplication] = []) async -> (Transcript, SessionCoordinator)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        await ensureSession()
        guard let session = currentSession() else { return nil }
        let now = Date()
        let transcript = Transcript(
            id: UUID(),
            text: trimmed,
            isFinal: true,
            locale: Self.speechLocale(),
            startedAt: now,
            updatedAt: now,
            providerID: FastPathEngine.typedProviderID,
            mentionedApplications: apps
        )
        return (transcript, session)
    }

    /// Immediately interrupts the active turn or listening state.
    public func interrupt() async {
        await currentSession()?.interrupt(source: .ui)
        await closeEarlyCall()
        await endTheWindow()
    }
}
