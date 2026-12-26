import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// Ordered steps in the Versailles onboarding flow.
public enum OnboardingStep: String, CaseIterable, Hashable, Codable, Sendable {
    case welcome
    case permissions
    case voice
    case providers
    case shortcutAndDemo
    case completed

    /// Ordered sequence used to enforce prerequisites during navigation.
    public static let allOrdered: [OnboardingStep] = [
        .welcome,
        .permissions,
        .voice,
        .providers,
        .shortcutAndDemo,
        .completed,
    ]

    /// Zero-based position in the onboarding sequence.
    public var order: Int {
        switch self {
        case .welcome: return 0
        case .permissions: return 1
        case .voice: return 2
        case .providers: return 3
        case .shortcutAndDemo: return 4
        case .completed: return 5
        }
    }

    /// Whether this step can be skipped without blocking completion.
    public var isOptional: Bool {
        switch self {
        case .voice:
            return true
        case .providers:
            // Users may skip decision API key setup by explicitly choosing local FastPath-only mode.
            return true
        case .welcome, .permissions, .shortcutAndDemo, .completed:
            return false
        }
    }

    /// Next step in sequence, or `nil` when already at `completed`.
    public var next: OnboardingStep? {
        switch self {
        case .welcome: return .permissions
        case .permissions: return .voice
        case .voice: return .providers
        case .providers: return .shortcutAndDemo
        case .shortcutAndDemo: return .completed
        case .completed: return nil
        }
    }
}

/// View-ready state for one permission row in the onboarding checklist.
public struct PermissionItemState: Hashable, Codable, Sendable {
    public var permission: Permission
    public var status: PermissionStatus
    public var title: String
    public var reason: String
    public var panelName: String
    public var openSettingsLabel: String
    public var isRequired: Bool

    public init(
        permission: Permission,
        status: PermissionStatus,
        title: String,
        reason: String,
        panelName: String,
        openSettingsLabel: String,
        isRequired: Bool
    ) {
        self.permission = permission
        self.status = status
        self.title = title
        self.reason = reason
        self.panelName = panelName
        self.openSettingsLabel = openSettingsLabel
        self.isRequired = isRequired
    }
}

/// Result of running the "Test connection" action in the providers step.
public enum ConnectionTestResult: Hashable, Codable, Sendable {
    case idle
    case passed(providerID: ProviderID, detail: String)
    case failed(providerID: ProviderID, message: String)
}

/// Persistable snapshot of onboarding progress. Contains no secret values and no free strings.
public struct OnboardingState: Hashable, Codable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var locale: OnboardingLocale
    public var currentStep: OnboardingStep
    public var completedSteps: Set<OnboardingStep>
    public var skippedSteps: Set<OnboardingStep>
    public var welcomeAcknowledged: Bool
    public var permissionStatuses: [Permission: PermissionStatus]
    public var selectedSpeechEngine: SpeechEngineOption?
    /// Derived/effective FastPath-only mode flag. Recomputed on restore from `SecretStore`
    /// and the separately persisted `fastPathOnlyUserChoice`.
    public var fastPathOnlyMode: Bool
    /// Explicit user choice to stay in FastPath-only (local-only) mode, stored separately
    /// from the derived `fastPathOnlyMode` flag so forged derived flags alone cannot bypass
    /// `providers`.
    ///
    /// By design, `fastPathOnlyUserChoice == true` with `demoCompleted == true` and no decision
    /// key completes onboarding in local-only mode: the state file belongs to the user, so
    /// trusting the explicit preference introduces no privilege escalation.
    public var fastPathOnlyUserChoice: Bool
    public var configuredDecisionKeyPresent: Bool
    public var globalShortcut: String
    public var demoCompleted: Bool
    public var demoSkipped: Bool
    public var lastConnectionTest: ConnectionTestResult
    /// Last real test outcome per provider (closed codes only), unique by provider id.
    public var providerConnectionRecords: [ProviderConnectionRecord]

    public init(
        version: Int = Self.currentVersion,
        locale: OnboardingLocale = .ptBR,
        currentStep: OnboardingStep = .welcome,
        completedSteps: Set<OnboardingStep> = [],
        skippedSteps: Set<OnboardingStep> = [],
        welcomeAcknowledged: Bool = false,
        permissionStatuses: [Permission: PermissionStatus] = [:],
        selectedSpeechEngine: SpeechEngineOption? = nil,
        fastPathOnlyMode: Bool = false,
        fastPathOnlyUserChoice: Bool = false,
        configuredDecisionKeyPresent: Bool = false,
        globalShortcut: String = "Option+Space",
        demoCompleted: Bool = false,
        demoSkipped: Bool = false,
        lastConnectionTest: ConnectionTestResult = .idle,
        providerConnectionRecords: [ProviderConnectionRecord] = []
    ) {
        self.version = version
        self.locale = locale
        self.currentStep = currentStep
        self.completedSteps = completedSteps
        self.skippedSteps = skippedSteps
        self.welcomeAcknowledged = welcomeAcknowledged
        self.permissionStatuses = permissionStatuses
        self.selectedSpeechEngine = selectedSpeechEngine
        self.fastPathOnlyMode = fastPathOnlyMode
        self.fastPathOnlyUserChoice = fastPathOnlyUserChoice
        self.configuredDecisionKeyPresent = configuredDecisionKeyPresent
        self.globalShortcut = globalShortcut
        self.demoCompleted = demoCompleted
        self.demoSkipped = demoSkipped
        self.lastConnectionTest = lastConnectionTest
        self.providerConnectionRecords = providerConnectionRecords
    }

    /// The explicit local-only choice and the flag derived from it, together: one is never changed without the other.
    public mutating func setLocalOnly(_ enabled: Bool) {
        fastPathOnlyUserChoice = enabled
        fastPathOnlyMode = enabled
        if !enabled { skippedSteps.remove(.providers) }
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case version
        case locale
        case currentStep
        case completedSteps
        case skippedSteps
        case welcomeAcknowledged
        case permissionStatuses
        case selectedSpeechEngine
        case fastPathOnlyMode
        case fastPathOnlyUserChoice
        case configuredDecisionKeyPresent
        case globalShortcut
        case demoCompleted
        case demoSkipped
        case lastConnectionTest
        case providerConnectionRecords
    }

    public init(from decoder: any Decoder) throws {
        try StrictDecoding.rejectUnknownKeys(in: decoder, allowed: CodingKeys.allCases.map(\.rawValue), path: "$")
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedVersion = try container.decode(Int.self, forKey: .version)
        guard decodedVersion == Self.currentVersion else {
            throw VersaillesError.unsupported(
                "Unsupported onboarding state version \(decodedVersion); expected version \(Self.currentVersion)"
            )
        }
        self.version = decodedVersion
        self.locale = try container.decodeIfPresent(OnboardingLocale.self, forKey: .locale) ?? .ptBR
        self.currentStep = try container.decode(OnboardingStep.self, forKey: .currentStep)
        self.completedSteps = try container.decodeIfPresent(Set<OnboardingStep>.self, forKey: .completedSteps) ?? []
        self.skippedSteps = try container.decodeIfPresent(Set<OnboardingStep>.self, forKey: .skippedSteps) ?? []
        self.welcomeAcknowledged = try container.decodeIfPresent(Bool.self, forKey: .welcomeAcknowledged) ?? false

        let rawStatuses = try container.decodeIfPresent([String: PermissionStatus].self, forKey: .permissionStatuses) ?? [:]
        var decodedStatuses: [Permission: PermissionStatus] = [:]
        for (rawKey, status) in rawStatuses {
            guard let permission = Permission(rawValue: rawKey) else {
                throw VersaillesError.invalidInput("Unknown permission key at $.permissionStatuses")
            }
            decodedStatuses[permission] = status
        }
        self.permissionStatuses = decodedStatuses

        self.selectedSpeechEngine = try container.decodeIfPresent(SpeechEngineOption.self, forKey: .selectedSpeechEngine)
        self.fastPathOnlyMode = try container.decodeIfPresent(Bool.self, forKey: .fastPathOnlyMode) ?? false
        self.fastPathOnlyUserChoice = try container.decodeIfPresent(Bool.self, forKey: .fastPathOnlyUserChoice) ?? false
        self.configuredDecisionKeyPresent = try container.decodeIfPresent(Bool.self, forKey: .configuredDecisionKeyPresent) ?? false
        self.globalShortcut = try container.decodeIfPresent(String.self, forKey: .globalShortcut) ?? "Option+Space"
        self.demoCompleted = try container.decodeIfPresent(Bool.self, forKey: .demoCompleted) ?? false
        self.demoSkipped = try container.decodeIfPresent(Bool.self, forKey: .demoSkipped) ?? false
        self.lastConnectionTest = try container.decodeIfPresent(ConnectionTestResult.self, forKey: .lastConnectionTest) ?? .idle
        self.providerConnectionRecords = try container.decodeIfPresent([ProviderConnectionRecord].self, forKey: .providerConnectionRecords) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(locale, forKey: .locale)
        try container.encode(currentStep, forKey: .currentStep)
        try container.encode(completedSteps, forKey: .completedSteps)
        try container.encode(skippedSteps, forKey: .skippedSteps)
        try container.encode(welcomeAcknowledged, forKey: .welcomeAcknowledged)

        var rawStatuses: [String: PermissionStatus] = [:]
        for (permission, status) in permissionStatuses {
            rawStatuses[permission.rawValue] = status
        }
        try container.encode(rawStatuses, forKey: .permissionStatuses)

        try container.encodeIfPresent(selectedSpeechEngine, forKey: .selectedSpeechEngine)
        try container.encode(fastPathOnlyMode, forKey: .fastPathOnlyMode)
        try container.encode(fastPathOnlyUserChoice, forKey: .fastPathOnlyUserChoice)
        try container.encode(configuredDecisionKeyPresent, forKey: .configuredDecisionKeyPresent)
        try container.encode(globalShortcut, forKey: .globalShortcut)
        try container.encode(demoCompleted, forKey: .demoCompleted)
        try container.encode(demoSkipped, forKey: .demoSkipped)
        try container.encode(lastConnectionTest, forKey: .lastConnectionTest)
        try container.encode(
            providerConnectionRecords.sorted { $0.providerID.rawValue < $1.providerID.rawValue },
            forKey: .providerConnectionRecords
        )
    }
}

/// View-ready descriptor for the active onboarding step.
public struct OnboardingStepDescriptor: Hashable, Sendable {
    public var step: OnboardingStep
    public var title: String
    public var body: String
    public var primaryActionLabel: String
    public var skipActionLabel: String?
    public var isOptional: Bool
    public var isComplete: Bool
}

// MARK: - Strict OnboardingState Validation (no unknown keys, no free strings)

/// Strict schema validator for persisted `OnboardingState` documents.
public enum OnboardingStateValidator: Sendable {
    static let rootAllowedKeys: Set<String> = [
        "version",
        "locale",
        "currentStep",
        "completedSteps",
        "skippedSteps",
        "welcomeAcknowledged",
        "permissionStatuses",
        "selectedSpeechEngine",
        "fastPathOnlyMode",
        "fastPathOnlyUserChoice",
        "configuredDecisionKeyPresent",
        "globalShortcut",
        "demoCompleted",
        "demoSkipped",
        "lastConnectionTest",
        "providerConnectionRecords",
    ]
    static let connectionTestCases: Set<String> = ["idle", "passed", "failed"]
    static let passedAllowedKeys: Set<String> = ["providerID", "detail"]
    static let failedAllowedKeys: Set<String> = ["providerID", "message"]
    static let recordOutcomes: Set<String> = ["passed", "failed"]
    static let maxProviderConnectionRecords = 64
    static let permissionAllowedKeys: Set<String> = Set(Permission.allCases.map(\.rawValue))
    static let allSchemaKeys: Set<String> = rootAllowedKeys
        .union(connectionTestCases)
        .union(passedAllowedKeys)
        .union(failedAllowedKeys)
        .union(ProviderConnectionRecord.allowedKeys)
        .union(permissionAllowedKeys)

    /// Closed set of status codes allowed to be persisted inside `lastConnectionTest`.
    public static let allowedConnectionTestCodes: Set<String> = [
        "decision_ready",
        "generator_ready",
        "generator_ready_no_decision",
        "missing_secret",
        "secret_store_error",
        "missing_factory",
        "invalid_configuration",
        "initialization_failed",
        "config_error",
        "no_provider_ready",
        "custom_ok",
        "custom_failed",
        "connection_ok",
        "rejected_key",
        "insufficient_balance",
        "unreachable",
        "timeout",
        "endpoint_not_found",
        "server_error",
        "no_free_endpoint",
        "local_only",
        "paid_call_ok",
        "request_rejected",
        "rate_limited",
    ]

    private static let allowedNamedKeys: Set<String> = [
        "space", "return", "enter", "tab", "escape", "esc",
        "delete", "backspace", "up", "down", "left", "right",
        "home", "end", "pageup", "pagedown",
        "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10",
        "f11", "f12", "f13", "f14", "f15", "f16", "f17", "f18", "f19", "f20",
    ]

    /// Canonical name of each modifier alias, so `Cmd+Command+V` counts as a repeat.
    private static let canonicalModifier: [String: String] = [
        "command": "command", "cmd": "command",
        "option": "option", "opt": "option", "alt": "option",
        "control": "control", "ctrl": "control",
        "shift": "shift",
        "function": "function", "fn": "function",
    ]

    /// True when `shortcut` matches the closed modifier+key syntax (e.g. `Option+Space`, `Command+Shift+K`),
    /// or is made of two or more different modifiers (e.g. `Fn+Control`).
    ///
    /// The check is structural: every part must come from a closed list, so free text and secrets fail
    /// by construction. No entropy heuristic runs here. It read long chains such as `Ctrl+Opt+Shift+Cmd+V`
    /// as secrets and refused 71 valid shortcuts.
    public static func isValidGlobalShortcut(_ shortcut: String) -> Bool {
        guard !shortcut.isEmpty, shortcut.count <= 64 else { return false }
        guard shortcut.trimmingCharacters(in: .whitespacesAndNewlines) == shortcut else { return false }

        let parts = shortcut.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isWhitespace) }) else {
            return false
        }

        // All parts except the last must be known modifiers, none repeated under any alias.
        var seenModifiers: Set<String> = []
        for modifier in parts.dropLast() {
            guard let canonical = canonicalModifier[modifier.lowercased()],
                  seenModifiers.insert(canonical).inserted else { return false }
        }

        // Final part must be one more modifier, a known named key or a single ASCII letter/digit.
        let keyLower = parts[parts.count - 1].lowercased()
        if let canonical = canonicalModifier[keyLower] {
            return !seenModifiers.isEmpty && !seenModifiers.contains(canonical)
        }
        if allowedNamedKeys.contains(keyLower) {
            return true
        }
        if keyLower.utf8.count == 1, let byte = keyLower.utf8.first {
            return (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte)
        }
        return false
    }

    /// The entropy heuristic reads long chords such as `Control+Option+Shift` as credentials. A value that matches
    /// the closed shortcut grammar cannot hold one, so only that value skips the scan.
    private static func withoutValidShortcut(_ root: StrictJSONValue) -> StrictJSONValue {
        guard case let .object(entries) = root else { return root }
        return .object(entries.map { entry in
            guard entry.key == "globalShortcut", case let .string(value) = entry.value,
                  isValidGlobalShortcut(value) else { return entry }
            return (key: entry.key, value: .null)
        })
    }

    static func validateStrictJSON(_ root: StrictJSONValue) throws {
        try SecretHeuristics.scan(
            withoutValidShortcut(root),
            path: "$",
            allowedSchemaKeys: allSchemaKeys,
            exemptFromForbiddenNameCheck: []
        )

        guard case let .object(rootEntries) = root else {
            throw VersaillesError.decoding("Expected JSON object at $")
        }

        for (key, value) in rootEntries {
            guard rootAllowedKeys.contains(key) else {
                throw VersaillesError.invalidInput("Unknown JSON key at $")
            }

            if key == "permissionStatuses" {
                guard case let .object(permEntries) = value else {
                    throw VersaillesError.decoding("Expected JSON object at $.permissionStatuses")
                }
                for (permKey, _) in permEntries where !permissionAllowedKeys.contains(permKey) {
                    throw VersaillesError.invalidInput("Unknown permission key at $.permissionStatuses")
                }
            }

            if key == "lastConnectionTest" {
                guard case let .object(testEntries) = value, testEntries.count == 1 else {
                    throw VersaillesError.invalidInput("Invalid object shape at $.lastConnectionTest")
                }
                let (caseKey, payload) = testEntries[0]
                guard connectionTestCases.contains(caseKey) else {
                    throw VersaillesError.invalidInput("Unknown case key at $.lastConnectionTest")
                }
                guard case let .object(payloadEntries) = payload else {
                    throw VersaillesError.decoding("Expected JSON object at $.lastConnectionTest.\(caseKey)")
                }
                switch caseKey {
                case "idle":
                    guard payloadEntries.isEmpty else {
                        throw VersaillesError.invalidInput("Unknown JSON key at $.lastConnectionTest.idle")
                    }
                case "passed":
                    for (pKey, _) in payloadEntries where !passedAllowedKeys.contains(pKey) {
                        throw VersaillesError.invalidInput("Unknown JSON key at $.lastConnectionTest.passed")
                    }
                case "failed":
                    for (fKey, _) in payloadEntries where !failedAllowedKeys.contains(fKey) {
                        throw VersaillesError.invalidInput("Unknown JSON key at $.lastConnectionTest.failed")
                    }
                default:
                    throw VersaillesError.invalidInput("Unknown case key at $.lastConnectionTest")
                }
            }

            if key == "providerConnectionRecords" {
                guard case let .array(items) = value else {
                    throw VersaillesError.decoding("Expected JSON array at $.providerConnectionRecords")
                }
                guard items.count <= maxProviderConnectionRecords else {
                    throw VersaillesError.invalidInput("Too many entries at $.providerConnectionRecords")
                }
                for item in items {
                    guard case let .object(fields) = item else {
                        throw VersaillesError.decoding("Expected JSON object at $.providerConnectionRecords[]")
                    }
                    for (fieldKey, _) in fields where !ProviderConnectionRecord.allowedKeys.contains(fieldKey) {
                        throw VersaillesError.invalidInput("Unknown JSON key at $.providerConnectionRecords[]")
                    }
                }
            }

            if key == "version", case let .number(numberText) = value, let versionInt = Int(numberText),
               versionInt != OnboardingState.currentVersion {
                throw VersaillesError.unsupported(
                    "Unsupported onboarding state version \(versionInt); expected version \(OnboardingState.currentVersion)"
                )
            }
        }
    }

    /// Validates an `OnboardingState` value against the closed schema (no free strings).
    public static func validate(_ state: OnboardingState) throws {
        guard state.version == OnboardingState.currentVersion else {
            throw VersaillesError.unsupported(
                "Unsupported onboarding state version \(state.version); expected version \(OnboardingState.currentVersion)"
            )
        }
        guard state.skippedSteps.allSatisfy(\.isOptional) else {
            throw VersaillesError.invalidInput("skippedSteps may only contain optional steps")
        }
        guard isValidGlobalShortcut(state.globalShortcut) else {
            throw VersaillesError.invalidInput("globalShortcut violates closed modifier+key format")
        }
        guard !(state.demoCompleted && state.demoSkipped) else {
            throw VersaillesError.invalidInput("demoCompleted and demoSkipped are mutually exclusive")
        }

        switch state.lastConnectionTest {
        case .idle:
            break
        case let .passed(providerID, detail):
            guard ConfigurationValidator.isValidIdentifier(providerID.rawValue) else {
                throw VersaillesError.invalidInput("lastConnectionTest.passed.providerID violates closed identifier format")
            }
            guard allowedConnectionTestCodes.contains(detail) else {
                throw VersaillesError.invalidInput("lastConnectionTest.passed.detail must be a closed status code")
            }
        case let .failed(providerID, message):
            guard ConfigurationValidator.isValidIdentifier(providerID.rawValue) else {
                throw VersaillesError.invalidInput("lastConnectionTest.failed.providerID violates closed identifier format")
            }
            guard allowedConnectionTestCodes.contains(message) else {
                throw VersaillesError.invalidInput("lastConnectionTest.failed.message must be a closed status code")
            }
        }

        guard state.providerConnectionRecords.count <= maxProviderConnectionRecords else {
            throw VersaillesError.invalidInput("providerConnectionRecords has too many entries")
        }
        var seenRecordIDs = Set<String>()
        for record in state.providerConnectionRecords {
            guard ConfigurationValidator.isValidIdentifier(record.providerID.rawValue) else {
                throw VersaillesError.invalidInput("providerConnectionRecords.providerID violates closed identifier format")
            }
            guard seenRecordIDs.insert(record.providerID.rawValue).inserted else {
                throw VersaillesError.invalidInput("providerConnectionRecords has duplicate provider ids")
            }
            guard allowedConnectionTestCodes.contains(record.code) else {
                throw VersaillesError.invalidInput("providerConnectionRecords.code must be a closed status code")
            }
        }
    }
}

/// Atomic `0600` strict persistence for `OnboardingState` inside a `0700` user-owned directory.
public struct OnboardingStateStore: Sendable {
    /// Default state path (`~/Library/Application Support/Versailles/onboarding.json`
    /// on macOS; `$XDG_CONFIG_HOME/versailles/onboarding.json` or
    /// `~/.config/versailles/onboarding.json` on Linux).
    public static var defaultURL: URL {
        PortableStorageDirectory.defaultVersaillesDirectory
            .appendingPathComponent("onboarding.json", isDirectory: false)
    }

    public let fileURL: URL

    public init(fileURL: URL = defaultURL) {
        self.fileURL = fileURL
    }

    /// Strictly decodes and validates raw JSON onboarding state data without filesystem I/O.
    public static func decode(_ data: Data) throws -> OnboardingState {
        let root = try StrictJSONParser.parse(data)
        try OnboardingStateValidator.validateStrictJSON(root)

        let state: OnboardingState
        do {
            state = try JSONDecoder().decode(OnboardingState.self, from: data)
        } catch {
            throw StrictDecoding.wrapDecodingError(
                error,
                allowedKeys: OnboardingStateValidator.allSchemaKeys,
                label: "onboarding state"
            )
        }
        try OnboardingStateValidator.validate(state)
        return state
    }

    public func loadIfPresent() throws -> OnboardingState? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw VersaillesError.decoding("Failed to read onboarding state")
        }
        return try Self.decode(data)
    }

    public func save(_ state: OnboardingState) throws {
        try OnboardingStateValidator.validate(state)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(state)

        // Defense in depth: verify encoded bytes pass strict decoding and secret heuristics before touching disk.
        _ = try Self.decode(data)

        try SecureFileStorage.writeAtomically(data, to: fileURL, errorLabel: "onboarding state")
    }
}

/// The local-only choice, kept beside the providers in `onboarding.json`: where the welcome and where Settings
/// read and write it, so the two never disagree about what the person chose.
public enum LocalOnlyChoice {
    /// True only when the person explicitly chose local-only. An unreadable file throws: it is never read as a choice.
    public static func isOn(in store: OnboardingStateStore) throws -> Bool {
        try store.loadIfPresent()?.fastPathOnlyUserChoice ?? false
    }

    /// Records the choice without touching steps, permissions or records already saved.
    public static func set(_ enabled: Bool, in store: OnboardingStateStore) throws {
        var state = try store.loadIfPresent() ?? OnboardingState()
        state.setLocalOnly(enabled)
        try store.save(state)
    }
}

/// Injectable connection check executed when the user presses "Test connection".
public typealias OnboardingConnectionTester =
    @Sendable (ProviderBuildResult, ProvidersConfiguration) async -> ConnectionTestResult

/// Portable state machine coordinating Versailles onboarding without UI or macOS imports.
public actor OnboardingFlow {
    /// Minimum permissions required before Versailles can safely observe, act, and be stopped.
    /// Not Screen Recording: the screen is read through Accessibility, and a request goes on without the picture.
    public static let minimumRequiredPermissions: Set<Permission> = [
        .accessibility,
        .inputMonitoring,
    ]

    /// Display order of all permissions in step 2.
    public static let orderedPermissions: [Permission] = [
        .accessibility,
        .screenRecording,
        .inputMonitoring,
        .microphone,
        .speechRecognition,
    ]

    /// Minimum non-whitespace length for saved API keys.
    public static let minimumAPIKeyLength = 8

    private var state: OnboardingState
    /// Why the last check could not read an enabled decision key. Not persisted: every check rebuilds it.
    private var decisionKeyProblem: SecretAccessProblem?
    private var connectionTestGeneration: UInt64 = 0
    private let permissions: any PermissionsProvider
    private let hardware: any HardwareProfileProvider
    private let secretStore: any SecretStore
    private let configurationStore: ConfigurationStore
    private let transport: any HTTPTransport
    private let platformFactories: PlatformProviderFactories
    private let connectionTester: OnboardingConnectionTester
    private let stateStore: OnboardingStateStore?
    private let parakeetModelProvider: (any ParakeetModelAvailabilityProvider)?
    private let parakeetModelDirectory: URL

    public init(
        state: OnboardingState = OnboardingState(),
        permissions: any PermissionsProvider,
        hardware: any HardwareProfileProvider,
        secretStore: any SecretStore,
        configurationStore: ConfigurationStore,
        transport: any HTTPTransport,
        platformFactories: PlatformProviderFactories = PlatformProviderFactories(),
        connectionTester: @escaping OnboardingConnectionTester = OnboardingFlow.defaultConnectionTester,
        stateStore: OnboardingStateStore? = nil,
        parakeetModelProvider: (any ParakeetModelAvailabilityProvider)? = nil,
        parakeetModelDirectory: URL = SpeechRecommendation.defaultParakeetModelDirectory()
    ) {
        self.state = state
        self.permissions = permissions
        self.hardware = hardware
        self.secretStore = secretStore
        self.configurationStore = configurationStore
        self.transport = transport
        self.platformFactories = platformFactories
        self.connectionTester = connectionTester
        self.stateStore = stateStore
        self.parakeetModelProvider = parakeetModelProvider
        self.parakeetModelDirectory = parakeetModelDirectory
    }

    /// True only when the injected port reports the local Parakeet model as downloaded and ready.
    /// A missing port is treated as `.notDownloaded` (conservative until the app wires the real one).
    private func isParakeetModelReady() async -> Bool {
        guard let parakeetModelProvider else { return false }
        return await parakeetModelProvider.parakeetModelState() == .ready
    }

    /// Returns a snapshot of the current persistable state.
    public func currentState() -> OnboardingState {
        state
    }

    /// Why no enabled decision key could be confirmed in the last check, when a saved key exists but
    /// could not be read. `nil` when a key was read or when none is saved.
    public func decisionKeyReadProblem() -> SecretAccessProblem? {
        decisionKeyProblem
    }

    /// Looks for a readable key among the enabled decision providers. A read failure is kept with its
    /// reason and never counted as "no key saved".
    private func readDecisionKey(in configuration: ProvidersConfiguration) async -> (present: Bool, problem: SecretAccessProblem?) {
        let decisionRefs = configuration.providers
            .filter { $0.enabled && $0.effectiveKind == .decision }
            .compactMap(\.secretRef)
        var problem: SecretAccessProblem?
        for ref in decisionRefs {
            do {
                if let secret = try await secretStore.secret(for: ref), !secret.reveal().isEmpty {
                    return (true, nil)
                }
            } catch {
                problem = problem ?? SecretAccessProblem(error: error) ?? .other(code: Self.systemCode(of: error))
            }
        }
        return (false, problem)
    }

    private static func systemCode(of error: any Error) -> Int32 {
        if case let .system(_, code) = error as? VersaillesError { return code }
        return -1
    }

    /// Updates the onboarding UI language.
    public func setLocale(_ locale: OnboardingLocale) {
        state.locale = locale
    }

    /// Returns view-ready copy and completion state for the active step.
    public func currentDescriptor() -> OnboardingStepDescriptor {
        let step = state.currentStep
        let locale = state.locale
        return OnboardingStepDescriptor(
            step: step,
            title: OnboardingStrings.stepTitle(step, locale: locale),
            body: OnboardingStrings.stepBody(step, locale: locale),
            primaryActionLabel: OnboardingStrings.primaryActionLabel(step, locale: locale),
            skipActionLabel: OnboardingStrings.skipActionLabel(step, locale: locale),
            isOptional: step.isOptional,
            isComplete: isStepSatisfied(step)
        )
    }

    /// Marks the welcome/safety explanation as read.
    public func acknowledgeWelcome() {
        state.welcomeAcknowledged = true
        syncCompletedSteps()
    }

    /// Reads current permission statuses from `PermissionsProvider` (never auto-approves)
    /// and returns version-aware localized checklist items.
    public func refreshPermissions() async -> [PermissionItemState] {
        let info = await hardware.current()
        var items: [PermissionItemState] = []

        for permission in Self.orderedPermissions {
            let status = await permissions.status(permission)
            state.permissionStatuses[permission] = status
            items.append(PermissionItemState(
                permission: permission,
                status: status,
                title: OnboardingStrings.permissionTitle(permission, locale: state.locale),
                reason: OnboardingStrings.permissionReason(permission, locale: state.locale),
                panelName: OnboardingStrings.permissionPanelName(permission, osVersion: info.osVersion, locale: state.locale),
                openSettingsLabel: OnboardingStrings.openSettingsLabel(locale: state.locale),
                isRequired: Self.minimumRequiredPermissions.contains(permission)
            ))
        }

        syncCompletedSteps()
        return items
    }

    /// Opens the macOS System Settings pane for one permission in response to explicit user action.
    public func openSystemSettings(for permission: Permission) async {
        await permissions.openSystemSettings(for: permission)
    }

    /// Evaluates Soto-style STT recommendations using `HardwareProfileProvider` and the
    /// measured on-disk size of `parakeetModelDirectory` (without blocking the actor).
    public func evaluateSpeechRecommendation() async -> SpeechRecommendation {
        let info = await hardware.current()
        let modelDirectory = parakeetModelDirectory
        let installedBytes = await isParakeetModelReady() ? await Task.detached(priority: .utility) {
            SpeechRecommendation.measureDirectoryBytes(at: modelDirectory)
        }.value : nil
        return SpeechRecommendation.recommend(
            for: info,
            locale: state.locale,
            installedParakeetBytes: installedBytes
        )
    }

    /// Selects a speech-to-text engine only after confirming real availability on this hardware/OS
    /// and enforcing that the flow has reached the `voice` step with prior steps satisfied.
    /// Parakeet local additionally requires the downloaded model: when the injected port
    /// does not report `.ready`, selection is refused with a clear "modelo não baixado" error
    /// (there is no automatic download; the UI offers the explicit download action instead).
    public func selectSpeechEngine(_ option: SpeechEngineOption) async throws {
        let info = await hardware.current()
        let recommendation = SpeechRecommendation.recommend(for: info, locale: state.locale)
        guard let descriptor = recommendation.options.first(where: { $0.option == option }),
              descriptor.isAvailableNow else {
            throw VersaillesError.unsupported("Selected speech engine is not available on this system")
        }

        if option == .parakeetLocal {
            let modelState = await parakeetModelProvider?.parakeetModelState() ?? .notDownloaded
            guard modelState == .ready else {
                throw VersaillesError.providerUnavailable(
                    "Parakeet local model not downloaded yet (modelo não baixado): state=\(modelState.rawValue)"
                )
            }
        }

        try requireAtLeastStep(.voice)
        state.selectedSpeechEngine = option
        state.skippedSteps.remove(.voice)
        syncCompletedSteps()
    }

    /// Enables or disables local-only FastPath mode as an explicit user choice,
    /// updating both `fastPathOnlyUserChoice` and the derived `fastPathOnlyMode` flag.
    public func setFastPathOnlyMode(_ enabled: Bool) throws {
        try requireAtLeastStep(.providers)
        state.setLocalOnly(enabled)
        syncCompletedSteps()
    }

    /// Saves a provider API key into `SecretStore` (never into `providers.json` or onboarding state),
    /// confirms persistence by reading back from `SecretStore`, and marks the decision step satisfied
    /// **only** when `ref` belongs to an enabled decision provider in the real configuration.
    /// The `isDecisionProvider` parameter is kept for compatibility and is never trusted as proof.
    public func saveAPIKey(_ rawKey: String, for ref: SecretRef, isDecisionProvider: Bool = false) async throws {
        _ = isDecisionProvider
        guard ConfigurationValidator.isValidSecretRef(ref) else {
            throw VersaillesError.invalidInput("secretRef violates closed identifier format")
        }
        try requireAtLeastStep(.providers)

        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw VersaillesError.invalidInput("API key cannot be empty")
        }
        guard trimmed.count >= Self.minimumAPIKeyLength else {
            throw VersaillesError.invalidInput("API key does not meet minimum length")
        }

        try await secretStore.setSecret(Secret(trimmed), for: ref)

        // Confirm persistence by reading back from SecretStore (never accept write by declaration).
        let readBack = try await secretStore.secret(for: ref)
        guard let readBack, readBack.reveal() == trimmed else {
            throw VersaillesError.providerUnavailable("SecretStore did not confirm saved secret")
        }

        let config = try configurationStore.loadIfPresent() ?? .defaults
        try ConfigurationValidator.validate(config)
        let isRealEnabledDecisionRef = config.providers.contains {
            $0.enabled && $0.effectiveKind == .decision && $0.secretRef == ref
        }

        // A new key invalidates any earlier test of the providers that use it.
        let owners = Set(config.providers.filter { $0.secretRef == ref }.map(\.id))
        state.providerConnectionRecords.removeAll { owners.contains($0.providerID) }

        if isRealEnabledDecisionRef {
            decisionKeyProblem = nil
            state.configuredDecisionKeyPresent = true
            state.fastPathOnlyUserChoice = false
            state.fastPathOnlyMode = false
            state.skippedSteps.remove(.providers)
        }
        syncCompletedSteps()
    }

    /// Checks `SecretStore` for enabled decision keys from `ConfigurationStore` (or an explicit
    /// valid configuration) and keeps `completedSteps` synchronized with the real outcome.
    public func refreshDecisionKeyStatus(configuration: ProvidersConfiguration? = nil) async -> Bool {
        let resolvedConfig: ProvidersConfiguration
        if let configuration {
            do {
                try ConfigurationValidator.validate(configuration)
                resolvedConfig = configuration
            } catch {
                decisionKeyProblem = nil
                state.configuredDecisionKeyPresent = false
                syncCompletedSteps()
                return false
            }
        } else {
            do {
                resolvedConfig = try configurationStore.loadIfPresent() ?? .defaults
            } catch {
                // Corrupt configuration is undetermined, never treated as "valid without keys".
                decisionKeyProblem = nil
                state.configuredDecisionKeyPresent = false
                syncCompletedSteps()
                return false
            }
        }

        let (present, problem) = await readDecisionKey(in: resolvedConfig)
        decisionKeyProblem = problem
        state.configuredDecisionKeyPresent = present
        state.fastPathOnlyMode = state.fastPathOnlyUserChoice
        syncCompletedSteps()
        return present
    }

    /// Validates and persists the BYOK providers configuration via `ConfigurationStore`.
    public func saveProvidersConfiguration(_ configuration: ProvidersConfiguration) throws {
        let previous = try? configurationStore.loadIfPresent()
        try configurationStore.save(configuration)
        // A test result is only meaningful for the settings it ran against: drop the record of
        // any provider that was removed or whose type, model or address changed.
        let current = Dictionary(configuration.providers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let before = Dictionary((previous?.providers ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        state.providerConnectionRecords.removeAll { record in
            guard let now = current[record.providerID] else { return true }
            guard let was = before[record.providerID] else { return false }
            return now.type != was.type || now.model != was.model
                || now.baseURL != was.baseURL || now.secretRef != was.secretRef
        }
    }

    // MARK: - Per-provider connection status

    /// Status for one provider: `.keySaved` until a real test ran, then `.verified` or `.failed`.
    /// This is what the provider list badge should show instead of a bare "Configurado".
    public func connectionStatus(for providerID: ProviderID) -> ProviderConnectionStatus {
        guard let record = state.providerConnectionRecords.first(where: { $0.providerID == providerID }) else {
            return ProviderConnectionStatus(providerID: providerID, state: .keySaved)
        }
        return ProviderConnectionStatus(
            providerID: providerID,
            state: record.outcome == .passed ? .verified : .failed,
            code: record.code
        )
    }

    /// Status of every provider in `configuration` (or the stored one), keyed by provider id.
    public func connectionStatuses(in configuration: ProvidersConfiguration? = nil) -> [ProviderID: ProviderConnectionStatus] {
        let resolved: ProvidersConfiguration
        if let configuration {
            resolved = configuration
        } else {
            resolved = (try? configurationStore.loadIfPresent()) ?? .defaults
        }
        var result: [ProviderID: ProviderConnectionStatus] = [:]
        for entry in resolved.providers {
            result[entry.id] = connectionStatus(for: entry.id)
        }
        return result
    }

    /// Forgets the last test result of a provider (the key or settings changed outside the flow).
    public func invalidateConnectionStatus(for providerID: ProviderID) {
        state.providerConnectionRecords.removeAll { $0.providerID == providerID }
    }

    private func recordConnectionResult(_ report: ProviderConnectionReport, entry: ConfiguredProvider) {
        // Neither a cancelled test nor "Jev has no free test" says anything about the provider.
        if report.failure == .noFreeEndpoint || report.failure == .cancelled { return }
        let persisted = Self.persistedRealStatus(for: report, entry: entry)
        let record: ProviderConnectionRecord
        switch persisted {
        case let .passed(id, code): record = ProviderConnectionRecord(providerID: id, outcome: .passed, code: code)
        case let .failed(id, code): record = ProviderConnectionRecord(providerID: id, outcome: .failed, code: code)
        case .idle: return
        }
        state.providerConnectionRecords.removeAll { $0.providerID == record.providerID }
        state.providerConnectionRecords.append(record)
    }

    /// Builds a `ProviderRegistry` via `ProviderFactory` and runs the injected connection tester.
    /// Stores only a closed status code in `state.lastConnectionTest` so no free text is persisted.
    public func testConnection(configuration: ProvidersConfiguration? = nil) async -> ConnectionTestResult {
        connectionTestGeneration &+= 1
        let generation = connectionTestGeneration

        let resolvedConfig: ProvidersConfiguration
        if let configuration {
            resolvedConfig = configuration
        } else {
            do {
                resolvedConfig = try configurationStore.loadIfPresent() ?? .defaults
            } catch {
                let failure = ConnectionTestResult.failed(
                    providerID: ProviderID(rawValue: "config"),
                    message: "Failed to load providers configuration: \(StrictDecoding.errorCategory(error))"
                )
                if generation == connectionTestGeneration {
                    state.lastConnectionTest = .failed(
                        providerID: ProviderID(rawValue: "config"),
                        message: "config_error"
                    )
                }
                return failure
            }
        }

        let factory = ProviderFactory(
            secretStore: secretStore,
            transport: transport,
            platformFactories: platformFactories
        )
        let buildResult = await factory.build(configuration: resolvedConfig)
        let result = await connectionTester(buildResult, resolvedConfig)

        if generation == connectionTestGeneration {
            state.lastConnectionTest = Self.persistedStatusCode(for: result, buildResult: buildResult)
        }
        return result
    }

    /// Runs the real (network) connection check for one provider and stores only a closed
    /// status code in `lastConnectionTest`; the pt-BR message lives in the returned report.
    /// Returns `nil` when no provider with `providerID` exists in the resolved configuration.
    public func testProviderConnection(providerID: ProviderID, in configuration: ProvidersConfiguration? = nil) async -> ProviderConnectionReport? {
        await runRealConnectionCheck(providerID: providerID, in: configuration, paidJevCall: false)
    }

    /// Runs the explicit paid Jev check (one minimal `/v1/systemone` call). This must only
    /// be wired to an explicit user action such as the "Testar com chamada real" button;
    /// nothing in the flow calls it automatically.
    public func testProviderWithRealCall(providerID: ProviderID, in configuration: ProvidersConfiguration? = nil) async -> ProviderConnectionReport? {
        await runRealConnectionCheck(providerID: providerID, in: configuration, paidJevCall: true)
    }

    /// Lists the models a provider exposes to the configured key (free-text fallback when unavailable).
    public func listProviderModels(providerID: ProviderID, in configuration: ProvidersConfiguration? = nil) async -> ModelListResult? {
        guard let entry = resolveProviderEntry(providerID: providerID, in: configuration) else {
            return nil
        }
        let tester = ProviderConnectionTester(secretStore: secretStore, transport: transport)
        return await tester.listModels(for: entry)
    }

    private func resolveProviderEntry(providerID: ProviderID, in configuration: ProvidersConfiguration?) -> ConfiguredProvider? {
        let resolved: ProvidersConfiguration
        if let configuration {
            resolved = configuration
        } else {
            resolved = (try? configurationStore.loadIfPresent()) ?? .defaults
        }
        return resolved.providers.first { $0.id == providerID }
    }

    private func runRealConnectionCheck(providerID: ProviderID, in configuration: ProvidersConfiguration?, paidJevCall: Bool) async -> ProviderConnectionReport? {
        guard let entry = resolveProviderEntry(providerID: providerID, in: configuration) else {
            return nil
        }
        connectionTestGeneration &+= 1
        let generation = connectionTestGeneration
        let tester = ProviderConnectionTester(secretStore: secretStore, transport: transport)
        let report = paidJevCall
            ? await tester.testJevWithRealCall(entry)
            : await tester.test(entry)
        if generation == connectionTestGeneration {
            state.lastConnectionTest = Self.persistedRealStatus(for: report, entry: entry)
        }
        // Per provider, so an overlapping test of another provider never overwrites this one.
        recordConnectionResult(report, entry: entry)
        return report
    }

    private static func persistedRealStatus(for report: ProviderConnectionReport, entry: ConfiguredProvider) -> ConnectionTestResult {
        if report.isSuccess {
            let code: String
            if report.performedPaidCall {
                code = "paid_call_ok"
            } else if entry.type == .apple {
                code = "local_only"
            } else {
                code = "connection_ok"
            }
            return .passed(providerID: report.providerID, detail: code)
        }
        let code: String
        switch report.failure {
        case .missingSecret: code = "missing_secret"
        case .secretStoreError: code = "secret_store_error"
        case .invalidConfiguration: code = "invalid_configuration"
        case .rejectedKey: code = "rejected_key"
        case .insufficientBalance: code = "insufficient_balance"
        case .endpointNotFound: code = "endpoint_not_found"
        case .serverError: code = "server_error"
        case .unreachable: code = "unreachable"
        case .timeout: code = "timeout"
        case .noFreeEndpoint: code = "no_free_endpoint"
        case .requestRejected: code = "request_rejected"
        case .rateLimited: code = "rate_limited"
        case .decoding, .cancelled, nil: code = "custom_failed"
        }
        return .failed(providerID: report.providerID, message: code)
    }

    /// Sets the global invocation shortcut string (must satisfy the closed modifier+key format).
    public func setGlobalShortcut(_ shortcut: String) throws {
        try requireAtLeastStep(.shortcutAndDemo)
        guard OnboardingStateValidator.isValidGlobalShortcut(shortcut) else {
            throw VersaillesError.invalidInput("Global shortcut violates closed modifier+key format")
        }
        state.globalShortcut = shortcut
        syncCompletedSteps()
    }

    /// Marks the safe final demo command (e.g., "abre a Calculadora") as completed.
    public func markDemoCompleted() throws {
        try requireAtLeastStep(.shortcutAndDemo)
        state.demoCompleted = true
        state.demoSkipped = false
        syncCompletedSteps()
    }

    /// Completes onboarding without claiming that the calculator demo succeeded.
    @discardableResult
    public func skipDemo() throws -> OnboardingStep {
        try requireAtLeastStep(.shortcutAndDemo)
        guard OnboardingStateValidator.isValidGlobalShortcut(state.globalShortcut) else {
            throw VersaillesError.invalidInput("A valid global shortcut is required before skipping the demo")
        }
        state.demoCompleted = false
        state.demoSkipped = true
        state.currentStep = .completed
        syncCompletedSteps()
        return state.currentStep
    }

    /// Returns the localized safe demonstration command for the final step.
    public func demoCommand() -> String {
        OnboardingStrings.demoCommand(locale: state.locale)
    }

    /// Advances to the next step only when the current step and all prior steps are satisfied now.
    @discardableResult
    public func advance() throws -> OnboardingStep {
        let current = state.currentStep
        guard arePrerequisitesSatisfied(before: current) && isStepSatisfied(current) else {
            throw VersaillesError.invalidInput(
                "Onboarding step '\(current.rawValue)' is not complete yet"
            )
        }
        if let next = current.next {
            state.currentStep = next
        }
        syncCompletedSteps()
        return state.currentStep
    }

    /// Skips the current step if it is optional and all prior steps are satisfied.
    /// Skipping `providers` enables FastPath-only mode.
    @discardableResult
    public func skipCurrentStep() throws -> OnboardingStep {
        let current = state.currentStep
        guard current.isOptional else {
            throw VersaillesError.invalidInput("Onboarding step '\(current.rawValue)' cannot be skipped")
        }
        guard arePrerequisitesSatisfied(before: current) else {
            throw VersaillesError.invalidInput("Prior onboarding steps are not complete yet")
        }
        state.skippedSteps.insert(current)
        state.completedSteps.remove(current)
        if current == .providers {
            state.fastPathOnlyUserChoice = true
            state.fastPathOnlyMode = true
        }
        if let next = current.next {
            state.currentStep = next
        }
        syncCompletedSteps()
        return state.currentStep
    }

    /// Navigates backward freely, or forward only when every preceding step is satisfied now.
    public func goTo(step: OnboardingStep) throws {
        if step.order > state.currentStep.order {
            guard arePrerequisitesSatisfied(before: step) else {
                throw VersaillesError.invalidInput(
                    "Cannot navigate to '\(step.rawValue)' while required prior steps are incomplete"
                )
            }
        }
        state.currentStep = step
        syncCompletedSteps()
    }

    /// Persists the current state via `OnboardingStateStore` (when configured).
    public func persist() throws {
        guard let stateStore else { return }
        syncCompletedSteps()
        try stateStore.save(state)
    }

    /// Restores saved state from `OnboardingStateStore` if present, revalidating **every**
    /// persisted claim against live `PermissionsProvider`, `HardwareProfileProvider`,
    /// `ConfigurationStore`, and `SecretStore` before accepting any step as complete.
    ///
    /// By design, `fastPathOnlyUserChoice == true` with `demoCompleted == true` and no decision
    /// key restores as completed in local-only mode (the state file belongs to the user, so
    /// there is no privilege escalation). The derived `fastPathOnlyMode` field in the file is
    /// still ignored and recalculated from `fastPathOnlyUserChoice` and `SecretStore`.
    public func restoreIfPresent() async throws -> Bool {
        guard let stateStore, let loaded = try stateStore.loadIfPresent() else {
            return false
        }

        // Start from persisted user preferences only; rebuild authority and derived flags from live sources.
        // `welcomeAcknowledged` and `demoCompleted` have no external source and are kept only when
        // coherent with the restored step (checked in step 5 below).
        // `fastPathOnlyMode` is derived below from `SecretStore` truth + `fastPathOnlyUserChoice`.
        var rebuilt = OnboardingState(
            version: OnboardingState.currentVersion,
            locale: loaded.locale,
            currentStep: .welcome,
            completedSteps: [],
            skippedSteps: loaded.skippedSteps.filter(\.isOptional),
            welcomeAcknowledged: loaded.welcomeAcknowledged,
            permissionStatuses: [:],
            selectedSpeechEngine: nil,
            fastPathOnlyMode: false,
            fastPathOnlyUserChoice: loaded.fastPathOnlyUserChoice,
            configuredDecisionKeyPresent: false,
            globalShortcut: loaded.globalShortcut,
            demoCompleted: loaded.demoCompleted,
            demoSkipped: loaded.demoSkipped,
            lastConnectionTest: loaded.lastConnectionTest,
            providerConnectionRecords: loaded.providerConnectionRecords
        )

        // 1. Revalidate permissions against PermissionsProvider (never request).
        for permission in Self.orderedPermissions {
            rebuilt.permissionStatuses[permission] = await permissions.status(permission)
        }

        // 2. Revalidate selected speech engine against real hardware & OS version
        // (and, for Parakeet, against the downloaded-model port: a persisted selection
        // whose model is gone or never downloaded is dropped, never trusted).
        if let selected = loaded.selectedSpeechEngine {
            let info = await hardware.current()
            let recommendation = SpeechRecommendation.recommend(for: info, locale: loaded.locale)
            var parakeetReady = true
            if selected == .parakeetLocal {
                parakeetReady = await isParakeetModelReady()
            }
            if let descriptor = recommendation.options.first(where: { $0.option == selected }),
               descriptor.isAvailableNow,
               parakeetReady {
                rebuilt.selectedSpeechEngine = selected
            }
        }

        // 3. Revalidate decision key presence against ConfigurationStore + SecretStore.
        // A key that exists but cannot be read keeps its reason (`decisionKeyReadProblem()`).
        decisionKeyProblem = nil
        if let config = try? configurationStore.loadIfPresent() ?? .defaults {
            let (present, problem) = await readDecisionKey(in: config)
            rebuilt.configuredDecisionKeyPresent = present
            decisionKeyProblem = problem
        }

        // 3b. Recalculate derived fastPathOnlyMode from external truth and explicit user choice:
        // - valid decision key present -> false unless user explicitly chose FastPath-only;
        // - no valid decision key -> true only when user explicitly chose FastPath-only.
        rebuilt.fastPathOnlyMode = rebuilt.fastPathOnlyUserChoice

        state = rebuilt

        // 4. Derive currentStep from the first currently unsatisfied step (never advance past saved step).
        var firstUnsatisfied: OnboardingStep = .completed
        for step in OnboardingStep.allOrdered where step != .completed {
            if !isStepSatisfied(step) {
                firstUnsatisfied = step
                break
            }
        }
        state.currentStep = loaded.currentStep.order <= firstUnsatisfied.order
            ? loaded.currentStep
            : firstUnsatisfied

        // 5. Keep non-externally-verifiable UI flags coherent with the restored step.
        if state.currentStep.order <= OnboardingStep.welcome.order {
            state.welcomeAcknowledged = false
        }
        if state.currentStep.order < OnboardingStep.shortcutAndDemo.order {
            state.demoCompleted = false
            state.demoSkipped = false
        }

        syncCompletedSteps()
        return true
    }

    /// True when the minimum required permissions are all granted.
    public func hasMinimumPermissions() -> Bool {
        Self.minimumRequiredPermissions.allSatisfy { state.permissionStatuses[$0] == .granted }
    }

    /// True when the prerequisites for `step` are satisfied right now.
    public func isStepSatisfied(_ step: OnboardingStep) -> Bool {
        switch step {
        case .welcome:
            return state.welcomeAcknowledged
        case .permissions:
            return hasMinimumPermissions()
        case .voice:
            return state.selectedSpeechEngine != nil || state.skippedSteps.contains(.voice)
        case .providers:
            return state.configuredDecisionKeyPresent || state.fastPathOnlyMode
        case .shortcutAndDemo:
            return OnboardingStateValidator.isValidGlobalShortcut(state.globalShortcut)
                && (state.demoCompleted || state.demoSkipped)
        case .completed:
            return arePrerequisitesSatisfied(before: .completed)
        }
    }

    /// Offline default connection tester that checks built registry readiness without network I/O.
    /// Does not report success for a generator-only registry when an enabled decision provider failed.
    public static let defaultConnectionTester: OnboardingConnectionTester = { buildResult, configuration in
        if let decision = await buildResult.registry.decisionProvider() {
            return .passed(providerID: decision.id, detail: "Decision provider ready")
        }

        let enabledDecisionEntries = configuration.providers.filter { $0.enabled && $0.effectiveKind == .decision }
        if let firstDecision = enabledDecisionEntries.first {
            let decisionIDs = Set(enabledDecisionEntries.map(\.id))
            if let decisionIssue = buildResult.issues.first(where: { decisionIDs.contains($0.providerID) }) {
                return .failed(providerID: decisionIssue.providerID, message: decisionIssue.message)
            }
            if let configIssue = buildResult.issues.first(where: { $0.kind == .invalidConfiguration }) {
                return .failed(providerID: configIssue.providerID, message: configIssue.message)
            }
            let safeID = ConfigurationValidator.isValidIdentifier(firstDecision.id.rawValue)
                ? firstDecision.id
                : ProviderID(rawValue: "decision")
            return .failed(providerID: safeID, message: "No enabled decision provider is ready")
        }

        if let generator = await buildResult.registry.generatorProvider() {
            return .passed(providerID: generator.id, detail: "Generator provider ready (no decision provider configured)")
        }
        if let firstIssue = buildResult.issues.first {
            return .failed(providerID: firstIssue.providerID, message: firstIssue.message)
        }
        return .failed(
            providerID: ProviderID(rawValue: "none"),
            message: "No enabled provider is ready"
        )
    }

    // MARK: - Private helpers

    private func arePrerequisitesSatisfied(before step: OnboardingStep) -> Bool {
        for candidate in OnboardingStep.allOrdered where candidate.order < step.order {
            if !isStepSatisfied(candidate) {
                return false
            }
        }
        return true
    }

    private func requireAtLeastStep(_ step: OnboardingStep) throws {
        guard state.currentStep.order >= step.order, arePrerequisitesSatisfied(before: step) else {
            throw VersaillesError.invalidInput(
                "Onboarding step '\(step.rawValue)' cannot be modified before completing required prior steps"
            )
        }
    }

    private func syncCompletedSteps() {
        var completed: Set<OnboardingStep> = []
        var allPriorSatisfied = true
        for step in OnboardingStep.allOrdered where step != .completed {
            let wasCompleted = step != .shortcutAndDemo || state.demoCompleted
            if allPriorSatisfied && isStepSatisfied(step) && wasCompleted && !state.skippedSteps.contains(step) {
                completed.insert(step)
            } else if !isStepSatisfied(step) {
                allPriorSatisfied = false
            }
        }
        if allPriorSatisfied && state.currentStep == .completed {
            completed.insert(.completed)
        }
        state.completedSteps = completed
    }

    private static func persistedStatusCode(
        for result: ConnectionTestResult,
        buildResult: ProviderBuildResult
    ) -> ConnectionTestResult {
        switch result {
        case .idle:
            return .idle
        case let .passed(providerID, detail):
            let safeID = ConfigurationValidator.isValidIdentifier(providerID.rawValue)
                ? providerID
                : ProviderID(rawValue: "provider")
            let code: String
            switch detail {
            case "Decision provider ready": code = "decision_ready"
            case "Generator provider ready": code = "generator_ready"
            case "Generator provider ready (no decision provider configured)": code = "generator_ready_no_decision"
            default:
                code = OnboardingStateValidator.allowedConnectionTestCodes.contains(detail) ? detail : "custom_ok"
            }
            return .passed(providerID: safeID, detail: code)
        case let .failed(providerID, message):
            let safeID = ConfigurationValidator.isValidIdentifier(providerID.rawValue)
                ? providerID
                : ProviderID(rawValue: "provider")
            let code: String
            if let issue = buildResult.issues.first(where: { $0.providerID == providerID }) {
                switch issue.kind {
                case .missingSecret: code = "missing_secret"
                case .secretStoreError: code = "secret_store_error"
                case .missingFactory: code = "missing_factory"
                case .invalidConfiguration: code = "invalid_configuration"
                case .initializationFailed: code = "initialization_failed"
                }
            } else if OnboardingStateValidator.allowedConnectionTestCodes.contains(message) {
                code = message
            } else if message == "No enabled provider is ready" || message == "No enabled decision provider is ready" {
                code = "no_provider_ready"
            } else {
                code = "custom_failed"
            }
            return .failed(providerID: safeID, message: code)
        }
    }
}
