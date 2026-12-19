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
    private let permissions: any PermissionsProvider
    private let store: ConfigurationStore
    private let factory: ProviderFactory
    private let defaults: UserDefaults
    private let shortcut: GlobalShortcut
    private let runDemo: @MainActor (String) async -> Bool
    private let onMute: @MainActor (Bool) -> Void
    private(set) var rows: [PermissionItemState] = []
    private(set) var recommendation: SpeechRecommendation?
    private(set) var descriptor: OnboardingStepDescriptor?
    private(set) var configuration = ProvidersConfiguration()
    private(set) var issues: [ProviderBuildIssue] = []
    public private(set) var state = OnboardingState()
    public private(set) var silent: Bool
    public private(set) var ready = false
    public private(set) var busy = false
    public var notice: String?
    var shortcutDraft = "Option+Space"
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
                defaults: UserDefaults = .standard, runDemo: @escaping @MainActor (String) async -> Bool,
                onMute: @escaping @MainActor (Bool) -> Void) {
        self.permissions = permissions
        self.shortcut = shortcut
        self.store = store
        self.defaults = defaults
        self.runDemo = runDemo
        self.onMute = onMute
        silent = defaults.bool(forKey: "Versailles.silent")
        factory = ProviderFactory(secretStore: secrets, transport: transport, platformFactories: factories)
        flow = OnboardingFlow(permissions: permissions, hardware: hardware, secretStore: secrets,
            configurationStore: store, transport: transport, platformFactories: factories, stateStore: progress)
    }

    public func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            configuration = try store.loadIfPresent() ?? .defaults
            _ = try await flow.restoreIfPresent()
            recommendation = await flow.evaluateSpeechRecommendation()
            await refreshPermissions()
            shortcutDraft = state.globalShortcut
            ready = true
            notice = nil
            if state.currentStep.order >= OnboardingStep.shortcutAndDemo.order {
                do { try shortcut.register(state.globalShortcut) }
                catch { notice = "Atalho indisponível. Escolha outra combinação." }
            }
            if state.currentStep.order >= OnboardingStep.providers.order { await inspectProviders() }
        } catch {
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
        await refreshPermissions()
        guard await flow.hasMinimumPermissions() else { return false }
        if !voice { return true }
        guard state.permissionStatuses[.microphone] == .granted else { return false }
        return state.selectedSpeechEngine != .appleSpeech || state.permissionStatuses[.speechRecognition] == .granted
    }

    func request(_ permission: Permission) async {
        _ = await permissions.request(permission)
        await refreshPermissions()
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

    func choose(_ option: SpeechEngineOption) async throws {
        try await flow.selectSpeechEngine(option)
        await update()
    }

    func mute(_ enabled: Bool) {
        silent = enabled
        defaults.set(enabled, forKey: "Versailles.silent")
        onMute(enabled)
    }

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

    private func inspectProviders() async {
        issues = await factory.build(configuration: configuration).issues
        _ = await flow.refreshDecisionKeyStatus(configuration: configuration)
        await update()
    }

    func save(_ entry: ConfiguredProvider, key: Secret? = nil) async throws {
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
            try await flow.saveAPIKey(key.reveal(), for: ref)
        }
        await inspectProviders()
        notice = "Ajustes do provedor salvos."
    }

    func test(_ entry: ConfiguredProvider) async {
        let result = await flow.testConnection(configuration: .init(providers: [entry]))
        switch result {
        case .passed: notice = "Provedor pronto na verificação local. A API não foi consultada."
        default: notice = "Provedor indisponível. Confira a chave e se ele está ativo."
        }
    }

    public func routingServices() async -> RoutingServices {
        guard state.currentStep == .completed, !state.fastPathOnlyMode, state.configuredDecisionKeyPresent else {
            return RoutingServices(registry: ProviderRegistry())
        }
        let entries = configuration.providers.filter { $0.effectiveKind == .decision || $0.effectiveKind == .generator }
        return RoutingServices(registry: await factory.build(configuration: .init(providers: entries)).registry)
    }

    /// Never fall back to cloud transcription when the user chose local speech.
    public func voiceProviders() async throws -> (any SpeechToTextProvider, (any TextToSpeechProvider)?) {
        guard let selected = state.selectedSpeechEngine, !state.skippedSteps.contains(.voice),
              selected != .parakeetLocal else { throw VersaillesError.missingCapability("speech") }
        let entries = configuration.providers.filter {
            if $0.effectiveKind == .speechToText {
                return $0.type == (selected == .appleSpeech ? .apple : .openAISpeech)
            }
            return $0.effectiveKind == .textToSpeech
        }
        let registry = await factory.build(configuration: .init(providers: entries)).registry
        guard let speech = await registry.speechToTextProvider() else {
            throw VersaillesError.missingCapability("speech")
        }
        return (speech, await registry.textToSpeechProvider())
    }
}
