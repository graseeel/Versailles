import Foundation
import VersaillesCore
import VersaillesProviders

/// The planner's text model: the first connected generator that answers, in priority order.
///
/// A generator can be registered and still unusable: an old key saved for a provider of higher priority,
/// an expired ChatGPT session. The first such failure used to end the turn although a working generator
/// (QuebraGalho, for example) was connected right below it. Now a failure that happens before any text
/// arrives moves on to the next generator; once text has arrived, the answer is that generator's and a
/// failure is reported as is. A timeout or a cancellation never moves on, so a turn never waits twice.
public struct GeneratorFallback: GeneratorProvider, Sendable {
    /// The candidates, highest priority first. Never empty.
    public let generators: [any GeneratorProvider]

    public var id: ProviderID { generators[0].id }
    public let kind = ProviderKind.generator
    public var displayName: String { generators[0].displayName }
    /// The first generator's capabilities: the request is built for it. A request handed to a later one
    /// that takes no images goes without its image.
    public var capabilities: Set<Capability> { generators[0].capabilities }

    /// Like the capabilities: the request is built for the first generator, and a later one ignores what it lacks.
    public var canTurnThinkingOff: Bool { generators[0].canTurnThinkingOff }

    /// Nil without generators; the single generator itself when there is only one.
    public static func make(_ generators: [any GeneratorProvider]) -> (any GeneratorProvider)? {
        guard let first = generators.first else { return nil }
        guard generators.count > 1 else { return first }
        return GeneratorFallback(first: first, rest: Array(generators.dropFirst()))
    }

    /// The first generator is separate, so the list is never empty.
    init(first: any GeneratorProvider, rest: [any GeneratorProvider]) {
        self.generators = [first] + rest
    }

    public func warmUp() async {
        await withTaskGroup(of: Void.self) { group in
            for generator in generators {
                group.addTask { await generator.warmUp() }
            }
        }
    }

    public func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let generators = self.generators
        return AsyncThrowingStream { continuation in
            let task = Task {
                var lastError: Error?
                for (index, generator) in generators.enumerated() {
                    let attempt = generator.capabilities.contains(.imageInput) ? request : Self.withoutImages(request)
                    var answered = false
                    do {
                        for try await event in generator.generate(attempt) {
                            answered = true
                            continuation.yield(event)
                        }
                        continuation.finish()
                        return
                    } catch {
                        lastError = error
                        let isLast = index == generators.count - 1
                        if answered || isLast || Task.isCancelled || !Self.movesOn(after: error) {
                            continuation.finish(throwing: error)
                            return
                        }
                    }
                }
                continuation.finish(throwing: lastError ?? VersaillesError.providerUnavailable("no generator"))
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Failures that say this generator cannot answer at all, so the next one may.
    static func movesOn(after error: Error) -> Bool {
        // The person's Claude Code could not answer (no acceptance, not installed, signed out, plan limit, process
        // ended): the next text model in the list may.
        if let error = error as? ClaudeCodeError { return error.movesToNextProvider }
        guard let error = error as? VersaillesError else { return false }
        switch error {
        case let .http(status, _):
            // Request refused (400: a parameter this model does not take), key, session or plan refused
            // (401, 402, 403), model unknown to this account (404), rate limited (429) or the service is down (5xx).
            return [400, 401, 402, 403, 404, 429].contains(status) || (500...599).contains(status)
        case .network, .providerUnavailable, .missingCapability, .unsupported:
            return true
        case .timeout, .cancelled, .decoding, .invalidInput, .permissionDenied, .system, .elementNotFound:
            return false
        }
    }

    static func withoutImages(_ request: GenerationRequest) -> GenerationRequest {
        var copy = request
        copy.messages = request.messages.map { message in
            var message = message
            message.content = message.content.filter { part in
                if case .image = part { return false }
                return true
            }
            return message
        }
        return copy
    }
}
