import Foundation
import Observation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// The same flow, store and provider factories back onboarding, settings and live sessions.
@MainActor @Observable
public final class ShellModel {
    let flow: OnboardingFlow
    let parakeet: ParakeetControl
    private let permissions: any PermissionsProvider
    private let store: ConfigurationStore
    private let factory: ProviderFactory
    let modelTransport: any HTTPTransport
    let secrets: any SecretStore
    @ObservationIgnored private(set) lazy var chatGPT = ChatGPTSignInModel(
        secretStore: secrets, transport: modelTransport, defaults: defaults,
        onChange: { [weak self] _ in Task { await self?.chatGPTAccountChanged() } }
    )
    private let defaults: UserDefaults
    private let shortcut: GlobalShortcut
    private let runDemo: @MainActor (String) async -> Bool
    private let onMute: @MainActor (Bool) -> Void
    private(set) var rows: [PermissionItemState] = []
    private(set) var recommendation: SpeechRecommendation?
    private(set) var descriptor: OnboardingStepDescriptor?
    private(set) var configuration = ProvidersConfiguration()
    private(set) var issues: [ProviderBuildIssue] = []
    private(set) var connectionStatuses: [ProviderID: ProviderConnectionStatus] = [:]
    // Only the runtime's closed codes survive a reload. The detailed report stays in memory.
    private var connectionErrors: [ProviderID: String] = [:]
    private(set) var modelListErrors: [ProviderID: String] = [:]
    public private(set) var state = OnboardingState()
    public private(set) var silent: Bool
    public private(set) var ready = false
    public private(set) var busy = false
    public var notice: String?
    var shortcutDraft = "Option+Space"
    var shortcutPressed: Bool { shortcut.feedback.pressed }
    var shortcutRegistered: Bool { shortcut.value == state.globalShortcut }
    var canContinue: Bool {
        switch state.currentStep {
        case .welcome: return true
        case .shortcutAndDemo:
            return state.demoCompleted && shortcutRegistered && shortcutDraft == state.globalShortcut
        default: return descriptor?.isComplete == true
        }
    }

    static let presets = ProvidersConfiguration.defaults.providers + [
        ConfiguredProvider.openAISpeechToText(enabled: true), .openAITextToSpeech(enabled: true)
    ]

    var remainingPresets: [ConfiguredProvider] {
        Self.presets.filter { entry in !configuration.providers.contains { $0.id == entry.id } }
    }

    public init(permissions: any PermissionsProvider, hardware: any HardwareProfileProvider,
                secrets: any SecretStore, transport: any HTTPTransport,
                factories: PlatformProviderFactories, shortcut: GlobalShortcut,
                store: ConfigurationStore = .init(), progress: OnboardingStateStore? = .init(),
                defaults: UserDefaults = .standard, parakeetManager: ParakeetModelManager = .init(),
                runDemo: @escaping @MainActor (String) async -> Bool,
                onMute: @escaping @MainActor (Bool) -> Void) {
        parakeet = ParakeetControl(service: .using(parakeetManager))
        self.permissions = permissions
        self.secrets = secrets
        modelTransport = transport
        self.shortcut = shortcut
        self.store = store
        self.defaults = defaults
        self.runDemo = runDemo
        self.onMute = onMute
        silent = defaults.bool(forKey: "Versailles.silent")
        factory = ProviderFactory(secretStore: secrets, transport: transport, platformFactories: factories)
        flow = OnboardingFlow(permissions: permissions, hardware: hardware, secretStore: secrets,
            configurationStore: store, transport: transport, platformFactories: factories, stateStore: progress,
            parakeetModelProvider: parakeet.service,
            parakeetModelDirectory: parakeetManager.modelDirectory)
    }

    public func load() async {
        guard !busy else {
            ShortcutTrace.log("load skipped: busy", level: .warning)
            return
        }
        busy = true
        defer { busy = false }
        do {
            configuration = try store.loadIfPresent() ?? .defaults
            _ = try await flow.restoreIfPresent()
            if configuration.providers.contains(where: { $0.type == .chatGPTSubscription }) {
                await chatGPT.load()
            }
            connectionErrors.removeAll()
            modelListErrors.removeAll()
            await refreshConnectionStatuses()
            recommendation = await flow.evaluateSpeechRecommendation()
            await refreshPermissions()
            shortcutDraft = state.globalShortcut
            ready = true
            notice = nil
            ShortcutTrace.log("load: step=\(state.currentStep.rawValue) shortcut=\(state.globalShortcut)")
            if state.currentStep.order >= OnboardingStep.shortcutAndDemo.order {
                do { try shortcut.register(state.globalShortcut) }
                catch {
                    ShortcutTrace.log("load: shortcut not registered: \(ShortcutTrace.describe(error))", level: .error)
                    notice = "Atalho indisponível. Escolha outra combinação."
                }
            } else {
                ShortcutTrace.log("load: shortcut not registered: onboarding before the shortcut step", level: .warning)
            }
            if state.currentStep.order >= OnboardingStep.providers.order { await inspectProviders() }
        } catch {
            ShortcutTrace.log("load failed: \(ShortcutTrace.describe(error))", level: .error)
            ready = false
            notice = "Não foi possível ler os ajustes. Confira os arquivos de configuração e tente novamente."
        }
    }

    private func update() async {
        state = await flow.currentState()
        descriptor = await flow.currentDescriptor()
    }

    public func refreshPermissions() async {
        rows = await flow.refreshPermissions()
        await update()
    }

    public func hasAccess(voice: Bool) async -> Bool {
        await missingPermission(voice: voice) == nil
    }

    /// The first permission that is off, in the order the person is asked for them, or nil when all needed are on.
    public func missingPermission(voice: Bool) async -> Permission? {
        await refreshPermissions()
        let needed: [Permission] = [.accessibility, .screenRecording, .inputMonitoring]
            + (voice ? [.microphone] : [])
            + (voice && state.selectedSpeechEngine == .appleSpeech ? [.speechRecognition] : [])
        return needed.first { state.permissionStatuses[$0] != .granted }
    }

    func request(_ permission: Permission) async {
        let result = await permissions.request(permission)
        await refreshPermissions()
        // When macOS already holds an answer for this app (for example after the signature changed), these two
        // requests show no prompt and the button looks dead: send the person to the right pane instead.
        // Only the Settings URL is opened; the privacy database is never touched.
        guard Self.requestMayShowNoPrompt(permission), result != .granted,
              state.permissionStatuses[permission] != .granted else { return }
        await permissions.openSystemSettings(for: permission)
        notice = Self.silentRequestNotice(preferredLanguages: Locale.preferredLanguages)
    }

    /// Screen recording and Input Monitoring requests are silent when macOS keeps a stored answer.
    static func requestMayShowNoPrompt(_ permission: Permission) -> Bool {
        permission == .screenRecording || permission == .inputMonitoring
    }

    /// Short line shown when a request came back without granting, in the system language.
    static func silentRequestNotice(preferredLanguages: [String]) -> String {
        if preferredLanguages.first?.lowercased().hasPrefix("pt") == true {
            return "O macOS não mostrou o aviso. Remova o Versailles antigo da lista com − e adicione de novo com +."
        }
        return "macOS did not show the prompt. Remove the old Versailles from the list with − and add it again with +."
    }

    func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard ready, !busy else { return }
        busy = true
        notice = nil
        Task {
            defer { busy = false }
            do {
                try await work()
                try await flow.persist()
            } catch is GlobalShortcut.ShortcutError {
                notice = "Atalho inválido ou em uso. Tente outra combinação."
            } catch {
                notice = "Não foi possível salvar. Confira os dados, as permissões e o acesso às Chaves."
            }
            await update()
        }
    }

    func next(skip: Bool = false) async throws {
        if skip {
            try await flow.skipCurrentStep()
        } else {
            guard canContinue else { throw VersaillesError.invalidInput("incomplete step") }
            if state.currentStep == .welcome { await flow.acknowledgeWelcome() }
            try await flow.advance()
        }
        await update()
        if state.currentStep == .providers { await inspectProviders() }
        if state.currentStep == .shortcutAndDemo {
            do { try shortcut.register(state.globalShortcut) }
            catch { notice = "Atalho indisponível. Escolha outra combinação." }
        }
    }

    func back() async throws {
        guard state.currentStep.order > 0 else { return }
        try await flow.goTo(step: OnboardingStep.allOrdered[state.currentStep.order - 1])
        await update()
    }

    public func refreshSpeechRecommendation() async {
        recommendation = await flow.evaluateSpeechRecommendation()
    }

    func choose(_ option: SpeechEngineOption) async throws {
        if option == .parakeetLocal {
            do { try await parakeet.prepare() }
            catch is CancellationError {
                notice = "Preparação cancelada. O modelo continua neste Mac."
                return
            } catch ParakeetControl.PreparationError.timedOut {
                notice = "A preparação passou de um minuto. Tente de novo ou escolha outra voz."
                return
            } catch {
                notice = "Não foi possível preparar o Parakeet Ultra. Confira o modelo e tente novamente."
                return
            }
        }
        try await flow.selectSpeechEngine(option)
        await refreshSpeechRecommendation()
        await update()
    }

    func mute(_ enabled: Bool) {
        silent = enabled
        defaults.set(enabled, forKey: "Versailles.silent")
        onMute(enabled)
    }

    /// The shortcut recorder holds the hot key while it listens, so ⌥Espaço does not start a session.
    func suspendShortcut() { shortcut.suspend() }
    func resumeShortcut() throws { try shortcut.resume() }

    func applyShortcut() async throws {
        let prior = shortcut.value
        shortcutDraft = GlobalShortcut.spelling(shortcutDraft)
        try shortcut.register(shortcutDraft)
        do {
            try await flow.setGlobalShortcut(shortcutDraft)
            try await flow.persist()
        } catch {
            if let prior { try? shortcut.register(prior) } else { shortcut.unregister() }
            try? await flow.setGlobalShortcut(state.globalShortcut)
            throw error
        }
        await update()
        notice = "Atalho ativo."
    }

    func testDemo() async throws {
        guard shortcutRegistered, shortcutDraft == state.globalShortcut,
              await hasAccess(voice: false), await runDemo(flow.demoCommand()) else {
            notice = "Teste interrompido ou indisponível. Confira as permissões e tente de novo."
            return
        }
        try await flow.markDemoCompleted()
        await update()
        notice = "A Calculadora foi aberta pelo Versailles."
    }

    private func chatGPTAccountChanged() async {
        let id = ChatGPTSubscriptionGenerator.Configuration.defaultID
        await flow.invalidateConnectionStatus(for: id)
        connectionErrors[id] = nil
        modelListErrors[id] = nil
        await refreshConnectionStatuses()
        await inspectProviders()
        do { try await flow.persist() }
        catch { notice = "Não foi possível atualizar o estado da conexão do ChatGPT." }
    }

    func availableModels(_ entry: ConfiguredProvider, key: Secret?) async -> [String] {
        guard ready, !busy, !Task.isCancelled else { return [] }
        busy = true
        defer { busy = false }
        notice = nil
        modelListErrors[entry.id] = nil
        let result = await fetchModelList(entry, key: key)
        guard !Task.isCancelled else { return [] }
        switch result {
        case .loaded(let models) where !models.isEmpty:
            if entry.type == .chatGPTSubscription { return models.map(\.id) }
            return Array(Set(models.map(\.id))).sorted()
        case .unavailable(let report):
            notice = report.messagePtBR
        default:
            notice = "Lista indisponível. Digite o modelo."
        }
        if configuration.providers.contains(where: { $0.id == entry.id }) {
            modelListErrors[entry.id] = notice
        }
        return []
    }

    func connectionError(for id: ProviderID) -> String? {
        if let message = connectionErrors[id] { return message }
        guard let status = connectionStatuses[id], status.state == .failed else { return nil }
        guard let entry = configuration.providers.first(where: { $0.id == id }) else { return status.detailPtBR }
        return status.detailPtBR(for: entry)
    }

    func refreshConnectionStatuses(afterSaving savedID: ProviderID? = nil) async {
        if configuration.providers.contains(where: { $0.type == .chatGPTSubscription }) {
            await chatGPT.load()
        }
        let updated = await flow.connectionStatuses(in: configuration)
        connectionErrors = connectionErrors.filter { id, _ in
            guard let status = updated[id], status == connectionStatuses[id] else { return false }
            // A local probe can fail before any connection record exists.
            return id != savedID || status.state == .failed
        }
        connectionStatuses = updated
    }

    func presentConnectionReport(_ report: ProviderConnectionReport?) async {
        await refreshConnectionStatuses()
        notice = report?.messagePtBR ?? "Provedor indisponível."
        guard let report, report.failure != .cancelled, report.failure != .noFreeEndpoint else { return }
        modelListErrors[report.providerID] = nil
        connectionErrors[report.providerID] = report.isSuccess ? nil : report.messagePtBR
    }

    private func inspectProviders() async {
        issues = await factory.build(configuration: configuration).issues
        _ = await flow.refreshDecisionKeyStatus(configuration: configuration)
        await update()
    }

    func moveProvider(_ id: ProviderID, to index: Int) async throws {
        let proposed = orderedProviders(moving: id, to: index)
        try await flow.saveProvidersConfiguration(proposed)
        configuration = proposed
        await refreshConnectionStatuses()
        await inspectProviders()
    }

    func save(_ entry: ConfiguredProvider, key: Secret? = nil) async throws {
        // A subscription's reference holds the whole session, never an API key.
        let key = entry.type == .chatGPTSubscription ? nil : key
        var proposed = configuration
        if let index = proposed.providers.firstIndex(where: { $0.id == entry.id && $0.effectiveKind == entry.effectiveKind }) {
            proposed.providers[index] = entry
        } else {
            proposed.providers.append(entry)
        }
        if let key, key.reveal().trimmingCharacters(in: .whitespacesAndNewlines).count < OnboardingFlow.minimumAPIKeyLength {
            throw VersaillesError.invalidInput("key too short")
        }
        try await flow.saveProvidersConfiguration(proposed)
        configuration = proposed
        if let key, let ref = entry.secretRef {
            do { try await flow.saveAPIKey(key.reveal(), for: ref) }
            catch {
                // The configuration may already have invalidated an earlier test.
                await refreshConnectionStatuses(afterSaving: entry.id)
                throw error
            }
        }
        await refreshConnectionStatuses(afterSaving: entry.id)
        modelListErrors[entry.id] = nil
        await inspectProviders()
        notice = "Ajustes do provedor salvos."
    }

    func test(_ entry: ConfiguredProvider) async {
        let result = await flow.testConnection(configuration: .init(providers: [entry]))
        await refreshConnectionStatuses()
        switch result {
        case .passed:
            notice = "Provedor pronto na verificação local. A API não foi consultada."
            if connectionStatuses[entry.id]?.state != .failed { connectionErrors[entry.id] = nil }
        default:
            notice = "Provedor indisponível. Confira a chave e se ele está ativo."
            connectionErrors[entry.id] = notice
        }
    }

    public func routingServices(applications: (any FastPathApplicationResolving)? = nil) async -> RoutingServices {
        guard state.currentStep == .completed, !state.fastPathOnlyMode, state.configuredDecisionKeyPresent else {
            return RoutingServices(registry: ProviderRegistry(), applications: applications)
        }
        let entries = configuration.providers.filter { $0.effectiveKind == .decision || $0.effectiveKind == .generator }
        return RoutingServices(registry: await factory.build(configuration: .init(providers: entries)).registry,
                               applications: applications)
    }

    /// Never fall back to cloud transcription when the user chose local speech.
    public func voiceProviders() async throws -> (any SpeechToTextProvider, (any TextToSpeechProvider)?) {
        guard let selected = state.selectedSpeechEngine, !state.skippedSteps.contains(.voice) else {
            throw VersaillesError.missingCapability("speech")
        }
        let entries = configuration.providers.filter {
            if $0.effectiveKind == .speechToText {
                return selected != .parakeetLocal && $0.type == (selected == .appleSpeech ? .apple : .openAISpeech)
            }
            return $0.effectiveKind == .textToSpeech
        }
        let registry = await factory.build(configuration: .init(providers: entries)).registry
        if selected == .parakeetLocal {
            guard let provider = await parakeet.service.readyProvider() else {
                throw VersaillesError.missingCapability("speech")
            }
            await registry.register(provider, priority: 100)
        }
        guard let speech = await registry.speechToTextProvider() else {
            throw VersaillesError.missingCapability("speech")
        }
        return (speech, await registry.textToSpeechProvider())
    }
}
