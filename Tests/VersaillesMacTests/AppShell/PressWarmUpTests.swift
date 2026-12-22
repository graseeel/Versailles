import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

/// The connections to the models open at the press of the shortcut, once, and never for an app without a key.
@Suite("Connections warmed at the press", .timeLimit(.minutes(1)))
struct PressWarmUpTests {
    private func registry(withKey: Bool, transport: any HTTPTransport) async throws -> ProviderRegistry {
        let entry = ConfiguredProvider.openAI()
        let secrets = InMemorySecretStore()
        if withKey, let ref = entry.secretRef { try await secrets.setSecret(Secret("sk-testkey12345678"), for: ref) }
        return await ProviderFactory(secretStore: secrets, transport: transport)
            .build(configuration: ProvidersConfiguration(providers: [entry])).registry
    }

    /// The press asks for it, and then the session does when the pill opens for speech.
    @Test func onePressOpensOneConnection() async throws {
        let transport = WarmedTransport()
        let services = RoutingServices(registry: try await registry(withKey: true, transport: transport))
        let router = await services.makeRouter()
        #expect(transport.warmed.isEmpty, "nothing before a press")
        async let press: Void = router.warmUp()
        async let session: Void = router.warmUp()
        _ = await (press, session)
        await router.warmUp()
        #expect(transport.warmed.count == 1, "\(transport.warmed)")

        // The next press has a router of its own.
        await services.makeRouter().warmUp()
        #expect(transport.warmed.count == 2)
    }

    /// What the app does at the press: whoever prepares the pill gets the router with the network still silent.
    @Test func thePressWarmsWithoutHoldingThePill() async throws {
        let transport = WarmedTransport()
        let registry = try await registry(withKey: true, transport: transport)
        let decision = SilentDecision()
        await registry.register(decision, priority: 1)
        let press = PressedRouter.prepare { await RoutingServices(registry: registry).makeRouter() }
        let router = await press.value
        await pollWhile { transport.warmed.isEmpty }
        await pollWhile { await !decision.isAsked }
        #expect(transport.warmed.count == 1, "nobody but the press asked")
        let session = Task { await router.warmUp() }
        await decision.answer()
        await session.value
        #expect(transport.warmed.count == 1)
    }

    @Test func anAppWithoutAKeyOpensNothing() async throws {
        let transport = WarmedTransport()
        let services = RoutingServices(registry: try await registry(withKey: false, transport: transport))
        await services.makeRouter().warmUp()
        #expect(transport.warmed.isEmpty, "\(transport.warmed)")
    }

    /// A decision model that does not answer (up to 3 s) holds nobody back.
    @Test func theWritingModelDoesNotWaitForTheDecisionModel() async throws {
        let transport = WarmedTransport()
        let registry = try await registry(withKey: true, transport: transport)
        let decision = SilentDecision()
        await registry.register(decision, priority: 1)
        let router = await RoutingServices(registry: registry).makeRouter()
        let warming = Task { await router.warmUp() }
        await pollWhile { transport.warmed.isEmpty }
        #expect(transport.warmed.count == 1)
        await pollWhile { await !decision.isAsked }
        await decision.answer()
        await warming.value
    }
}

private final class WarmedTransport: HTTPTransport, @unchecked Sendable {
    private let base = MockHTTPTransport()
    private let lock = NSLock()
    private var hosts: [String] = []
    var warmed: [String] { lock.withLock { hosts } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse { try await base.send(request) }
    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> { base.stream(request) }
    func warmUp(host: String, port: Int) async { lock.withLock { hosts.append(host) } }
}

/// Its connection takes as long as the test wants.
private actor SilentDecision: DecisionProvider {
    nonisolated let id = ProviderID(rawValue: "silent-decision")
    nonisolated let kind = ProviderKind.decision
    nonisolated let displayName = "Silent"
    nonisolated let capabilities: Set<Capability> = [.decisionChoice, .decisionNoul]
    nonisolated let limits = DecisionLimits(maxQuestions: 16, contextTokens: 128_000)
    private var waiting: CheckedContinuation<Void, Never>?
    private var answered = false
    var isAsked: Bool { waiting != nil || answered }

    func warmUp() async {
        guard !answered else { return }
        await withCheckedContinuation { waiting = $0 }
    }

    func answer() {
        answered = true
        waiting.take()?.resume()
    }

    func decide(_ request: DecisionRequest) async throws -> DecisionResponse { throw VersaillesError.providerUnavailable("test") }
}
