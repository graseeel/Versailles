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
    /// The field the text was read back in, as it is now: the proof that the step did what was asked. Nil when the text
    /// was not seen there, or was not looked for.
    public var writtenField: ScreenElement?
    public var openedApplication: AppRef?
    /// Whether that application was already running; nil when unknown.
    public var openedApplicationWasRunning: Bool? = nil
    /// Whether the action's side effect had already been applied (including partial `typeText`).
    public var effectApplied: Bool
    /// Whether the step was refused because its target is no longer the element the safety check approved.
    /// Nothing was sent to the screen; the caller should observe again and decide again.
    public var targetChanged: Bool
    /// How the step reached the screen: the most intrusive of accessibility, keystrokes and the real mouse.
    /// Nil when it touched none of them (waiting, opening an application).
    public var inputLevel: InputLevel?
    /// The windows over a target that they hide whole, which had no other way to be pressed: empty otherwise.
    public var hiddenBehind: [Rect] = []
    /// Where the wheel turned, over an area checked to be there; nil for anything else.
    public var wheelPoint: Point?
    /// Whether the text the new one was to go by (`TextPlacement`) was there as it was typed; nil when it went by none.
    public var foundItsText: Bool?
    /// Where the cursor was put for the text, in UTF-16 units of what the field held; nil when nobody can say.
    public var typedFrom: Int?
    /// A text was typed over, and the new one could not go on to its end: neither of them is whole.
    public var stoppedHalfway = false

    /// Refused before anything reached the screen: it is as it was, and nothing on it is waited for.
    public var wasRefusedUntouched: Bool {
        if case .failed = outcome { return targetChanged && !effectApplied }
        return false
    }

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
        inputLevel: InputLevel? = nil,
        writtenField: ScreenElement? = nil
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
        self.writtenField = writtenField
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
            inputLevel: result.inputLevel,
            openedApplication: result.openedApplication
        )
    }
}

private enum TargetResolutionError: Error {
    /// Another window is over the place, and there is no free one to use instead. `hidden`: the windows, when they hide
    /// all of the target, or leave only other controls of it in sight.
    case underWindow(ElementID, hidden: [Rect])
    /// Something is over the place asked for on a progress bar, and no other way took the media there.
    case barOutOfReach(ElementID)
    case targetNotApproved(ElementID)
    /// The accessibility action failed in a way that is not a refusal, and a real click was not allowed in its
    /// place (see `ClickRoute`): nothing more was sent.
    case clickNotSent(ElementID, action: String, reason: String)
    case focusMoved(ElementID)
    /// The progress bar was clicked twice and does not show the asked time.
    case seekUnconfirmed
    case elementDisabled(ElementID)
    case noFocusedElement
    case noApprovedApplication
    /// Text or a paste was asked for, but the approved field names no application.
    case noApplicationForField
    case secureFieldAtPoint
    case missingFrame(ElementID)
    case appNotInFront(String)
    case appLeftFront(String)
    case pressUnconfirmed(ElementID)
    /// An action other than a press, sent, without an answer that says whether it happened.
    case actionUnconfirmed(ElementID, action: String)
    /// An action that was never sent, because the check before it failed: a plain failure (C).
    case actionNotSent(ElementID, action: String)
    case controlCharacter
    /// The application never answered whether the field still has the focus (busy with earlier keys, or
    /// hung), so no key was sent after that check.
    case focusUnanswered(ElementID)
    /// The text was written, and right after it the field did not hold it (N3).
    case textNotKept(ElementID)
    /// The application, or this macOS, has no such item in the Window menu.
    case noWindowCommand(WindowHalf)
    /// The old text was typed over, and the rest of the new one could not follow, for this reason.
    case stoppedHalfway(String)
    /// The person's own text would get a line break where nothing tells that a key only breaks the line. No key was sent.
    case lineBreakMaySend
}

private extension ApprovedElementError {
    var elementID: ElementID {
        switch self {
        case let .vanished(id), let .changed(id, _), let .covered(id): id
        }
    }

    func naming(_ id: ElementID?) -> ApprovedElementError {
        guard let id else { return self }
        return switch self {
        case .vanished: .vanished(id)
        case let .changed(_, attribute): .changed(id, attribute: attribute)
        case .covered: .covered(id)
        }
    }
}

private struct StepExecutionMetadata: Sendable {
    var previousValue: String?
    var usedAccessibilityAction: String?
    var writtenField: ScreenElement?
    var openedApplication: AppRef?
    var openedApplicationWasRunning: Bool?
    var effectApplied = false
    var targetChanged = false
    var inputLevel: InputLevel?
    var hiddenBehind: [Rect] = []
    var wheelPoint: Point?
    var foundItsText: Bool?
    var typedFrom: Int?
    var stoppedHalfway = false
}

private actor StepMetadataTracker {
    private var metadata = StepExecutionMetadata()

    func setPreviousValue(_ value: String?) {
        metadata.previousValue = value
    }

    func setWrittenField(_ field: ScreenElement?) {
        metadata.writtenField = field
    }

    func setUsedAccessibilityAction(_ name: String?) {
        metadata.usedAccessibilityAction = name
    }

    func setOpenedApplication(_ app: AppRef?, wasRunning: Bool?) {
        metadata.openedApplication = app
        metadata.openedApplicationWasRunning = wasRunning
    }

    func markEffectApplied() {
        metadata.effectApplied = true
    }

    /// Only while nothing has been applied: after that, deciding the request again would repeat it.
    func markTargetChanged() {
        if !metadata.effectApplied { metadata.targetChanged = true }
    }

    func turnedWheel(at point: Point) {
        metadata.wheelPoint = point
    }

    func foundItsText(_ found: Bool) {
        metadata.foundItsText = found
    }

    func typesFrom(_ place: Int) {
        metadata.typedFrom = place
    }

    func stopHalfway() {
        metadata.stoppedHalfway = true
    }

    func hidden(behind windows: [Rect]) {
        metadata.hiddenBehind = windows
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
    private var handledInputEventCount = 0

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

    func snapshot() -> ActionExecutorInterruptionSnapshot {
        ActionExecutorInterruptionSnapshot(
            activeStepCount: activeSteps.count,
            handledInputEventCount: handledInputEventCount
        )
    }

    func handle(_ event: UserInputEvent, eventBus: EventBus?) async {
        handledInputEventCount += 1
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

struct ActionExecutorInterruptionSnapshot: Sendable {
    let activeStepCount: Int
    let handledInputEventCount: Int
}

/// An executor that ends a change of text whole, whoever stops it (`ActionExecutor.typeGroups`).
protocol ChangingText: Sendable {
    /// Whether a text is being typed over another now, or was and the session has yet to read how it ended. Nothing else of the session goes
    /// on before that.
    var isChangingText: Bool { get }
    /// The session has read the result of the step.
    func resultWasRead()
}

extension ActionExecutor: ChangingText {
    var isChangingText: Bool { interruptSession.isChangingText }
    func resultWasRead() { interruptSession.resultWasRead() }
}

/// Owns the persistent user-activity listener and double-Escape detector for an `ActionExecutor`.
private final class InterruptSession: @unchecked Sendable {
    let state: ExecutorInterruptState
    private let lock = NSLock()
    private var monitorTask: Task<Void, Never>?
    private var pendingActivityStream: AsyncStream<UserInputEvent>?
    private var changes = 0
    /// The session does not know yet how the last change ended: a stop that comes between its last key and that moment has it to tell too.
    private var isUnread = false

    var isChangingText: Bool { lock.withLock { changes > 0 || isUnread } }
    func beginChange() { lock.withLock { (changes, isUnread) = (changes + 1, true) } }
    func endChange() { lock.withLock { changes -= 1 } }
    func resultWasRead() { lock.withLock { isUnread = false } }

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

    func snapshot() async -> ActionExecutorInterruptionSnapshot {
        await state.snapshot()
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
    private let system: HostSystem
    private let textInserter: (any TextInserter)?
    private let pointerGuide: (any PointerGuide)?
    private let clock: any Clock<Duration>
    private let pointerClock: any Clock<Duration>
    private let typingPacing: TypingPacing
    private let menuCommand: (any MenuCommandPressing)?
    private let style: @Sendable () -> ActionStyle
    private let interruptSession: InterruptSession
    private let trail: PointerTrail
    private let logSink: (any LogSink)?

    /// - Parameters:
    ///   - textInserter: writes a whole text at the keyboard focus without keystrokes ("só colar o texto").
    ///     Without one, that mode types the text in a single burst instead.
    ///   - pointerGuide: the visible cursor shown going to a point before the real mouse clicks there, in
    ///     foreground mode. Without one nothing is drawn.
    ///   - pointerTrail: shared by sessions that draw over the same desktop.
    ///   - clock: paces the typing, the drag and the waits for the target app to come to the front.
    ///   - pointerClock: times the short wait a real click gives the visible cursor (`pointerArrivalCap`).
    ///   - typingPacing: how text is typed: blocks with no wait by default, see `TypingPacing`.
    ///   - menuCommand: presses the menu item that stands for the keys of a window's place (`WindowHalf`). Without one the
    ///     keys are sent.
    ///   - style: the person's "Como escrever" and "Onde agir" choices; read once at the start of every step.
    ///   - logSink: where a drag given up halfway is noted ("drag cancelled"). Without one nothing is logged.
    ///   - system: the one whose names `open` understands.
    public init(
        input: any InputDriver,
        applications: any ApplicationController,
        accessibility: any AccessibilityReader,
        eventBus: EventBus? = nil,
        configuration: ActionExecutorConfiguration = ActionExecutorConfiguration(),
        applicationResolver: (any FastPathApplicationResolving)? = nil,
        textInserter: (any TextInserter)? = nil,
        pointerGuide: (any PointerGuide)? = nil,
        pointerTrail: PointerTrail = PointerTrail(),
        clock: any Clock<Duration> = ContinuousClock(),
        pointerClock: any Clock<Duration> = ContinuousClock(),
        typingPacing: TypingPacing = TypingPacing(),
        menuCommand: (any MenuCommandPressing)? = nil,
        style: @escaping @Sendable () -> ActionStyle = { ActionStyle.load() },
        logSink: (any LogSink)? = nil,
        system: HostSystem = .current
    ) {
        self.system = system
        self.input = input
        self.applications = applications
        self.accessibility = accessibility
        self.eventBus = eventBus
        self.configuration = configuration
        self.applicationResolver = applicationResolver
        self.textInserter = textInserter
        self.pointerGuide = pointerGuide
        self.trail = pointerTrail
        self.clock = clock
        self.pointerClock = pointerClock
        self.typingPacing = typingPacing
        self.menuCommand = menuCommand
        self.style = style
        self.logSink = logSink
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

    func interruptionSnapshot() async -> ActionExecutorInterruptionSnapshot {
        await interruptSession.snapshot()
    }

    /// Executes one step and returns only its terminal `ActionOutcome`.
    public func execute(_ step: ActionStep, approvedTarget: ScreenElement? = nil) async -> ActionOutcome {
        await executeStep(step, approvedTarget: approvedTarget).outcome
    }

    /// Executes one step, publishing lifecycle events and returning timing and undo metadata.
    ///
    /// - Parameter approvedTarget: the element the safety check evaluated for this step: the referenced
    ///   element, or the focused one for actions that go to the keyboard focus. A step that references an
    ///   element, or sends keystrokes, fails without it. Before acting, the live element must still match it.
    ///   For an action at a point it is the element the safety check found there, which must still be what a
    ///   click at that point reaches.
    public func executeStep(
        _ step: ActionStep,
        approvedTarget: ScreenElement? = nil
    ) async -> ActionExecutionResult {
        await executeStep(step, approvedTarget: approvedTarget, approvedDropTarget: nil, approvedApplication: nil)
    }

    /// - Parameters:
    ///   - approvedDropTarget: for a drag, the element the safety check found at the destination.
    ///   - approvedApplication: the application in front when the step was checked, the only one a shortcut
    ///     may go to. Without it, the application of `approvedTarget` is used.
    public func executeStep(
        _ step: ActionStep,
        approvedTarget: ScreenElement?,
        approvedDropTarget: ScreenElement?,
        approvedApplication: AppRef?
    ) async -> ActionExecutionResult {
        await executeStep(
            step, approvedTarget: approvedTarget, approvedDropTarget: approvedDropTarget,
            approvedApplication: approvedApplication, openURLWith: nil
        )
    }

    /// The same, and for `open-url` the application to open the URL with (the browser the request itself
    /// just opened, direct writing). Nil opens the URL in its default handler, as before.
    public func executeStep(
        _ step: ActionStep,
        approvedTarget: ScreenElement?,
        approvedDropTarget: ScreenElement?,
        approvedApplication: AppRef?,
        openURLWith: AppRef?
    ) async -> ActionExecutionResult {
        await executeStep(
            step, approvedTarget: approvedTarget, approvedDropTarget: approvedDropTarget,
            approvedApplication: approvedApplication, openURLWith: openURLWith, scrollPoint: nil
        )
    }

    public func pointerSurroundings() async -> PointerSurroundings {
        await input.pointerSurroundings()
    }

    public func isSelected(_ element: ScreenElement) async -> Bool? {
        let live = try? await accessibility.pin(element)
        // An item that is gone or changed is not the one that was selected.
        guard Self.takesTextInBlocks(element) else { return live?.isSelected ?? false }
        guard let live, let selection = try? await accessibility.place(.beside(""), in: live) else { return nil }
        return !selection.range.isEmpty
    }

    public func selection(in list: ScreenElement) async -> ElementSelection? { await accessibility.selection(in: list) }

    public func offersToUndoADeletion(in app: AppRef) async -> Bool {
        await menuCommand?.offersMenuItem(beginningWithAnyOf: ItemDeletion.undoTitles, in: app, timeout: ItemDeletion.menuTimeout) ?? false
    }

    /// The same, and for a scroll without a target the point the wheel goes to (`ScrollAreaChooser`):
    /// `approvedTarget` is then the area to scroll, which needs no keyboard focus.
    public func executeStep(
        _ step: ActionStep,
        approvedTarget: ScreenElement?,
        approvedDropTarget: ScreenElement?,
        approvedApplication: AppRef?,
        openURLWith: AppRef?,
        scrollPoint: Point?
    ) async -> ActionExecutionResult {
        await run(
            step, approvedTarget: approvedTarget, approvedDropTarget: approvedDropTarget,
            approvedApplication: approvedApplication, openURLWith: openURLWith, scrollPoint: scrollPoint, isLast: false
        )
    }

    public func executeLastStep(
        _ step: ActionStep,
        approvedTarget: ScreenElement?,
        approvedDropTarget: ScreenElement?,
        approvedApplication: AppRef?,
        openURLWith: AppRef?,
        scrollPoint: Point?
    ) async -> ActionExecutionResult {
        await run(
            step, approvedTarget: approvedTarget, approvedDropTarget: approvedDropTarget,
            approvedApplication: approvedApplication, openURLWith: openURLWith, scrollPoint: scrollPoint, isLast: true
        )
    }

    public func pointerGone() async { await trail.end() }

    public var drawsPointer: Bool { pointerGuide != nil && style().visibility == .foreground }

    public var glidesScrolls: Bool { true }

    public func glide(dx: Double, dy: Double, at point: Point, in app: AppRef, checksWindow: Bool) async -> Bool {
        if checksWindow, await accessibility.windowInFront(of: app, at: point) == nil { return false }
        guard !Task.isCancelled else { return false }
        return (try? await input.execute(.scroll(at: point, dx: dx, dy: dy))) != nil
    }

    public func wheelReaches(_ area: ScreenElement, at point: Point) async -> Bool {
        (try? await accessibility.pin(area, at: point)) != nil
    }

    private func run(
        _ step: ActionStep,
        approvedTarget: ScreenElement?,
        approvedDropTarget: ScreenElement?,
        approvedApplication: AppRef?,
        openURLWith: AppRef?,
        scrollPoint: Point?,
        isLast: Bool
    ) async -> ActionExecutionResult {
        await trail.end()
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
            try step.action.validate(on: system)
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
        // Whatever became of the step before, nobody waits for its result any more.
        interruptSession.resultWasRead()

        let style = self.style()
        let stepID = UUID()
        let tracker = StepMetadataTracker()
        let pointer = StepPointer()
        let executionTask = Task<Void, Error> {
            do {
                let step = try await self.fromWhereItIs(step, on: approvedTarget, tracker: tracker)
                do {
                    try await self.performAction(
                        step.action,
                        scrollPoint: scrollPoint,
                        approvedTarget: approvedTarget,
                        approvedDropTarget: approvedDropTarget,
                        approvedApplication: approvedApplication,
                        openURLWith: openURLWith,
                        replacingAllowed: step.userAskedToReplaceText,
                        replacesFieldText: step.replacesFieldText,
                        textPlacement: step.textPlacement,
                        mayBreakTheLine: step.mayBreakTheLine,
                        readsBackText: step.rationale != ActionStep.directWriteRationale,
                        mayHover: BarGoal(of: step, on: approvedTarget) == nil,
                        deleting: step.deletedItem,
                        style: style,
                        tracker: tracker,
                        pointer: pointer
                    )
                    try await self.confirmSeek(step, on: approvedTarget) {
                        try await self.performAction(
                            step.action, scrollPoint: scrollPoint, approvedTarget: approvedTarget,
                            approvedDropTarget: approvedDropTarget, approvedApplication: approvedApplication,
                            openURLWith: openURLWith, replacingAllowed: false, style: style, tracker: tracker,
                            pointer: pointer
                        )
                    }
                } catch where Self.isCover(error) || Self.isUnconfirmedSeek(error) {
                    // The place on the progress bar cannot be clicked, or the click did not take the media there.
                    guard let goal = BarGoal(of: step, on: approvedTarget), let bar = approvedTarget else { throw error }
                    try await self.reach(goal, on: bar, after: error, context: StepContext(
                        style: style, approvedTarget: bar, approvedDropTarget: nil, tracker: tracker, pointer: pointer,
                        mayHover: false
                    ))
                }
            } catch let error as ApprovedElementError {
                await tracker.markTargetChanged()
                // A second check names the element by its private id; report the approved one instead.
                throw error.elementID == approvedDropTarget?.id ? error : error.naming(approvedTarget?.id)
            } catch VersaillesError.elementNotFound(let id) {
                // Reported by the live handle, so under its private id; name the approved one instead.
                await tracker.markTargetChanged()
                throw ApprovedElementError.vanished(approvedTarget?.id ?? id)
            } catch TargetResolutionError.focusMoved(let id) {
                await tracker.markTargetChanged()
                throw TargetResolutionError.focusMoved(approvedTarget?.id ?? id)
            } catch TargetResolutionError.focusUnanswered(let id) {
                // Read under the live handle's private id; name the approved field instead.
                throw TargetResolutionError.focusUnanswered(approvedTarget?.id ?? id)
            } catch TargetResolutionError.textNotKept(let id) {
                // Read under the live handle's private id; name the approved field instead.
                throw TargetResolutionError.textNotKept(approvedTarget?.id ?? id)
            } catch let error as TargetResolutionError {
                if case .appLeftFront = error { await tracker.markTargetChanged() }
                if case .barOutOfReach = error { await tracker.markTargetChanged() }
                if case let .underWindow(id, hidden) = error {
                    await tracker.markTargetChanged()
                    await tracker.hidden(behind: hidden)
                    throw TargetResolutionError.underWindow(approvedTarget?.id ?? id, hidden: hidden)
                }
                throw error
            }
        }

        var outcome: ActionOutcome
        do {
            try await withTaskCancellationHandler {
                await interruptSession.state.beginStep(id: stepID) {
                    executionTask.cancel()
                }
                interruptSession.startMonitoring(eventBus: eventBus)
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

        // The action went out without waiting for the drawn cursor; the cursor still ends its trip, so the
        // person sees it reach the target. A step that did not succeed cuts it short, and so does an interruption.
        if outcome != .success { pointer.cancel() }
        if isLast, outcome == .success {
            // A later step can dismiss the remaining drawing before its own check.
            trail.follow(pointer, guide: pointerGuide)
        } else {
            await withTaskCancellationHandler {
                await pointer.settle()
            } onCancel: {
                pointer.cancel()
            }
            // Whatever happened, the cursor drawing goes away before the next safety check looks at the screen.
            await pointerGuide?.finish()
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
        var result = ActionExecutionResult(
            step: step,
            outcome: outcome,
            duration: duration,
            interruptSource: interruptSource,
            previousValue: metadata.previousValue,
            usedAccessibilityAction: metadata.usedAccessibilityAction,
            openedApplication: metadata.openedApplication,
            effectApplied: metadata.effectApplied,
            targetChanged: metadata.targetChanged,
            inputLevel: metadata.inputLevel,
            writtenField: outcome == .success ? metadata.writtenField : nil
        )
        result.hiddenBehind = metadata.hiddenBehind
        result.wheelPoint = metadata.wheelPoint
        result.foundItsText = metadata.foundItsText
        result.typedFrom = metadata.typedFrom
        result.stoppedHalfway = metadata.stoppedHalfway
        result.openedApplicationWasRunning = metadata.openedApplicationWasRunning
        return result
    }

    /// What one step needs while it runs: the person's choices and the element the safety check approved.
    private struct StepContext: Sendable {
        let style: ActionStyle
        let approvedTarget: ScreenElement?
        let approvedDropTarget: ScreenElement?
        let tracker: StepMetadataTracker
        let pointer: StepPointer
        /// Whether a covered click waits for the pointer to bring hidden controls back. A place on a progress bar has
        /// faster ways, tried first.
        var mayHover = true
    }

    /// The longest a real click waits for the drawn cursor to reach its point (CUA idea, our design). The
    /// accessibility press does not wait at all: it needs no pointer.
    static let pointerArrivalCap = Duration.milliseconds(40)

    /// How long the target application gets to come to the front, and how often that is checked.
    private static let frontTimeout = Duration.milliseconds(750)
    private static let frontPoll = Duration.milliseconds(25)
    /// How many times, `frontPoll` apart, an application is asked whether it has moved the focus.
    private static let focusPolls = 10
    /// How many times in a row a read of the approved field may go unanswered before typing gives up, and the
    /// pause between two tries. An application still busy with the keys just sent (a long text, a fresh
    /// document) can miss the reader's short limit for a moment; about a second covers that without ever
    /// sending a key to a field whose focus was not confirmed.
    private static let unansweredFocusReads = 12
    private static let unansweredFocusPause = Duration.milliseconds(50)

    /// How often, and for how long, the window and the focus of an application just launched are looked for.
    static let windowPoll = Duration.milliseconds(50)
    static let windowChecks = 60
    private static let windowWait = Duration.seconds(3)

    /// An application just launched has no window for some hundreds of milliseconds, and typing then finds nothing
    /// with the keyboard. Waits until it is in front with a window and names a focused element, which need not be a
    /// text field (a calculator's display); never longer than `windowWait`. Both are asked of the application.
    private func awaitWindow(of app: AppRef) async throws {
        let started = ContinuousClock.now
        for _ in 0..<Self.windowChecks where ContinuousClock.now - started < Self.windowWait {
            if let front = try? await accessibility.frontmostApplication(), front.pid == app.pid,
               let tree = try? await accessibility.snapshot(AccessibilityQuery(
                   app: front, maxElements: 2, maxDepth: 0, interactiveOnly: false, includeOffscreen: false)),
               tree.elements.contains(where: { $0.rawRole == "AXWindow" }),
               (try? await accessibility.focusedElementNow(in: front)) != nil {
                return
            }
            try await clock.sleep(for: Self.windowPoll)
        }
    }

    /// The identity to open for `name`: the installed application the catalog knows by it, else the running
    /// application whose bundle identifier it is (a system app the catalog does not list is still there to be
    /// brought forward). Anything else is refused: a name is never handed to the system to guess. The folders that Windows knows by a name of
    /// its own ("shell:Downloads") are in no catalog, and only the ones of the table are opened; so are the pages of its Settings.
    private func applicationIdentifier(for name: String) async throws -> String {
        if system == .windows, FastPathConfig.windowsSystemFolders.values.contains(name) { return name }
        if system == .windows, let page = FastPathConfig.windowsSettingsPage(named: name) { return page }
        guard let applicationResolver else { return name }
        if let resolved = applicationResolver.resolveExactApplication(named: name) { return resolved.bundleID }
        let running = try await applications.runningApplications()
        guard let bundleID = running.compactMap(\.bundleID).first(where: { $0.caseInsensitiveCompare(name) == .orderedSame })
        else { throw VersaillesError.invalidInput(ApplicationOpenFailure.unresolvedReason(name)) }
        return bundleID
    }

    /// Where a step takes the media by its progress bar.
    private struct BarGoal {
        let second: Int
        /// The place of the bar the click goes to.
        let point: Point
        /// A time said as such ("2 minutos"), not a place ("metade").
        let isExact: Bool
        /// The very start or the very end.
        let isAnEnd: Bool
        /// How long the media is, only when the bar itself says so: one that counts in hundredths is no clock to go by.
        let total: Int?
        /// How far from it the bar may be, in seconds: for a place, a hundredth of the media or two points of the bar.
        let slack: Int

        init?(of step: ActionStep, on bar: ScreenElement?) {
            guard let bar, bar.role == .slider, let goal = ScreenIntentResolver.barGoal(of: step.rationale),
                  case let .click(.point(point), _, _) = step.action else { return nil }
            let total = ScreenIntentResolver.timeShown(by: bar, in: [bar])?.total
            let secondsInAPoint = Double(total ?? 0) / max(bar.frame?.size.width ?? 0, 100)
            self.point = point
            self.total = total
            second = goal
            isExact = ScreenIntentResolver.seekTarget(of: step.rationale) != nil
            isAnEnd = goal <= 1 || total.map { goal >= $0 - 1 } == true
            slack = isExact ? seekTolerance : max(seekTolerance, (total ?? 0) / 100, Int(2 * secondsInAPoint)) + 1
        }

        func isReached(at second: Int) -> Bool { abs(second - self.second) <= slack }
        /// For a click: a bar may have room at its ends, and a place then lands a little beside.
        func isClicked(at second: Int) -> Bool {
            abs(second - self.second) <= (isExact ? slack : max(slack, (total ?? 0) * 3 / 100))
        }
    }

    private enum BarAnswer { case there, elsewhere, still }

    /// A time forward or back on a bar that may hold the place of the last jump: the one of a browser's own player is not written
    /// while it plays. One step of it and the same one back bring it up to date, and the click goes as far as asked from there.
    private func fromWhereItIs(_ step: ActionStep, on bar: ScreenElement?, tracker: StepMetadataTracker) async throws -> ActionStep {
        guard let bar, let seconds = ScreenIntentResolver.secondsFromHere(step.rationale),
              case let .click(.point(point), button, count) = step.action, let frame = bar.frame,
              let (before, total) = ScreenIntentResolver.timeShown(by: bar, in: [bar]), total > 0,
              // With something over it, the other ways to the bar are tried, or none.
              let live = try? await accessibility.pin(bar, at: point), let old = ScreenIntentResolver.position(of: live),
              // At its end there is no step forward to take back: the one back would leave what is live behind.
              old < total - Self.seekTolerance,
              live.actions.contains("AXIncrement"), live.actions.contains("AXDecrement") else { return step }
        try Task.checkCancellation()
        await tracker.use(.accessibility)
        try? await accessibility.perform("AXIncrement", on: live.id)
        let there: Int?
        do {
            there = try await position(of: bar, reads: Self.valueReads) { $0 != old }
        } catch {
            await takeBack(on: live)
            throw error
        }
        await takeBack(on: live)
        guard let there, let now = try await position(of: bar, reads: Self.valueReads, when: { $0 != there }),
              abs(now - before) > Self.seekTolerance else { return step }
        let second = min(max(now + seconds, 0), total)
        var upToDate = step
        upToDate.action = .click(
            target: .point(Point(x: frame.minX + frame.size.width * Double(second) / Double(total), y: point.y)), button: button, count: count)
        upToDate.rationale = ScreenIntentResolver.seekRationale(to: second)
        logBar("was old; the time is counted from where the media is")
        return upToDate
    }

    /// The step back goes out whatever became of the request meanwhile: a "pare" leaves the media where it was.
    private func takeBack(on bar: ScreenElement) async {
        await Task { [accessibility] in try? await accessibility.perform("AXDecrement", on: bar.id) }.value
    }

    /// After a click that moves the media, the bar is read back, and for an exact time clicked once more when it did not
    /// move. A bar that cannot be read is taken at its word: there is nothing to check against. Where a player answers for its
    /// bar, what is drawn over them both is not known, and may have taken the first click: no second one goes there.
    private func confirmSeek(_ step: ActionStep, on bar: ScreenElement?, again: () async throws -> Void) async throws {
        guard let goal = BarGoal(of: step, on: bar) else { return }
        var answer = try await barAnswer(to: goal, at: goal.point, of: bar)
        if answer == .still, goal.isExact, (try? await accessibility.element(at: goal.point))?.role == .slider {
            try await again()
            answer = try await barAnswer(to: goal, at: goal.point, of: bar)
        }
        guard answer == .there else { throw TargetResolutionError.seekUnconfirmed }
    }

    private func barAnswer(to goal: BarGoal, at point: Point, of bar: ScreenElement?) async throws -> BarAnswer {
        guard goal.isExact || goal.total != nil else { return .there }
        let before = bar.flatMap(ScreenIntentResolver.position)
        var (last, readings) = (before, 0)
        for _ in 0..<Self.seekReads {
            var read = try? await accessibility.element(at: point)
            // Something else answers there (hidden controls, an old answer): the bar itself says.
            if read?.role != .slider, let bar { read = try? await accessibility.pin(bar) }
            guard let read, read.role == .slider, let now = ScreenIntentResolver.position(of: read) else { return .there }
            if goal.isClicked(at: now) { return .there }
            // It went to another place and stays there: a second click would leave it there too.
            readings = now == last && now != before ? readings + 1 : 0
            if readings >= Self.settledReads, goal.total != nil { return .elsewhere }
            last = now
            try await clock.sleep(for: Self.frontPoll)
        }
        return .still
    }

    private static let settledReads = 4
    private static let seekReads = 20
    private static let seekTolerance = 3

    private func performAction(
        _ action: Action,
        scrollPoint: Point?,
        approvedTarget: ScreenElement?,
        approvedDropTarget: ScreenElement?,
        approvedApplication: AppRef?,
        openURLWith: AppRef?,
        replacingAllowed: Bool,
        replacesFieldText: Bool = false,
        textPlacement: TextPlacement? = nil,
        mayBreakTheLine: Bool = false,
        readsBackText: Bool = true,
        mayHover: Bool = true,
        deleting deletedItem: AskedDeletion.Item? = nil,
        style: ActionStyle,
        tracker: StepMetadataTracker,
        pointer: StepPointer
    ) async throws {
        try Task.checkCancellation()
        let context = StepContext(
            style: style,
            approvedTarget: approvedTarget,
            approvedDropTarget: approvedDropTarget,
            tracker: tracker,
            pointer: pointer,
            mayHover: mayHover
        )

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
            // Moving presses nothing, so what is under the pointer does not matter.
            try await bringTargetToFront(approvedTarget)
            await awaitPointer(at: to, pulse: false, context: context)
            try Task.checkCancellation()
            await tracker.use(.mouse)
            try await input.execute(.moveMouse(to: to))
            await tracker.markEffectApplied()

        case let .drag(from, to):
            try await performDrag(from: from, to: to, context: context)

        case let .scroll(.focused, dx, dy) where scrollPoint != nil && approvedTarget == nil && approvedApplication != nil:
            // The application did not answer in time: the wheel goes to its window, in front of all others by the
            // system's own list, and nothing is asked of it here either.
            guard var point = scrollPoint, let app = approvedApplication else { return }
            guard await isFrontmost(app) else { throw TargetResolutionError.appLeftFront(app.name) }
            if let cover = await accessibility.windowCover(overFrontWindowOf: app),
               let over = cover.windows.first(where: { $0.frame.contains(point) }) {
                logCover(by: "window", role: nil, app: over.app)
                guard Self.mayGoAround(cover, on: cover.home), let free = FreePart.places(
                    in: cover.home, under: cover.windows.map(\.frame), near: point).first
                else { throw TargetResolutionError.underWindow(ElementID(rawValue: "window"), hidden: []) }
                point = free
            }
            await awaitPointer(at: point, pulse: false, context: context)
            try Task.checkCancellation()
            guard await accessibility.windowInFront(of: app, at: point) != nil else {
                throw TargetResolutionError.appLeftFront(app.name)
            }
            await tracker.use(.mouse)
            try await input.execute(.scroll(at: point, dx: dx, dy: dy))
            await tracker.markEffectApplied()

        case let .scroll(target, dx, dy):
            let (point, element): (Point, ScreenElement?) = if target == .focused, let scrollPoint,
                let approvedTarget {
                // The mouse check right before the wheel still proves the point reaches this area.
                (scrollPoint, approvedTarget)
            } else {
                try await resolvePoint(for: target, approvedTarget: approvedTarget)
            }
            try Task.checkCancellation()
            try await mouse({ .scroll(at: $0, dx: dx, dy: dy) }, at: point, orElse: .anywhere, on: element, pulse: false,
                            context: context)
            await tracker.markEffectApplied()

        case let .typeText(asked, target):
            var field = try await focusTarget(target ?? .focused, context: context)
            try Task.checkCancellation()
            var text = asked, atOnce = false, byKeys = false, takesAway = false
            var lineBreak: KeyCombo? = Self.returnKey, cursor: CursorLeft?, wasSelected: TextPlacement?
            if case .instead("", _)? = textPlacement, !text.isEmpty {
                guard !ControlCharacterPolicy.containsForbidden(text) else { throw TargetResolutionError.controlCharacter }
                // A text that was all taken away goes back there, and only while nothing else is. Its lines were in this box.
                guard try await fieldInFront(field, context: context).value?.allSatisfy(\.isWhitespace) == true else {
                    throw VersaillesError.invalidInput(ExistingTextProtection.unseenTextReason)
                }
                if !mayBreakTheLine { lineBreak = Self.softReturnKey }
            } else if case let .instead(old, _)? = textPlacement, !text.isEmpty {
                guard !ControlCharacterPolicy.containsForbidden(text) else { throw TargetResolutionError.controlCharacter }
                // A text that has lines got them there, with the key that a message box leaves for that. In any other, none is known.
                if !mayBreakTheLine { lineBreak = [old, field.value ?? ""].contains(where: Self.hasLines) ? Self.softReturnKey : nil }
                // Corrected, and nothing was wrong with it.
                guard let change = try await placeChange(from: old, to: text, in: field, breaksLines: lineBreak != nil, context: context) else { return }
                (text, byKeys, atOnce, takesAway) = (change.text, change.isAll, !change.isAll, true)
                (cursor, wasSelected) = (change.cursor, change.wasSelected)
            } else if var textPlacement, !text.isEmpty {
                guard !ControlCharacterPolicy.containsForbidden(text) else { throw TargetResolutionError.controlCharacter }
                if case let .replacing(old, _) = textPlacement, old.trimmingCharacters(in: .whitespacesAndNewlines) == text { textPlacement = .unlessThere(text) }
                let place = try await makePlace(textPlacement, in: field, context: context)
                if case .unlessThere = textPlacement, place.foundText { return }
                // A line break is typed as the Return key, which a box too short to be an editor may take for "send", and so may
                // the tall one of a chat: the gate was shown the text without this one, and says where it does nothing else.
                let breaks = Self.isTall(field) && mayBreakTheLine
                func apart(_ blank: String) -> String { breaks || blank.isEmpty ? blank : " " }
                text = apart(place.before) + text + (text.last?.isWhitespace == true ? "" : apart(place.after))
                // Half of the new text in the place of the old one would be the loss of it.
                takesAway = !place.range.isEmpty
                if case .replacing = textPlacement { atOnce = takesAway }
            }
            let selects = replacesFieldText && textPlacement == nil && !text.isEmpty && Self.holdsReplaceableText(field)
            if selects {
                guard !ControlCharacterPolicy.containsForbidden(text) else { throw TargetResolutionError.controlCharacter }
                field = try await selectAll(in: field, context: context)
            }
            let written: ScreenElement
            do {
                written = try await write(
                    text, into: field, byKeys: selects || byKeys, replaces: replacesFieldText && textPlacement == nil, atOnce: atOnce,
                    takesAway: takesAway || selects, lineBreak: lineBreak, context: context)
            } catch TargetResolutionError.lineBreakMaySend {
                if let wasSelected { _ = try? await accessibility.place(wasSelected, in: field) }
                throw TargetResolutionError.lineBreakMaySend
            }
            if let cursor { await putBack(cursor, in: written) }
            if readsBackText {
                await tracker.setWrittenField(
                    try await confirmWritten(asked, into: written, before: field.value, typed: true))
            }

        // No key does it on Windows: the application is told apart by its windows, and none has to come to the front first.
        case let .press(combo) where combo.windowsCommand?.isDoneWithoutKeys == true:
            guard let command = combo.windowsCommand, let app = approvedApplication ?? approvedTarget?.app else {
                throw TargetResolutionError.noApprovedApplication
            }
            try Task.checkCancellation()
            await tracker.use(.accessibility)
            do {
                try await applications.perform(command, in: app)
            } catch let error where !(error is CancellationError) {
                guard let half = WindowHalf(combo) else { throw error }
                throw TargetResolutionError.noWindowCommand(half)
            }
            await tracker.markEffectApplied()

        // One that deletes an item goes only to that item, whatever the key: on Windows it may be Ctrl+D.
        case let .press(combo) where combo.targetsFrontApplication && deletedItem == nil:
            guard let app = approvedApplication ?? approvedTarget?.app else {
                throw TargetResolutionError.noApprovedApplication
            }
            try await bringToFront(app)
            try Task.checkCancellation()
            if let menuCommand, let half = WindowHalf(combo) {
                await tracker.use(.accessibility)
                guard await half.place(app, by: menuCommand) else { throw TargetResolutionError.noWindowCommand(half) }
                await tracker.markEffectApplied()
                return
            }
            await focusPageBeforePageEnd(combo, in: app)
            let key = await asThisMacTakesIt(combo, in: app)
            try Task.checkCancellation()
            await tracker.use(.keys)
            try await input.execute(.press(key))
            await tracker.markEffectApplied()

        case let .press(combo):
            // The gate judged the control that has the focus: a key that acts on it goes to that one only.
            let acts = Self.actsOnFocus(combo) || deletedItem != nil
            let focused = try await confirmFocus(approvedTarget, sameElement: acts, forKey: true)
            try Task.checkCancellation()
            // Keystrokes go to whichever application is in front, not to the one that owns the element.
            try await bringTargetToFront(approvedTarget)
            _ = try await awaitFocus(focused, sameElement: acts, forKey: true)
            if let app = approvedApplication ?? approvedTarget?.app {
                await focusPageBeforePageEnd(combo, in: app, focused: approvedTarget)
            }
            // The wait for the focus can take long enough for another application to come forward, or another item to be chosen.
            if let deletedItem { try await requireSame(deletedItem) }
            try await requireFront(approvedTarget)
            await tracker.use(.keys)
            try await input.execute(.press(combo))
            await tracker.markEffectApplied()

        case let .openApplication(name):
            let identifier = try await applicationIdentifier(for: name)
            let running = try? await applications.runningApplications()
            let opened = try await applications.open(application: identifier)
            let wasRunning = running?.contains {
                $0.pid == opened.pid || ($0.bundleID != nil && $0.bundleID == opened.bundleID)
            }
            await tracker.setOpenedApplication(opened, wasRunning: wasRunning)
            await tracker.markEffectApplied()
            if wasRunning == false { try await awaitWindow(of: opened) }

        case let .openURL(url):
            if let openURLWith {
                try await applications.open(url: url, with: openURLWith)
            } else {
                try await applications.open(url: url)
            }
            await tracker.markEffectApplied()

        case let .activate(app):
            try await applications.activate(app)
            await tracker.markEffectApplied()

        case let .performElementAction(elementID, name):
            if let deletedItem { try await requireSame(deletedItem) }
            let element = try await pinElement(elementID, approvedTarget: approvedTarget)
            try Task.checkCancellation()
            await tracker.use(.accessibility)
            if let titles = ItemDeletion.menuTitles(for: name) {
                // The menu takes what is chosen now, which has to be the very item that was judged.
                guard element.isSelected else { throw ApprovedElementError.changed(elementID, attribute: "selection") }
                guard let menuCommand, let app = element.app ?? approvedApplication else {
                    throw VersaillesError.unsupported("There is no menu to press")
                }
                switch await menuCommand.pressMenuItem(titledAnyOf: titles, in: app, timeout: ItemDeletion.menuTimeout) {
                case .pressed: await tracker.markEffectApplied()
                case .unconfirmed:
                    await tracker.markEffectApplied()
                    throw TargetResolutionError.actionUnconfirmed(elementID, action: name)
                case .notPressed: throw VersaillesError.unsupported("The menu of the application has no command that deletes the chosen item")
                }
                return
            }
            do {
                try await accessibility.perform(name, on: element.id)
            } catch VersaillesError.timeout {
                // R3: as for a click, the action may have happened: report it as applied, never repeat it.
                await tracker.setUsedAccessibilityAction(name)
                await tracker.markEffectApplied()
                throw name == configuration.preferredClickAction
                    ? TargetResolutionError.pressUnconfirmed(elementID)
                    : TargetResolutionError.actionUnconfirmed(elementID, action: name)
            } catch AccessibilityActionError.unconfirmed {
                // R4: sent, and answered with an error that does not prove the app refused it.
                await tracker.setUsedAccessibilityAction(name)
                await tracker.markEffectApplied()
                throw TargetResolutionError.actionUnconfirmed(elementID, action: name)
            } catch AccessibilityActionError.notSent {
                // C: the check before the action failed, so nothing was sent and nothing may have happened.
                throw TargetResolutionError.actionNotSent(elementID, action: name)
            } catch let refusal as VersaillesError {
                // The press is not offered (a browser that just woke names none) or was refused: nothing was sent, so
                // the approved element gets the mouse click a click on it would, with all of its checks.
                guard case .unsupported = refusal, name == configuration.preferredClickAction else { throw refusal }
                guard !element.refusesClicks else { throw TargetResolutionError.elementDisabled(elementID) }
                try Task.checkCancellation()
                try await clickWithTheMouse(
                    element, approvedID: elementID, button: .left, count: 1,
                    reason: element.actions.contains(name) ? .refused : .noAccessibilityAction, context: context)
                await tracker.markEffectApplied()
                return
            }
            await tracker.setUsedAccessibilityAction(name)
            await tracker.markEffectApplied()

        case let .setValue(elementID, value):
            let element = try await pinElement(elementID, approvedTarget: approvedTarget)
            await tracker.setPreviousValue(element.value)
            try Task.checkCancellation()
            var isJudged = false
            if case let .instead(old, _)? = textPlacement {
                if try await retype(value, insteadOf: old, in: elementID, readsBackText: readsBackText, context: context) { return }
                isJudged = true
            } else if value.isEmpty, replacingAllowed, ExistingTextProtection.isMultiline(element), element.value?.isEmpty == false {
                return try await eraseAll(in: elementID, context: context)
            }
            let written: String
            switch ExistingTextProtection.decide(
                newValue: value, element: element, replacingAllowed: replacingAllowed || isJudged
            ) {
            case .replace:
                written = value
            case let .append(whole):
                logSink?.log(.info, category: "ActionExecutor",
                             "set-value converted to append: kept existing text element=\(elementID.rawValue)")
                written = whole
            case .refuse:
                logSink?.log(.info, category: "ActionExecutor",
                             "set-value refused: existing text unreadable element=\(elementID.rawValue)")
                throw VersaillesError.invalidInput(ExistingTextProtection.refusalReason)
            }
            await tracker.use(.accessibility)
            try await accessibility.setValue(written, on: element.id)
            await tracker.markEffectApplied()
            if readsBackText {
                _ = try await confirmWritten(written, into: element, before: element.value, typed: false)
            }

        case let .wait(milliseconds):
            try await cooperativeWait(milliseconds: milliseconds)
        }

        try Task.checkCancellation()
    }

    /// Whether the action is carried out on the application the approved element belongs to.
    private static func actsOnTargetApplication(_ action: Action) -> Bool {
        switch action {
        case .openApplication, .openURL, .activate, .wait: false
        // A shortcut goes to the application that was in front, which brings itself forward if needed.
        case let .press(combo): !combo.targetsFrontApplication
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
        try await bringToFront(app)
    }

    /// Fails unless the application of `target` is still the one in front, without bringing it back.
    ///
    /// The last check before every key: keystrokes go to whichever application is in front, and one that
    /// activates itself (a dialog, a call, an update) would get them. Bringing the approved one back could
    /// take the keys away from what the person is doing now, so the step stops instead.
    ///
    /// With no application known for the approved element there is nothing to compare the front with, so the
    /// keys are not sent. `bringTargetToFront`, which sends nothing, still lets it pass.
    private func requireFront(_ target: ScreenElement?) async throws {
        guard let app = target?.app else { throw TargetResolutionError.noApplicationForField }
        guard await isFrontmost(app) else { throw TargetResolutionError.appLeftFront(app.name) }
    }

    private func bringToFront(_ app: AppRef) async throws {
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
    /// visible cursor has had up to `pointerArrivalCap` to reach `point`: the mouse never waits for the whole
    /// animation, which goes on while it acts.
    ///
    /// The real mouse acts on whatever is at the point, so the last thing done before it is to check that
    /// this is still `element`. Returns the live element, nil when none was approved.
    @discardableResult
    private func mouse(
        _ primitive: InputPrimitive,
        at point: Point,
        on element: ScreenElement?,
        pulse: Bool,
        context: StepContext
    ) async throws -> ScreenElement? {
        try await mouse({ _ in primitive }, at: point, orElse: .nowhere, on: element, pulse: pulse, context: context)
    }

    /// Where else the mouse may act when another window is over the point.
    private enum Elsewhere {
        /// A place chosen by the person, by a picture or by what it means (a time on a bar) is that place or none.
        case nowhere
        /// Any part of the element does the same: its largest free one.
        case freePart
        /// Any place of the area turns the same wheel.
        case anywhere
    }

    @discardableResult
    private func mouse(
        _ primitive: (Point) -> InputPrimitive,
        at wanted: Point,
        orElse elsewhere: Elsewhere,
        on element: ScreenElement?,
        pulse: Bool,
        context: StepContext
    ) async throws -> ScreenElement? {
        var point = wanted
        try await bringTargetToFront(context.approvedTarget)
        await awaitPointer(at: point, pulse: pulse, context: context)
        try Task.checkCancellation()
        let live: ScreenElement?
        covered: do {
            live = try await confirmPoint(point, reaches: element)
        } catch ApprovedElementError.covered(let id) {
            guard let element else { throw ApprovedElementError.covered(id) }
            let pinned = try? await accessibility.pin(element)
            let cover = if let pinned { await accessibility.windowCover(over: pinned) } else { WindowCover?.none }
            let window = cover?.windows.first { $0.frame.contains(point) }
            let hit = window == nil ? try? await accessibility.element(at: point) : nil
            logCover(by: window == nil ? "element" : "window", role: hit?.rawRole, app: window == nil ? hit?.app : window?.app)
            if let cover, window != nil || elsewhere == .anywhere {
                let free = try await freePoint(of: pinned ?? element, instead: point, elsewhere, under: cover, id: id)
                await awaitPointer(at: free, pulse: pulse, context: context)
                try Task.checkCancellation()
                // The same check, at the new place: what it refuses there is refused.
                live = try await confirmPoint(free, reaches: element)
                point = free
                break covered
            }
            guard context.mayHover, Self.revealsByHovering(primitive(point)) else { throw ApprovedElementError.covered(id) }
            // Only a passive surface of the same app that holds the control (the video under its own progress
            // bar) is worth a hover; a button, a field or a dialog in front means the target is really covered.
            guard let hit, Self.mayHideControls(hit, over: element) else { throw ApprovedElementError.covered(id) }
            // Players and toolbars hide their controls until the pointer is over them: the progress bar of a video
            // is in the tree, but the hit test reaches the video above it (field test of 21/12/2026, 15h25: the
            // seek failed twice as "covered"). The pointer goes there first, with no button down, and the same
            // check runs once more; still covered, nothing is clicked.
            try Task.checkCancellation()
            await context.tracker.use(.mouse)
            try await input.execute(.moveMouse(to: point))
            try await clock.sleep(for: Self.hoverRevealDelay)
            try Task.checkCancellation()
            do {
                live = try await confirmPoint(point, reaches: element)
            } catch ApprovedElementError.covered {
                throw ApprovedElementError.covered(id)
            }
        }
        try Task.checkCancellation()
        await context.tracker.use(.mouse)
        try await input.execute(primitive(point))
        if element != nil, case .scroll = primitive(point) { await context.tracker.turnedWheel(at: point) }
        return live
    }

    /// Another place of `element` for the mouse, out from under the windows over `point`. Throws when there is none, or
    /// when one of them asks for an answer: that one is dealt with first, by the person.
    private func freePoint(
        of element: ScreenElement, instead point: Point, _ elsewhere: Elsewhere, under cover: WindowCover, id: ElementID
    ) async throws -> Point {
        let windows = cover.windows.map(\.frame)
        guard let area = element.frame?.intersection(cover.home), Self.mayGoAround(cover, on: area) else {
            throw TargetResolutionError.underWindow(id, hidden: [])
        }
        switch elsewhere {
        case .nowhere:
            break
        case .freePart:
            if let free = FreePart.point(of: area, under: windows),
               !(await accessibility.isAnotherControl(at: free, inside: element)) { return free }
            throw TargetResolutionError.underWindow(id, hidden: windows.filter { $0.intersection(area) != nil })
        case .anywhere:
            for place in FreePart.places(in: area, under: windows, near: point) {
                try Task.checkCancellation()
                if (try? await accessibility.pin(element, at: place)) != nil { return place }
            }
        }
        guard windows.contains(where: { $0.contains(point) }) else { throw ApprovedElementError.covered(id) }
        throw TargetResolutionError.underWindow(id, hidden: [])
    }

    /// Whether what is over `area` only floats there. A permission or password dialog, a password manager and anything
    /// that waits for an answer stop the step, as before.
    static func mayGoAround(_ cover: WindowCover, on area: Rect) -> Bool {
        !cover.windows.contains { window in
            window.frame.intersection(area) != nil && (window.asksForAnAnswer
                || SurfaceClassifier.isSystemSecurityDialog(owner: window.app)
                || SurfaceClassifier.isPasswordManagerSurface(app: window.app))
        }
    }

    private static func isUnconfirmedSeek(_ error: any Error) -> Bool {
        if case .seekUnconfirmed? = error as? TargetResolutionError { return true }
        return false
    }

    private static func isCover(_ error: any Error) -> Bool {
        if case .covered? = error as? ApprovedElementError { return true }
        if case .underWindow? = error as? TargetResolutionError { return true }
        return false
    }

    /// Who is over the place, never what it says.
    private func logCover(by what: String, role: String?, app: AppRef?) {
        logSink?.log(.info, category: "ActionExecutor",
                     "covered by=\(what) role=\(role ?? "-") app=\(app?.bundleID ?? app?.name ?? "-")")
    }

    // MARK: The media, by its bar

    private static let barRead = Duration.milliseconds(25)
    private static let barReads = 12

    /// The other ways to a place of the progress bar, each one only when the bar did not show the one before: another place
    /// of the bar, clicked, then the bar's own value or steps, then the keys a slider takes. Throws `refusal`, or that the bar
    /// is out of reach, with the media where it was.
    private func reach(_ goal: BarGoal, on bar: ScreenElement, after refusal: any Error, context: StepContext) async throws {
        guard case .covered? = refusal as? ApprovedElementError else {
            // A bar that is no clock may be right where the click left it: nothing says so.
            if Self.isUnconfirmedSeek(refusal), goal.total == nil { throw refusal }
            var moved = false
            do {
                moved = try await moveMedia(by: bar, to: goal, leaps: Self.isUnconfirmedSeek(refusal), context: context)
            } catch let error where Self.isUnconfirmedSeek(refusal) && !(error is CancellationError) && !Task.isCancelled {}
            if !moved { throw refusal }
            return
        }
        let point = goal.point
        let cover = try? await accessibility.element(at: point)
        // A dialog of the application itself is answered first.
        guard cover.map(Self.isADialog) != true else { throw refusal }
        if try await clickBeside(for: goal, on: bar, under: cover, context: context) { return }
        if try await moveMedia(by: bar, to: goal, leaps: true, context: context) { return }
        // Nothing moved. Controls that hide leave the bar in the tree, under the video: the pointer brings them back, once.
        var hovering = context
        hovering.mayHover = true
        do {
            try await mouse(.click(button: .left, at: point, count: 1), at: point, on: bar, pulse: true, context: hovering)
        } catch where Self.isCover(error) {
            guard await context.tracker.snapshot().effectApplied else { throw TargetResolutionError.barOutOfReach(bar.id) }
            throw TargetResolutionError.seekUnconfirmed
        }
        await context.tracker.markEffectApplied()
        guard try await barAnswer(to: goal, at: point, of: bar) == .there else { throw TargetResolutionError.seekUnconfirmed }
        logBar("reached by=hover")
    }

    /// Clicks the bar beside what is over the place asked for, at the first one the hit test says is the bar's.
    private func clickBeside(
        for goal: BarGoal, on bar: ScreenElement, under cover: ScreenElement?, context: StepContext
    ) async throws -> Bool {
        guard let frame = (try? await accessibility.pin(bar))?.frame else { return false }
        for place in PlayerControls.places(
            beside: goal.point, on: frame, under: cover?.frame, mayMove: !goal.isExact && !goal.isAnEnd) {
            try Task.checkCancellation()
            do {
                try await mouse(.click(button: .left, at: place, count: 1), at: place, on: bar, pulse: true, context: context)
            } catch where Self.isCover(error) {
                continue
            }
            await context.tracker.markEffectApplied()
            guard try await barAnswer(to: goal, at: place, of: bar) == .there else { return false }
            logBar("reached by=\(place.x == goal.point.x ? "height" : "side")")
            return true
        }
        return false
    }

    private func logBar(_ line: String) { logSink?.log(.info, category: "ActionExecutor", "bar \(line)") }

    /// The bar's own value, when it takes one and says how long the media is. Returns where the media is then, nil when it is
    /// where it was.
    private func write(_ goal: BarGoal, on live: ScreenElement, of bar: ScreenElement, from start: Int, context: StepContext) async throws -> Int? {
        guard let total = goal.total, let value = ProgressBarKeys.value(for: goal.second, of: total, on: live) else { return nil }
        await context.tracker.use(.accessibility)
        // Whatever it answers, the bar says whether it took it.
        try? await accessibility.setValue(value, on: live.id)
        if let read = try await position(of: bar, reads: Self.valueReads, when: goal.isReached) {
            await context.tracker.markEffectApplied()
            logBar("reached by=value")
            return read
        }
        guard let near = try await moved(bar, from: start) else { return nil }
        await context.tracker.markEffectApplied()
        return near
    }

    /// Far from where the media is: the keys a slider takes, with the focus on it, on a bar that says how long the media is.
    /// Returns where the media is then, nil with the media where it was.
    private func leap(on bar: ScreenElement, to goal: BarGoal, from start: Int, context: StepContext) async throws -> Int? {
        guard let total = goal.total else { return nil }
        do {
            try await takeFocus(bar, context: context)
        } catch let error where !(error is CancellationError) && !Task.isCancelled {
            logBar("keys sent=no")
            return nil
        }
        do {
            let read = try await leapByKeys(bar, to: goal, total: total, from: start, context: context)
            if read != nil { await context.tracker.markEffectApplied() }
            return read
        } catch let error where !(error is CancellationError) && !Task.isCancelled {
            // Some keys went, and the focus or the front was lost: the media is somewhere on the way.
            await context.tracker.markEffectApplied()
            throw TargetResolutionError.seekUnconfirmed
        }
    }

    /// Home or End first when that is nearer, one page and one arrow to learn how far each goes, then all the others together:
    /// a bar may show the last of many keys a quarter of a second late.
    private func leapByKeys(_ bar: ScreenElement, to goal: BarGoal, total: Int, from start: Int, context: StepContext) async throws -> Int? {
        let first = ProgressBarKeys.first(from: start, to: goal.second, total: total)
        if first != .page { try await press(first == .end ? "end" : "home", on: bar, context: context) }
        if goal.isAnEnd {
            guard let read = try await position(of: bar, when: goal.isReached) else { return try await moved(bar, from: start) }
            logBar("reached by=keys count=1")
            return read
        }
        let base = first == .home ? 0 : start
        // The first page may be longer than what is left before the end: there it is tried backwards.
        let forward = first == .home || goal.second > start && start + max(total / 10, ProgressBarSteps.far) < total - 1
        try await press(forward ? "page-up" : "page-down", on: bar, context: context)
        guard var now = try await position(of: bar, when: {
            // After Home the old place may still show, then the start.
            (first != .home || $0 < start - 1) && ProgressBarSteps.size(from: base, to: $0, forward: forward) != nil
        }) else { return try await moved(bar, from: start) }
        var page = abs(now - base)
        try await press(forward ? "right" : "left", on: bar, context: context)
        let before = now
        let stepped = try await position(of: bar, when: { ProgressBarSteps.size(from: before, to: $0, forward: forward) != nil })
        let step = stepped.flatMap { ProgressBarSteps.size(from: before, to: $0, forward: forward) }
        now = stepped ?? now
        var keys = (first == .home ? 1 : 0) + 2
        // A place read before the controls came back was an old one, and the page measured from it is wrong: the second
        // round goes by what the first one did.
        for _ in 0..<2 {
            let plan = ProgressBarKeys.plan(from: now, to: goal.second, page: ProgressBarKeys.whole(page, of: step), step: step, total: total)
            guard let plan, plan != (0, 0) else { break }
            for _ in 0..<abs(plan.pages) { try await press(plan.pages > 0 ? "page-up" : "page-down", on: bar, context: context) }
            for _ in 0..<abs(plan.steps) { try await press(plan.steps > 0 ? "right" : "left", on: bar, context: context) }
            keys += abs(plan.pages) + abs(plan.steps)
            let from = now
            if let read = try await position(of: bar, reads: Self.seekReads, when: goal.isReached) {
                now = read
                break
            }
            guard let read = try await moved(bar, from: from) else { break }
            now = read
            if plan.pages != 0 { page = max(abs(now - from - plan.steps * (step ?? 0)) / abs(plan.pages), 1) }
        }
        logBar("reached by=keys count=\(keys)")
        return now
    }

    /// Where the media is now, nil when that is where it was.
    private func moved(_ bar: ScreenElement, from start: Int) async throws -> Int? {
        try await position(of: bar, reads: 1) { abs($0 - start) >= 2 }
    }

    private static let valueReads = 5

    /// Takes the media to `goal` by the steps of its progress bar: the bar's own increment, or an arrow key with
    /// the focus on it. One step is sent, its size read, and the rest go together, never past what was asked. False with
    /// the media where it was: the bar does not say or does not move, or the way is too long for steps. `leaps`: the bar's
    /// value is tried first, and a long way is made by the keys.
    private func moveMedia(by bar: ScreenElement, to place: BarGoal, leaps: Bool, context: StepContext) async throws -> Bool {
        let goal = place.second
        guard var live = try? await accessibility.pin(bar), let start = ScreenIntentResolver.position(of: live) else { return false }
        // Over the bar, what waits for an answer comes first, and a key could be meant for it.
        if let frame = live.frame, let cover = await accessibility.windowCover(over: live), !Self.mayGoAround(cover, on: frame) {
            return false
        }
        var (now, isNearby) = (start, false)
        if leaps, let read = try await write(place, on: live, of: bar, from: now, context: context) {
            if place.isReached(at: read) { return true }
            now = read
            live = try await accessibility.pin(bar)
        }
        if leaps, place.isAnEnd || abs(goal - now) > ProgressBarSteps.far {
            guard let read = try await leap(on: bar, to: place, from: now, context: context) else { return false }
            if place.isReached(at: read) { return true }
            guard abs(goal - read) <= ProgressBarSteps.far else { throw TargetResolutionError.seekUnconfirmed }
            (now, isNearby) = (read, true)
            live = try await accessibility.pin(bar)
        } else if abs(goal - now) > ProgressBarSteps.far {
            guard let place = await freePlace(on: live, near: goal, from: now) else { return false }
            try await mouse(.click(button: .left, at: place.point, count: 1), at: place.point, on: bar, pulse: true, context: context)
            await context.tracker.markEffectApplied()
            guard let read = try await position(of: bar, when: { abs($0 - place.second) <= place.slack }) else {
                throw TargetResolutionError.seekUnconfirmed
            }
            (now, isNearby) = (read, true)
            live = try await accessibility.pin(bar)
        }
        if abs(goal - now) <= 1 { return true }
        let forward = goal > now
        let before = now
        do {
            try await step(live, of: bar, forward: forward, context: context)
        } catch let error where !(error is CancellationError) && !Task.isCancelled {
            // Not sent: the bar took neither.
            logSink?.log(.info, category: "ActionExecutor", "bar steps sent=no")
            if await context.tracker.snapshot().effectApplied { throw error }
            return false
        }
        guard let read = try await position(of: bar, when: { ProgressBarSteps.size(from: before, to: $0, forward: forward) != nil }),
              let size = ProgressBarSteps.size(from: before, to: read, forward: forward) else {
            logSink?.log(.info, category: "ActionExecutor", "bar steps moved=no")
            if await context.tracker.snapshot().effectApplied { throw TargetResolutionError.seekUnconfirmed }
            return false
        }
        switch ProgressBarSteps.next(at: read, goal: goal, step: size, forward: forward) {
        case .takeBack:
            try await step(live, of: bar, forward: !forward, context: context)
            logSink?.log(.info, category: "ActionExecutor", "bar steps size=\(size) taken back")
            // After the click on the bar, or the keys, this is as near as its steps go.
            return isNearby
        case let .go(more):
            await context.tracker.markEffectApplied()
            for _ in 0..<more {
                try Task.checkCancellation()
                try await step(live, of: bar, forward: forward, context: context)
            }
            let end = read + (forward ? 1 : -1) * more * size
            guard try await position(of: bar, when: { forward ? $0 >= end - 1 : $0 <= end + 1 + more }) != nil else {
                throw TargetResolutionError.seekUnconfirmed
            }
            logSink?.log(.info, category: "ActionExecutor", "bar steps size=\(size) count=\(more + 1)")
            return true
        }
    }

    /// The place of the bar nearest to `goal` that no window covers, when it is nearer than where the media is.
    private func freePlace(on bar: ScreenElement, near goal: Int, from now: Int) async -> (point: Point, second: Int, slack: Int)? {
        guard let frame = bar.frame, frame.size.width > 2,
              let total = ScreenIntentResolver.timeShown(by: bar, in: [bar])?.total, total > 0,
              let cover = await accessibility.windowCover(over: bar), Self.mayGoAround(cover, on: frame),
              let point = FreePart.along(
                  frame, nearest: frame.minX + Double(goal) / Double(total) * frame.size.width, under: cover.windows.map(\.frame))
        else { return nil }
        let second = Int(((point.x - frame.minX) / frame.size.width * Double(total)).rounded())
        guard abs(goal - second) < abs(goal - now), abs(goal - second) <= ProgressBarSteps.far else { return nil }
        // Two points of the bar, and the second or two the media plays meanwhile.
        return (point, second, 3 + Int(2 * Double(total) / frame.size.width))
    }

    /// Reads the bar until it says what is expected; nil when it does not in time, or no longer can be read.
    private func position(of bar: ScreenElement, reads: Int = barReads, when expected: (Int) -> Bool) async throws -> Int? {
        for read in 0..<reads {
            if read > 0 { try await clock.sleep(for: Self.barRead) }
            try Task.checkCancellation()
            guard let live = try? await accessibility.pin(bar), let now = ScreenIntentResolver.position(of: live) else { return nil }
            if expected(now) { return now }
        }
        return nil
    }

    /// One step of the bar. A bar that offers none gets the arrow key, and only while it holds the focus.
    private func step(_ live: ScreenElement, of bar: ScreenElement, forward: Bool, context: StepContext) async throws {
        let action = forward ? "AXIncrement" : "AXDecrement"
        if live.actions.contains(action) {
            await context.tracker.use(.accessibility)
            do {
                return try await accessibility.perform(action, on: live.id)
            } catch VersaillesError.timeout {
                return // It may have worked: the bar says.
            } catch AccessibilityActionError.unconfirmed {
                return
            } catch VersaillesError.unsupported {
                // Offered and refused: the key.
            }
        }
        try await takeFocus(bar, context: context)
        try await press(forward ? "right" : "left", on: bar, context: context)
    }

    private func takeFocus(_ bar: ScreenElement, context: StepContext) async throws {
        try await bringTargetToFront(bar)
        var focused = try await accessibility.pin(bar)
        if !(await holdsFocus(focused)) {
            await context.tracker.use(.accessibility)
            try await accessibility.focus(focused.id)
            for _ in 0..<Self.focusPolls {
                focused = try await accessibility.pin(bar)
                if await holdsFocus(focused) { break }
                try await clock.sleep(for: Self.frontPoll)
            }
        }
        guard await holdsFocus(focused) else { throw TargetResolutionError.focusMoved(bar.id) }
    }

    /// A key for the bar, only while it holds the focus and its application is in front.
    private func press(_ key: String, on bar: ScreenElement, context: StepContext) async throws {
        guard await holdsFocus(try await accessibility.pin(bar)) else { throw TargetResolutionError.focusMoved(bar.id) }
        try await requireFront(bar)
        try Task.checkCancellation()
        await context.tracker.use(.keys)
        try await input.execute(.press(KeyCombo(key: key)))
    }

    /// How long a hover gets to bring hidden controls back before the click is checked again.
    static let hoverRevealDelay = Duration.milliseconds(250)

    /// The thing hit is a passive surface (a group, an image, a video, a scroll area) of the approved element's
    /// own app, and it holds the approved element: what players and toolbars draw their hidden controls over.
    static func mayHideControls(_ hit: ScreenElement, over approved: ScreenElement) -> Bool {
        guard [.group, .image, .other, .scrollArea].contains(hit.role), !isADialog(hit) else { return false }
        if let hitApp = hit.app?.pid, let approvedApp = approved.app?.pid, hitApp != approvedApp { return false }
        guard let outer = hit.frame, let inner = approved.frame else { return false }
        return outer.minX <= inner.minX && outer.minY <= inner.minY
            && outer.maxX >= inner.maxX && outer.maxY >= inner.maxY
    }

    private static func isADialog(_ hit: ScreenElement) -> Bool {
        ["AXSheet", "AXWindow", "AXDialog"].contains(hit.rawRole)
            || ["AXDialog", "AXSystemDialog", "AXFloatingWindow"].contains(hit.subrole ?? "")
            || hit.subrole?.hasPrefix("AXApplicationAlert") == true || hit.subrole == "AXApplicationDialog"
    }

    /// A click (no button held, nothing dragged): hovering first changes nothing the person did not ask for.
    static func revealsByHovering(_ primitive: InputPrimitive) -> Bool {
        if case .click = primitive { return true }
        return false
    }

    /// Checks that a real click at `point` reaches the approved element.
    ///
    /// The safety check finds no element at some legitimate points (the Dock, the menu bar, an app without
    /// an accessibility tree). Those go ahead, except over a password field, which it would have refused.
    private func confirmPoint(_ point: Point, reaches element: ScreenElement?) async throws -> ScreenElement? {
        if let element { return try await accessibility.pin(element, at: point) }
        if case let .external(front)? = try? await accessibility.frontmostResolution(),
           let hit = try? await accessibility.element(at: point, in: front),
           [hit.rawRole, hit.subrole].contains("AXSecureTextField") {
            throw TargetResolutionError.secureFieldAtPoint
        }
        return nil
    }

    /// Starts the drawn cursor towards `point` in foreground mode, without waiting for it. Nil when nothing
    /// is drawn (background mode, no guide).
    @discardableResult
    private func startPointer(at point: Point, pulse: Bool, context: StepContext) -> PointerTrip? {
        guard context.style.visibility == .foreground, let pointerGuide else { return nil }
        return context.pointer.start(guide: pointerGuide, point: point, pulse: pulse)
    }

    /// Starts the drawn cursor and gives it at most `pointerArrivalCap` to arrive: what a real mouse action
    /// waits before it goes, so the cursor is seen heading there first without holding the action up.
    private func awaitPointer(at point: Point, pulse: Bool, context: StepContext) async {
        guard let trip = startPointer(at: point, pulse: pulse, context: context) else { return }
        await trip.arrival(within: Self.pointerArrivalCap, clock: pointerClock)
    }

    private func logClick(_ route: ClickRoute, element: ElementID?) {
        logSink?.log(.info, category: "ActionExecutor", "click \(route.logLine) element=\(element?.rawValue ?? "-")")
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
            try await mouse(
                .click(button: button, at: point, count: count),
                at: point,
                on: context.approvedTarget,
                pulse: true,
                context: context
            )
            logClick(.mouse(.pointTarget), element: context.approvedTarget?.id)
            return nil

        case let .element(elementID):
            let element = try await pinElement(elementID, approvedTarget: context.approvedTarget)
            guard !element.refusesClicks else { throw TargetResolutionError.elementDisabled(elementID) }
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
        let mouseReason: ClickRoute.MouseReason
        // AXPress represents a single primary click only.
        if button == .left && count == 1 && element.actions.contains(preferred) {
            do {
                // Foreground mode: the person sees the cursor head for the target, but the press needs no
                // pointer and goes out at once; the element was pinned just before. The cursor ends its trip
                // during and after the press (the step waits for it before removing it).
                if let frame = element.frame { startPointer(at: frame.center, pulse: true, context: context) }
                try Task.checkCancellation()
                await context.tracker.use(.accessibility)
                try await accessibility.perform(preferred, on: element.id)
                logClick(.ax, element: approvedID)
                return preferred
            } catch let error as ApprovedElementError {
                throw error
            } catch let error as TargetResolutionError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch VersaillesError.cancelled {
                throw VersaillesError.cancelled
            } catch VersaillesError.elementNotFound {
                throw VersaillesError.elementNotFound(element.id)
            } catch VersaillesError.timeout {
                // The application may have pressed it and answered late. Count that as applied, so the failure
                // is reported instead of decided again, and never click: a real click could press it twice
                // The next reading of the screen shows what happened.
                logClick(.none(.timeout), element: approvedID)
                await context.tracker.markEffectApplied()
                let live = try await accessibility.pin(element)
                if live.value != element.value || live.isSelected != element.isSelected { return preferred }
                throw TargetResolutionError.pressUnconfirmed(approvedID)
            } catch AccessibilityActionError.unconfirmed {
                // R4: the press was sent and the app answered with an error that is not a refusal (the
                // element left during it, a generic failure). It may have worked, so the same as a timeout.
                logClick(.none(.unconfirmed), element: approvedID)
                await context.tracker.markEffectApplied()
                let live = try? await accessibility.pin(element)
                if let live, live.value != element.value || live.isSelected != element.isSelected { return preferred }
                throw TargetResolutionError.actionUnconfirmed(approvedID, action: preferred)
            } catch AccessibilityActionError.notSent {
                // C: nothing was sent, and the app is not answering questions either, so no real click in
                // its place. A plain failure: the next reading of the screen decides what comes next.
                logClick(.none(.notSent), element: approvedID)
                throw TargetResolutionError.actionNotSent(approvedID, action: preferred)
            } catch VersaillesError.unsupported {
                // The element refused the action itself: the only failure a real click may stand in for.
                mouseReason = .refused
            } catch {
                // Anything else (no permission, a failure of unknown kind) is not a refusal: a real click in its
                // place would be a silent switch to the mouse. Reported, nothing more sent.
                logClick(.none(.failed), element: approvedID)
                throw TargetResolutionError.clickNotSent(approvedID, action: preferred, reason: Self.describe(error))
            }
        } else {
            mouseReason = element.actions.contains(preferred) ? .buttonOrCount : .noAccessibilityAction
        }

        // A list row or cell with no press (Notes): selecting it is what the click is for, and accessibility
        // does that without the pointer, where the click point may miss (M14, reteste 05:26).
        if button == .left, count == 1, element.role == .row || element.role == .cell,
           try await selectRow(element, approvedID: approvedID, context: context) {
            return Self.selectionAttribute
        }

        // A mouse click needs the element on a screen: bring it into view first, and click where it then is,
        // never at the centre of a frame the window cuts off.
        var target = element
        if target.actions.contains("AXScrollToVisible"), let frame = target.frame {
            let screens = await input.pointerSurroundings().screens
            if !screens.isEmpty, !screens.contains(where: { $0.contains(frame.center) }) {
                try? await accessibility.perform("AXScrollToVisible", on: target.id)
                if let live = try? await accessibility.pin(target) { target = live }
            }
        }
        try await clickWithTheMouse(
            target, approvedID: approvedID, button: button, count: count, reason: mouseReason, context: context)
        return nil
    }

    private func clickWithTheMouse(
        _ element: ScreenElement, approvedID: ElementID, button: MouseButton, count: Int,
        reason: ClickRoute.MouseReason, context: StepContext
    ) async throws {
        // The real mouse stands in only for the approved element itself, at a point inside it; the hit test
        // right before the click (`mouse` → `pin(_:at:)`) then checks that the point still reaches it, in its
        // own window, with nothing of another application over it.
        let point = try ClickRoute.mousePoint(
            for: element, approvedID: approvedID, approvedTarget: context.approvedTarget
        )
        try Task.checkCancellation()
        try await mouse(
            { .click(button: button, at: $0, count: count) },
            at: point,
            orElse: .freePart,
            on: element,
            pulse: true,
            context: context
        )
        logClick(.mouse(reason), element: approvedID)
    }

    /// What a row selected through accessibility reports as the action used.
    static let selectionAttribute = "AXSelected"

    /// Selects a row through accessibility, and says whether it is selected now, read again from the row.
    /// False sends the caller on to the real click: selecting twice is harmless, so any failure here that is
    /// not about the element itself (gone, changed, cancelled) leaves that to the check.
    private func selectRow(_ element: ScreenElement, approvedID: ElementID, context: StepContext) async throws -> Bool {
        try await bringTargetToFront(context.approvedTarget)
        if let frame = element.frame { startPointer(at: frame.center, pulse: true, context: context) }
        try Task.checkCancellation()
        do {
            await context.tracker.use(.accessibility)
            try await accessibility.select(element.id)
        } catch let error as ApprovedElementError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch VersaillesError.cancelled {
            throw VersaillesError.cancelled
        } catch VersaillesError.elementNotFound {
            throw VersaillesError.elementNotFound(element.id)
        } catch {
            // Refused or failed: the selection read below decides.
        }
        try Task.checkCancellation()
        guard let live = try? await accessibility.pin(element), live.isSelected else { return false }
        await context.tracker.markEffectApplied()
        logClick(.axSelect, element: approvedID)
        return true
    }

    private func performDrag(from: Point, to: Point, context: StepContext) async throws {
        let tracker = context.tracker
        try await bringTargetToFront(context.approvedTarget)
        await awaitPointer(at: from, pulse: false, context: context)
        try Task.checkCancellation()
        // Both ends before the button goes down: once it is, the drop can no longer be refused cleanly.
        _ = try await confirmPoint(to, reaches: context.approvedDropTarget)
        _ = try await confirmPoint(from, reaches: context.approvedTarget)
        try Task.checkCancellation()
        await tracker.use(.mouse)
        try await input.execute(.moveMouse(to: from))
        try Task.checkCancellation()
        try await input.execute(.mouseDown(button: .left, at: from))
        await tracker.markEffectApplied()
        do {
            // The hand moves in small steps, as a person drags: apps that track a drag (lists, sliders, the
            // Finder) need moves with the button held, which the driver sends as drag events, not one jump.
            // The drawn cursor follows along to the destination.
            startPointer(at: to, pulse: false, context: context)
            try await clock.sleep(for: DragPath.pauseAfterPress)
            for point in DragPath.points(from: from, to: to) {
                try Task.checkCancellation()
                try await input.execute(.moveMouse(to: point))
                try await clock.sleep(for: DragPath.stepInterval)
            }
            try Task.checkCancellation()
            try await input.execute(.mouseUp(button: .left, at: to))
        } catch {
            // Interrupted with the button still down. Never drop it at the destination, which could finish
            // the drag the person stopped: Esc (most apps cancel the drag on it), the pointer back to where
            // it began, and only then the release. Outside cooperative cancellation, so the button is never
            // left held down. Each call is best effort: the release must happen even if Esc was refused.
            let inputDriver = input
            await Task.detached(priority: .userInitiated) {
                try? await inputDriver.execute(.press(Self.escapeKey))
                try? await inputDriver.execute(.moveMouse(to: from))
                try? await inputDriver.execute(.mouseUp(button: .left, at: from))
            }.value
            logSink?.log(.info, category: "ActionExecutor", "drag cancelled: released at the origin, not the destination")
            await eventBus?.publish(.assistantSpeech(SpokenMessages.dragStopped()))
            throw error
        }
    }

    // MARK: Focus

    /// Asks for the focus and returns the element the text was approved for. Whether it really got the focus
    /// is checked by `write`, right before each group of keystrokes.
    private func focusTarget(_ target: ActionTarget, context: StepContext) async throws -> ScreenElement {
        switch target {
        case let .point(point):
            guard let approved = context.approvedTarget else { throw TargetResolutionError.noFocusedElement }
            let live = try await mouse(
                .click(button: .left, at: point, count: 1), at: point, on: approved, pulse: true, context: context
            )
            await context.tracker.markEffectApplied()
            return live ?? approved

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
                // The control is gone; whatever is at its old position was never approved, unless the page put it there.
                if let other = await successor(of: element, byName: true) { return other }
                throw VersaillesError.elementNotFound(element.id)
            } catch {
                guard let frame = element.frame else {
                    throw error
                }
                try await mouse(
                    .click(button: .left, at: frame.center, count: 1),
                    at: frame.center,
                    on: element,
                    pulse: true,
                    context: context
                )
                await context.tracker.markEffectApplied()
            }
            return element

        case .focused:
            return try await confirmFocus(context.approvedTarget)
        }
    }

    /// Checks that keyboard input still goes to `target`, and returns it as it is now. Without an approved
    /// element there is no proof of where the keys would land, so nothing is sent.
    ///
    /// The field that took the place of the approved one (`ReplacedField`) is returned instead of it. `forKey`: a key acts
    /// on the field instead of writing in it, so it follows only from one search field to another. `justTyped`: a key of this same text went
    /// to `target` a moment ago, so a display may already show it.
    private func confirmFocus(
        _ target: ScreenElement?, sameElement: Bool = false, forKey: Bool = false, justTyped: Bool = false
    ) async throws -> ScreenElement {
        guard let target else { throw TargetResolutionError.noFocusedElement }
        var why: any Error = TargetResolutionError.focusMoved(target.id)
        do {
            let live = try await pinAnswered(target)
            if await takesKeys(live, sameElement: sameElement) { return live }
        } catch let error as ApprovedElementError {
            why = error
            if justTyped, case .changed(_, attribute: "title") = error, let app = target.app, await isFrontmost(app),
               let display = await focusedNow(in: app), ElementIdentity.isDisplay(target, nowShowing: display) { return display }
        }
        if Self.isGone(why), FieldFinder.isTextField(target) {
            // Another field may be on its way.
            return try await awaitFocus(target, sameElement: sameElement, forKey: forKey)
        }
        if let other = await successor(of: target, forKey: forKey, byName: false) {
            logReplaced(target)
            return other
        }
        throw why
    }

    /// `confirmFocus` for right after a focus request or an activation, which applications carry out late. So does a page
    /// that puts another field in the place of the approved one: between the two, neither has the focus.
    private func awaitFocus(
        _ target: ScreenElement, sameElement: Bool = false, forKey: Bool = false
    ) async throws -> ScreenElement {
        var live = target
        var why: any Error = TargetResolutionError.focusMoved(target.id)
        for poll in 0...Self.focusPolls {
            if poll > 0 { try await clock.sleep(for: Self.frontPoll) }
            // One that is gone does not come back.
            if !Self.isGone(why) {
                do {
                    live = try await pinAnswered(live)
                    if await takesKeys(live, sameElement: sameElement) { return live }
                } catch let error as ApprovedElementError {
                    why = error
                }
            }
            if let other = await successor(of: live, forKey: forKey, byName: Self.isGone(why)) {
                logReplaced(live)
                return other
            }
            // Only a field that left may have another one on its way.
            if why is ApprovedElementError, !Self.isGone(why) || !FieldFinder.isTextField(live) { throw why }
        }
        throw why
    }

    /// A page end goes to the page: with the focus on a browser button, the key presses nothing there.
    private func focusPageBeforePageEnd(_ combo: KeyCombo, in app: AppRef, focused known: ScreenElement? = nil) async {
        guard system == .windows else { return }
        let isPageEnd = combo.key == "home" || combo.key == "end"
            || (combo.key == "up" || combo.key == "down") && combo.modifiers == [.command]
        guard isPageEnd else { return }
        let focused: ScreenElement?
        if let known { focused = known } else { focused = try? await accessibility.focusedElementNow(in: app) }
        guard focused?.role == .button,
              let snapshot = try? await accessibility.snapshot(AccessibilityQuery(
                  app: app, maxElements: 500, maxDepth: 32, interactiveOnly: false, includeOffscreen: false, maxShownInPage: 1500)),
              let page = snapshot.elements.first(where: { $0.rawRole == "AXWebArea" })
                  ?? snapshot.elements.first(where: { $0.role == .scrollArea })
        else { return }
        try? await accessibility.perform("AXFocus", on: page.id)
    }

    private static func isGone(_ error: any Error) -> Bool {
        if case ApprovedElementError.vanished = error { true } else { false }
    }

    /// The field with the keyboard focus, when it is the one the page put in the place of `field`.
    private func successor(of field: ScreenElement, forKey: Bool = false, byName: Bool) async -> ScreenElement? {
        guard FieldFinder.isTextField(field), let app = field.app, await isFrontmost(app),
              let other = try? await accessibility.pinFocused(inWindowOf: field),
              ReplacedField.isSuccessor(other, of: field, byName: byName),
              !forKey || (FieldFinder.isSearch(field) && FieldFinder.isSearch(other)) else { return nil }
        return other
    }

    private func logReplaced(_ field: ScreenElement) {
        logSink?.log(.info, category: "ActionExecutor", "field replaced by the page element=\(field.id.rawValue)")
    }

    /// Whether the keyboard focus is on `live`, by its own word or by its application's.
    ///
    /// The screen reading takes the focus from the element the application names, and some elements it names
    /// (a display, a whole area) never say so themselves; an application may also hand out another object for the
    /// same element on each request. So before giving the focus up, the application is asked again, and its answer
    /// counts only when it is the approved element by everything that identifies one, in the application in front.
    /// A password field never counts this way.
    private func holdsFocus(_ live: ScreenElement) async -> Bool {
        if live.isFocused { return true }
        guard let app = live.app, live.frame != nil, await isFrontmost(app),
              let named = try? await accessibility.focusedElementNow(in: app), named.frame != nil,
              !ObservationValuePolicy.isSecureSingleElement(named),
              !ObservationValuePolicy.isSecureSingleElement(live) else { return false }
        return ElementIdentity.mismatch(approved: live, live: named) == nil
    }

    /// Whether keys may go out for `live`: it holds the focus, or neither it nor what holds the focus now takes
    /// text, and both are in the same window of the application in front. An app that opens moves its focus from one
    /// part of its window to another (Calculator: a group, then a scroll area), and the keys go to the same place.
    /// With `sameElement`, only the element itself counts.
    private func takesKeys(_ live: ScreenElement, sameElement: Bool) async -> Bool {
        if await holdsFocus(live) { return true }
        guard !sameElement, !Self.takesText(live), let app = live.app, await isFrontmost(app),
              let beside = try? await accessibility.focusedElementBeside(live) else { return false }
        return !Self.takesText(beside)
    }

    /// Return, Enter, the space bar and the two delete keys act on whatever has the focus, modifiers or not.
    private static func actsOnFocus(_ combo: KeyCombo) -> Bool {
        ["return", "enter", "space", "delete", "forward-delete"].contains(combo.key.lowercased())
    }

    /// The start and the end of a text, asked for with the keys of other systems: Command or Control with Home or End. In a text of a Mac
    /// those only scroll, so the cursor stays where it was and what is typed next goes in there. The ones that move it have the arrows. A
    /// sheet, a list and a page take the others as they come, a shell goes to its marks with the arrows and the file manager opens what is
    /// selected. In a box with nothing in it the arrow may be for the last message sent. With no answer about the focus, nobody knows which it is.
    private func asThisMacTakesIt(_ combo: KeyCombo, in app: AppRef) async -> KeyCombo {
        #if os(Windows)
        // Control with Home or End is the way there, and with Shift the arrows would select a paragraph instead.
        return combo
        #else
        guard let arrow = ["home": "up", "end": "down"][combo.key], !combo.modifiers.isDisjoint(with: [.command, .control]),
              !combo.modifiers.contains(.option), !KnownApplications.isTerminal(app.bundleID), app.bundleID?.lowercased() != "com.apple.finder",
              let focused = await focusedNow(in: app), focused.role != .comboBox, Self.takesText(focused),
              focused.value?.contains(where: { !$0.isWhitespace }) == true, !Self.isOfACell(focused) else { return combo }
        return (try? KeyCombo(
            key: Self.movesWithHomeAndEnd(app) ? combo.key : arrow, modifiers: combo.modifiers.subtracting([.control]).union([.command]))) ?? combo
        #endif
    }

    /// Whether a box is where a cell of a sheet is written, called by its place: "B12", "Célula AA7".
    private static func isOfACell(_ box: ScreenElement) -> Bool {
        [box.title, box.label, box.help].contains { name in
            name?.split(separator: " ").last.map { $0.wholeMatch(of: /[A-Z]{1,3}[1-9][0-9]*/) != nil } == true
        }
    }

    private func focusedNow(in app: AppRef) async -> ScreenElement? { try? await accessibility.focusedElementNow(in: app) }

    /// Applications that move the cursor with Command and End, and do something else with the arrows: the next paragraph, the source of a name.
    private static func movesWithHomeAndEnd(_ app: AppRef) -> Bool {
        guard let id = app.bundleID?.lowercased() else { return false }
        return id == "com.microsoft.word" || id == "com.google.android.studio" || id.hasPrefix("com.jetbrains.")
    }

    private static func takesText(_ element: ScreenElement) -> Bool {
        [.textField, .textArea, .comboBox].contains(element.role)
            || ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(element.rawRole)
            || ObservationValuePolicy.isSecureSingleElement(element)
    }

    /// `pin` for the focus checks before keys, when the application may simply be busy.
    ///
    /// The reader reports a read the application did not answer in time as `VersaillesError.timeout`. Right
    /// after a group of keys that is usually the application still handling them, not a moved focus, and a
    /// read changes nothing on screen, so it is asked again, `unansweredFocusReads` times at most. Every other
    /// answer (another element, a moved focus, a vanished field) is final at once. When the application never
    /// answers, the step fails before any further key, with a reason that says so.
    private func pinAnswered(_ target: ScreenElement) async throws -> ScreenElement {
        var unanswered = 0
        while true {
            do {
                return try await accessibility.pin(target)
            } catch VersaillesError.timeout {
                unanswered += 1
                guard unanswered < Self.unansweredFocusReads else { throw TargetResolutionError.focusUnanswered(target.id) }
                try await clock.sleep(for: Self.unansweredFocusPause)
            }
        }
    }

    // MARK: Writing text

    /// Writes `text` at the focus the way the person chose: real fast typing, or the whole text at once.
    ///
    /// Text from the model reaches this point only after the safety check approved the step, and a secure
    /// field is refused there; the inserter refuses one again on its own. Keystrokes follow the keyboard focus
    /// wherever it goes, so `field` must have it before every group.
    /// With `byKeys` the text always goes as keys: it follows a shortcut, and the two arrive in order only by the same way.
    /// `replaces`: the text takes the place of what the field holds. `atOnce`: whole, whatever the person chose, when the field
    /// lets it. `takesAway`: some text is selected, and the first key takes it away. `lineBreak`: the key for a line break; with none, a
    /// text that has one is not typed. Returns the field that got the text: `field`, or the one the page put in its place.
    private func write(
        _ text: String, into field: ScreenElement, byKeys: Bool, replaces: Bool, atOnce: Bool, takesAway: Bool, lineBreak: KeyCombo?,
        context: StepContext
    ) async throws -> ScreenElement {
        guard !text.isEmpty else { return field }
        // R1: the safety check refuses it first; this holds for any caller that skipped it.
        guard !ControlCharacterPolicy.containsForbidden(text) else { throw TargetResolutionError.controlCharacter }
        // B: with no application known, a direct insertion would go to whatever has the focus system-wide.
        guard context.approvedTarget?.app != nil else { throw TargetResolutionError.noApplicationForField }

        // Any other control reads only the first character of a keyboard event, so it gets one event per character.
        let keys = Self.takesTextInBlocks(field) ? nil : Self.keysOneByOne(text, limit: typingPacing.insertThreshold)
        let plan: TypingPlan = if context.style.typingMode == .paste || atOnce {
            .insertAtOnce
        } else if let keys {
            .groups(keys, interval: max(Self.keyInterval, typingPacing.characterInterval))
        } else {
            TypingPlan.make(text, pacing: typingPacing)
        }

        if context.style.visibility == .foreground, let pointerGuide {
            // Only a drawing: the keys do not wait for it, and it is over before the cursor is removed.
            let center = context.approvedTarget?.frame?.center
            context.pointer.add(Task { await pointerGuide.beginTyping(near: center) })
        }

        switch plan {
        case let .groups(groups, interval):
            return try await typeGroups(
                groups, interval: interval > .zero ? interval : nil, into: field, replaces: replaces, takesAway: takesAway,
                lineBreak: lineBreak, context: context)

        case .insertAtOnce:
            inserting: if let textInserter, !byKeys {
                let focused = try await awaitFocus(field)
                try Task.checkCancellation()
                if Self.needsSelecting(focused, insteadOf: field, replaces: replaces) { break inserting }
                do {
                    await context.tracker.use(.accessibility)
                    try await textInserter.insert(text, in: context.approvedTarget?.app, into: focused)
                    await context.tracker.markEffectApplied()
                    return focused
                } catch TextInsertionError.notApplied {
                    // Nothing changed on screen, so writing it another way cannot duplicate it.
                } catch TextInsertionError.focusChanged {
                    // N7: the focus is on another element. Nothing was inserted, but keystrokes would follow
                    // the same focus, so the step stops here.
                    throw TargetResolutionError.focusMoved(field.id)
                } catch is CancellationError {
                    await context.tracker.markEffectApplied()
                    throw CancellationError()
                } catch VersaillesError.cancelled {
                    await context.tracker.markEffectApplied()
                    throw VersaillesError.cancelled
                }
            }
            // One burst, but every line break is a Return that can move the focus: the text after it is
            // checked like a group of its own.
            return try await typeGroups(
                keys ?? TypingPlan.splittingLineBreaks(text),
                interval: keys == nil ? nil : Self.keyInterval,
                into: field,
                replaces: replaces,
                takesAway: takesAway,
                lineBreak: lineBreak,
                context: context
            )
        }
    }

    // MARK: Replacing what a field holds

    /// Whether there may be something to replace: a text field, not known to be empty. A field that takes several lines is a
    /// document unless the router said it searches, and only what the router marked gets here.
    private static func holdsReplaceableText(_ field: ScreenElement) -> Bool {
        takesTextInBlocks(field) && field.value?.isEmpty != true
    }

    /// Whether what `focused` holds is still to be selected: the page put it in the place of `field`, which was.
    private static func needsSelecting(_ focused: ScreenElement, insteadOf field: ScreenElement, replaces: Bool) -> Bool {
        replaces && focused.id != field.id && holdsReplaceableText(focused)
    }

    /// Selects everything in `field`, so that the next text typed takes its place. The same checks as for any key come right
    /// before it: elsewhere the shortcut would select a page or a whole list.
    /// Returns the field where it was done.
    /// `isReplacement`: `field` is already the one the page put in the place of the approved one.
    private func selectAll(
        in field: ScreenElement, isReplacement: Bool = false, context: StepContext
    ) async throws -> ScreenElement {
        // B: `write` refuses it too, but that is after the shortcut.
        guard context.approvedTarget?.app != nil else { throw TargetResolutionError.noApplicationForField }
        try await bringTargetToFront(context.approvedTarget)
        let focused = try await awaitFocus(field, sameElement: true)
        // The step was judged on a field that looked empty, or on another field's text: nobody was asked about a text that
        // shows up now. Only a search on one line is typed over all the time.
        let seen = context.approvedTarget?.value
        let isAnotherText = (isReplacement || focused.id != field.id)
            && !ElementIdentity.isSameValue(seen, focused.value, approvedIsRedacted: true)
        if focused.value?.isEmpty == false, seen?.isEmpty == true || isAnotherText,
           !FieldFinder.isSearch(focused) || ExistingTextProtection.isMultiline(focused) {
            throw VersaillesError.invalidInput(ExistingTextProtection.unseenTextReason)
        }
        try await requireFront(context.approvedTarget)
        try Task.checkCancellation()
        await context.tracker.use(.keys)
        try await input.execute(.press(Self.selectAllKey))
        await context.tracker.markEffectApplied()
        return focused
    }

    // MARK: Where the text goes

    /// Puts the cursor of `field` where `placement` says. When the application does not let that be done, or does not say what is
    /// selected, the text goes below everything: typing takes the place of a selection, and only the assistant's own may go.
    private func makePlace(_ placement: TextPlacement, in field: ScreenElement, context: StepContext) async throws -> TextSelection {
        if case .beside = placement {
            // The cursor stays where it is, so nothing has to be made sure of: with no answer it is typed like any dictation.
            guard let place = try? await accessibility.place(placement, in: field) else { return TextSelection(range: 0..<0, before: "", foundText: false) }
            await context.tracker.typesFrom(place.range.lowerBound)
            return place
        }
        let focused = try await fieldInFront(field, context: context)
        if let place = try? await accessibility.place(placement, in: focused) {
            await context.tracker.foundItsText(place.foundText)
            await context.tracker.typesFrom(place.range.lowerBound)
            return place
        }
        try await requireFront(context.approvedTarget)
        try Task.checkCancellation()
        await context.tracker.foundItsText(false)
        // With nobody to say what is selected, a key that moves the cursor is what keeps it. An editor may hold a text and tell of none.
        if placement == .atTop {
            await context.tracker.use(.keys)
            try await input.execute(.press(Self.documentStartKey))
            await context.tracker.markEffectApplied()
            return TextSelection(range: 0..<0, before: "", after: focused.value?.isEmpty == true ? "" : "\n", foundText: true)
        }
        guard focused.value?.isEmpty != true else { return TextSelection(range: 0..<0, before: "", foundText: false) }
        await context.tracker.use(.keys)
        try await input.execute(.press(Self.documentEndKey))
        await context.tracker.markEffectApplied()
        let isNew = switch placement { case .ownLine, .unlessThere, .afterSelected, .apart, .atEnd: true; case .replacing, .instead, .after, .beside, .atTop, .cursor: false }
        return TextSelection(range: 0..<0, before: isNew ? "\n" : "\n\n", foundText: false)
    }

    /// Whether a line break typed in `field` is a new line, and not the key that sends.
    private static func isTall(_ field: ScreenElement) -> Bool { (field.frame?.size.height ?? 0) >= RiskClassifier.tallBox }

    /// `value` in the place of `old`, which the field holds, as it is typed: a value set by accessibility is not brought back by Command-Z in
    /// every editor. False: this one takes nothing but a whole value, or only keys, and one of them may send the text.
    private func retype(
        _ value: String, insteadOf old: String, in elementID: ElementID, readsBackText: Bool, context: StepContext
    ) async throws -> Bool {
        guard !ControlCharacterPolicy.containsForbidden(value) else { throw TargetResolutionError.controlCharacter }
        let field = try await focusTarget(.element(elementID), context: context)
        try Task.checkCancellation()
        // The gate was shown a whole value, and no key: only the one that got the lines there is known to break them.
        let lineBreak = [old, field.value ?? ""].contains(where: Self.hasLines) ? Self.softReturnKey : nil
        let written: ScreenElement
        var wasSelected: TextPlacement?
        do {
            guard let change = try await placeChange(from: old, to: value, in: field, breaksLines: lineBreak != nil, context: context) else { return true }
            wasSelected = change.wasSelected
            written = try await write(
                change.text, into: field, byKeys: change.isAll, replaces: false, atOnce: !change.isAll, takesAway: true, lineBreak: lineBreak, context: context)
            if let cursor = change.cursor { await putBack(cursor, in: written) }
        } catch TargetResolutionError.lineBreakMaySend {
            if let wasSelected { _ = try? await accessibility.place(wasSelected, in: field) }
            return false
        }
        if readsBackText { await context.tracker.setWrittenField(try await confirmWritten(value, into: written, before: field.value, typed: true)) }
        return true
    }

    /// With the keys, for Command-Z to bring it back.
    private func eraseAll(in elementID: ElementID, context: StepContext) async throws {
        let field = try await selectAll(in: try await focusTarget(.element(elementID), context: context), context: context)
        _ = try await confirmFocus(field, sameElement: true)
        try await requireFront(context.approvedTarget)
        try Task.checkCancellation()
        try await input.execute(.press(Self.deleteKey))
        await context.tracker.markEffectApplied()
    }

    /// Selects what `new` changes in `old`, which the person wrote, for that alone to be typed over (`TextChange.difference`). `isAll`: the
    /// application selects nothing it is asked to, and all that the field holds was selected with the keyboard. Nil: nothing changes. What
    /// is there now has to be what the person asked to be another. `breaksLines`: a key is known that only breaks the line there. With
    /// none, a new line can only go in with all of the text at once, and `wasSelected` is what to select again when it does not.
    private func placeChange(
        from old: String, to new: String, in field: ScreenElement, breaksLines: Bool, context: StepContext
    ) async throws -> (text: String, isAll: Bool, cursor: CursorLeft?, wasSelected: TextPlacement?)? {
        guard let change = TextChange.difference(from: old, to: new) else { return nil }
        let focused = try await fieldInFront(field, context: context)
        let value = focused.value ?? "", selected = await accessibility.selectedRange(in: focused, holding: value)
        var wasSelected: TextPlacement?
        if !breaksLines, change.text.contains(where: \.isNewline) {
            guard let selected, let back = TextPlacement.back(to: selected, in: value) else { throw TargetResolutionError.lineBreakMaySend }
            wasSelected = back
        }
        if let place = try? await accessibility.place(.instead(of: old, only: change.range), in: focused) {
            guard place.foundText else { throw VersaillesError.invalidInput(ExistingTextProtection.unseenTextReason) }
            await context.tracker.foundItsText(true)
            await context.tracker.typesFrom(place.range.lowerBound - change.range.lowerBound)
            let cursor = selected.flatMap { CursorLeft(at: $0.upperBound, in: value, typing: change.text, over: place.range) }
            return (change.text, false, cursor, wasSelected)
        }
        guard focused.value.map({ TextPlacement.isAll(old, of: $0) }) == true else {
            throw VersaillesError.invalidInput(ExistingTextProtection.unseenTextReason)
        }
        guard breaksLines || !new.contains(where: \.isNewline) else { throw TargetResolutionError.lineBreakMaySend }
        _ = try await selectAll(in: focused, context: context)
        await context.tracker.foundItsText(true)
        return (new, true, nil, nil)
    }

    /// Where the person had the cursor, once some of the text around it is another.
    private struct CursorLeft {
        var place: Int, whole: String

        /// Nil when typing `text` over `range` of `value` leaves it there by itself.
        init?(at cursor: Int, in value: String, typing text: String, over range: Range<Int>) {
            var units = Array(value.utf16)
            guard range.upperBound <= units.count, cursor <= units.count else { return nil }
            let end = range.lowerBound + text.utf16.count
            place = cursor >= range.upperBound ? cursor - range.upperBound + end : min(cursor, range.lowerBound)
            units.replaceSubrange(range, with: Array(text.utf16))
            whole = String(decoding: units, as: UTF16.self)
            if place == end || cursor > range.lowerBound && cursor < range.upperBound { return nil }
        }
    }

    /// What they type next goes where they were writing, and not in the middle of the text. Only once all of the change is there: keys still
    /// on their way would fall where the cursor goes.
    private func putBack(_ cursor: CursorLeft, in field: ScreenElement) async {
        guard let live = try? await accessibility.pin(field), live.value.map({ TextPlacement.isAll(cursor.whole, of: $0) }) == true else { return }
        _ = try? await accessibility.place(.cursor(cursor.place), in: live)
    }

    /// Whether there is a line break between two words of `text`.
    private static func hasLines(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).contains(where: \.isNewline)
    }

    /// The approved field, with the focus and its application in front, before anything is selected in it.
    private func fieldInFront(_ field: ScreenElement, context: StepContext) async throws -> ScreenElement {
        guard context.approvedTarget?.app != nil else { throw TargetResolutionError.noApplicationForField }
        try await bringTargetToFront(context.approvedTarget)
        let focused = try await awaitFocus(field, sameElement: true)
        await context.tracker.use(.accessibility)
        return focused
    }

    // MARK: Typing outside a text field

    /// The wait between two keys sent to something that is not a text field. A text field needs none.
    ///
    /// Not measured yet: Calculator took 47*12= key by key and showed 564 (21/12/2026), but with whole steps in
    /// between. This is `TypingPacing.minimumInterval`, the shortest wait the paced typing already uses.
    static let keyInterval = Duration.milliseconds(10)

    /// Whether `field` is a text field, which takes a whole block from one keyboard event.
    static func takesTextInBlocks(_ field: ScreenElement) -> Bool {
        [ElementRole.textField, .textArea, .comboBox].contains(field.role)
            || WrittenTextCheck.textRawRoles.contains(field.rawRole)
    }

    /// `text` as one key per visible character; nil past `limit` characters. Nobody types that much into a
    /// calculator: it is an editor whose role is not a text field's, and it keeps the blocks.
    ///
    /// A sum loses its spaces and gets the signs a keyboard has: × ÷ − are on no key.
    static func keysOneByOne(_ text: String, limit: Int) -> [String]? {
        let characters = Array(text.precomposedStringWithCanonicalMapping)
        guard characters.count <= limit else { return nil }
        return (sumKeys(characters) ?? characters).map { String($0) }
    }

    /// The keys of an arithmetic sum, nil for any other text (a phone or a card number has no sign of a sum). A line
    /// break stays: it is the Return key, which gives the result too.
    private static func sumKeys(_ characters: [Character]) -> [Character]? {
        let keys: [Character] = characters.filter { !$0.isWhitespace || $0.isNewline }.map {
            switch $0 {
            case "×": "*"
            case "÷": "/"
            case "−": "-"
            default: $0
            }
        }
        guard keys.allSatisfy({ $0.isNewline || "0123456789+-*/=().,%".contains($0) }),
              keys.contains(where: { "0123456789".contains($0) }),
              keys.contains(where: { "+*/=".contains($0) }) else { return nil }
        return keys
    }

    // MARK: Reading the text back (N3)

    /// The pause before the field is read again, and before the second reading when keys may still be on their way.
    /// Both together stay within 150 ms; the reader's own reading is short too.
    static let writtenTextPause = Duration.milliseconds(60)

    /// Why a step that wrote text failed when the text was not in the field right after (N3).
    static let textNotKeptReason = "The text did not stay in the field: it was empty or unchanged right after writing"

    /// The click was not sent because something else is drawn where it would land.
    static func isCovered(_ reason: String) -> Bool { reason.hasPrefix(coveredReason) }
    private static let coveredReason = "Approved element is covered at the click position"
    /// The same, by another window: the pointer over the target would bring nothing back.
    static func isUnderWindow(_ reason: String) -> Bool { reason.hasPrefix(coveredReason + byWindow) }
    private static let byWindow = " by another window"
    /// The same, on a progress bar that the pointer, its own steps and the keyboard did not move either.
    static func isOutOfReach(_ reason: String) -> Bool { reason.hasPrefix(coveredReason + everyWayTried) }
    private static let everyWayTried = ", and nothing else moved the bar"

    /// Whether `reason` is the failure of `confirmWritten`.
    static func isTextNotKept(_ reason: String) -> Bool {
        reason.hasPrefix(textNotKeptReason)
    }

    /// The place a window could not be put in, when `reason` says that there is no command for it.
    static func windowNotPlaced(_ reason: String) -> WindowHalf? { WindowHalf.allCases.first { noWindowCommandReason($0) == reason } }
    private static func noWindowCommandReason(_ half: WindowHalf) -> String { "The Window menu has no command for the \(half) half of the screen" }

    /// Reads the field once more right after writing into it (N3): the step fails when the text is not
    /// there. From a retest: a field that loses the focus and clears itself got "Pronto" with nothing in it.
    ///
    /// Only text fields are read, never a secure one or one that shows its value masked (`WrittenTextCheck`). A
    /// reader that cannot read the field again, or a reading that fails, changes nothing: the step stays as it was.
    /// After `type`, keys may still be on their way when the field is still focused and unchanged, so it is read
    /// one more time, after the same short pause; a field that lost the focus is final at once.
    ///
    /// A page may have put another field in the place of this one, which is then empty or gone: the text is looked for in
    /// the field with the focus too (`ReplacedField`). Returns the field the text was seen in, nil when it was not seen.
    private func confirmWritten(
        _ text: String, into field: ScreenElement, before: String?, typed: Bool
    ) async throws -> ScreenElement? {
        guard accessibility.readsWrittenFields,
              WrittenTextCheck.shouldRead(text: text, field: field, typed: typed, on: system) else { return nil }
        let attempts = typed ? 2 : 1
        for attempt in 1...attempts {
            try await clock.sleep(for: Self.writtenTextPause)
            try Task.checkCancellation()
            let reading: WrittenFieldReading
            do {
                reading = try await accessibility.readWrittenField(field)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                logSink?.log(.info, category: "ActionExecutor", "written text not read back element=\(field.id.rawValue)")
                return nil
            }
            guard case let .read(answer, isFocused) = reading else { return nil }
            let value = typed && WrittenTextCheck.tellsNothing(field, now: answer) ? nil : answer
            let lost: Bool
            if let value {
                lost = WrittenTextCheck.isLost(written: text, before: before, now: value)
            } else {
                // Nothing to compare: after `type`, a field without the focus is where the keys did not stay.
                lost = typed && !isFocused
            }
            guard lost else {
                guard isFocused, ReplacedField.holds(text, value: value) else { return nil }
                var written = field
                written.value = value
                written.isFocused = true
                return written
            }
            var isReplaced = false
            // A field that still holds what it held is the one on screen, unless it is gone.
            let mayBeReplaced = WrittenTextCheck.folded(value ?? "").isEmpty ? true : await hasLeft(field)
            if mayBeReplaced, !isFocused || attempt == attempts, let other = await successor(of: field, byName: true) {
                if ReplacedField.holds(text, other) {
                    logReplaced(field)
                    return other
                }
                isReplaced = other.id != field.id
            }
            if typed, isFocused || isReplaced, attempt == 1 { continue }
            logSink?.log(.info, category: "ActionExecutor",
                         "written text not kept element=\(field.id.rawValue) focused=\(isFocused) typed=\(typed)")
            throw TargetResolutionError.textNotKept(field.id)
        }
        return nil
    }

    public func textLeft(
        of typed: String, with earlier: String?, in field: ScreenElement, allowing corrections: TypedText.Corrections
    ) async -> TextLeft? {
        var live = field, readings = 1
        // The last words may still be on their way.
        if case .justTyped = corrections { readings = 3 }
        for attempt in 0..<readings {
            if attempt > 0, (try? await clock.sleep(for: Self.writtenTextPause)) == nil { return nil }
            do { live = try await accessibility.pin(live) } catch VersaillesError.timeout { continue } catch { return nil }
            // Nothing in it: the text was sent, and does not come back.
            guard !ObservationValuePolicy.isSecureSingleElement(live), !WrittenFieldReading.isMasked(live.value),
                  let value = live.value, !value.allSatisfy(\.isWhitespace) else { return nil }
            var place = TypedText.place(of: typed, in: value, allowing: corrections)
            if place == nil, readings > 1, let cursor = await accessibility.selectedRange(in: live, holding: value)?.upperBound {
                place = TypedText.place(of: typed, in: value, allowing: corrections, cursor: cursor)
            }
            guard let place else { continue }
            let whole = earlier.map { TypedText.whole(of: place, with: $0, in: value) } ?? place
            return TextLeft(whole: String(decoding: Array(value.utf16)[whole], as: UTF16.self), start: whole.lowerBound, isMoreOfAnother: whole != place)
        }
        return nil
    }

    public func text(in field: ScreenElement) async -> FieldText? {
        guard let live = try? await accessibility.pin(field), !ObservationValuePolicy.isSecureSingleElement(live),
              !WrittenFieldReading.isMasked(live.value), let value = live.value else { return nil }
        return FieldText(whole: value, selected: await accessibility.selectedRange(in: live, holding: value))
    }

    public func selectAgain(_ before: FieldText, in field: ScreenElement) async {
        guard let selected = before.selected, let live = try? await accessibility.pin(field), live.value == before.whole,
              let place = selected.isEmpty ? .cursor(selected.lowerBound) : TextPlacement.back(to: selected, in: before.whole) else { return }
        _ = try? await accessibility.place(place, in: live)
    }

    private func hasLeft(_ field: ScreenElement) async -> Bool {
        do {
            _ = try await accessibility.pin(field)
            return false
        } catch {
            return Self.isGone(error)
        }
    }

    /// Sends `groups` in order, `interval` apart, as `sendGroups` does, once the field is in front and has the focus.
    ///
    /// Typing over a text (`takesAway`) ends whole: the first key took the old one away, so a "stop" that comes after it waits for the
    /// last one, which is a moment later. New text, which takes nothing away, stops where it is.
    private func typeGroups(
        _ groups: [String],
        interval: Duration?,
        into field: ScreenElement,
        replaces: Bool,
        takesAway: Bool,
        lineBreak: KeyCombo?,
        context: StepContext
    ) async throws -> ScreenElement {
        guard lineBreak != nil || !groups.contains(where: { $0.contains(where: \.isNewline) }) else { throw TargetResolutionError.lineBreakMaySend }
        let lineBreak = lineBreak ?? Self.softReturnKey
        try await bringTargetToFront(context.approvedTarget)
        // A space or a line break typed on a button presses it.
        let acts = groups.contains { $0.contains(where: \.isWhitespace) }
        var focused = try await awaitFocus(field, sameElement: acts), takesAway = takesAway
        if Self.needsSelecting(focused, insteadOf: field, replaces: replaces) {
            focused = try await selectAll(in: focused, isReplacement: true, context: context)
            takesAway = true
        }
        // What the person selected themselves goes away as well. A text that goes out in one event has no middle to stop in.
        if !takesAway, groups.reduce(0, { $0 + $1.utf16.count }) > typingPacing.maxGroupUTF16Units, let value = focused.value, !value.isEmpty,
           let selected = await accessibility.selectedRange(in: focused, holding: value), !selected.isEmpty { takesAway = true }
        await context.tracker.use(.keys)
        guard takesAway else {
            return try await sendGroups(groups, interval: interval, into: focused, sameElement: acts, takesAway: false, lineBreak: lineBreak, context: context)
        }
        try await requireFront(context.approvedTarget)
        // Marked before the last look at a stop: one that comes later finds the change going on, and waits for it.
        interruptSession.beginChange()
        defer { interruptSession.endChange() }
        try Task.checkCancellation()
        // Checked at every block, however long a line is, to stop right where the focus leaves it.
        let groups = interval == nil ? TypingPlan.checkedBlocks(groups.joined(), pacing: typingPacing) : groups
        // Of its own, since what is cancelled is the task that waits for it. The driver looks at that too, between two blocks.
        let change = Task { [focused] in
            try await sendGroups(groups, interval: interval, into: focused, sameElement: acts, takesAway: true, lineBreak: lineBreak, context: context)
        }
        return try await change.value
    }

    /// Before each group, the last checks are that `field` still has the focus and its application is still in front; if not, the step
    /// stops where it is, and what was sent is not sent again. With `takesAway`, that leaves half of a change there, and says so.
    private func sendGroups(
        _ groups: [String], interval: Duration?, into field: ScreenElement, sameElement: Bool, takesAway: Bool, lineBreak: KeyCombo,
        context: StepContext
    ) async throws -> ScreenElement {
        var focused = field
        for (index, group) in groups.enumerated() {
            do {
                if index > 0 {
                    if let interval { try await clock.sleep(for: interval) }
                    // Checked against its previous state, so a field that grows with the text stays the same one.
                    focused = try await confirmFocus(focused, sameElement: sameElement, justTyped: true)
                }
                try await requireFront(context.approvedTarget)
                try Task.checkCancellation()
                try await sendKeys(group, lineBreak: lineBreak, tracker: context.tracker)
            } catch where takesAway && index > 0 {
                await context.tracker.stopHalfway()
                throw TargetResolutionError.stoppedHalfway(Self.describe(error))
            }
        }
        return focused
    }

    /// One keyboard burst. Cancellation during it counts as applied: the driver may have posted some of it.
    ///
    /// A line break goes out as the Return key, not as a Unicode character: fields and chats act on the key. Where that would send the
    /// person's own text, `lineBreak` is another one.
    /// A Tab goes out as the Tab key, which a note writes as text and a form uses to move to the next field.
    private func sendKeys(_ text: String, lineBreak: KeyCombo, tracker: StepMetadataTracker) async throws {
        do {
            for piece in TypingPlan.splittingLineBreaks(text) {
                try Task.checkCancellation()
                if TypingPlan.isLineBreak(piece) {
                    try await input.execute(.press(lineBreak))
                } else if TypingPlan.isTab(piece) {
                    try await input.execute(.press(Self.tabKey))
                } else {
                    try await input.execute(.typeText(piece))
                }
                await tracker.markEffectApplied()
            }
        } catch is CancellationError {
            await tracker.markEffectApplied()
            throw CancellationError()
        } catch VersaillesError.cancelled {
            await tracker.markEffectApplied()
            throw VersaillesError.cancelled
        }
    }

    // swiftlint:disable:next force_try
    private static let returnKey = try! KeyCombo(key: "return")
    // swiftlint:disable:next force_try
    private static let softReturnKey = try! KeyCombo(key: "return", modifiers: [.shift])
    // swiftlint:disable:next force_try
    private static let selectAllKey = try! KeyCombo(key: "a", modifiers: [.command])
    // swiftlint:disable:next force_try
    private static let documentEndKey = try! KeyCombo(key: "down", modifiers: [.command])
    // swiftlint:disable:next force_try
    private static let documentStartKey = try! KeyCombo(key: "up", modifiers: [.command])
    // swiftlint:disable:next force_try
    private static let deleteKey = try! KeyCombo(key: "delete")
    // swiftlint:disable:next force_try
    private static let tabKey = try! KeyCombo(key: "tab")
    // swiftlint:disable:next force_try
    private static let escapeKey = try! KeyCombo(key: "escape")

    /// Why text with a control character is refused (R1), for the journal and the planner.
    static let controlCharacterReason =
        "Text contains a control character that could act as a key, so nothing was typed"

    // MARK: Resolving approved elements

    /// Where to act, and the approved element that has to be there (nil when none was seen at the point).
    private func resolvePoint(
        for target: ActionTarget,
        approvedTarget: ScreenElement?
    ) async throws -> (Point, ScreenElement?) {
        switch target {
        case let .point(point):
            return (point, approvedTarget)
        case let .element(elementID):
            let element = try await pinEnabledElement(elementID, approvedTarget: approvedTarget)
            guard let frame = element.frame else {
                throw TargetResolutionError.missingFrame(elementID)
            }
            return (frame.center, element)
        case .focused:
            let element = try await pinFocusedElement(approvedTarget)
            guard let frame = element.frame else {
                throw TargetResolutionError.missingFrame(approvedTarget?.id ?? element.id)
            }
            return (frame.center, element)
        }
    }

    /// Returns the live handle of the element the safety check approved, without a new tree reading.
    private func pinElement(_ id: ElementID, approvedTarget: ScreenElement?) async throws -> ScreenElement {
        guard let approvedTarget, approvedTarget.id == id else {
            throw TargetResolutionError.targetNotApproved(id)
        }
        return try await accessibility.pin(approvedTarget)
    }

    /// Fails unless what is about to be deleted is still what was judged: the line still says what it said and, for what takes whatever is chosen,
    /// that line is chosen, with no other. Only those few elements are asked.
    private func requireSame(_ item: AskedDeletion.Item) async throws {
        if let list = item.list {
            let isInSight = item.firstText == nil
            switch await accessibility.selection(in: list) {
            case let .items(count, first)?:
                // A list that says nothing is chosen, with a line that is, speaks of something else.
                guard count == item.count || count == 0 && isInSight, isInSight || ElementIdentity.isSameValue(item.firstText, first, approvedIsRedacted: true) else {
                    throw ApprovedElementError.changed(list.id, attribute: "selection")
                }
            default:
                guard isInSight else { throw ApprovedElementError.changed(list.id, attribute: "selection") }
            }
        }
        if let line = item.line {
            guard try await accessibility.pin(line).isSelected else { throw ApprovedElementError.changed(line.id, attribute: "selection") }
        }
        var changed = 0
        for (place, text) in item.texts.enumerated() {
            if let live = try? await accessibility.pin(text), ElementIdentity.isSameValue(text.value, live.value, approvedIsRedacted: true) { continue }
            changed += 1
            guard place > 0, changed <= item.mayChange else { throw ApprovedElementError.changed(text.id, attribute: "text of the item") }
        }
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
        guard await holdsFocus(element) else {
            throw TargetResolutionError.focusMoved(approvedTarget.id)
        }
        return element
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
            case let .covered(id):
                return "\(coveredReason): \(id.rawValue)"
            }
        }
        if let resolutionError = error as? TargetResolutionError {
            switch resolutionError {
            case let .underWindow(id, _):
                return "\(coveredReason)\(byWindow): \(id.rawValue)"
            case let .barOutOfReach(id):
                return "\(coveredReason)\(everyWayTried): \(id.rawValue)"
            case let .targetNotApproved(id):
                return "Element was not approved for this action: \(id.rawValue)"
            case let .clickNotSent(id, action, reason):
                return "\(action) failed (\(reason)) and a real click was not allowed in its place: \(id.rawValue)"
            case let .focusMoved(id):
                return "Keyboard focus left the approved element: \(id.rawValue)"
            case .seekUnconfirmed:
                return "The progress bar did not move to the asked time"
            case let .elementDisabled(id):
                return "Element is disabled: \(id.rawValue)"
            case .noFocusedElement:
                return "No focused element available"
            case .noApprovedApplication:
                return "No application known to be in front"
            case .noApplicationForField:
                return "No application known for the approved field"
            case .secureFieldAtPoint:
                return "Refusing to act on a secure field that was not part of the approval"
            case let .missingFrame(id):
                return "Element has no screen frame: \(id.rawValue)"
            case let .appNotInFront(name):
                return "Could not bring \(name) to the front"
            case let .appLeftFront(name):
                return "\(name) is no longer in front, so nothing more was sent"
            case let .pressUnconfirmed(id):
                return "Press did not answer in time and may have worked: \(id.rawValue)"
            case let .actionUnconfirmed(id, action):
                return "\(action) was sent without a clear answer and may have worked: \(id.rawValue)"
            case let .actionNotSent(id, action):
                return "\(action) was not sent because the application did not answer; nothing was done: \(id.rawValue)"
            case .controlCharacter:
                return controlCharacterReason
            case let .focusUnanswered(id):
                return "The application did not answer whether \(id.rawValue) still has the focus, so nothing more was typed"
            case let .textNotKept(id):
                return "\(textNotKeptReason): \(id.rawValue)"
            case let .noWindowCommand(half):
                return noWindowCommandReason(half)
            case let .stoppedHalfway(reason):
                return "Stopped halfway through a change of text: \(reason)"
            case .lineBreakMaySend:
                return ExistingTextProtection.lineBreakReason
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

// MARK: - Click route

/// Which way a click reached the screen, and why: the rule for when the real mouse may stand in for the
/// accessibility press, and the log line that says which one was used (`click path=ax|mouse|none reason=…`).
///
/// The rule: a left single click goes by accessibility when the element offers the action. The real mouse is used
/// only when (1) the element offers no accessibility press, or the click is not one (right button, double click),
/// or the element refused the press itself (`VersaillesError.unsupported`); and (2) the element is the one the
/// safety check approved; and (3) the click point lies inside its frame, and the hit test right before the click
/// still reaches it there, in its own window, with no other application's window over it. Any other failure of the
/// press (a timeout, an unclear answer, no answer, no permission, an unknown error) never turns into a real click:
/// it is reported and nothing more is sent.
enum ClickRoute: Equatable, Sendable {
    enum MouseReason: String, Sendable {
        /// The element has no accessibility press.
        case noAccessibilityAction = "no-ax-action"
        /// A right click or a double click, which accessibility has no press for.
        case buttonOrCount = "button-or-count"
        /// The element refused the press.
        case refused = "ax-refused"
        /// The target is a point, not an element.
        case pointTarget = "point-target"
    }

    enum FailureReason: String, Sendable {
        case timeout = "ax-timeout"
        case unconfirmed = "ax-unconfirmed"
        case notSent = "ax-not-sent"
        case failed = "ax-failed"
    }

    case ax
    /// A list row selected through accessibility instead of clicked (M14).
    case axSelect
    case mouse(MouseReason)
    /// The press failed and no real click was sent in its place.
    case none(FailureReason)

    var logLine: String {
        switch self {
        case .ax: "path=ax reason=ax-press"
        case .axSelect: "path=ax reason=ax-select"
        case let .mouse(reason): "path=mouse reason=\(reason.rawValue)"
        case let .none(reason): "path=none reason=\(reason.rawValue)"
        }
    }

    /// Where the real mouse may click `element`: the centre of its frame, provided it is the approved element
    /// and the point lies inside a frame that has an area. Throws otherwise, and nothing is clicked.
    static func mousePoint(
        for element: ScreenElement,
        approvedID: ElementID,
        approvedTarget: ScreenElement?
    ) throws -> Point {
        guard let approvedTarget, approvedTarget.id == approvedID else {
            throw TargetResolutionError.targetNotApproved(approvedID)
        }
        guard let frame = element.frame, frame.size.width > 0, frame.size.height > 0 else {
            throw TargetResolutionError.missingFrame(approvedID)
        }
        let point = frame.center
        guard frame.contains(point) else {
            throw TargetResolutionError.missingFrame(approvedID)
        }
        return point
    }
}

// MARK: - Drag path

/// The moves of a drag: small steps from the press to the drop instead of one jump.
public enum DragPath {
    /// The wait after the button goes down, before the first move: apps start a drag on a press that rests.
    public static let pauseAfterPress = Duration.milliseconds(30)
    /// The wait after each move.
    public static let stepInterval = Duration.milliseconds(8)
    /// About one move every 16 points, between 6 and 24 moves.
    static let pointsPerStep = 16.0
    static let minimumSteps = 6
    static let maximumSteps = 24

    /// The points the pointer passes through after the press, evenly spaced, the destination last.
    public static func points(from start: Point, to end: Point) -> [Point] {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let distance = (dx * dx + dy * dy).squareRoot()
        guard distance.isFinite else { return [end] }
        let steps = min(maximumSteps, max(minimumSteps, Int((distance / pointsPerStep).rounded(.up))))
        return (1...steps).map { index in
            if index == steps { return end }
            let fraction = Double(index) / Double(steps)
            return Point(x: start.x + dx * fraction, y: start.y + dy * fraction)
        }
    }
}

// MARK: - Drawn cursor

/// The drawn cursor on its way to a point, travelling in its own task while the step goes on.
final class PointerTrip: @unchecked Sendable {
    private let lock = NSLock()
    private var arrived = false
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var task: Task<Void, Never>?

    init(guide: any PointerGuide, point: Point, pulse: Bool) {
        let task = Task { [weak self] in
            await guide.travel(to: point)
            if pulse, !Task.isCancelled { await guide.click() }
            self?.arrive()
        }
        lock.withLock { self.task = task }
    }

    var hasArrived: Bool { lock.withLock { arrived } }

    /// Returns once the cursor has arrived, or after `cap` on `clock`, whichever comes first.
    func arrival(within cap: Duration, clock: any Clock<Duration>) async {
        let id = UUID()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let waiting = lock.withLock { () -> Bool in
                guard !arrived else { return false }
                waiters[id] = continuation
                return true
            }
            guard waiting else { continuation.resume(); return }
            Task { [weak self] in
                try? await clock.sleep(for: cap)
                self?.resume(id)
            }
        }
    }

    /// Waits for the whole trip, the pulse included.
    func settle() async {
        let task = lock.withLock { self.task }
        await task?.value
    }

    /// Cuts the trip short: the drawn cursor stops where it is.
    func cancel() {
        lock.withLock { task }?.cancel()
    }

    private func arrive() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            arrived = true
            defer { waiters.removeAll() }
            return Array(waiters.values)
        }
        waiting.forEach { $0.resume() }
    }

    private func resume(_ id: UUID) {
        lock.withLock { waiters.removeValue(forKey: id) }?.resume()
    }
}

/// The trips of the drawn cursor started during one step, settled before the cursor is removed.
final class StepPointer: @unchecked Sendable {
    private let lock = NSLock()
    private var trips: [PointerTrip] = []
    private var drawings: [Task<Void, Never>] = []

    @discardableResult
    func start(guide: any PointerGuide, point: Point, pulse: Bool) -> PointerTrip {
        lock.withLock { trips.last }?.cancel()
        let trip = PointerTrip(guide: guide, point: point, pulse: pulse)
        lock.withLock { trips.append(trip) }
        return trip
    }

    func add(_ drawing: Task<Void, Never>) { lock.withLock { drawings.append(drawing) } }

    func settle() async {
        for trip in lock.withLock({ trips }) { await trip.settle() }
        for drawing in lock.withLock({ drawings }) { await drawing.value }
    }

    func cancel() {
        lock.withLock { trips }.forEach { $0.cancel() }
    }
}

/// The drawn cursor of a request's last step, ending its trip after the step came back.
public final class PointerTrail: @unchecked Sendable {
    private let lock = NSLock()
    private var endings: Set<Task<Void, Never>> = []

    public init() {}

    func follow(_ pointer: StepPointer, guide: (any PointerGuide)?) {
        guard let guide else { return }
        let task = Task {
            await withTaskCancellationHandler {
                await pointer.settle()
            } onCancel: {
                pointer.cancel()
            }
            if !Task.isCancelled { await guide.waitForClickPulse() }
            await guide.finish()
        }
        _ = lock.withLock { endings.insert(task) }
    }

    /// Returns once the cursor is off the screen; at once when there is none.
    func end() async {
        while let task = lock.withLock({ endings.first }) {
            task.cancel()
            await task.value
            _ = lock.withLock { endings.remove(task) }
        }
    }
}
