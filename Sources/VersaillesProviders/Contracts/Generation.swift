import Foundation
import VersaillesCore

/// One part of a chat message.
public enum ContentPart: Hashable, Codable, Sendable {
    case text(String)
    case image(ImagePayload)
}

/// The role of one chat message.
public enum ChatRole: String, CaseIterable, Hashable, Codable, Sendable {
    case system
    case user
    case assistant
}

/// One message in a text-generation conversation.
public struct ChatMessage: Hashable, Codable, Sendable {
    public var role: ChatRole
    public var content: [ContentPart]

    public init(role: ChatRole, content: [ContentPart]) {
        self.role = role
        self.content = content
    }
}

/// Whether the model may reason before it writes.
public enum ThinkingChoice: String, Hashable, Codable, Sendable {
    /// Write at once. Only a generator whose `canTurnThinkingOff` is true obeys; the others ignore it.
    case off
}

/// A text-generation request; planners use canonical action lines rather than tool calling in v1.
public struct GenerationRequest: Hashable, Codable, Sendable {
    public var messages: [ChatMessage]
    public var modelOverride: String?
    public var maxOutputTokens: Int?
    public var temperature: Double?
    public var reasoningEffort: String?
    public var stopSequences: [String]
    /// Nil leaves the model's own default.
    public var thinking: ThinkingChoice?

    public init(
        messages: [ChatMessage],
        modelOverride: String? = nil,
        maxOutputTokens: Int? = nil,
        temperature: Double? = nil,
        reasoningEffort: String? = nil,
        stopSequences: [String] = [],
        thinking: ThinkingChoice? = nil
    ) {
        self.messages = messages
        self.modelOverride = modelOverride
        self.maxOutputTokens = maxOutputTokens
        self.temperature = temperature
        self.reasoningEffort = reasoningEffort
        self.stopSequences = stopSequences
        self.thinking = thinking
    }
}

/// Usage and timing accounting for a completed generation.
public struct GenerationUsage: Hashable, Codable, Sendable {
    public var model: String
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var timeToFirstToken: Duration?
    public var total: Duration
    /// The reasoning effort the request that produced this answer carried (nil: none was sent).
    public var reasoningEffort: String?
    /// Input tokens the provider served from its prompt cache (OpenAI `cached_tokens`, Anthropic
    /// `cache_read_input_tokens`, Gemini `cachedContentTokenCount`); nil when the answer did not say.
    public var cachedInputTokens: Int?
    /// Whether the text stopped before its end, for lack of room or because the provider held the rest back: what the provider
    /// itself says of the stop. Nil when it did not say, or in words nobody here knows.
    public var wasCut: Bool?

    public init(
        model: String,
        inputTokens: Int? = nil,
        outputTokens: Int? = nil,
        timeToFirstToken: Duration? = nil,
        total: Duration,
        reasoningEffort: String? = nil,
        cachedInputTokens: Int? = nil,
        wasCut: Bool? = nil
    ) {
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.timeToFirstToken = timeToFirstToken
        self.total = total
        self.reasoningEffort = reasoningEffort
        self.cachedInputTokens = cachedInputTokens
        self.wasCut = wasCut
    }
}

/// One streaming generation event.
public enum GenerationEvent: Hashable, Codable, Sendable {
    case textDelta(String)
    case finished(GenerationUsage)
}

/// A provider that streams generated text.
public protocol GeneratorProvider: Provider {
    /// Starts a generation; cancelling the consuming task cancels the HTTP request.
    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error>
    /// Opens the provider's transport without generating text or incurring model usage.
    func warmUp() async
    /// Whether `GenerationRequest.thinking == .off` is obeyed by the model this generator is set to.
    var canTurnThinkingOff: Bool { get }
}

public extension GeneratorProvider {
    func warmUp() async {}
    var canTurnThinkingOff: Bool { false }
}
