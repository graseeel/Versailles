import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// Loads `VERSAILLES_*` keys from `~/.config/versailles/keys.env` strictly in memory for agent test mode.
public enum AgentTestKeys {
    public static let variablePrefix = "VERSAILLES_"

    public static var defaultFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/versailles/keys.env")
    }

    /// Reads and validates a `keys.env` file.
    /// Requires a regular file (no symlinks), mode `0600`, and ownership matching the current user.
    /// Returns only entries whose names begin with `VERSAILLES_`. Never logs or echoes values.
    public static func loadEnvironment(from url: URL,
                                       expectedOwnerID: UInt64? = nil,
                                       fileManager: FileManager = .default) throws -> [String: String] {
        let path = url.path
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try fileManager.attributesOfItem(atPath: path)
        } catch {
            throw VersaillesError.invalidInput("keys file not readable: \(url.lastPathComponent)")
        }

        let fileType = attributes[.type] as? FileAttributeType
        guard fileType == .typeRegular else {
            throw VersaillesError.invalidInput("keys file must be a regular file (not a symbolic link)")
        }

#if os(Windows)
        // POSIX mode bits do not exist on Windows filesystems (corelibs does
        // not round-trip them). Substitute guard: the resolved file must
        // live inside the current user's profile directory, whose ACLs are
        // per-user by default. A keys file anywhere else is refused.
        let resolvedPath = url.standardized.resolvingSymlinksInPath().standardized.path
            .replacingOccurrences(of: "\\", with: "/").lowercased()
        let homePath = fileManager.homeDirectoryForCurrentUser.standardized.path
            .replacingOccurrences(of: "\\", with: "/").lowercased()
        guard resolvedPath == homePath || resolvedPath.hasPrefix(homePath + "/") else {
            throw VersaillesError.invalidInput("keys file must be inside the user profile directory")
        }
#else
        guard let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue,
              (permissions & 0o777) == 0o600 else {
            let found = (attributes[.posixPermissions] as? NSNumber).map { String($0.intValue & 0o777, radix: 8) } ?? "unknown"
            throw VersaillesError.invalidInput("keys file must have permission 600 (found \(found))")
        }
#endif

        if let expectedOwnerID {
            guard let ownerID = (attributes[.ownerAccountID] as? NSNumber)?.uint64Value,
                  ownerID == expectedOwnerID else {
                throw VersaillesError.invalidInput("keys file must be owned by the current user")
            }
        } else {
#if !os(Windows)
            guard let ownerName = attributes[.ownerAccountName] as? String,
                  ownerName == NSUserName() else {
                throw VersaillesError.invalidInput("keys file must be owned by the current user")
            }
#endif
        }

        let content: String
        do {
            content = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw VersaillesError.invalidInput("keys file is not valid UTF-8")
        }
        return parse(content)
    }

    /// Parses dotenv-style lines, with or without leading `export`, keeping only `VERSAILLES_*` names.
    public static func parse(_ content: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in content.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if line.hasPrefix("export"), let next = line.dropFirst(6).first, next.isWhitespace {
                line = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            }
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            guard key.hasPrefix(variablePrefix), isValidVariableName(key) else { continue }
            let rawValue = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            let value = unquote(rawValue)
            guard !value.isEmpty else { continue }
            result[key] = value
        }
        return result
    }

    private static func isValidVariableName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first,
              CharacterSet.letters.contains(first) || first == "_" else { return false }
        return name.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "_"
        }
    }

    private static func unquote(_ value: String) -> String {
        guard value.count >= 2 else { return value }
        if (value.hasPrefix("\"") && value.hasSuffix("\""))
            || (value.hasPrefix("'") && value.hasSuffix("'")) {
            return String(value.dropFirst().dropLast())
        }
        return value
    }
}

/// Read-only in-memory secret overlay placed above the normal secret store in agent test mode.
/// Writes and removals are refused so test keys never reach the Keychain.
public struct LayeredSecretStore: SecretStore, Sendable {
    private let overlay: any SecretStore
    private let base: any SecretStore

    public init(overlay: any SecretStore, base: any SecretStore) {
        self.overlay = overlay
        self.base = base
    }

    public func secret(for ref: SecretRef) async throws -> Secret? {
        if let value = try await overlay.secret(for: ref) {
            return value
        }
        return try await base.secret(for: ref)
    }

    public func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
        throw VersaillesError.unsupported("agent test secret overlay is read-only")
    }

    public func removeSecret(for ref: SecretRef) async throws {
        throw VersaillesError.unsupported("agent test secret overlay is read-only")
    }
}

/// Snapshot of paid HTTP call counting for one agent test run.
public struct AgentTestPaidCallUsage: Hashable, Sendable {
    public var calls: Int
    public var limitExceeded: Bool

    public init(calls: Int = 0, limitExceeded: Bool = false) {
        self.calls = calls
        self.limitExceeded = limitExceeded
    }
}

/// Raised locally when a test run attempts a paid HTTP call past the configured ceiling.
public struct PaidCallLimitError: Error, Hashable, Sendable, CustomStringConvertible {
    public let limit: Int

    public init(limit: Int) {
        self.limit = limit
    }

    public var description: String {
        "paid call limit reached (\(limit) calls maximum)"
    }
}

/// Wraps an `HTTPTransport` and refuses any call past `limit` before it leaves the machine.
public final class PaidCallLimitedTransport: HTTPTransport, @unchecked Sendable {
    public static let defaultLimit = 3

    private let base: any HTTPTransport
    private let limit: Int
    private let onLimitExceeded: (@Sendable () -> Void)?
    private let lock = NSLock()
    private var count = 0
    private var exceeded = false

    public init(base: any HTTPTransport,
                limit: Int = PaidCallLimitedTransport.defaultLimit,
                onLimitExceeded: (@Sendable () -> Void)? = nil) {
        self.base = base
        self.limit = max(0, limit)
        self.onLimitExceeded = onLimitExceeded
    }

    public var usage: AgentTestPaidCallUsage {
        lock.withLock { AgentTestPaidCallUsage(calls: count, limitExceeded: exceeded) }
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard acquireSlot() else {
            throw PaidCallLimitError(limit: limit)
        }
        return try await base.send(request)
    }

    public func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        guard acquireSlot() else {
            let error = PaidCallLimitError(limit: limit)
            return AsyncThrowingStream { continuation in
                continuation.finish(throwing: error)
            }
        }
        return base.stream(request)
    }

    /// A warm-up carries no request to a model, so it never takes a paid-call slot.
    public func warmUp(host: String, port: Int) async {
        await base.warmUp(host: host, port: port)
    }

    private func acquireSlot() -> Bool {
        let decision: (allowed: Bool, shouldNotify: Bool) = lock.withLock {
            if count >= limit {
                let first = !exceeded
                exceeded = true
                return (false, first)
            }
            count += 1
            return (true, false)
        }
        if decision.shouldNotify {
            onLimitExceeded?()
        }
        return decision.allowed
    }
}

/// Selects between the machine's saved provider configuration (`userConfig`) and the minimal
/// in-memory test configuration (`testConfig`) used when `--agent-test-keys` is active without
/// completed onboarding. Never writes to disk or Keychain.
public enum AgentTestProviderConfigSelector {
    public struct Selection: Hashable, Sendable {
        public var source: AgentTestProviderConfigSource
        public var configuration: ProvidersConfiguration?

        public init(source: AgentTestProviderConfigSource, configuration: ProvidersConfiguration?) {
            self.source = source
            self.configuration = configuration
        }
    }

    public static func select(hasTestKeys: Bool,
                              onboardingCompleted: Bool,
                              secretStore: any SecretStore) async -> Selection {
        guard hasTestKeys, !onboardingCompleted else {
            return Selection(source: .userConfig, configuration: nil)
        }
        let configuration = await minimalConfiguration(secretStore: secretStore)
        return Selection(source: .testConfig, configuration: configuration)
    }

    /// Minimal decision-only configuration: Jev (`jev-1.16.0`) first, else Gemini Decision,
    /// with no extra generator.
    public static func minimalConfiguration(secretStore: any SecretStore) async -> ProvidersConfiguration {
        let jevRef = SecretRef(name: "provider.jev.apiKey")
        if let secret = try? await secretStore.secret(for: jevRef), !secret.reveal().isEmpty {
            return ProvidersConfiguration(providers: [ConfiguredProvider.jev(model: "jev-1.16.0")])
        }
        let geminiRef = SecretRef(name: "provider.gemini.apiKey")
        if let secret = try? await secretStore.secret(for: geminiRef), !secret.reveal().isEmpty {
            return ProvidersConfiguration(providers: [ConfiguredProvider.geminiDecision()])
        }
        return ProvidersConfiguration(providers: [])
    }

    /// Builds a registry directly from the minimal in-memory test configuration using `ProviderFactory`.
    public static func buildTestRegistry(secretStore: any SecretStore,
                                         transport: any HTTPTransport,
                                         platformFactories: PlatformProviderFactories) async -> ProviderRegistry {
        let configuration = await minimalConfiguration(secretStore: secretStore)
        let factory = ProviderFactory(secretStore: secretStore,
                                      transport: transport,
                                      platformFactories: platformFactories)
        return await factory.build(configuration: configuration).registry
    }
}
