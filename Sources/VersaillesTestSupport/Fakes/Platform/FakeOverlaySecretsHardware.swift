import Foundation
import VersaillesCore
import VersaillesPlatform

/// One state shown by the overlay fake.
public struct OverlayStateRecord: Hashable, Sendable {
    public var state: AgentState
    public var detail: String?

    public init(state: AgentState, detail: String?) {
        self.state = state
        self.detail = detail
    }
}

/// One rectangle highlight shown by the overlay fake.
public struct OverlayHighlightRecord: Hashable, Sendable {
    public var rect: Rect
    public var style: HighlightStyle

    public init(rect: Rect, style: HighlightStyle) {
        self.rect = rect
        self.style = style
    }
}

/// An overlay fake that records UI operations and answers confirmations from a script.
public final class FakeOverlay: Overlay, @unchecked Sendable {
    private struct State {
        var states: [OverlayStateRecord] = []
        var highlights: [OverlayHighlightRecord] = []
        var pointerIntents: [Point] = []
        var confirmationRequests: [ConfirmationRequest] = []
        var confirmationResponses: [Bool]
        var defaultConfirmationResponse: Bool
        var hideCount = 0
    }

    private let state: LockedState<State>

    public init(confirmationResponses: [Bool] = [], defaultConfirmationResponse: Bool = true) {
        self.state = LockedState(State(
            confirmationResponses: confirmationResponses,
            defaultConfirmationResponse: defaultConfirmationResponse
        ))
    }

    /// Returns states shown so far.
    public func recordedStates() -> [OverlayStateRecord] {
        state.withValue { $0.states }
    }

    /// Returns highlights shown so far.
    public func recordedHighlights() -> [OverlayHighlightRecord] {
        state.withValue { $0.highlights }
    }

    /// Returns pointer intents shown so far.
    public func recordedPointerIntents() -> [Point] {
        state.withValue { $0.pointerIntents }
    }

    /// Returns confirmation requests received so far.
    public func recordedConfirmationRequests() -> [ConfirmationRequest] {
        state.withValue { $0.confirmationRequests }
    }

    /// Returns how many times the overlay was hidden.
    public func hideCount() -> Int {
        state.withValue { $0.hideCount }
    }

    public func show(state shownState: AgentState, detail: String?) async {
        state.withValue { $0.states.append(OverlayStateRecord(state: shownState, detail: detail)) }
    }

    public func highlight(_ rect: Rect, style: HighlightStyle) async {
        state.withValue { $0.highlights.append(OverlayHighlightRecord(rect: rect, style: style)) }
    }

    public func showPointerIntent(at point: Point) async {
        state.withValue { $0.pointerIntents.append(point) }
    }

    public func requestConfirmation(_ request: ConfirmationRequest) async -> Bool {
        state.withValue { value in
            value.confirmationRequests.append(request)
            guard request.expiresAt.timeIntervalSinceNow > 0 else { return false }
            if !value.confirmationResponses.isEmpty {
                return value.confirmationResponses.removeFirst()
            }
            return value.defaultConfirmationResponse
        }
    }

    public func hide() async {
        state.withValue { $0.hideCount += 1 }
    }
}

/// An in-memory secret store for tests.
public actor InMemorySecretStore: SecretStore {
    private var secrets: [String: Secret]

    public init(secrets: [SecretRef: Secret] = [:]) {
        self.secrets = Dictionary(uniqueKeysWithValues: secrets.map { ($0.key.name, $0.value) })
    }

    public func secret(for ref: SecretRef) async throws -> Secret? {
        secrets[ref.name]
    }

    public func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
        secrets[ref.name] = secret
    }

    public func removeSecret(for ref: SecretRef) async throws {
        secrets.removeValue(forKey: ref.name)
    }

    /// Returns the references currently present, sorted for deterministic tests.
    public func allRefs() -> [SecretRef] {
        secrets.keys.sorted().map(SecretRef.init(name:))
    }
}

/// A hardware profile fake returning one scripted value.
public struct FakeHardwareProfile: HardwareProfileProvider, Hashable, Sendable {
    public var hardwareInfo: HardwareInfo

    public init(hardwareInfo: HardwareInfo) {
        self.hardwareInfo = hardwareInfo
    }

    public func current() async -> HardwareInfo {
        hardwareInfo
    }
}

/// A permissions fake whose request results can be scripted.
public final class FakePermissionsProvider: PermissionsProvider, @unchecked Sendable {
    private struct State {
        var statuses: [Permission: PermissionStatus]
        var requestResults: [Permission: PermissionStatus]
        var requested: [Permission] = []
        var openedSettings: [Permission] = []
    }

    private let state: LockedState<State>

    public init(
        statuses: [Permission: PermissionStatus] = [:],
        requestResults: [Permission: PermissionStatus] = [:]
    ) {
        self.state = LockedState(State(statuses: statuses, requestResults: requestResults))
    }

    /// The person, or macOS, changes a permission.
    public func set(_ status: PermissionStatus, for permission: Permission) {
        state.withValue { $0.statuses[permission] = status }
    }

    /// Returns permissions requested so far.
    public func recordedRequests() -> [Permission] {
        state.withValue { $0.requested }
    }

    /// Returns permissions whose settings were opened.
    public func recordedOpenedSettings() -> [Permission] {
        state.withValue { $0.openedSettings }
    }

    public func status(_ permission: Permission) async -> PermissionStatus {
        state.withValue { $0.statuses[permission] ?? Self.defaultStatus(for: permission) }
    }

    public func request(_ permission: Permission) async -> PermissionStatus {
        state.withValue { value in
            value.requested.append(permission)
            let result = value.requestResults[permission] ?? .granted
            value.statuses[permission] = result
            return result
        }
    }

    public func openSystemSettings(for permission: Permission) async {
        state.withValue { $0.openedSettings.append(permission) }
    }

    private static func defaultStatus(for permission: Permission) -> PermissionStatus {
        switch permission {
        case .accessibility, .screenRecording, .inputMonitoring:
            return .unknown
        case .microphone, .speechRecognition:
            return .notDetermined
        }
    }
}
