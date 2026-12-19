import CoreGraphics
import Foundation
import os
import VersaillesCore
import VersaillesPlatform

/// A real user input event on the Mac driver variant, carrying the global mouse-down position.
///
/// The portable `UserInputEvent` (VersaillesPlatform) has no payload for clicks; this variant
/// exists so callers that must know *where* the user clicked (e.g. the session bridge that
/// replaces `SessionMouseDown`) never have to pair two streams by arrival order.
public enum MacUserInputEvent: Hashable, Sendable {
    case escapePressed(Date)
    case mouseMoved
    /// Mouse button pressed by the user; `point` is the global location of the `CGEvent`
    /// itself, in points (top-left origin, y down — the `CGEvent.location` convention).
    case mouseClicked(point: Point)
    case keyPressed

    /// The portable equivalent event, for bridges that only need the interruption signal.
    public var portable: UserInputEvent {
        switch self {
        case let .escapePressed(date): .escapePressed(date)
        case .mouseMoved: .mouseMoved
        case .mouseClicked: .mouseClicked
        case .keyPressed: .keyPressed
        }
    }
}

/// Injects synthetic mouse, keyboard and scroll events via `CGEvent` and monitors real user input.
///
/// Synthetic events are stamped with `agentTag` in `CGEventField.eventSourceUserData` using a
/// private `CGEventSource` so the listen-only `CGEventTap` filters them out of `userActivity`.
public final class CGEventInputDriver: InputDriver, @unchecked Sendable {
    public let agentTag: Int64
    public let classifier: CGUserInputClassifier

    private let lifecycleCondition = NSCondition()
    private var lifecycleState = TapLifecycleState()
    private let activeTapPort = OSAllocatedUnfairLock<UncheckedBox<CFMachPort?> >(initialState: UncheckedBox(value: nil))
    private let monitorStatus = OSAllocatedUnfairLock<VersaillesError?>(initialState: nil)
    /// Combined subscriber gate (item B, rodada 5): the shared tap starts on the first
    /// subscriber of either hub and stops only when the last subscriber of EITHER hub leaves.
    /// Previously each hub called `stopMonitoring` on its own last removal, killing the tap
    /// under the surviving hub's subscribers.
    lazy var tapSubscriptionGate: TapSubscriptionGate = TapSubscriptionGate(
        onStart: { [weak self] in
            _ = self?.startMonitoring()
        },
        onStop: { [weak self] in
            self?.stopMonitoring()
        }
    )

    private lazy var activityHub: UserActivityHub = {
        let hub = UserActivityHub()
        hub.tapGate = tapSubscriptionGate
        hub.onFinishAll = { [weak self] in self?.tapSubscriptionGate.hubEmptied(isMac: false) }
        return hub
    }()

    /// Broadcast hub for the Mac variant stream. Shares the tap lifecycle with `activityHub`
    /// through `tapSubscriptionGate` (combined count, qualquer hub): the biblical rule became
    /// "tap stops only when the last subscriber of EITHER hub leaves".
    private lazy var macActivityHub: MacUserActivityHub = {
        let hub = MacUserActivityHub()
        hub.tapGate = tapSubscriptionGate
        hub.onFinishAll = { [weak self] in self?.tapSubscriptionGate.hubEmptied(isMac: true) }
        return hub
    }()

    private enum MonitorPhase {
        case stopped
        case starting
        case running
        case stopping
    }

    private struct TapLifecycleState: @unchecked Sendable {
        var phase: MonitorPhase = .stopped
        var runLoop: CFRunLoop?
        var exitSemaphore: DispatchSemaphore?
        var stopRequested: OSAllocatedUnfairLock<Bool>?
    }

    private final class TapCallbackContext: @unchecked Sendable {
        weak var driver: CGEventInputDriver?
        let activeTapPort: OSAllocatedUnfairLock<UncheckedBox<CFMachPort?>>

        init(driver: CGEventInputDriver, activeTapPort: OSAllocatedUnfairLock<UncheckedBox<CFMachPort?>>) {
            self.driver = driver
            self.activeTapPort = activeTapPort
        }
    }

    private struct RawPointerBox: @unchecked Sendable {
        let pointer: UnsafeMutableRawPointer
    }

    private struct UncheckedBox<T>: @unchecked Sendable {
        let value: T
    }

    public init(agentTag: Int64 = CGInputMapping.defaultAgentEventTag) {
        self.agentTag = agentTag
        self.classifier = CGUserInputClassifier(agentTag: agentTag)
    }

    deinit {
        stopMonitoring()
    }

    /// Returns whether cooperative cancellation must be checked before executing `primitive`.
    ///
    /// `.mouseUp` bypasses cancellation so drag cleanup always releases the button even when
    /// invoked from an already-cancelled `Task`.
    public static func shouldCheckCancellation(for primitive: InputPrimitive) -> Bool {
        if case .mouseUp = primitive {
            return false
        }
        return true
    }

    /// Broadcast stream of real user input events; each access returns an independent subscriber.
    ///
    /// Lazily starts a listen-only `CGEventTap` when the first subscriber connects. If macOS denies
    /// Input Monitoring (or the process runs outside an Aqua GUI session), `lastMonitoringError`
    /// records `VersaillesError.permissionDenied(.inputMonitoring)` and the stream remains silent.
    public var userActivity: AsyncStream<UserInputEvent> {
        activityHub.makeStream()
    }

    /// Mac variant of `userActivity` whose `.mouseClicked` carries the global point of the
    /// mouse-down event.
    ///
    /// Semantics mirror `userActivity` exactly — each access returns an independent broadcast
    /// subscriber, the listen-only `CGEventTap` starts lazily on the first subscriber and is
    /// removed entirely (run-loop source included) when the last subscriber leaves — with two
    /// differences for the consumer:
    ///
    /// - mouse-down events yield `.mouseClicked(point:)` with the `CGEvent.location` of the
    ///   event itself (never a position sampled from a second stream), so the click point and
    ///   the click can never get mismatched;
    /// - synthetic events are filtered on three signals for every event type (mouse-down,
    ///   move and keyboard alike, on both this variant and the portable stream): the agent tag
    ///   (`CGInputMapping.defaultAgentEventTag`, `0x5645_5253_0000_0001`), a non-HID event
    ///   source (`eventSourceStateID != hidSystemState`) and events sourced from this process
    ///   (`eventSourceUnixProcessID == getpid()`).
    ///
    /// Intended replacement for the `SessionMouseDown` bridge in `AppShell/`: subscribe here,
    /// keep the set of streams the session needs, and yield `event.portable` downstream.
    /// If macOS denies Input Monitoring the stream stays silent and `lastMonitoringError`
    /// records `permissionDenied(.inputMonitoring)`, exactly like `userActivity`.
    public var userActivityWithMouseDownPoint: AsyncStream<MacUserInputEvent> {
        macActivityHub.makeStream()
    }

    /// Whether the listen-only `CGEventTap` monitor is currently running.
    public var isMonitoringActive: Bool {
        lifecycleCondition.lock()
        defer { lifecycleCondition.unlock() }
        return lifecycleState.phase == .running
    }

    /// The most recent error encountered when trying to start the `CGEventTap`, if any.
    public var lastMonitoringError: VersaillesError? {
        monitorStatus.withLock { $0 }
    }

    /// Executes one low-level input primitive via `CGEvent`.
    public func execute(_ primitive: InputPrimitive) async throws {
        if Self.shouldCheckCancellation(for: primitive) {
            try Task.checkCancellation()
        }
        guard CGPreflightPostEventAccess() else {
            throw VersaillesError.permissionDenied(.accessibility)
        }
        guard let source = CGEventSource(stateID: .privateState) else {
            throw VersaillesError.providerUnavailable("Unable to create private CGEventSource")
        }

        switch primitive {
        case let .moveMouse(to):
            let point = CGPoint(x: to.x, y: to.y)
            guard let event = CGEvent(
                mouseEventSource: source,
                mouseType: .mouseMoved,
                mouseCursorPosition: point,
                mouseButton: .left
            ) else {
                throw VersaillesError.providerUnavailable("Unable to construct mouseMoved CGEvent")
            }
            post(event)

        case let .mouseDown(button, at):
            let spec = CGInputMapping.mouseSpec(for: button)
            let point = CGPoint(x: at.x, y: at.y)
            guard let event = CGEvent(
                mouseEventSource: source,
                mouseType: spec.down,
                mouseCursorPosition: point,
                mouseButton: spec.button
            ) else {
                throw VersaillesError.providerUnavailable("Unable to construct mouseDown CGEvent")
            }
            post(event)

        case let .mouseUp(button, at):
            let spec = CGInputMapping.mouseSpec(for: button)
            let point = CGPoint(x: at.x, y: at.y)
            guard let event = CGEvent(
                mouseEventSource: source,
                mouseType: spec.up,
                mouseCursorPosition: point,
                mouseButton: spec.button
            ) else {
                throw VersaillesError.providerUnavailable("Unable to construct mouseUp CGEvent")
            }
            post(event)

        case let .click(button, at, count):
            guard count >= 1 else {
                throw VersaillesError.invalidInput("click count must be at least 1")
            }
            let spec = CGInputMapping.mouseSpec(for: button)
            let point = CGPoint(x: at.x, y: at.y)
            if let move = CGEvent(
                mouseEventSource: source,
                mouseType: .mouseMoved,
                mouseCursorPosition: point,
                mouseButton: spec.button
            ) {
                post(move)
            }
            for clickIndex in 1...count {
                try Task.checkCancellation()
                guard let down = CGEvent(
                    mouseEventSource: source,
                    mouseType: spec.down,
                    mouseCursorPosition: point,
                    mouseButton: spec.button
                ),
                let up = CGEvent(
                    mouseEventSource: source,
                    mouseType: spec.up,
                    mouseCursorPosition: point,
                    mouseButton: spec.button
                ) else {
                    throw VersaillesError.providerUnavailable("Unable to construct click CGEvent")
                }
                down.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
                up.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
                post(down)
                post(up)
            }

        case let .scroll(at, dx, dy):
            let point = CGPoint(x: at.x, y: at.y)
            if let move = CGEvent(
                mouseEventSource: source,
                mouseType: .mouseMoved,
                mouseCursorPosition: point,
                mouseButton: .left
            ) {
                post(move)
            }
            let wheelY = CGInputMapping.clampedScrollDelta(dy)
            let wheelX = CGInputMapping.clampedScrollDelta(dx)
            guard let scrollEvent = CGEvent(
                scrollWheelEvent2Source: source,
                units: .pixel,
                wheelCount: 2,
                wheel1: wheelY,
                wheel2: wheelX,
                wheel3: 0
            ) else {
                throw VersaillesError.providerUnavailable("Unable to construct scrollWheel CGEvent")
            }
            scrollEvent.location = point
            post(scrollEvent)

        case let .press(combo):
            guard let keyCode = CGInputMapping.keyCode(forKey: combo.key) else {
                throw VersaillesError.invalidInput("Unsupported key name: \(combo.key)")
            }
            let flags = CGInputMapping.eventFlags(for: combo.modifiers)
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
                throw VersaillesError.providerUnavailable("Unable to construct keyboard CGEvent")
            }
            down.flags = flags
            up.flags = flags
            post(down)
            post(up)

        case let .typeText(text):
            for chunk in UnicodeTypingChunker.chunk(text) {
                try Task.checkCancellation()
                guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                    throw VersaillesError.providerUnavailable("Unable to construct Unicode keyboard CGEvent")
                }
                down.flags = []
                up.flags = []
                chunk.withUnsafeBufferPointer { buffer in
                    guard let base = buffer.baseAddress else { return }
                    down.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: base)
                    up.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: base)
                }
                post(down)
                post(up)
            }
        }
    }

    /// Starts the listen-only `CGEventTap` on a dedicated high-priority thread.
    ///
    /// Thread-safe and idempotent: concurrent callers serialize through a state machine so at most
    /// one tap is ever active. The callback context holds only a `weak` reference to `self` so
    /// dropping the driver cleanly triggers `deinit` and stops the tap without leaking.
    ///
    /// Returns `false` when Input Monitoring is denied or the tap cannot be created (for example
    /// in a headless `Background` session).
    @discardableResult
    public func startMonitoring(location: CGEventTapLocation = .cgSessionEventTap) -> Bool {
        lifecycleCondition.lock()
        while lifecycleState.phase == .starting || lifecycleState.phase == .stopping {
            lifecycleCondition.wait()
        }
        if lifecycleState.phase == .running {
            lifecycleCondition.unlock()
            return true
        }
        // Rely on CGEvent.tapCreate as the authoritative permission check: on macOS 27.3,
        // CGPreflightListenEventAccess() can transiently return false under concurrent load
        // even when Input Monitoring is granted and tap creation succeeds immediately.
        lifecycleState.phase = .starting
        lifecycleCondition.unlock()

        let eventsOfInterest: CGEventMask =
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.keyDown.rawValue)

        let ready = DispatchSemaphore(value: 0)
        let exitSemaphore = DispatchSemaphore(value: 0)
        let stopRequested = OSAllocatedUnfairLock(initialState: false)
        let startedBox = OSAllocatedUnfairLock(initialState: false)
        let runLoopBox = OSAllocatedUnfairLock<UncheckedBox<CFRunLoop?>>(initialState: UncheckedBox(value: nil))
        let errorBox = OSAllocatedUnfairLock<VersaillesError?>(initialState: nil)

        // Retain the weak-wrapper context (never `self`) for the exact lifetime of the tap thread.
        let context = TapCallbackContext(driver: self, activeTapPort: activeTapPort)
        let retainedContext = Unmanaged.passRetained(context)
        let pointerBox = RawPointerBox(pointer: retainedContext.toOpaque())
        let tapPortLock = activeTapPort

        let thread = Thread {
            let contextPointer = pointerBox.pointer
            let callback: CGEventTapCallBack = { _, type, event, rawInfo in
                guard let rawInfo else { return Unmanaged.passUnretained(event) }
                let ctx = Unmanaged<TapCallbackContext>.fromOpaque(rawInfo).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    let port = ctx.activeTapPort.withLock { $0 }
                    if let tap = port.value {
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                    return Unmanaged.passUnretained(event)
                }
                ctx.driver?.handleTapEvent(type: type, event: event)
                return Unmanaged.passUnretained(event)
            }

            guard let tap = CGEvent.tapCreate(
                tap: location,
                place: .headInsertEventTap,
                options: .listenOnly,
                eventsOfInterest: eventsOfInterest,
                callback: callback,
                userInfo: contextPointer
            ) else {
                errorBox.withLock { $0 = .permissionDenied(.inputMonitoring) }
                startedBox.withLock { $0 = false }
                ready.signal()
                Unmanaged<TapCallbackContext>.fromOpaque(contextPointer).release()
                exitSemaphore.signal()
                return
            }

            let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            let runLoop = CFRunLoopGetCurrent()
            if let runLoopSource {
                CFRunLoopAddSource(runLoop, runLoopSource, .commonModes)
            }
            let tapBox = UncheckedBox<CFMachPort?>(value: tap)
            tapPortLock.withLock { $0 = tapBox }
            CGEvent.tapEnable(tap: tap, enable: true)

            let currentRunLoopBox = UncheckedBox<CFRunLoop?>(value: runLoop)
            runLoopBox.withLock { $0 = currentRunLoopBox }
            startedBox.withLock { $0 = true }
            ready.signal()

            // Guard against a stopMonitoring() arriving between ready.signal() and CFRunLoopRun().
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
                if stopRequested.withLock({ $0 }) {
                    CFRunLoopStop(runLoop)
                }
            }
            if !stopRequested.withLock({ $0 }) {
                CFRunLoopRun()
            }

            tapPortLock.withLock { $0 = UncheckedBox(value: nil) }
            if let runLoopSource {
                CFRunLoopRemoveSource(runLoop, runLoopSource, .commonModes)
            }
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)

            // Release the callback context only after the tap is invalidated and can no longer fire.
            Unmanaged<TapCallbackContext>.fromOpaque(contextPointer).release()
            exitSemaphore.signal()
        }
        thread.name = "dev.versailles.input.event-tap"
        thread.qualityOfService = .userInteractive
        thread.start()

        ready.wait()
        let started = startedBox.withLock { $0 }
        if !started {
            exitSemaphore.wait()
            let err = errorBox.withLock { $0 }
            monitorStatus.withLock { $0 = err }
            lifecycleCondition.lock()
            lifecycleState.phase = .stopped
            lifecycleState.runLoop = nil
            lifecycleState.exitSemaphore = nil
            lifecycleState.stopRequested = nil
            lifecycleCondition.broadcast()
            lifecycleCondition.unlock()
            return false
        }

        let createdRunLoop = runLoopBox.withLock { $0 }.value
        monitorStatus.withLock { $0 = nil }
        lifecycleCondition.lock()
        lifecycleState.phase = .running
        lifecycleState.runLoop = createdRunLoop
        lifecycleState.exitSemaphore = exitSemaphore
        lifecycleState.stopRequested = stopRequested
        lifecycleCondition.broadcast()
        lifecycleCondition.unlock()
        return true
    }

    /// Stops the listen-only `CGEventTap` if it is running. Thread-safe and idempotent.
    public func stopMonitoring() {
        lifecycleCondition.lock()
        while lifecycleState.phase == .starting {
            lifecycleCondition.wait()
        }
        while lifecycleState.phase == .stopping {
            lifecycleCondition.wait()
        }
        guard lifecycleState.phase == .running else {
            lifecycleCondition.unlock()
            return
        }
        lifecycleState.phase = .stopping
        let runLoop = lifecycleState.runLoop
        let exitSemaphore = lifecycleState.exitSemaphore
        let stopRequested = lifecycleState.stopRequested
        lifecycleState.runLoop = nil
        lifecycleState.exitSemaphore = nil
        lifecycleState.stopRequested = nil
        lifecycleCondition.unlock()

        stopRequested?.withLock { $0 = true }
        if let runLoop {
            CFRunLoopStop(runLoop)
            CFRunLoopWakeUp(runLoop)
        }
        exitSemaphore?.wait()

        lifecycleCondition.lock()
        lifecycleState.phase = .stopped
        lifecycleCondition.broadcast()
        lifecycleCondition.unlock()
    }

    private func post(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: agentTag)
        event.post(tap: .cghidEventTap)
    }

    private func handleTapEvent(type: CGEventType, event: CGEvent) {
        let userData = event.getIntegerValueField(.eventSourceUserData)
        let keyCode = (type == .keyDown) ? event.getIntegerValueField(.keyboardEventKeycode) : 0
        let isAutoRepeat = (type == .keyDown) ? (event.getIntegerValueField(.keyboardEventAutorepeat) != 0) : false
        let now = Date()
        let sourceStateID = event.getIntegerValueField(.eventSourceStateID)
        let sourceUnixProcessID = event.getIntegerValueField(.eventSourceUnixProcessID)

        // One classification per event, with the full synthetic filter (agent tag, non-HID
        // source, own PID) on every signal: mouse-downs, moves and keys alike. Both the
        // portable and Mac-variant streams consume the same verdict.
        guard let classified = classifier.classify(
            type: type,
            keyCode: keyCode,
            isAutoRepeat: isAutoRepeat,
            userData: userData,
            sourceStateID: sourceStateID,
            sourceUnixProcessID: sourceUnixProcessID,
            timestamp: now
        ) else { return }

        activityHub.yield(classified)
        switch classified {
        case .escapePressed:
            macActivityHub.yield(.escapePressed(now))
        case .mouseMoved:
            macActivityHub.yield(.mouseMoved)
        case .mouseClicked:
            macActivityHub.yield(.mouseClicked(point: Point(x: event.location.x, y: event.location.y)))
        case .keyPressed:
            macActivityHub.yield(.keyPressed)
        }
    }
}
