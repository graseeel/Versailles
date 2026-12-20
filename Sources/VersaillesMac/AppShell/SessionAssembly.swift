import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// Services shared by the routing port and the streaming planner.
public struct RoutingServices: Sendable {
    public let registry: ProviderRegistry
    public let fastPath: FastPathEngine
    public let prompt = PlannerPromptBuilder()
    public let parser = StreamingPlanParser()

    public init(registry: ProviderRegistry,
                applications: (any FastPathApplicationResolving)? = nil) {
        self.registry = registry
        var config = FastPathConfig.default
        config.appAliases["calculadora"] = "com.apple.calculator"
        config.appAliases["calculator"] = "com.apple.calculator"
        fastPath = FastPathEngine(config: config, appResolver: applications)
    }

    public func makeRouter() async -> any TurnRouter {
        let decision = await registry.decisionProvider(requiring: [.decisionChoice, .decisionNoul])
        let generator = await registry.generatorProvider(requiring: [.textGeneration, .streamingOutput])
        return InvokedRouter(engine: TurnRouterEngine(fastPath: fastPath,
            decisionProvider: decision, generator: generator, plannerPromptBuilder: prompt, planParser: parser))
    }
}

/// The menu, settings, confirmation panel and overlay all run in the app process.
private enum ShellIdentity {
    static let pid = ProcessInfo.processInfo.processIdentifier
    static let bundles: Set<String> = {
        var ids: Set<String> = ["dev.versailles.app", "dev.versailles.testhost"]
        if let bundle = Bundle.main.bundleIdentifier { ids.insert(bundle) }
        return ids
    }()
    static let agent = AgentProcessIdentity(pids: [pid], bundleIDPrefixes: bundles.sorted())
}

/// Preserve the invocation's privacy boundary during speculation and final routing.
struct InvokedRouter: TurnRouter {
    let engine: TurnRouterEngine

    func warmUp() async { await engine.decisionProvider?.warmUp() }

    // Keep the original observation available to the safety gate. Only the outbound
    // tree is pruned, including descendants whose AX owner was not populated.
    static func externalSnapshot(_ source: AccessibilitySnapshot?,
                                 metadata: ObservationMetadata? = nil) -> AccessibilitySnapshot? {
        let identity = ShellIdentity.agent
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

    func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute? {
        var outbound = context
        outbound.snapshot = Self.externalSnapshot(context.snapshot, metadata: context.observationMetadata)
        return await engine.speculate(transcript: transcript, context: outbound)
    }

    // The engine checks image presence. Also discard a prepared batch or prompt
    // when the latest frame differs from the one embedded in the partial.
    private func reusable(_ route: PreparedRoute?, image: ImagePayload?) -> PreparedRoute? {
        guard let route else { return nil }
        switch route.payload {
        case .local:
            return route
        case let .decision(request):
            let visual = engine.decisionProvider?.capabilities.contains(.imageInput) == true
            let expected = visual ? image : nil
            for evidence in request.evidence {
                if case let .image(embedded) = evidence.value, embedded != expected { return nil }
            }
        case let .planner(request):
            let expected = engine.generator?.capabilities.contains(.imageInput) == true ? image : nil
            for part in request.messages.flatMap(\.content) {
                if case let .image(embedded) = part, embedded != expected { return nil }
            }
        }
        return route
    }

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        try await route(transcript: transcript, context: context, preparedRoute: nil)
    }

    func route(transcript: Transcript, context: RoutingContext, preparedRoute: PreparedRoute?) async throws -> TurnRoute {
        guard transcript.isFinal else { return .ignore }
        let snapshot = Self.externalSnapshot(context.snapshot, metadata: context.observationMetadata)
        let session = RouterSessionContext(sessionOpen: context.sessionOpen,
            lastActionLine: context.history.last?.redactedLine, actionHistory: context.history,
            snapshotGeneration: context.snapshotGeneration, screenImageFrameInPoints: context.screenImageFrameInPoints,
            observationMetadata: context.observationMetadata)
        // Keep the spoken explanation for an unavailable route.
        switch try await engine.route(transcript: transcript, snapshot: snapshot,
            screenImage: context.screenImage, context: session,
            speculated: reusable(preparedRoute, image: context.screenImage)) {
        case let .steps(steps, _, .local): return .local(steps: steps)
        case let .steps(steps, _, .decision): return .decision(steps: steps)
        case let .planned(stream, _): return .planner(stream: stream)
        case let .unableToDecide(message, _): return .local(steps: [], spokenReply: message)
        case .ignored, .steps: return .ignore
        }
    }

    func continuePlanner(transcript: Transcript, context: RoutingContext) async throws
        -> AsyncThrowingStream<PlannedStep, Error>? {
        guard let snapshot = Self.externalSnapshot(context.snapshot, metadata: context.observationMetadata),
              let generator = engine.generator else { return nil }
        let image = generator.capabilities.contains(.imageInput) ? context.screenImage : nil
        let request = engine.plannerPromptBuilder.makeRequest(transcript: transcript, snapshot: snapshot,
                                                             screenImage: image, actionHistory: context.history)
        return engine.planParser.parse(generator.generate(request), snapshot: snapshot,
                                       snapshotGeneration: context.snapshotGeneration ?? 0)
    }
}

/// Concrete platform ports are supplied at the executable boundary or by TestSupport.
public struct SessionAssembly: Sendable {
    public let observer: any Observer
    public let screenObserver: ScreenObserver?
    public var detailedObserver: (any DetailedObserver)? { observer as? any DetailedObserver }
    public let input: any InputDriver
    public let applications: any ApplicationController
    public let accessibility: any AccessibilityReader
    public let microphone: any AudioInput
    public let speakers: any AudioOutput
    public let overlay: any Overlay
    public let journal = ActionJournal()
    /// Session-safety facts handed to the coordinator before each gate evaluation.
    public let gateEnrichment: any StepGateContextEnrichmentProvider
    public let installedApplications: (any FastPathApplicationResolving)?
    let acceptsInput: @MainActor @Sendable (UserInputEvent, Point?) -> Bool

    public init(screen: any ScreenSource, accessibility: any AccessibilityReader,
                input: any InputDriver, applications: any ApplicationController,
                microphone: any AudioInput, speakers: any AudioOutput, overlay: any Overlay,
                observer: (any Observer)? = nil,
                gateEnrichment: any StepGateContextEnrichmentProvider = SessionGateEnrichment(),
                installedApplications: (any FastPathApplicationResolving)? = nil,
                acceptsInput: @escaping @MainActor @Sendable (UserInputEvent, Point?) -> Bool = { _, _ in true }) {
        let selected = observer ?? ScreenObserver(accessibilityReader: accessibility, screenSource: screen,
            configuration: .init(ownProcessID: ShellIdentity.pid, ownBundleIdentifiers: ShellIdentity.bundles))
        self.observer = selected
        self.screenObserver = selected as? ScreenObserver
        self.accessibility = accessibility
        self.input = input
        self.applications = applications
        self.microphone = microphone
        self.speakers = speakers
        self.overlay = overlay
        self.gateEnrichment = gateEnrichment
        self.installedApplications = installedApplications
        self.acceptsInput = acceptsInput
    }

    // Keep the tracker scoped to one invocation, even when the assembly is reused.
    private func makeGate() -> SafetyStepGate {
        SafetyStepGate(taintTracker: TaintTracker(), ownProcessIdentity: ShellIdentity.agent)
    }

    /// Create a fresh stream subscription only for an explicitly invoked, authorized session.
    @MainActor
    public func makeSession(router: any TurnRouter, speech: any SpeechToTextProvider,
                            synthesis: (any TextToSpeechProvider)?, silent: Bool,
                            events: EventBus, reopenListeningOnAsk: Bool = false) throws -> SessionCoordinator {
        let filtered = try filteredActivity()
        let executor = ActionExecutor(input: input, applications: applications,
                                      accessibility: accessibility, eventBus: events,
                                      applicationResolver: installedApplications)
        let voice = VoicePipeline(dependencies: .init(audioInput: microphone, speechToText: speech,
                                                      textToSpeech: synthesis, audioOutput: speakers))
        return SessionCoordinator(dependencies: .init(router: router, gate: makeGate(), executor: executor,
            observer: observer, voice: voice, overlay: overlay, journal: journal, eventBus: events,
            userActivity: filtered, gateContextEnrichmentProvider: gateEnrichment), configuration: .init(silentMode: silent, reopenListeningOnAsk: reopenListeningOnAsk),
            applicationResolver: installedApplications)
    }

    /// A dedicated, text-only turn. A skipped or interrupted action cannot complete onboarding.
    public func runCalculator(using session: SessionCoordinator, command: String) async -> Bool {
        guard OnboardingLocale.allCases.contains(where: { OnboardingStrings.demoCommand(locale: $0) == command }) else {
            return false
        }
        let before = await journal.last()?.id
        let now = Date()
        let transcript = Transcript(id: UUID(), text: command, isFinal: true, locale: "pt-BR",
                                    startedAt: now, updatedAt: now, providerID: "local-demo")
        guard await TurnCompletion.run(transcript, using: session), let entry = await journal.last(), entry.id != before,
              entry.origin == .fastPath, entry.outcome == .success,
              entry.redactedLine == ActionJournal.sanitizedActionLine(for: .openApplication(name: "com.apple.calculator"))
        else { return false }
        return true
    }
}
