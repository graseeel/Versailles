import AppKit
import Observation
import VersaillesCore
import VersaillesMac
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

@MainActor
final class AppComposition {
    enum Trigger {
        case listen
        case text(String)
        case calculator(String)
    }

    /// Observation points for the one-shot agent test mode. They never approve a confirmation.
    struct AgentTestHooks {
        /// Replaces the configured decision and planner providers (scripted provider), when set.
        var registry: ProviderRegistry?
        var event: @MainActor (AgentEvent) async -> Void
        var timing: @MainActor (LoopTimingEvent) async -> Void
    }

    private let microphone = EngineAudioInput()
    private let permissions = MacPermissionsProvider()
    private let stateChanged: @MainActor (AgentState) -> Void
    private let activated: @MainActor () -> Void
    private let secretStore: any SecretStore
    private let httpTransport: any HTTPTransport
    private let usesTestKeys: Bool
    private(set) var lastProviderConfigSource: AgentTestProviderConfigSource?
    private(set) var running = false
    private var stopping = false
    private var session: SessionCoordinator?
    private var interruption: Task<Void, Never>?
    private var invocation: InvocationPanelController?
    private var invocationPreparing = false
    private let installedApplications = InstalledAppsCatalog()
    private lazy var applicationsMonitor = InstalledApplicationsMonitor(
        catalog: installedApplications, source: SpotlightInstalledApplicationSource())
    private(set) lazy var invocationModel = InvocationPanelModel()
    private(set) lazy var invocationWindow = InvocationPanelWindow(model: invocationModel)
    private(set) lazy var shortcut = GlobalShortcut(action: activated)
    private(set) lazy var overlay = NotchOverlay(audioLevels: microphone.level,
        onStop: { [weak self] in self?.stopRequested() }, onRetry: { [weak self] in self?.retryRequested() })
    var stopRequested: () -> Void = {}
    var retryRequested: () -> Void = {}

    private lazy var assembly = SessionAssembly(
        screen: ScreenCaptureKitSource(), accessibility: AXAccessibilityReader(),
        input: CGEventInputDriver(), applications: WorkspaceApplicationController(),
        microphone: microphone, speakers: EngineAudioOutput(), overlay: overlay,
        installedApplications: installedApplications,
        acceptsInput: { [weak overlay] event, point in
            overlay?.shouldInterrupt(for: event, mouseDown: point) ?? true
        })

    private(set) lazy var model = makeModel()

    private func makeModel() -> ShellModel {
        ShellModel(
            permissions: permissions, hardware: MacHardwareProfileProvider(), secrets: secretStore,
            transport: httpTransport, factories: Self.factories, shortcut: shortcut,
            runDemo: { [weak self] command in await self?.run(.calculator(command)) ?? false },
            onMute: { [weak self] muted in
                if let current = self?.session { Task { await current.setSilentMode(muted) } }
            })
    }

    private(set) lazy var setup = ShellWindow(model: model, onboarding: true)
    private(set) lazy var settings = ShellWindow(model: model, onboarding: false)

    init(stateChanged: @escaping @MainActor (AgentState) -> Void,
         activated: @escaping @MainActor () -> Void,
         secrets: any SecretStore = KeychainSecretStore(),
         transport: any HTTPTransport = URLSessionTransport(),
         usesTestKeys: Bool = false) {
        self.stateChanged = stateChanged
        self.activated = activated
        self.secretStore = secrets
        self.httpTransport = transport
        self.usesTestKeys = usesTestKeys
    }

    /// The session journal's sanitized entries, oldest first.
    func journalEntries() async -> [JournalEntry] { await assembly.journal.entries() }

    var invoking: Bool { invocation?.isActive == true || invocationPreparing }

    func toggleInvocation(textOnly: Bool = false) {
        if invocation?.isActive == true {
            invocation?.shortcutPressed()
            return
        }
        guard !invocationPreparing, !running else { return }
        let voiceSkipped = textOnly || model.state.selectedSpeechEngine == nil || model.state.skippedSteps.contains(.voice)
        invocationPreparing = true
        var currentToStop: SessionCoordinator?
        Task { [self] in
            defer {
                invocationPreparing = false
                if let currentToStop {
                    Task { await currentToStop.stop() }
                }
            }
            guard await model.hasAccess(voice: !voiceSkipped) else {
                model.notice = "Confira as permissões para usar este recurso."
                return
            }
            do {
                let events = EventBus()
                let router = await makeRouter()
                let speech: any SpeechToTextProvider
                let synthesis: (any TextToSpeechProvider)?
                if voiceSkipped {
                    speech = AppleSpeechProvider()
                    synthesis = nil
                } else {
                    (speech, synthesis) = try await model.voiceProviders()
                }
                let current = try assembly.makeSession(
                    router: router, speech: speech,
                    synthesis: synthesis ?? AppleTextToSpeechProvider(), silent: model.silent,
                    events: events)
                currentToStop = current
                guard let pipeline = await current.invocationVoicePipeline else {
                    await current.stop()
                    return
                }
                let controller = InvocationPanelController(
                    model: invocationModel,
                    voice: await InvocationVoiceAdapter(pipeline: pipeline),
                    coordinator: InvocationCoordinatorAdapter(session: current),
                    present: { [weak self] in
                        self?.invocationWindow.show(
                            onKey: { self?.invocation?.keyPressed() },
                            onCancel: { self?.invocation?.cancel() })
                    },
                    dismiss: { [weak self] in
                        self?.invocationWindow.hide()
                        Task { await self?.finishInvocation(current) }
                    },
                    announce: { NSAccessibility.post(element: NSApp as Any,
                        notification: .announcementRequested,
                        userInfo: [.announcement: $0, .priority: NSAccessibilityPriorityLevel.high.rawValue]) },
                    onFailure: { [weak self] in self?.model.notice = $0 })
                invocation = controller
                session = current
                currentToStop = nil
                let stream = await events.subscribe()
                let watcher = Task { [weak self] in
                    for await event in stream {
                        if case let .stateChanged(state) = event {
                            self?.stateChanged(state)
                            if state == .idle || state == .error { break }
                        }
                    }
                    await self?.finishInvocation(current)
                }
                await controller.prepareVoice()
                controller.open(voiceSkippedInOnboarding: voiceSkipped)
                await watcher.value
            } catch {
                model.notice = "Confira a voz selecionada, a chave do provedor e o Monitoramento de Entrada."
            }
        }
    }

    private func makeRouter() async -> any TurnRouter {
        if usesTestKeys || ProcessInfo.processInfo.environment["VERSAILLES_AGENT_TEST"] == "1" {
            let selection = await AgentTestProviderConfigSelector.select(
                hasTestKeys: usesTestKeys, onboardingCompleted: model.state.currentStep == .completed,
                secretStore: secretStore)
            lastProviderConfigSource = selection.source
            if selection.source == .testConfig, let configuration = selection.configuration {
                let factory = ProviderFactory(secretStore: secretStore, transport: httpTransport,
                                              platformFactories: Self.factories)
                let registry = await factory.build(configuration: configuration).registry
                return await RoutingServices(registry: registry, applications: installedApplications).makeRouter()
            }
        }
        return await model.routingServices(applications: installedApplications).makeRouter()
    }

    func startInstalledApplications() async {
        await applicationsMonitor.start()
        installedApplications.setMissHandler { [applicationsMonitor] in
            Task { await applicationsMonitor.refresh() }
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while installedApplications.snapshot().isEmpty && clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func runInvocationForAgentTest(_ command: String, hooks: AgentTestHooks) async -> Bool {
        guard !running, !invoking else { return false }
        running = true
        invocationPreparing = true
        defer {
            running = false
            invocationPreparing = false
            session = nil
            invocation = nil
            invocationWindow.hide()
            stateChanged(.idle)
        }
        guard await model.hasAccess(voice: false) else { return false }
        await startInstalledApplications()
        do {
            let events = EventBus()
            let observed = await events.subscribe()
            let stateStream = await events.subscribe()
            let registry: ProviderRegistry
            if let scripted = hooks.registry {
                registry = scripted
                lastProviderConfigSource = nil
            } else {
                let selection = await AgentTestProviderConfigSelector.select(
                    hasTestKeys: usesTestKeys, onboardingCompleted: model.state.currentStep == .completed,
                    secretStore: secretStore)
                lastProviderConfigSource = selection.source
                if selection.source == .testConfig, let configuration = selection.configuration {
                    let factory = ProviderFactory(secretStore: secretStore, transport: httpTransport,
                                                  platformFactories: Self.factories)
                    registry = await factory.build(configuration: configuration).registry
                } else {
                    registry = (await model.routingServices()).registry
                }
            }
            let current = try assembly.makeSession(
                router: await RoutingServices(registry: registry, applications: installedApplications).makeRouter(),
                speech: AppleSpeechProvider(), synthesis: AppleTextToSpeechProvider(), silent: true,
                events: events)
            session = current
            let observers = Task {
                for await event in observed { await hooks.event(event) }
            }
            let timing = await current.subscribeTiming()
            let timings = Task {
                for await event in timing { await hooks.timing(event) }
            }
            defer {
                observers.cancel()
                timings.cancel()
            }
            guard let pipeline = await current.invocationVoicePipeline else {
                await current.stop()
                return false
            }
            let controller = InvocationPanelController(
                model: invocationModel,
                voice: await InvocationVoiceAdapter(pipeline: pipeline),
                coordinator: InvocationCoordinatorAdapter(session: current),
                present: { [weak self] in
                    self?.invocationWindow.show(
                        onKey: { self?.invocation?.keyPressed() },
                        onCancel: { self?.invocation?.cancel() })
                },
                dismiss: { [weak self] in self?.invocationWindow.hide() },
                announce: { _ in })
            invocation = controller
            await controller.prepareVoice()
            controller.open(voiceSkippedInOnboarding: true)
            let completion = await TurnCompletion(session: current)
            invocationModel.draft = command
            controller.keyPressed()
            invocationModel.submit()
            for await event in stateStream {
                if case let .stateChanged(state) = event {
                    stateChanged(state)
                    if state == .idle || state == .error { break }
                }
            }
            let idle = await current.state == .idle
            let completed = await completion.succeeded()
            let succeeded = idle && completed
            await controller.shutdown()
            await current.stop()
            return succeeded
        } catch {
            model.notice = "Não foi possível concluir o comando digitado."
            return false
        }
    }

    private func finishInvocation(_ current: SessionCoordinator) async {
        guard session === current else { return }
        await current.stop()
        guard session === current else { return }
        session = nil
        invocation = nil
        invocationWindow.hide()
        stateChanged(.idle)
    }

    func stop() {
        invocation?.cancel()
        guard running, !stopping else { return }
        stopping = true
        if let session { interruption = Task { await session.interrupt(source: .ui) } }
    }

    @discardableResult
    func run(_ trigger: Trigger, agentTest: AgentTestHooks? = nil) async -> Bool {
        guard !running else { return false }
        running = true
        defer {
            running = false
            stopping = false
            session = nil
            interruption = nil
            stateChanged(.idle)
        }
        let listening: Bool
        if case .listen = trigger { listening = true } else { listening = false }
        guard await model.hasAccess(voice: listening) else {
            model.notice = "Confira as permissões para usar este recurso."
            return false
        }
        let events = EventBus()
        let stream = await events.subscribe()
        let observed = agentTest == nil ? nil : await events.subscribe()
        let current: SessionCoordinator
        do {
            let services: RoutingServices
            if case .calculator = trigger {
                lastProviderConfigSource = nil
                services = RoutingServices(registry: ProviderRegistry(), applications: installedApplications)
            } else if let registry = agentTest?.registry {
                lastProviderConfigSource = nil
                services = RoutingServices(registry: registry, applications: installedApplications)
            } else {
                let onboardingCompleted = model.state.currentStep == .completed
                let selection = await AgentTestProviderConfigSelector.select(
                    hasTestKeys: usesTestKeys,
                    onboardingCompleted: onboardingCompleted,
                    secretStore: secretStore)
                lastProviderConfigSource = selection.source
                if selection.source == .testConfig, let testConfig = selection.configuration {
                    let factory = ProviderFactory(
                        secretStore: secretStore,
                        transport: httpTransport,
                        platformFactories: Self.factories)
                    services = RoutingServices(registry: await factory.build(configuration: testConfig).registry,
                                               applications: installedApplications)
                } else {
                    services = await model.routingServices(applications: installedApplications)
                }
            }
            let router = await services.makeRouter()
            let speech: any SpeechToTextProvider
            let synthesis: (any TextToSpeechProvider)?
            if listening {
                (speech, synthesis) = try await model.voiceProviders()
            } else {
                speech = AppleSpeechProvider()
                synthesis = nil
            }
            guard !stopping else { return false }
            current = try assembly.makeSession(router: router, speech: speech,
                synthesis: synthesis ?? AppleTextToSpeechProvider(), silent: agentTest != nil || model.silent,
                events: events,
                reopenListeningOnAsk: listening)
        } catch {
            model.notice = "Confira a voz selecionada, a chave do provedor e o Monitoramento de Entrada."
            return false
        }
        session = current
        var observers: [Task<Void, Never>] = []
        if let agentTest, let observed {
            let timing = await current.subscribeTiming()
            observers.append(Task { for await event in observed { await agentTest.event(event) } })
            observers.append(Task { for await event in timing { await agentTest.timing(event) } })
        }
        defer { observers.forEach { $0.cancel() } }
        await current.start()
        let watch = Task { () -> AgentState? in
            for await event in stream {
                if case .stateChanged(let state) = event {
                    stateChanged(state)
                    if state == .idle || state == .error { return state }
                }
            }
            return nil
        }
        var success = false
        if !stopping {
            switch trigger {
            case .listen:
                let completion = await TurnCompletion(session: current)
                guard !stopping else { break }
                await current.beginListening()
                switch await watch.value {
                case .idle: success = await completion.succeeded()
                case .error: model.notice = "Não foi possível concluir o comando de voz."
                default: break
                }
            case .text(let text):
                let now = Date()
                success = await TurnCompletion.run(Transcript(id: UUID(), text: text, isFinal: true,
                    locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "keyboard"), using: current)
            case .calculator(let command):
                success = await assembly.runCalculator(using: current, command: command)
            }
        }
        await interruption?.value
        watch.cancel()
        _ = await watch.value
        await current.stop()
        if !observers.isEmpty {
            // Let the observers drain what the session already published before they are cancelled.
            try? await Task.sleep(for: .milliseconds(200))
        }
        return success && !stopping
    }

    private static let factories = PlatformProviderFactories(
        makeJev: { entry, key, transport in
            var config = JevDecisionProvider.Configuration(id: entry.id, model: entry.model, apiKey: key)
            config.displayName = entry.displayName ?? config.displayName
            config.baseURL = entry.baseURL ?? config.baseURL
            config.timeout = entry.limits?.timeoutDuration ?? config.timeout
            config.limits.maxQuestions = entry.limits?.maxQuestions ?? config.limits.maxQuestions
            config.limits.contextTokens = entry.limits?.contextTokens ?? config.limits.contextTokens
            config.capabilities.formIntersection(entry.capabilities)
            return JevDecisionProvider(configuration: config, transport: transport)
        },
        makeGeminiDecision: { entry, key, transport in
            var config = GeminiDecisionProvider.Configuration(id: entry.id, model: entry.model, apiKey: key)
            config.displayName = entry.displayName ?? config.displayName
            config.baseURL = entry.baseURL ?? config.baseURL
            config.timeout = entry.limits?.timeoutDuration ?? config.timeout
            config.limits.maxQuestions = entry.limits?.maxQuestions ?? config.limits.maxQuestions
            config.limits.contextTokens = entry.limits?.contextTokens ?? config.limits.contextTokens
            config.capabilities.formIntersection(entry.capabilities)
            return GeminiDecisionProvider(configuration: config, transport: transport)
        },
        makeAppleSpeech: { AppleSpeechProvider(id: $0.id) },
        makeAppleTextToSpeech: { AppleTextToSpeechProvider(id: $0.id) })
}
