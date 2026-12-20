import Foundation
import VersaillesCore
import VersaillesPlatform

/// Configuration controlling how `ActionExecutor` resolves targets and handles interruption.
public struct ActionExecutorConfiguration: Hashable, Sendable {
    /// Accessibility action preferred for a single left click when the target element supports it.
    public var preferredClickAction: String
    /// Window for detecting two Escape presses from the user.
    public var doubleEscapeWindow: Duration
    /// Whether any real user mouse move interrupts the running action.
    public var interruptOnMouseMove: Bool
    /// Whether any real user mouse click interrupts the running action.
    public var interruptOnMouseClick: Bool
    /// Whether any real user key press interrupts the running action.
    public var interruptOnKeyPress: Bool
    /// Chunk size used for cooperative cancellation during `wait` actions.
    public var waitSliceDuration: Duration

    public init(
        preferredClickAction: String = "AXPress",
        doubleEscapeWindow: Duration = .seconds(1),
        interruptOnMouseMove: Bool = true,
        interruptOnMouseClick: Bool = true,
        interruptOnKeyPress: Bool = true,
        waitSliceDuration: Duration = .milliseconds(25)
    ) {
        self.preferredClickAction = preferredClickAction
        self.doubleEscapeWindow = doubleEscapeWindow
        self.interruptOnMouseMove = interruptOnMouseMove
        self.interruptOnMouseClick = interruptOnMouseClick
        self.interruptOnKeyPress = interruptOnKeyPress
        self.waitSliceDuration = waitSliceDuration
    }
}

/// Detailed result returned by `ActionExecutor.executeStep(_:)`.
public struct ActionExecutionResult: Hashable, Sendable {
    public var step: ActionStep
    public var outcome: ActionOutcome
    public var duration: Duration
    public var interruptSource: InterruptSource?
    public var previousValue: String?
    public var usedAccessibilityAction: String?
    public var openedApplication: AppRef?
    /// Whether the action's side effect had already been applied (including partial `typeText`).
    public var effectApplied: Bool
    /// Whether the step was refused because its target is no longer the element the safety check approved.
    /// Nothing was sent to the screen; the caller should observe again and decide again.
    public var targetChanged: Bool

    /// True when cancellation arrived after the action's effect had already been applied.
    public var interruptedAfterApply: Bool {
        outcome == .cancelled && effectApplied
    }

    public init(
        step: ActionStep,
        outcome: ActionOutcome,
        duration: Duration,
        interruptSource: InterruptSource? = nil,
        previousValue: String? = nil,
        usedAccessibilityAction: String? = nil,
        openedApplication: AppRef? = nil,
        effectApplied: Bool? = nil,
        targetChanged: Bool = false
    ) {
        self.step = step
        self.outcome = outcome
        self.duration = duration
        self.interruptSource = interruptSource
        self.previousValue = previousValue
        self.usedAccessibilityAction = usedAccessibilityAction
        self.openedApplication = openedApplication
        self.effectApplied = effectApplied ?? (outcome == .success)
        self.targetChanged = targetChanged
    }
}

public extension ActionJournal {
    /// Records the result produced by `ActionExecutor.executeStep(_:)`.
    @discardableResult
    func record(_ result: ActionExecutionResult, recordedAt: Date = Date()) -> JournalEntry {
        record(
            step: result.step,
            outcome: result.outcome,
            duration: result.duration,
            recordedAt: recordedAt,
            interruptSource: result.interruptSource,
            previousValue: result.previousValue,
            effectApplied: result.effectApplied
        )
    }
}

private enum TargetResolutionError: Error {
    case targetNotApproved(ElementID)
    case focusMoved(ElementID)
    case elementDisabled(ElementID)
    case noFocusedElement
    case missingFrame(ElementID)
}

private struct StepExecutionMetadata: Sendable {
    var previousValue: String?
    var usedAccessibilityAction: String?
    var openedApplication: AppRef?
    var effectApplied = false
    var targetChanged = false
}

private actor StepMetadataTracker {
    private var metadata = StepExecutionMetadata()

    func setPreviousValue(_ value: String?) {
        metadata.previousValue = value
    }

    func setUsedAccessibilityAction(_ name: String?) {
        metadata.usedAccessibilityAction = name
    }

    func setOpenedApplication(_ app: AppRef?) {
        metadata.openedApplication = app
    }

    func markEffectApplied() {
        metadata.effectApplied = true
    }

    func markTargetChanged() {
        metadata.targetChanged = true
    }

    func snapshot() -> StepExecutionMetadata {
        metadata
    }
}

private actor ExecutorInterruptState {
    private struct ActiveStep {
        let cancel: @Sendable () -> Void
        var interruptSource: InterruptSource?
    }

    private var detector: ExecutionInterruptDetector
    private var activeSteps: [UUID: ActiveStep] = [:]

    init(detector: ExecutionInterruptDetector) {
        self.detector = detector
    }

    func beginStep(id: UUID, cancel: @escaping @Sendable () -> Void) {
        activeSteps[id] = ActiveStep(cancel: cancel, interruptSource: nil)
    }

    func endStep(id: UUID) -> InterruptSource? {
        activeSteps.removeValue(forKey: id)?.interruptSource
    }

    func resetDetector() {
        detector.doubleEscapeTracker.reset()
    }

    func handle(_ event: UserInputEvent, eventBus: EventBus?) async {
        // Always track Escape presses so Esc×2 survives across and between rapid steps.
        if case .escapePressed = event {
            guard let source = detector.consume(event) else { return }
            await triggerInterrupt(source, eventBus: eventBus)
            return
        }

        // Mouse and non-Escape keyboard activity only interrupts while a step is actively running.
        guard !activeSteps.isEmpty, let source = detector.consume(event) else { return }
        await triggerInterrupt(source, eventBus: eventBus)
    }

    private func triggerInterrupt(_ source: InterruptSource, eventBus: EventBus?) async {
        var didTrigger = false
        for id in Array(activeSteps.keys) {
            if activeSteps[id]?.interruptSource == nil {
                activeSteps[id]?.interruptSource = source
                activeSteps[id]?.cancel()
                didTrigger = true
            }
        }
        if didTrigger, let eventBus {
            await eventBus.publish(.interrupted(source))
        }
    }
}

/// Owns the persistent user-activity listener and double-Escape detector for an `ActionExecutor`.
private final class InterruptSession: @unchecked Sendable {
    let state: ExecutorInterruptState
    private let lock = NSLock()
    private var monitorTask: Task<Void, Never>?

    init(configuration: ActionExecutorConfiguration) {
        let detector = ExecutionInterruptDetector(
            doubleEscapeWindow: configuration.doubleEscapeWindow,
            interruptOnMouseMove: configuration.interruptOnMouseMove,
            interruptOnMouseClick: configuration.interruptOnMouseClick,
            interruptOnKeyPress: configuration.interruptOnKeyPress
        )
        self.state = ExecutorInterruptState(detector: detector)
    }

    deinit {
        stopMonitoring()
    }

    func ensureMonitoringStarted(input: any InputDriver, eventBus: EventBus?) {
        lock.lock()
        defer { lock.unlock() }
        guard monitorTask == nil else { return }

        // Subscribe synchronously before returning so early user activity is not missed.
        let activityStream = input.userActivity
        let state = self.state
        monitorTask = Task {
            for await event in activityStream {
                if Task.isCancelled { break }
                await state.handle(event, eventBus: eventBus)
            }
        }
    }

    func stopMonitoring() {
        lock.lock()
        let task = monitorTask
        monitorTask = nil
        lock.unlock()
        task?.cancel()
    }
}

/// Executes `ActionStep` values against `InputDriver`, `ApplicationController` and `AccessibilityReader`.
///
/// Safety policy checks are intentionally outside this type and composed in Phase 2 by the agent loop.
/// The caller passes the element that check approved; the executor never looks an element id up in a new
/// reading of the screen, because ids are only reading order and may name another control by then.
public struct ActionExecutor: Sendable {
    public let input: any InputDriver
    public let applications: any ApplicationController
    public let accessibility: any AccessibilityReader
    public let eventBus: EventBus?
    public let configuration: ActionExecutorConfiguration
    private let applicationResolver: (any FastPathApplicationResolving)?
    private let interruptSession: InterruptSession

    public init(
        input: any InputDriver,
        applications: any ApplicationController,
        accessibility: any AccessibilityReader,
        eventBus: EventBus? = nil,
        configuration: ActionExecutorConfiguration = ActionExecutorConfiguration(),
        applicationResolver: (any FastPathApplicationResolving)? = nil
    ) {
        self.input = input
        self.applications = applications
        self.accessibility = accessibility
        self.eventBus = eventBus
        self.configuration = configuration
        self.applicationResolver = applicationResolver
        self.interruptSession = InterruptSession(configuration: configuration)
    }

    /// Clears any remembered Escape press on this executor's interrupt detector.
    public func resetInterruptState() async {
        await interruptSession.state.resetDetector()
    }

    /// Stops the persistent `userActivity` monitor owned by this executor.
    public func stopMonitoring() {
        interruptSession.stopMonitoring()
    }

    /// Executes one step and returns only its terminal `ActionOutcome`.
    public func execute(_ step: ActionStep, approvedTarget: ScreenElement? = nil) async -> ActionOutcome {
        await executeStep(step, approvedTarget: approvedTarget).outcome
    }

    /// Executes one step, publishing lifecycle events and returning timing and undo metadata.
    ///
    /// - Parameter approvedTarget: the element the safety check evaluated for this step: the referenced
    ///   element, or the focused one for actions that go to the keyboard focus. A step that references an
    ///   element fails without it. Before acting, the live element must still match it.
    public func executeStep(
        _ step: ActionStep,
        approvedTarget: ScreenElement? = nil
    ) async -> ActionExecutionResult {
        let clock = ContinuousClock()
        let start = clock.now

        if let eventBus {
            await eventBus.publish(.stepProposed(step))
        }

        if Task.isCancelled {
            return await finish(
                step: step,
                outcome: .cancelled,
                start: start,
                clock: clock,
                interruptSource: nil,
                metadata: StepExecutionMetadata()
            )
        }

        do {
            try step.action.validate()
        } catch {
            return await finish(
                step: step,
                outcome: .failed(reason: Self.describe(error)),
                start: start,
                clock: clock,
                interruptSource: nil,
                metadata: StepExecutionMetadata()
            )
        }

        interruptSession.ensureMonitoringStarted(input: input, eventBus: eventBus)

        let stepID = UUID()
        let tracker = StepMetadataTracker()
        let executionTask = Task<Void, Error> {
            do {
                try await self.performAction(
                    step.action,
                    approvedTarget: approvedTarget,
                    tracker: tracker
                )
            } catch let error as ApprovedElementError {
                await tracker.markTargetChanged()
                throw error
            } catch VersaillesError.elementNotFound(let id) {
                // Reported by the live handle, so under its private id; name the approved one instead.
                await tracker.markTargetChanged()
                throw ApprovedElementError.vanished(approvedTarget?.id ?? id)
            } catch let error as TargetResolutionError {
                if case .focusMoved = error { await tracker.markTargetChanged() }
                throw error
            }
        }

        await interruptSession.state.beginStep(id: stepID) {
            executionTask.cancel()
        }

        var outcome: ActionOutcome
        do {
            try await withTaskCancellationHandler {
                try await executionTask.value
            } onCancel: {
                executionTask.cancel()
            }
            outcome = Task.isCancelled ? .cancelled : .success
        } catch is CancellationError {
            outcome = .cancelled
        } catch VersaillesError.cancelled {
            outcome = .cancelled
        } catch {
            outcome = Task.isCancelled ? .cancelled : .failed(reason: Self.describe(error))
        }

        let interruptSource = await interruptSession.state.endStep(id: stepID)
        if interruptSource != nil {
            outcome = .cancelled
        }

        let metadata = await tracker.snapshot()
        return await finish(
            step: step,
            outcome: outcome,
            start: start,
            clock: clock,
            interruptSource: interruptSource,
            metadata: metadata
        )
    }

    private func finish(
        step: ActionStep,
        outcome: ActionOutcome,
        start: ContinuousClock.Instant,
        clock: ContinuousClock,
        interruptSource: InterruptSource?,
        metadata: StepExecutionMetadata
    ) async -> ActionExecutionResult {
        let duration = start.duration(to: clock.now)
        if let eventBus {
            await eventBus.publish(.stepFinished(step, outcome))
        }
        return ActionExecutionResult(
            step: step,
            outcome: outcome,
            duration: duration,
            interruptSource: interruptSource,
            previousValue: metadata.previousValue,
            usedAccessibilityAction: metadata.usedAccessibilityAction,
            openedApplication: metadata.openedApplication,
            effectApplied: metadata.effectApplied,
            targetChanged: metadata.targetChanged
        )
    }

    /// What one step needs while it runs: the element the safety check approved.
    private struct StepContext: Sendable {
        let approvedTarget: ScreenElement?
        let tracker: StepMetadataTracker
    }

    private func performAction(
        _ action: Action,
        approvedTarget: ScreenElement?,
        tracker: StepMetadataTracker
    ) async throws {
        try Task.checkCancellation()
        let context = StepContext(approvedTarget: approvedTarget, tracker: tracker)

        switch action {
        case let .click(target, button, count):
            let usedAction = try await performClick(target: target, button: button, count: count, context: context)
            await tracker.setUsedAccessibilityAction(usedAction)
            await tracker.markEffectApplied()

        case let .moveMouse(to):
            try await input.execute(.moveMouse(to: to))
            await tracker.markEffectApplied()

        case let .drag(from, to):
            try await performDrag(from: from, to: to, context: context)

        case let .scroll(target, dx, dy):
            let point = try await resolvePoint(for: target, approvedTarget: approvedTarget)
            try Task.checkCancellation()
            try await input.execute(.scroll(at: point, dx: dx, dy: dy))
            await tracker.markEffectApplied()

        case let .typeText(text, target):
            try await focusTarget(target ?? .focused, context: context)
            try Task.checkCancellation()
            do {
                try await input.execute(.typeText(text))
                if !text.isEmpty {
                    await tracker.markEffectApplied()
                }
            } catch is CancellationError {
                if !text.isEmpty {
                    await tracker.markEffectApplied()
                }
                throw CancellationError()
            } catch VersaillesError.cancelled {
                if !text.isEmpty {
                    await tracker.markEffectApplied()
                }
                throw VersaillesError.cancelled
            }

        case let .press(combo):
            try await confirmFocus(approvedTarget)
            try Task.checkCancellation()
            try await input.execute(.press(combo))
            await tracker.markEffectApplied()

        case let .openApplication(name):
            let identifier: String
            if let applicationResolver {
                guard let resolved = applicationResolver.resolveExactApplication(named: name) else {
                    throw VersaillesError.invalidInput("Application identity is unresolved or ambiguous: \(name)")
                }
                identifier = resolved.bundleID
            } else {
                identifier = name
            }
            let opened = try await applications.open(application: identifier)
            await tracker.setOpenedApplication(opened)
            await tracker.markEffectApplied()

        case let .openURL(url):
            try await applications.open(url: url)
            await tracker.markEffectApplied()

        case let .activate(app):
            try await applications.activate(app)
            await tracker.markEffectApplied()

        case let .performElementAction(elementID, name):
            let element = try await pinElement(elementID, approvedTarget: approvedTarget)
            try Task.checkCancellation()
            try await accessibility.perform(name, on: element.id)
            await tracker.setUsedAccessibilityAction(name)
            await tracker.markEffectApplied()

        case let .setValue(elementID, value):
            let element = try await pinElement(elementID, approvedTarget: approvedTarget)
            await tracker.setPreviousValue(element.value)
            try Task.checkCancellation()
            try await accessibility.setValue(value, on: element.id)
            await tracker.markEffectApplied()

        case let .wait(milliseconds):
            try await cooperativeWait(milliseconds: milliseconds)
        }

        try Task.checkCancellation()
    }

    // MARK: Clicking

    private func performClick(
        target: ActionTarget,
        button: MouseButton,
        count: Int,
        context: StepContext
    ) async throws -> String? {
        switch target {
        case let .point(point):
            try await input.execute(.click(button: button, at: point, count: count))
            return nil

        case let .element(elementID):
            let element = try await pinEnabledElement(elementID, approvedTarget: context.approvedTarget)
            try Task.checkCancellation()
            return try await clickElement(element, approvedID: elementID, button: button, count: count, context: context)

        case .focused:
            let element = try await pinFocusedElement(context.approvedTarget)
            try Task.checkCancellation()
            return try await clickElement(
                element,
                approvedID: context.approvedTarget?.id ?? element.id,
                button: button,
                count: count,
                context: context
            )
        }
    }

    private func clickElement(
        _ element: ScreenElement,
        approvedID: ElementID,
        button: MouseButton,
        count: Int,
        context: StepContext
    ) async throws -> String? {
        let preferred = configuration.preferredClickAction
        // AXPress represents a single primary click only.
        if button == .left && count == 1 && element.actions.contains(preferred) {
            do {
                try await accessibility.perform(preferred, on: element.id)
                return preferred
            } catch is CancellationError {
                throw CancellationError()
            } catch VersaillesError.cancelled {
                throw VersaillesError.cancelled
            } catch VersaillesError.elementNotFound {
                throw VersaillesError.elementNotFound(element.id)
            } catch {
                // Fall back to coordinate click when the element rejects the AX action.
            }
        }

        guard let frame = element.frame else {
            throw TargetResolutionError.missingFrame(approvedID)
        }
        try Task.checkCancellation()
        try await input.execute(.click(button: button, at: frame.center, count: count))
        return nil
    }

    private func performDrag(from: Point, to: Point, context: StepContext) async throws {
        let tracker = context.tracker
        try await input.execute(.moveMouse(to: from))
        try Task.checkCancellation()
        try await input.execute(.mouseDown(button: .left, at: from))
        await tracker.markEffectApplied()
        do {
            try Task.checkCancellation()
            try await input.execute(.moveMouse(to: to))
            try Task.checkCancellation()
            try await input.execute(.mouseUp(button: .left, at: to))
        } catch {
            // Run mouseUp outside cooperative cancellation so the button is never left held down.
            let inputDriver = input
            await Task.detached(priority: .userInitiated) {
                try? await inputDriver.execute(.mouseUp(button: .left, at: to))
            }.value
            throw error
        }
    }

    // MARK: Focus

    private func focusTarget(_ target: ActionTarget, context: StepContext) async throws {
        switch target {
        case let .point(point):
            try await input.execute(.click(button: .left, at: point, count: 1))

        case let .element(elementID):
            let element = try await pinEnabledElement(elementID, approvedTarget: context.approvedTarget)
            try Task.checkCancellation()
            do {
                try await accessibility.focus(element.id)
            } catch is CancellationError {
                throw CancellationError()
            } catch VersaillesError.cancelled {
                throw VersaillesError.cancelled
            } catch VersaillesError.elementNotFound {
                // The control is gone; whatever is at its old position was never approved.
                throw VersaillesError.elementNotFound(element.id)
            } catch {
                guard let frame = element.frame else {
                    throw error
                }
                try await input.execute(.click(button: .left, at: frame.center, count: 1))
            }

        case .focused:
            try await confirmFocus(context.approvedTarget)
        }
    }

    // MARK: Resolving approved elements

    private func resolvePoint(for target: ActionTarget, approvedTarget: ScreenElement?) async throws -> Point {
        switch target {
        case let .point(point):
            return point
        case let .element(elementID):
            let element = try await pinEnabledElement(elementID, approvedTarget: approvedTarget)
            guard let frame = element.frame else {
                throw TargetResolutionError.missingFrame(elementID)
            }
            return frame.center
        case .focused:
            let element = try await pinFocusedElement(approvedTarget)
            guard let frame = element.frame else {
                throw TargetResolutionError.missingFrame(approvedTarget?.id ?? element.id)
            }
            return frame.center
        }
    }

    /// Returns the live handle of the element the safety check approved, without a new tree reading.
    private func pinElement(_ id: ElementID, approvedTarget: ScreenElement?) async throws -> ScreenElement {
        guard let approvedTarget, approvedTarget.id == id else {
            throw TargetResolutionError.targetNotApproved(id)
        }
        return try await accessibility.pin(approvedTarget)
    }

    private func pinEnabledElement(_ id: ElementID, approvedTarget: ScreenElement?) async throws -> ScreenElement {
        let element = try await pinElement(id, approvedTarget: approvedTarget)
        guard element.isEnabled else {
            throw TargetResolutionError.elementDisabled(id)
        }
        return element
    }

    private func pinFocusedElement(_ approvedTarget: ScreenElement?) async throws -> ScreenElement {
        guard let approvedTarget else {
            throw TargetResolutionError.noFocusedElement
        }
        let element = try await pinEnabledElement(approvedTarget.id, approvedTarget: approvedTarget)
        guard element.isFocused else {
            throw TargetResolutionError.focusMoved(approvedTarget.id)
        }
        return element
    }

    /// Checks that keyboard input still goes to the focused element the safety check saw. When it saw none,
    /// there is nothing to compare with and the input follows the focus, as the check assumed.
    private func confirmFocus(_ approvedTarget: ScreenElement?) async throws {
        guard let approvedTarget else { return }
        guard try await accessibility.pin(approvedTarget).isFocused else {
            throw TargetResolutionError.focusMoved(approvedTarget.id)
        }
    }

    private func cooperativeWait(milliseconds: Int) async throws {
        guard milliseconds > 0 else { return }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(milliseconds))
        let slice = configuration.waitSliceDuration

        while true {
            try Task.checkCancellation()
            let now = clock.now
            guard now < deadline else { return }
            let remaining = now.duration(to: deadline)
            let sleepDuration = remaining < slice ? remaining : slice
            try await Task.sleep(for: sleepDuration)
        }
    }

    private static func describe(_ error: Error) -> String {
        if let approvalError = error as? ApprovedElementError {
            switch approvalError {
            case let .vanished(id):
                return "Approved element is no longer on screen: \(id.rawValue)"
            case let .changed(id, attribute):
                return "Approved element changed before the action: \(id.rawValue) (\(attribute))"
            }
        }
        if let resolutionError = error as? TargetResolutionError {
            switch resolutionError {
            case let .targetNotApproved(id):
                return "Element was not approved for this action: \(id.rawValue)"
            case let .focusMoved(id):
                return "Keyboard focus left the approved element: \(id.rawValue)"
            case let .elementDisabled(id):
                return "Element is disabled: \(id.rawValue)"
            case .noFocusedElement:
                return "No focused element available"
            case let .missingFrame(id):
                return "Element has no screen frame: \(id.rawValue)"
            }
        }
        if let versaillesError = error as? VersaillesError {
            switch versaillesError {
            case let .permissionDenied(permission):
                return "Permission denied: \(permission.rawValue)"
            case let .elementNotFound(id):
                return "Element not found: \(id.rawValue)"
            case let .invalidInput(message):
                return message
            case let .unsupported(message):
                return message
            case let .providerUnavailable(message):
                return message
            case let .missingCapability(message):
                return message
            case let .network(message):
                return message
            case let .http(status, preview):
                return "HTTP \(status): \(preview)"
            case let .decoding(message):
                return message
            case let .system(operation, code):
                return "\(operation) failed with OSStatus \(code)"
            case .timeout:
                return "Timed out"
            case .cancelled:
                return "Cancelled"
            }
        }
        return String(describing: error)
    }
}
