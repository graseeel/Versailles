import Foundation
import LocalAuthentication
import Security
import VersaillesCore
import VersaillesPlatform

/// A `SecretStore` backed by the macOS keychain, with two backends chosen by signing context.
///
/// Backends:
/// - `.dataProtection`: the data-protection keychain, used by the signed app with the
///   `keychain-access-groups` entitlement (Developer ID distribution).
/// - `.legacyLogin`: the file-based login keychain, used in development and tests where that
///   entitlement cannot exist.
///
/// In `.automatic` mode the first operation probes `.dataProtection`; `errSecMissingEntitlement`
/// (-34018) permanently moves the instance to `.legacyLogin` and the transition is logged once,
/// without any sensitive data. Other errors never trigger the fallback.
///
/// The store uses one service namespace and the stable `SecretRef.name` as account. It never writes
/// secret values to logs or errors. In SSH/background sessions Keychain operations can fail with
/// `errSecInteractionNotAllowed`; callers should degrade rather than retry in a loop.
public struct KeychainSecretStore: SecretStore, Sendable {
    /// The keychain backend selected by the caller or resolved automatically.
    public enum Backend: String, Sendable, Hashable, CaseIterable {
        /// Probe `.dataProtection` once and fall back to `.legacyLogin` on `errSecMissingEntitlement`.
        case automatic
        /// Signed-app data-protection keychain (`kSecUseDataProtectionKeychain`).
        case dataProtection
        /// Legacy login keychain for development and tests.
        case legacyLogin
    }

    /// The keychain implementation an automatic instance is bound to after probing.
    public enum KeychainImplementation: String, Sendable, Hashable {
        case dataProtection
        case legacyLogin
    }

    public let service: String
    /// Optional keychain access group required by a signed app using the data-protection keychain.
    /// It is only emitted in `.dataProtection` queries; the legacy login keychain does not use it.
    public let accessGroup: String?
    public let backend: Backend
    /// The sink that records the one-time automatic fallback. Injected for tests.
    public let logSink: any LogSink

    private let resolver: BackendResolver

    public init(
        service: String = "dev.versailles.secrets",
        accessGroup: String? = nil,
        backend: Backend = .automatic,
        logSink: any LogSink = StderrLogSink()
    ) {
        self.service = service
        self.accessGroup = accessGroup
        self.backend = backend
        self.logSink = logSink
        self.resolver = BackendResolver()
    }

    /// The implementation the automatic resolver has committed to, if probing already happened.
    public func resolvedImplementation() async -> KeychainImplementation? {
        await resolver.resolved()
    }

    public func secret(for ref: SecretRef) async throws -> Secret? {
        try await performWithBackendResolution { implementation in
            var query = baseQuery(for: ref, implementation: implementation)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne

            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            switch status {
            case errSecSuccess:
                // The frozen SecretStore contract has no corruption diagnostic. Empty or non-UTF-8
                // keychain payloads are therefore treated as absent rather than exposed as secrets.
                guard let data = result as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty else {
                    return nil
                }
                return Secret(value)
            case errSecItemNotFound:
                return nil
            default:
                throw RawKeychainFailure(operation: "read", status: status)
            }
        }
    }

    public func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
        try await performWithBackendResolution { implementation in
            let data = Data(secret.reveal().utf8)
            let query = baseQuery(for: ref, implementation: implementation)
            let update = [kSecValueData as String: data]
            let status = Self.performWrite(
                update: { SecItemUpdate(query as CFDictionary, update as CFDictionary) },
                add: {
                    var item = query
                    item[kSecValueData as String] = data
                    item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
                    // Secrets stay local to this Mac on both backends: never sync to iCloud Keychain.
                    item[kSecAttrSynchronizable as String] = false
                    return SecItemAdd(item as CFDictionary, nil)
                }
            )
            guard status == errSecSuccess else {
                throw RawKeychainFailure(operation: "write", status: status)
            }
        }
    }

    public func removeSecret(for ref: SecretRef) async throws {
        try await performWithBackendResolution { implementation in
            let status = SecItemDelete(baseQuery(for: ref, implementation: implementation) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw RawKeychainFailure(operation: "delete", status: status)
            }
        }
    }

    /// Runs one operation against the resolved backend, probing and falling back when automatic.
    private func performWithBackendResolution<T>(_ operation: (KeychainImplementation) throws -> T) async throws -> T {
        let implementation: KeychainImplementation
        switch backend {
        case .dataProtection: implementation = .dataProtection
        case .legacyLogin: implementation = .legacyLogin
        case .automatic:
            if let resolved = await resolver.resolved() {
                implementation = resolved
            } else {
                implementation = .dataProtection
            }
        }

        do {
            let result = try operation(implementation)
            if backend == .automatic, implementation == .dataProtection {
                await resolver.recordDataProtectionSuccess()
            }
            return result
        } catch let failure as RawKeychainFailure {
            guard backend == .automatic,
                  implementation == .dataProtection,
                  Self.shouldFallBackToLegacyLogin(status: failure.status) else {
                throw Self.keychainError(failure.operation, status: failure.status)
            }
            if await resolver.recordFallbackToLegacyLogin() {
                logSink.log(
                    .notice,
                    category: "secrets",
                    "Data-protection keychain unavailable without the keychain-access-groups entitlement "
                        + "(OSStatus -34018); using the legacy login keychain for development and tests."
                )
            }
            do {
                return try operation(.legacyLogin)
            } catch let legacyFailure as RawKeychainFailure {
                throw Self.keychainError(legacyFailure.operation, status: legacyFailure.status)
            }
        }
    }

    /// Runs update-or-add with a single retry as update if a concurrent writer created the item
    /// between our `errSecItemNotFound` update and our `SecItemAdd` (`errSecDuplicateItem` / -25299).
    static func performWrite(update: () -> OSStatus, add: () -> OSStatus) -> OSStatus {
        let updateStatus = update()
        guard updateStatus == errSecItemNotFound else {
            return updateStatus
        }
        let addStatus = add()
        if addStatus == errSecDuplicateItem {
            return update()
        }
        return addStatus
    }

    /// Creates a non-interactive authentication context so Keychain never presents a prompt (AB-02).
    ///
    /// `kSecUseAuthenticationUISkip` is deprecated on modern macOS; setting `interactionNotAllowed = true`
    /// on an `LAContext` passed via `kSecUseAuthenticationContext` is the supported API to forbid UI.
    static func nonInteractiveAuthContext() -> LAContext {
        let context = LAContext()
        context.interactionNotAllowed = true
        return context
    }

    /// Only the missing-entitlement error proves the data-protection keychain cannot be used here.
    /// Interaction or availability errors (-25308 and others) never downgrade the backend.
    static func shouldFallBackToLegacyLogin(status: OSStatus) -> Bool {
        status == errSecMissingEntitlement
    }

    /// Builds the base query for one backend. Internal so tests can inspect the exact keychain keys.
    func baseQuery(for ref: SecretRef, implementation: KeychainImplementation) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: ref.name,
            // Explicitly keep secrets local (never iCloud Keychain synced) across both backends.
            kSecAttrSynchronizable as String: false,
            // Never allow Keychain to show an authentication UI dialog (AB-02).
            // Uses LAContext.interactionNotAllowed = true instead of deprecated kSecUseAuthenticationUISkip.
            kSecUseAuthenticationContext as String: Self.nonInteractiveAuthContext(),
        ]
        switch implementation {
        case .dataProtection:
            query[kSecUseDataProtectionKeychain as String] = true
            if let accessGroup {
                query[kSecAttrAccessGroup as String] = accessGroup
            }
        case .legacyLogin:
            // No kSecUseDataProtectionKeychain and no access group: the item lives in the
            // file-based login keychain, which does not require distribution entitlements.
            break
        }
        return query
    }

    static func keychainError(_ operation: String, status: OSStatus) -> VersaillesError {
        // Single swap point: every keychain error flows through this one function.
        // OSStatus is safe diagnostic metadata; it does not contain the secret or keychain item data.
        .system(operation: "keychain.\(operation)", code: status)
    }
}

/// A pre-mapping keychain failure that keeps the raw OSStatus available for fallback decisions.
private struct RawKeychainFailure: Error {
    var operation: String
    var status: OSStatus
}

/// Caches the automatic backend resolution so probing and fallback happen once per instance.
///
/// Reads of absent items can succeed without the entitlement, so committing to `.dataProtection`
/// is always reversible exactly once: the first `errSecMissingEntitlement` moves the instance to
/// `.legacyLogin` for good, no matter which state the probe was in, and that transition is logged once.
private actor BackendResolver {
    private enum State {
        case unresolved
        case dataProtection
        case fellBackToLegacyLogin
    }

    private var state: State = .unresolved

    func resolved() -> KeychainSecretStore.KeychainImplementation? {
        switch state {
        case .unresolved: return nil
        case .dataProtection: return .dataProtection
        case .fellBackToLegacyLogin: return .legacyLogin
        }
    }

    /// Records a successful data-protection operation. Never log-worthy.
    func recordDataProtectionSuccess() {
        if case .unresolved = state {
            state = .dataProtection
        }
    }

    /// Records the permanent fallback. Returns true only for the caller performing the
    /// transition, which is the one responsible for logging it — even if a previous read had
    /// already committed the probe to `.dataProtection`.
    func recordFallbackToLegacyLogin() -> Bool {
        if case .fellBackToLegacyLogin = state {
            return false
        }
        state = .fellBackToLegacyLogin
        return true
    }
}
