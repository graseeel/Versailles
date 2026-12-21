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
/// - `.legacyLogin`: the file-based login keychain, used by builds without that entitlement
///   (the locally signed app, development and tests).
///
/// In `.automatic` mode the backend follows the process entitlements: without
/// `keychain-access-groups` (or an application identifier) the store goes straight to
/// `.legacyLogin`, before any keychain call. Probing the data-protection keychain with a read is
/// not a valid test: without the entitlement a read answers `errSecItemNotFound` (-25300), not
/// `errSecMissingEntitlement`, so a probe-by-read reported every saved key as missing on launch.
/// `errSecMissingEntitlement` (-34018) still moves an entitled-looking instance to `.legacyLogin`.
///
/// Legacy login keychain and rebuilt apps: an item is bound to the code directory hash (cdhash) of
/// the build that created it (its partition list), even when the designated requirement is the
/// same. A build without a Team ID cannot read, delete or safely update an item created by another
/// build without the person's keychain password. Updating such an item reports success but leaves it
/// unreadable for every build. So the legacy backend:
/// - never shows a keychain dialog: reads of another build's item fail with a status
///   (`errSecAuthFailed`, -25293) that is thrown, never reported as "absent";
/// - never updates an item it cannot read: it saves its own copy under `<ref>#<build>` and reads the
///   newest copy it can open. `KeychainHandoff` moves the copies to a new build at install time.
///
/// The store never writes secret values to logs or errors.
public struct KeychainSecretStore: SecretStore, Sendable {
    /// The keychain backend selected by the caller or resolved automatically.
    public enum Backend: String, Sendable, Hashable, CaseIterable {
        /// Use `.dataProtection` when the process has the entitlement, `.legacyLogin` otherwise.
        case automatic
        /// Signed-app data-protection keychain (`kSecUseDataProtectionKeychain`).
        case dataProtection
        /// Legacy login keychain for builds without the entitlement.
        case legacyLogin
    }

    /// The keychain implementation an automatic instance is bound to after its first operation.
    public enum KeychainImplementation: String, Sendable, Hashable {
        case dataProtection
        case legacyLogin
    }

    public let service: String
    /// Optional keychain access group required by a signed app using the data-protection keychain.
    /// It is only emitted in `.dataProtection` queries; the legacy login keychain does not use it.
    public let accessGroup: String?
    public let backend: Backend
    /// The sink that records the one-time backend choice. Injected for tests.
    public let logSink: any LogSink

    private let resolver: BackendResolver
    private let hasDataProtectionEntitlement: @Sendable () -> Bool

    public init(
        service: String = "dev.versailles.secrets",
        accessGroup: String? = nil,
        backend: Backend = .automatic,
        logSink: any LogSink = StderrLogSink(),
        hasDataProtectionEntitlement: @escaping @Sendable () -> Bool = KeychainSecretStore.processHasDataProtectionEntitlement
    ) {
        self.service = service
        self.accessGroup = accessGroup
        self.backend = backend
        self.logSink = logSink
        self.hasDataProtectionEntitlement = hasDataProtectionEntitlement
        self.resolver = BackendResolver()
    }

    /// The implementation the automatic resolver has committed to, if an operation already ran.
    public func resolvedImplementation() async -> KeychainImplementation? {
        await resolver.resolved()
    }

    public func secret(for ref: SecretRef) async throws -> Secret? {
        try await performWithBackendResolution { implementation in
            switch implementation {
            case .dataProtection:
                return try dataProtectionRead(ref)
            case .legacyLogin:
                return try LegacyUserInteraction.disabled { try legacyItems.read(ref) }
            }
        }
    }

    public func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
        try await performWithBackendResolution { implementation in
            switch implementation {
            case .dataProtection:
                try dataProtectionWrite(secret, for: ref)
            case .legacyLogin:
                try LegacyUserInteraction.disabled { try legacyItems.write(secret, for: ref) }
            }
        }
    }

    public func removeSecret(for ref: SecretRef) async throws {
        try await performWithBackendResolution { implementation in
            switch implementation {
            case .dataProtection:
                let status = SecItemDelete(baseQuery(for: ref, implementation: .dataProtection) as CFDictionary)
                guard status == errSecSuccess || status == errSecItemNotFound else {
                    throw RawKeychainFailure(operation: "delete", status: status)
                }
            case .legacyLogin:
                try LegacyUserInteraction.disabled { try legacyItems.remove(ref) }
            }
        }
    }

    /// The legacy login keychain items of this store's service.
    var legacyItems: LegacyKeychainItems {
        LegacyKeychainItems(service: service)
    }

    /// Runs one operation against the resolved backend, choosing it first when automatic.
    private func performWithBackendResolution<T>(_ operation: (KeychainImplementation) throws -> T) async throws -> T {
        let implementation: KeychainImplementation
        switch backend {
        case .dataProtection: implementation = .dataProtection
        case .legacyLogin: implementation = .legacyLogin
        case .automatic:
            if let resolved = await resolver.resolved() {
                implementation = resolved
            } else if hasDataProtectionEntitlement() {
                implementation = .dataProtection
            } else {
                if await resolver.recordLegacyLoginWithoutEntitlement() {
                    logSink.log(
                        .notice,
                        category: "secrets",
                        "No keychain-access-groups entitlement in this build; "
                            + "using the legacy login keychain."
                    )
                }
                implementation = .legacyLogin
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

    private func dataProtectionRead(_ ref: SecretRef) throws -> Secret? {
        var query = baseQuery(for: ref, implementation: .dataProtection)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            // The frozen SecretStore contract has no corruption diagnostic. Empty or non-UTF-8
            // keychain payloads are therefore treated as absent rather than exposed as secrets.
            return LegacyKeychainItems.decode(result as? Data)
        case errSecItemNotFound:
            return nil
        default:
            throw RawKeychainFailure(operation: "read", status: status)
        }
    }

    private func dataProtectionWrite(_ secret: Secret, for ref: SecretRef) throws {
        let data = Data(secret.reveal().utf8)
        let query = baseQuery(for: ref, implementation: .dataProtection)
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
    /// It covers data-protection items; the legacy keychain's access dialogs are switched off by
    /// `LegacyUserInteraction` instead.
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

    /// True when this process may use the data-protection keychain: it has a
    /// `keychain-access-groups` entitlement or an application identifier.
    public static func processHasDataProtectionEntitlement() -> Bool {
        guard let task = SecTaskCreateFromSelf(kCFAllocatorDefault) else { return false }
        for entitlement in ["keychain-access-groups", "com.apple.application-identifier", "application-identifier"] {
            if SecTaskCopyValueForEntitlement(task, entitlement as CFString, nil) != nil {
                return true
            }
        }
        return false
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

/// The legacy login keychain items of one service, one or more per secret reference.
///
/// Account `<ref>` or `<ref>#<build>`: `#` cannot occur in a `SecretRef` name, so the reference is
/// always the part before it. Each build reads the newest copy it can open and writes its own copy
/// when every existing one belongs to another build. Callers wrap calls in
/// `LegacyUserInteraction.disabled` so the system never shows a keychain dialog.
struct LegacyKeychainItems: Sendable {
    let service: String

    struct Candidate: Hashable, Sendable {
        var account: String
        var modified: Date
    }

    /// One secret this build can read, for the install-time hand-off.
    struct ReadableItem: Sendable {
        var ref: SecretRef
        var account: String
        var secret: Secret
    }

    static let separator: Character = "#"

    static func referenceName(ofAccount account: String) -> String {
        String(account.split(separator: separator, maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    }

    /// Short id of the running build (prefix of its unique code hash), used to name its own copies.
    static let buildToken: String = {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, [], &information) == errSecSuccess,
              let dictionary = information as? [String: Any],
              let unique = dictionary[kSecCodeInfoUnique as String] as? Data, !unique.isEmpty else {
            return randomToken()
        }
        return unique.prefix(6).map { String(format: "%02x", $0) }.joined()
    }()

    static func randomToken() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
    }

    static func decode(_ data: Data?) -> Secret? {
        guard let data, let value = String(data: data, encoding: .utf8), !value.isEmpty else { return nil }
        return Secret(value)
    }

    func query(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
            kSecUseAuthenticationContext as String: KeychainSecretStore.nonInteractiveAuthContext(),
        ]
    }

    /// Every item of the service, newest first. Reading attributes needs no access to the data.
    func allCandidates() throws -> [Candidate] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false,
            kSecUseAuthenticationContext as String: KeychainSecretStore.nonInteractiveAuthContext(),
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        query[kSecReturnData as String] = false
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw RawKeychainFailure(operation: "read", status: status) }
        let rows = result as? [[String: Any]] ?? []
        return rows.compactMap { row -> Candidate? in
            guard let account = row[kSecAttrAccount as String] as? String else { return nil }
            return Candidate(account: account, modified: row[kSecAttrModificationDate as String] as? Date ?? .distantPast)
        }
        .sorted { $0.modified != $1.modified ? $0.modified > $1.modified : $0.account > $1.account }
    }

    func candidates(for ref: SecretRef) throws -> [Candidate] {
        try allCandidates().filter { Self.referenceName(ofAccount: $0.account) == ref.name }
    }

    func readData(account: String) -> (status: OSStatus, data: Data?) {
        var query = query(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result as? Data)
    }

    /// The newest readable copy. Throws the first access failure when copies exist but none opens.
    func read(_ ref: SecretRef) throws -> Secret? {
        var failure: OSStatus?
        for candidate in try candidates(for: ref) {
            let (status, data) = readData(account: candidate.account)
            switch status {
            case errSecSuccess:
                if let secret = Self.decode(data) { return secret }
            case errSecItemNotFound:
                continue
            default:
                failure = failure ?? status
            }
        }
        if let failure { throw RawKeychainFailure(operation: "read", status: failure) }
        return nil
    }

    func write(_ secret: Secret, for ref: SecretRef) throws {
        let data = Data(secret.reveal().utf8)
        let candidates = try candidates(for: ref)
        if let own = candidates.first(where: { readData(account: $0.account).status == errSecSuccess }) {
            let status = SecItemUpdate(query(account: own.account) as CFDictionary,
                                       [kSecValueData as String: data] as CFDictionary)
            guard status == errSecSuccess else { throw RawKeychainFailure(operation: "write", status: status) }
            return
        }
        // Never update an item this build cannot read: the update "succeeds" and leaves the item
        // unreadable for every build. Save this build's own copy instead.
        let taken = Set(candidates.map(\.account))
        var account = taken.isEmpty ? ref.name : "\(ref.name)\(Self.separator)\(Self.buildToken)"
        if taken.contains(account) {
            account = "\(ref.name)\(Self.separator)\(Self.randomToken())"
        }
        let query = query(account: account)
        let status = KeychainSecretStore.performWrite(
            update: { SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) },
            add: {
                var item = query
                item[kSecValueData as String] = data
                item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
                item[kSecAttrSynchronizable as String] = false
                return SecItemAdd(item as CFDictionary, nil)
            }
        )
        guard status == errSecSuccess else { throw RawKeychainFailure(operation: "write", status: status) }
    }

    /// Deletes every copy. Copies of another build cannot be deleted without the keychain password;
    /// their status is thrown after the others are gone.
    func remove(_ ref: SecretRef) throws {
        var failure: OSStatus?
        for candidate in try candidates(for: ref) {
            let status = SecItemDelete(query(account: candidate.account) as CFDictionary)
            if status != errSecSuccess, status != errSecItemNotFound {
                failure = failure ?? status
            }
        }
        if let failure { throw RawKeychainFailure(operation: "delete", status: failure) }
    }

    /// The newest readable copy of every reference of the service.
    func readableItems() throws -> [ReadableItem] {
        var found: [String: ReadableItem] = [:]
        for candidate in try allCandidates() {
            let name = Self.referenceName(ofAccount: candidate.account)
            guard found[name] == nil else { continue }
            let (status, data) = readData(account: candidate.account)
            guard status == errSecSuccess, let secret = Self.decode(data) else { continue }
            found[name] = ReadableItem(ref: SecretRef(name: name), account: candidate.account, secret: secret)
        }
        return found.values.sorted { $0.ref.name < $1.ref.name }
    }

    /// Deletes exact accounts. Returns how many were deleted.
    func delete(accounts: [String]) -> Int {
        accounts.reduce(0) { count, account in
            SecItemDelete(query(account: account) as CFDictionary) == errSecSuccess ? count + 1 : count
        }
    }
}

/// Switches off the legacy keychain's own dialogs ("wants to use your confidential information")
/// around one operation, so a read of another build's item fails with a status instead of asking
/// for the keychain password. `LAContext.interactionNotAllowed` does not cover these dialogs.
///
/// The switch is process-wide, so operations are serialized and the previous value is restored.
enum LegacyUserInteraction {
    private static let lock = NSLock()

    static func disabled<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        let previous = isAllowed()
        setAllowed(false)
        defer { setAllowed(previous) }
        return try body()
    }

    static func currentlyAllowed() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isAllowed()
    }

    // The legacy keychain has no non-deprecated switch for its own dialogs.
    #if compiler(>=6.4)
    @diagnose(DeprecatedDeclaration, as: ignored)
    private static func isAllowed() -> Bool {
        var allowed = DarwinBoolean(true)
        return SecKeychainGetUserInteractionAllowed(&allowed) == errSecSuccess ? allowed.boolValue : true
    }

    @diagnose(DeprecatedDeclaration, as: ignored)
    private static func setAllowed(_ allowed: Bool) {
        _ = SecKeychainSetUserInteractionAllowed(allowed)
    }
    #else
    private static func isAllowed() -> Bool {
        var allowed = DarwinBoolean(true)
        return SecKeychainGetUserInteractionAllowed(&allowed) == errSecSuccess ? allowed.boolValue : true
    }

    private static func setAllowed(_ allowed: Bool) {
        _ = SecKeychainSetUserInteractionAllowed(allowed)
    }
    #endif
}

/// A pre-mapping keychain failure that keeps the raw OSStatus available for fallback decisions.
struct RawKeychainFailure: Error {
    var operation: String
    var status: OSStatus
}

/// Caches the automatic backend resolution so the choice and its log happen once per instance.
private actor BackendResolver {
    private enum State {
        case unresolved
        case dataProtection
        case legacyLogin
    }

    private var state: State = .unresolved

    func resolved() -> KeychainSecretStore.KeychainImplementation? {
        switch state {
        case .unresolved: return nil
        case .dataProtection: return .dataProtection
        case .legacyLogin: return .legacyLogin
        }
    }

    /// Records a successful data-protection operation. Never log-worthy.
    func recordDataProtectionSuccess() {
        if case .unresolved = state {
            state = .dataProtection
        }
    }

    /// Records the choice made from the entitlements. Returns true only for the caller that made
    /// it, which logs it.
    func recordLegacyLoginWithoutEntitlement() -> Bool {
        guard case .unresolved = state else { return false }
        state = .legacyLogin
        return true
    }

    /// Records the permanent fallback after -34018. Returns true only for the caller performing the
    /// transition, which is the one responsible for logging it — even if a previous operation had
    /// already committed to `.dataProtection`.
    func recordFallbackToLegacyLogin() -> Bool {
        if case .legacyLogin = state {
            return false
        }
        state = .legacyLogin
        return true
    }
}
