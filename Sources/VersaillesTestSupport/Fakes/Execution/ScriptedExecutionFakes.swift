import Foundation
import VersaillesCore
import VersaillesPlatform

/// Wraps any `AccessibilityReader` to inject failures on specific operations during tests.
public final class ScriptedAccessibilityReader: AccessibilityReader, @unchecked Sendable {
    public let base: any AccessibilityReader
    private let state: LockedState<State>

    private struct State {
        var performError: VersaillesError?
        var focusError: VersaillesError?
        var setValueError: VersaillesError?
        var setValueDelay: Duration?
        var appliedValues: [String] = []
    }

    public init(
        base: any AccessibilityReader,
        performError: VersaillesError? = nil,
        focusError: VersaillesError? = nil,
        setValueError: VersaillesError? = nil,
        setValueDelay: Duration? = nil
    ) {
        self.base = base
        self.state = LockedState(
            State(
                performError: performError,
                focusError: focusError,
                setValueError: setValueError,
                setValueDelay: setValueDelay
            )
        )
    }

    /// Returns values successfully applied via `setValue`.
    public func appliedValues() -> [String] {
        state.withValue { $0.appliedValues }
    }

    public func frontmostApplication() async throws -> AppRef? {
        try await base.frontmostApplication()
    }

    public func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        try await base.snapshot(query)
    }

    public func frontmostResolution() async throws -> FrontmostResolution {
        try await base.frontmostResolution()
    }

    public func element(at point: Point) async throws -> ScreenElement? {
        try await base.element(at: point)
    }

    public func element(at point: Point, in app: AppRef) async throws -> ScreenElement? {
        try await base.element(at: point, in: app)
    }

    public func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        try await base.pin(approved)
    }

    public func select(_ element: ElementID) async throws {
        try await base.select(element)
    }

    public func perform(_ actionName: String, on element: ElementID) async throws {
        if let error = state.withValue({ $0.performError }) {
            throw error
        }
        try await base.perform(actionName, on: element)
    }

    public func setValue(_ value: String, on element: ElementID) async throws {
        let (error, delay) = state.withValue { ($0.setValueError, $0.setValueDelay) }
        if let delay {
            // Intentionally ignore cooperative cancellation to simulate an IPC call already in flight.
            await Task.detached {
                try? await Task.sleep(for: delay)
            }.value
        }
        if let error {
            throw error
        }
        try await base.setValue(value, on: element)
        state.withValue { $0.appliedValues.append(value) }
    }

    public func focus(_ element: ElementID) async throws {
        if let error = state.withValue({ $0.focusError }) {
            throw error
        }
        try await base.focus(element)
    }

    public func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> {
        base.changes(for: app)
    }
}

/// Wraps any `InputDriver` to record primitives and inject a failure on a chosen call index.
public final class ScriptedInputDriver: InputDriver, @unchecked Sendable {
    public let base: any InputDriver
    private let state: LockedState<State>

    private struct State {
        var recorded: [InputPrimitive] = []
        var failAtCallIndex: Int?
        var failError: VersaillesError
        var callCount = 0
        var checkCancellation: Bool
        var cancelSleepAtCallIndex: Int?
        var cancelSleepDuration: Duration
    }

    public init(
        base: any InputDriver,
        failAtCallIndex: Int? = nil,
        failError: VersaillesError = .providerUnavailable("Injected input failure"),
        checkCancellation: Bool = false,
        cancelSleepAtCallIndex: Int? = nil,
        cancelSleepDuration: Duration = .seconds(5)
    ) {
        self.base = base
        self.state = LockedState(
            State(
                failAtCallIndex: failAtCallIndex,
                failError: failError,
                checkCancellation: checkCancellation,
                cancelSleepAtCallIndex: cancelSleepAtCallIndex,
                cancelSleepDuration: cancelSleepDuration
            )
        )
    }

    public var userActivity: AsyncStream<UserInputEvent> {
        base.userActivity
    }

    /// Returns all primitives attempted through this wrapper, including the failing call.
    public func recordedPrimitives() -> [InputPrimitive] {
        state.withValue { $0.recorded }
    }

    public func execute(_ primitive: InputPrimitive) async throws {
        let shouldCheck = state.withValue { $0.checkCancellation }
        if shouldCheck {
            try Task.checkCancellation()
        }
        let (index, injectedError, sleepDuration) = state.withValue { current -> (Int, VersaillesError?, Duration?) in
            let idx = current.callCount
            current.callCount += 1
            current.recorded.append(primitive)
            let err = (current.failAtCallIndex == idx) ? current.failError : nil
            let sleep = (current.cancelSleepAtCallIndex == idx) ? current.cancelSleepDuration : nil
            return (idx, err, sleep)
        }
        _ = index
        if let sleepDuration {
            try await Task.sleep(for: sleepDuration)
        }
        if let injectedError {
            throw injectedError
        }
        try await base.execute(primitive)
    }
}
