import Foundation
import VersaillesCore

/// Persisted configuration for one provider instance.
public struct ProviderConfig: Hashable, Codable, Sendable {
    public var id: ProviderID
    public var kind: ProviderKind
    public var vendor: String
    public var baseURL: URL?
    public var model: String
    public var secret: SecretRef?
    public var priority: Int
    public var enabled: Bool
    public var options: [String: String]

    public init(
        id: ProviderID,
        kind: ProviderKind,
        vendor: String,
        baseURL: URL? = nil,
        model: String,
        secret: SecretRef? = nil,
        priority: Int,
        enabled: Bool = true,
        options: [String: String] = [:]
    ) {
        self.id = id
        self.kind = kind
        self.vendor = vendor
        self.baseURL = baseURL
        self.model = model
        self.secret = secret
        self.priority = priority
        self.enabled = enabled
        self.options = options
    }
}

/// A snapshot of one registered provider and its routing metadata.
public struct ProviderDescriptor: Hashable, Codable, Sendable {
    public var id: ProviderID
    public var kind: ProviderKind
    public var displayName: String
    public var capabilities: Set<Capability>
    public var priority: Int
    public var enabled: Bool

    public init(
        id: ProviderID,
        kind: ProviderKind,
        displayName: String,
        capabilities: Set<Capability>,
        priority: Int,
        enabled: Bool
    ) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.capabilities = capabilities
        self.priority = priority
        self.enabled = enabled
    }
}

/// Routes work to the highest-priority enabled conforming provider that satisfies all required capabilities.
public actor ProviderRegistry {
    private struct Registration {
        var provider: any Provider
        var priority: Int
        var enabled: Bool
        var order: Int

        var descriptor: ProviderDescriptor {
            ProviderDescriptor(
                id: provider.id,
                kind: provider.kind,
                displayName: provider.displayName,
                capabilities: provider.capabilities,
                priority: priority,
                enabled: enabled
            )
        }
    }

    private var registrations: [String: Registration] = [:]
    private var nextOrder = 0

    public init() {}

    /// Registers or replaces a provider as enabled at a priority.
    public func register(_ provider: any Provider, priority: Int) {
        register(provider, priority: priority, enabled: true)
    }

    /// Registers or replaces a provider with an explicit enabled state.
    public func register(_ provider: any Provider, priority: Int, enabled: Bool) {
        let key = registrationKey(id: provider.id, kind: provider.kind)
        registrations[key] = Registration(provider: provider, priority: priority, enabled: enabled, order: nextOrder)
        nextOrder += 1
    }

    /// Enables or disables a previously registered provider.
    public func setEnabled(_ enabled: Bool, id: ProviderID, kind: ProviderKind) {
        let key = registrationKey(id: id, kind: kind)
        registrations[key]?.enabled = enabled
    }

    /// Returns the highest-priority enabled decision provider with every required capability.
    public func decisionProvider(requiring capabilities: Set<Capability> = []) -> (any DecisionProvider)? {
        bestProvider(requiring: capabilities, as: (any DecisionProvider).self)
    }

    /// Returns the highest-priority enabled generator provider with every required capability.
    public func generatorProvider(requiring capabilities: Set<Capability> = []) -> (any GeneratorProvider)? {
        bestProvider(requiring: capabilities, as: (any GeneratorProvider).self)
    }

    /// Every enabled generator provider with the required capabilities, highest priority first, so a caller can
    /// fall back to the next one when the first cannot answer (a stale key, an expired session).
    public func generatorProviders(requiring capabilities: Set<Capability> = []) -> [any GeneratorProvider] {
        rankedProviders(requiring: capabilities, as: (any GeneratorProvider).self)
    }

    /// Returns the highest-priority enabled speech-to-text provider with every required capability.
    public func speechToTextProvider(requiring capabilities: Set<Capability> = []) -> (any SpeechToTextProvider)? {
        bestProvider(requiring: capabilities, as: (any SpeechToTextProvider).self)
    }

    /// Returns the highest-priority enabled text-to-speech provider with every required capability.
    public func textToSpeechProvider(requiring capabilities: Set<Capability> = []) -> (any TextToSpeechProvider)? {
        bestProvider(requiring: capabilities, as: (any TextToSpeechProvider).self)
    }

    /// Returns routing metadata for all registered providers, highest priority first.
    public func all() -> [ProviderDescriptor] {
        registrations.values
            .sorted { lhs, rhs in
                if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
                return lhs.order < rhs.order
            }
            .map(\.descriptor)
    }

    private func bestProvider<Routed>(requiring capabilities: Set<Capability>, as type: Routed.Type) -> Routed? {
        rankedProviders(requiring: capabilities, as: type).first
    }

    private func rankedProviders<Routed>(requiring capabilities: Set<Capability>, as type: Routed.Type) -> [Routed] {
        let candidates = registrations.values
            .filter { registration in
                registration.enabled && capabilities.isSubset(of: registration.provider.capabilities)
            }
            .sorted { lhs, rhs in
                if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
                return lhs.order < rhs.order
            }

        return candidates.compactMap { $0.provider as? Routed }
    }

    private func registrationKey(id: ProviderID, kind: ProviderKind) -> String {
        "\(kind.rawValue):\(id.rawValue)"
    }
}
