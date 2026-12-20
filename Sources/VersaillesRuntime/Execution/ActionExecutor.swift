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
    /// How the step reached the screen: the most intrusive of accessibility, keystrokes and the real mouse.
    /// Nil when it touched none of them (waiting, opening an application).
    public var inputLevel: InputLevel?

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
        targetChanged: Bool = false,
        inputLevel: InputLevel? = nil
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
        self.inputLevel = inputLevel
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
            effectApplied: result.effectApplied,
            inputLevel: result.inputLevel
        )
    }
}

private enum TargetResolutionError: Error {
    case targetNotApproved(ElementID)
    case focusMoved(ElementID)
    case elementDisabled(ElementID)
    case noFocusedElement
    case missingFrame(ElementID)
    case appNotInFront(String)
}

private struct StepExecutionMetadata: Sendable {
    var previousValue: String?
    var usedAccessibilityAction: String?
    var openedApplication: AppRef?
    var effectApplied = false
    var targetChanged = false
    var inputLevel: InputLevel?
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

    /// Keeps the most intrusive level the step has used so far.
    func use(_ level: InputLevel) {
        if let current = metadata.inputLevel, current >= level { return }
        metadata.inputLevel = level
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
    private var pendingActivityStream: AsyncStream<UserInputEvent>?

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

    func prepareMonitoring(input: any InputDriver) {
        lock.lock()
        defer { lock.unlock() }
        guard monitorTask == nil, pendingActivityStream == nil else { return }

        // Subscribe synchronously before returning so early user activity is not missed.
        pendingActivityStream = input.userActivity
    }

    func startMonitoring(eventBus: EventBus?) {
        lock.lock()
        guard monitorTask == nil, let activityStream = pendingActivityStream else {
            lock.unlock()
            return
        }
        pendingActivityStream = nil
        let state = self.state
        monitorTask = Task {
            for await event in activityStream {
                if Task.isCancelled { break }
                await state.handle(event, eventBus: eventBus)
            }
        }
        lock.unlock()
    }

    func stopMonitoring() {
        lock.lock()
        let task = monitorTask
        monitorTask = nil
        pendingActivityStream = nil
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
    private let textInserter: (any TextInserter)?
    private let pointerGuide: (any PointerGuide)?
    private let clock: any Clock<Duration>
    private let typingPacing: TypingPacing
    private let style: @Sendable () -> ActionStyle
    private let interruptSession: InterruptSession

    /// - Parameters:
    ///   - textInserter: writes a whole text at the keyboard focus without keystrokes ("só colar o texto").
    ///     Without one, that mode types the text in a single burst instead.
    ///   - pointerGuide: the visible cursor shown going to a point before the real mouse clicks there, in
    ///     foreground mode. Without one nothing is drawn.
    ///   - clock: paces the typing and the waits for the target app to come to the front.
    ///   - typingPacing: the limits that keep typing fast and visible.
    ///   - style: the person's "Como escrever" and "Onde agir" choices; read once at the start of every step.
    public init(
        input: any InputDriver,
        applications: any ApplicationController,
        accessibility: any AccessibilityReader,
        eventBus: EventBus? = nil,
        configuration: ActionExecutorConfiguration = ActionExecutorConfiguration(),
        applicationResolver: (any FastPathApplicationResolving)? = nil,
        textInserter: (any TextInserter)? = nil,
        pointerGuide: (any PointerGuide)? = nil,
        clock: any Clock<Duration> = ContinuousClock(),
        typingPacing: TypingPacing = TypingPacing(),
        style: @escaping @Sendable () -> ActionStyle = { ActionStyle.load() }
    ) {
        self.input = input
        self.applications = applications
        self.accessibility = accessibility
        self.eventBus = eventBus
        self.configuration = configuration
        self.applicationResolver = applicationResolver
        self.textInserter = textInserter
        self.pointerGuide = pointerGuide
        self.clock = clock
        self.typingPacing = typingPacing
        self.style = style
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

        interruptSession.prepareMonitoring(input: input)

        let style = self.style()
        let stepID = UUID()
        let tracker = StepMetadataTracker()
        let executionTask = Task<Void, Error> {
            do {
                try await self.performAction(
                    step.action,
                    approvedTarget: approvedTarget,
                    style: style,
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
        interruptSession.startMonitoring(eventBus: eventBus)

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

        // Whatever happened, the cursor drawing goes away before the next safety check looks at the screen.
        await pointerGuide?.finish()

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
            targetChanged: metadata.targetChanged,
            inputLevel: metadata.inputLevel
        )
    }

    /// What one step needs while it runs: the person's choices and the element the safety check approved.
    private struct StepContext: Sendable {
        let style: ActionStyle
        let approvedTarget: ScreenElement?
        let tracker: StepMetadataTracker
    }

    /// How long the target application gets to come to the front, and how often that is checked.
    private static let frontTimeout = Duration.milliseconds(750)
    private static let frontPoll = Duration.milliseconds(25)

    private func performAction(
        _ action: Action,
        approvedTarget: ScreenElement?,
        style: ActionStyle,
        tracker: StepMetadataTracker
    ) async throws {
        try Task.checkCancellation()
        let context = StepContext(style: style, approvedTarget: approvedTarget, tracker: tracker)

        // Foreground mode acts in front of the screen so the person can see it. Background mode brings the
        // window forward only when keystrokes or the mouse leave no other way (see `bringTargetToFront`).
        if style.visibility == .foreground, Self.actsOnTargetApplication(action) {
            try await bringTargetToFront(approvedTarget)
        }

        switch action {
        case let .click(target, button, count):
            let usedAction = try await performClick(target: target, button: button, count: count, context: context)
            await tracker.setUsedAccessibilityAction(usedAction)
            await tracker.markEffectApplied()

        case let .moveMouse(to):
            try await mouse(.moveMouse(to: to), at: to, pulse: false, context: context)
            await tracker.markEffectApplied()

        case let .drag(from, to):
            try await performDrag(from: from, to: to, context: context)

        case let .scroll(target, dx, dy):
            let point = try await resolvePoint(for: target, approvedTarget: approvedTarget)
            try Task.checkCancellation()
            try await mouse(.scroll(at: point, dx: dx, dy: dy), at: point, pulse: false, context: context)
            await tracker.markEffectApplied()

        case let .typeText(text, target):
            try await focusTarget(target ?? .focused, context: context)
            try Task.checkCancellation()
            try await write(text, context: context)

        case let .press(combo):
            try await confirmFocus(approvedTarget)
            try Task.checkCancellation()
            // Keystrokes go to whichever application is in front, not to the one that owns the element.
            try await bringTargetToFront(approvedTarget)
            await tracker.use(.keys)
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
            await tracker.use(.accessibility)
            try await accessibility.perform(name, on: element.id)
            await tracker.setUsedAccessibilityAction(name)
            await tracker.markEffectApplied()

        case let .setValue(elementID, value):
            let element = try await pinElement(elementID, approvedTarget: approvedTarget)
            await tracker.setPreviousValue(element.value)
            try Task.checkCancellation()
            await tracker.use(.accessibility)
            try await accessibility.setValue(value, on: element.id)
            await tracker.markEffectApplied()

        case let .wait(milliseconds):
            try await cooperativeWait(milliseconds: milliseconds)
        }

        try Task.checkCancellation()
    }

    /// Whether the action is carried out on the application the approved element belongs to.
    private static func actsOnTargetApplication(_ action: Action) -> Bool {
        switch action {
        case .openApplication, .openURL, .activate, .wait: false
        default: true
        }
    }

    // MARK: Front application and visible pointer

    private func isFrontmost(_ app: AppRef) async -> Bool {
        guard case let .external(front)? = try? await accessibility.frontmostResolution() else { return false }
        return front.pid == app.pid
    }

    /// Brings the application of the approved element to the front and waits until it is there.
    ///
    /// Keystrokes and mouse events always go to the application in front, whichever window the approved
    /// element sits in, so every path that uses them calls this first, in either mode. Foreground mode also
    /// calls it before accessibility actions, so the person sees the app being worked on.
    /// Does nothing when the element names no application or the application is already in front.
    /// If the application does not come forward in time, nothing is sent to the screen.
    private func bringTargetToFront(_ target: ScreenElement?) async throws {
        guard let app = target?.app else { return }
        if await isFrontmost(app) { return }
        try await applications.activate(app)
        let polls = max(1, Int(Self.frontTimeout / Self.frontPoll))
        for _ in 0..<polls {
            try Task.checkCancellation()
            try await clock.sleep(for: Self.frontPoll)
            if await isFrontmost(app) { return }
        }
        throw TargetResolutionError.appNotInFront(app.name)
    }

    /// Sends one mouse primitive after the front application is right and, in foreground mode, after the
    /// visible cursor has finished travelling to `point`: the cursor arrives, then the mouse acts.
    private func mouse(
        _ primitive: InputPrimitive,
        at point: Point,
        pulse: Bool,
        context: StepContext
    ) async throws {
        try await bringTargetToFront(context.approvedTarget)
        try await showPointer(at: point, pulse: pulse, context: context)
        try Task.checkCancellation()
        await context.tracker.use(.mouse)
        try await input.execute(primitive)
    }

    private func showPointer(at point: Point, pulse: Bool, context: StepContext) async throws {
        guard context.style.visibility == .foreground, let pointerGuide else { return }
        await pointerGuide.travel(to: point)
        try Task.checkCancellation()
        if pulse { await pointerGuide.click() }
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
            try await mouse(.click(button: button, at: point, count: count), at: point, pulse: true, context: context)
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
                await context.tracker.use(.accessibility)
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
        try await mouse(
            .click(button: button, at: frame.center, count: count),
            at: frame.center,
            pulse: true,
            context: context
        )
        return nil
    }

    private func performDrag(from: Point, to: Point, context: StepContext) async throws {
        let tracker = context.tracker
        try await bringTargetToFront(context.approvedTarget)
        try await showPointer(at: from, pulse: false, context: context)
        try Task.checkCancellation()
        await tracker.use(.mouse)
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
            try await mouse(.click(button: .left, at: point, count: 1), at: point, pulse: true, context: context)

        case let .element(elementID):
            let element = try await pinEnabledElement(elementID, approvedTarget: context.approvedTarget)
            try Task.checkCancellation()
            do {
                await context.tracker.use(.accessibility)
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
                try await mouse(
                    .click(button: .left, at: frame.center, count: 1),
                    at: frame.center,
                    pulse: true,
                    context: context
                )
            }

        case .focused:
            try await confirmFocus(context.approvedTarget)
        }
    }

    // MARK: Writing text

    /// Writes `text` at the focus the way the person chose: real fast typing, or the whole text at once.
    ///
    /// Text from the model reaches this point only after the safety check approved the step, and a secure
    /// field is refused there; the inserter refuses one again on its own.
    private func write(_ text: String, context: StepContext) async throws {
        guard !text.isEmpty else { return }

        let plan: TypingPlan = context.style.typingMode == .paste
            ? .insertAtOnce
            : TypingPlan.make(text, pacing: typingPacing)

        if context.style.visibility == .foreground, let pointerGuide {
            await pointerGuide.beginTyping(near: context.approvedTarget?.frame?.center)
        }

        switch plan {
        case let .groups(groups, interval):
            try await bringTargetToFront(context.approvedTarget)
            await context.tracker.use(.keys)
            for (index, group) in groups.enumerated() {
                try Task.checkCancellation()
                try await sendKeys(group, tracker: context.tracker)
                if index < groups.count - 1 {
                    try await clock.sleep(for: interval)
                }
            }

        case .insertAtOnce:
            if let textInserter {
                do {
                    await context.tracker.use(.accessibility)
                    try await textInserter.insert(text, in: context.approvedTarget?.app)
                    await context.tracker.markEffectApplied()
                    return
                } catch TextInsertionError.notApplied {
                    // Nothing changed on screen, so writing it another way cannot duplicate it.
                } catch is CancellationError {
                    await context.tracker.markEffectApplied()
                    throw CancellationError()
                } catch VersaillesError.cancelled {
                    await context.tracker.markEffectApplied()
                    throw VersaillesError.cancelled
                }
            }
            try await bringTargetToFront(context.approvedTarget)
            await context.tracker.use(.keys)
            try await sendKeys(text, tracker: context.tracker)
        }
    }

    /// One keyboard burst. Cancellation during it counts as applied: the driver may have posted some of it.
    private func sendKeys(_ text: String, tracker: StepMetadataTracker) async throws {
        do {
            try await input.execute(.typeText(text))
            await tracker.markEffectApplied()
        } catch is CancellationError {
            await tracker.markEffectApplied()
            throw CancellationError()
        } catch VersaillesError.cancelled {
            await tracker.markEffectApplied()
            throw VersaillesError.cancelled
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
            case let .appNotInFront(name):
                return "Could not bring \(name) to the front"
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
