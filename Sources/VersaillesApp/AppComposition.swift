import AppKit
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

    private let microphone = EngineAudioInput()
    private let permissions = MacPermissionsProvider()
    private let stateChanged: @MainActor (AgentState) -> Void
    private let activated: @MainActor () -> Void
    private(set) var running = false
    private var stopping = false
    private var session: SessionCoordinator?
    private var interruption: Task<Void, Never>?
    private(set) lazy var shortcut = GlobalShortcut(action: activated)
    private(set) lazy var overlay = NotchOverlay(audioLevels: microphone.level,
        onStop: { [weak self] in self?.stopRequested() }, onRetry: { [weak self] in self?.retryRequested() })
    var stopRequested: () -> Void = {}
    var retryRequested: () -> Void = {}

    private lazy var assembly = SessionAssembly(
        screen: ScreenCaptureKitSource(), accessibility: AXAccessibilityReader(),
        input: CGEventInputDriver(), applications: WorkspaceApplicationController(),
        microphone: microphone, speakers: EngineAudioOutput(), overlay: overlay,
        acceptsInput: { [weak overlay] event, point in
            overlay?.shouldInterrupt(for: event, mouseDown: point) ?? true
        })

    private(set) lazy var model = makeModel()

    private func makeModel() -> ShellModel {
        ShellModel(
            permissions: permissions, hardware: MacHardwareProfileProvider(), secrets: KeychainSecretStore(),
            transport: URLSessionTransport(), factories: Self.factories, shortcut: shortcut,
            runDemo: { [weak self] command in await self?.run(.calculator(command)) ?? false },
            onMute: { [weak self] muted in
                if let current = self?.session { Task { await current.setSilentMode(muted) } }
            })
    }

    private(set) lazy var setup = ShellWindow(model: model, onboarding: true)
    private(set) lazy var settings = ShellWindow(model: model, onboarding: false)

    init(stateChanged: @escaping @MainActor (AgentState) -> Void, activated: @escaping @MainActor () -> Void) {
        self.stateChanged = stateChanged
        self.activated = activated
    }

    func stop() {
        guard running, !stopping else { return }
        stopping = true
        if let session { interruption = Task { await session.interrupt(source: .ui) } }
    }

    @discardableResult
    func run(_ trigger: Trigger) async -> Bool {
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
        let current: SessionCoordinator
        do {
            let services: RoutingServices
            if case .calculator = trigger {
                services = RoutingServices(registry: ProviderRegistry())
            } else {
                services = await model.routingServices()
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
                synthesis: synthesis ?? AppleTextToSpeechProvider(), silent: model.silent, events: events,
                reopenListeningOnAsk: listening)
        } catch {
            model.notice = "Confira a voz selecionada, a chave do provedor e o Monitoramento de Entrada."
            return false
        }
        session = current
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
