import Foundation
import VersaillesCore
import VersaillesProviders

/// A scripted generation rule; returning nil passes the request to the next rule.
public typealias GenerationRule = @Sendable (GenerationRequest) -> [GenerationEvent]?

/// A generator fake that streams scripted events with configurable per-event latency.
public final class FakeGeneratorProvider: GeneratorProvider, @unchecked Sendable {
    public let id: ProviderID
    public let kind = ProviderKind.generator
    public let displayName: String
    public let capabilities: Set<Capability>
    public let canTurnThinkingOff: Bool

    private let rules: [GenerationRule]
    private let fallbackEvents: [GenerationEvent]
    private let latency: Duration
    private let failure: VersaillesError?
    private let requests = LockedState<[GenerationRequest]>([])

    public init(
        id: ProviderID = ProviderID(rawValue: "fake-generator"),
        displayName: String = "Fake Generator Provider",
        capabilities: Set<Capability> = [.textInput, .imageInput, .textGeneration, .streamingOutput],
        rules: [GenerationRule] = [],
        fallbackEvents: [GenerationEvent]? = nil,
        latency: Duration = .zero,
        failure: VersaillesError? = nil,
        canTurnThinkingOff: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.capabilities = capabilities
        self.rules = rules
        self.fallbackEvents = fallbackEvents ?? [
            .textDelta("ok"),
            .finished(GenerationUsage(model: "fake-generator-model", inputTokens: 0, outputTokens: 1, total: latency)),
        ]
        self.latency = latency
        self.failure = failure
        self.canTurnThinkingOff = canTurnThinkingOff
    }

    /// Creates a provider that always emits the same events.
    public convenience init(events: [GenerationEvent], latency: Duration = .zero) {
        self.init(fallbackEvents: events, latency: latency)
    }

    /// Returns requests received so far.
    public func recordedRequests() -> [GenerationRequest] {
        requests.withValue { $0 }
    }

    public func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        requests.withValue { $0.append(request) }
        let selectedEvents = rules.lazy.compactMap { $0(request) }.first ?? fallbackEvents

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if let failure {
                        throw failure
                    }
                    for event in selectedEvents {
                        if latency > .zero {
                            try await Task.sleep(for: latency)
                        }
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
