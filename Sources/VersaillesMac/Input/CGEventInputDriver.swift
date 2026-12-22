import AppKit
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

    /// The modifier flags a posted key event writes into the system's modifier state.
    static let modifierMask: CGEventFlags = [.maskAlphaShift, .maskShift, .maskControl, .maskAlternate,
                                             .maskCommand, .maskSecondaryFn]

    /// Where the agent's events go: the HID event tap in the app; a test collects them instead.
    private let sink: @Sendable (CGEvent) -> Void
    private let canPost: @Sendable () -> Bool
    /// The modifier state of the system (`CGEventSource.flagsState(.hidSystemState)` in the app).
    private let modifierState: @Sendable () -> CGEventFlags
    /// Waits between the halves of a click (`ClickPacing`). Never throws: a cancelled wait ends early, so a
    /// button that went down is always released.
    private let pause: @Sendable (Duration) async -> Void
    /// Runs before a volume key goes down, and is waited for: the sound lowered while the person spoke comes back first.
    private let beforeVolumeKey: @Sendable () async -> Void
    /// The buttons the agent holds down (a `.mouseDown` with no `.mouseUp` yet). While one is held, a move is
    /// sent as that button's drag event, as a hand on the mouse would produce, not as a plain move.
    private let heldButtons = OSAllocatedUnfairLock<Set<MouseButton>>(initialState: [])

    public convenience init(agentTag: Int64 = CGInputMapping.defaultAgentEventTag,
                            beforeVolumeKey: @escaping @Sendable () async -> Void = {}) {
        self.init(agentTag: agentTag, canPost: { CGPreflightPostEventAccess() },
                  modifierState: { CGEventSource.flagsState(.hidSystemState) },
                  sink: { $0.post(tap: .cghidEventTap) }, beforeVolumeKey: beforeVolumeKey)
    }

    /// A test passes its own permission, modifier state and sink: nothing reaches the system. It may pass its
    /// own `pause` too, to record the waits of a click instead of spending them.
    init(agentTag: Int64 = CGInputMapping.defaultAgentEventTag, canPost: @escaping @Sendable () -> Bool,
         modifierState: @escaping @Sendable () -> CGEventFlags, sink: @escaping @Sendable (CGEvent) -> Void,
         pause: @escaping @Sendable (Duration) async -> Void = { try? await ContinuousClock().sleep(for: $0, tolerance: ClickPacing.tolerance) },
         beforeVolumeKey: @escaping @Sendable () async -> Void = {}) {
        self.agentTag = agentTag
        self.classifier = CGUserInputClassifier(agentTag: agentTag)
        self.canPost = canPost
        self.modifierState = modifierState
        self.sink = sink
        self.pause = pause
        self.beforeVolumeKey = beforeVolumeKey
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
        guard canPost() else {
            throw VersaillesError.permissionDenied(.accessibility)
        }
        if case let .press(combo) = primitive,
           [KeyName.volumeUp, .volumeDown, .volumeMute].contains(where: { $0.rawValue == combo.key }) {
            await beforeVolumeKey()
        }
        guard let source = CGEventSource(stateID: .privateState) else {
            throw VersaillesError.providerUnavailable("Unable to create private CGEventSource")
        }

        switch primitive {
        case let .moveMouse(to):
            let point = CGPoint(x: to.x, y: to.y)
            // With a button held (a drag), the move is that button's drag event: apps that track a drag
            // ignore plain moves while the button is down.
            let held = heldButtons.withLock { Self.dragButton(holding: $0) }
            let spec = held.map { CGInputMapping.mouseSpec(for: $0) }
            guard let event = CGEvent(
                mouseEventSource: source,
                mouseType: spec?.drag ?? .mouseMoved,
                mouseCursorPosition: point,
                mouseButton: spec?.button ?? .left
            ) else {
                throw VersaillesError.providerUnavailable("Unable to construct mouseMoved CGEvent")
            }
            post(event)

        case let .mouseDown(button, at):
            heldButtons.withLock { _ = $0.insert(button) }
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
            heldButtons.withLock { _ = $0.remove(button) }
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
                if clickIndex > 1 { await pause(ClickPacing.betweenClicks) }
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
                // Held for a moment, as a finger would: some controls miss a press whose release arrives in
                // the same instant. The wait never throws, so the release always follows.
                await pause(ClickPacing.pressHold)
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

        case let .press(combo) where Self.mediaKeyType(of: combo) != nil:
            guard combo.modifiers.isEmpty, let type = Self.mediaKeyType(of: combo) else {
                throw VersaillesError.invalidInput("A media key takes no modifiers: \(combo.key)")
            }
            // Down then up, as the keyboard's own media key sends them. Tagged like every event of the agent, so
            // the shortcut monitor and the interrupt detector never take it for the person's key.
            for down in [true, false] {
                guard let event = Self.mediaKeyEvent(type: type, down: down) else {
                    throw VersaillesError.providerUnavailable("Unable to construct media key event")
                }
                post(event)
            }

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
            let before = modifiersBeforeKeys()
            post(down)
            post(up)
            handBackModifiers(posted: flags, keyCode: keyCode, before: before, source: source)

        case let .typeText(text):
            let before = modifiersBeforeKeys()
            var typed = false
            defer { if typed { handBackModifiers(posted: [], keyCode: 0, before: before, source: source) } }
            for chunk in UnicodeTypingChunker.chunk(text) {
                try Task.checkCancellation()
                typed = true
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

    /// Keys macOS marks with Fn by itself. Apple (`NSEvent.ModifierFlags.function`): "the F keys at the top of most
    /// keyboards (F1, F2, and so on) and the navigation keys in the center of most keyboards (Help, Forward, Delete,
    /// Home, End, Page Up, Page Down, and the arrow keys)". After the agent's Cmd+F19 the system said Fn+Command.
    static let keysMarkedWithFn: Set<CGKeyCode> = {
        let named: [KeyName] = [.f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12, .f13, .f14, .f15, .f16,
                                .f17, .f18, .f19, .forwardDelete, .home, .end, .pageUp, .pageDown, .up, .down, .left, .right]
        // F20 and Help have no key name of their own.
        return Set(named.map(CGInputMapping.keyCode(for:))).union([0x5A, 0x72])
    }()

    /// The modifier keys, in the order the agent's own come up after its key event. Fn is never one of them: a lone
    /// Fn can open the emoji picker or dictation, so its flag only ever disappears with another key's event.
    private static let modifierKeys: [(flag: CGEventFlags, keyCode: CGKeyCode)] = [
        (.maskCommand, 0x37), (.maskShift, 0x38), (.maskAlternate, 0x3A), (.maskControl, 0x3B),
    ]

    /// The flagsChanged events that bring the system's modifier state back to `before` after the agent's key events
    /// carrying `posted` (measured on 20/12/2026: posted flags become the modifier state of the whole system, key table
    /// included, until the next real modifier change; the next letter typed would then be a shortcut). Each modifier
    /// only the agent had comes up in turn, and the last event carries exactly `before`. Empty when nothing differs.
    static func modifierHandBack(posted: CGEventFlags, keyCode: CGKeyCode,
                                 before: CGEventFlags) -> [(keyCode: CGKeyCode, flags: CGEventFlags)] {
        var written = posted.intersection(modifierMask)
        if keysMarkedWithFn.contains(keyCode) { written.insert(.maskSecondaryFn) }
        let held = before.intersection(modifierMask)
        guard written != held else { return [] }
        var stillDown = written.subtracting(held).subtracting(.maskSecondaryFn)
        var events: [(keyCode: CGKeyCode, flags: CGEventFlags)] = []
        for key in modifierKeys where stillDown.contains(key.flag) {
            stillDown.remove(key.flag)
            events.append((key.keyCode, before.union(stillDown)))
        }
        if events.isEmpty {
            // Only the person's own modifiers went missing (a plain key while they held Control), or only Fn was
            // added: one event puts the state back, on the key of a modifier that went missing, never Caps Lock's
            // (it would toggle) nor Fn's. With none of those, Command's: "Command up" while it was not down.
            let missing = held.subtracting(written)
            let key = modifierKeys.first { missing.contains($0.flag) }?.keyCode ?? 0x37
            events.append((key, before))
        }
        return events
    }

    /// The flags of the agent's last key events, the modifier state handed back after them, and when.
    private let lastKeys = OSAllocatedUnfairLock<(written: CGEventFlags, handedBack: CGEventFlags,
                                                  at: ContinuousClock.Instant)?>(initialState: nil)
    /// How long after its key events the system may still report the agent's flags (measured: ~30 ms).
    static let echoWindow: Duration = .milliseconds(500)

    /// The modifier state before the agent's key events: the person's own keys. macOS applies posted events a little
    /// later (measured: still the earlier state right after posting, the new one ~30 ms on), so right after the
    /// agent's previous key events the system may still report their flags. That state is the agent's own; the one
    /// handed back after them is the person's. Fn is left out of the comparison: macOS adds it to some keys itself.
    /// Only right after them: later, the same modifiers are the person's own keys.
    private func modifiersBeforeKeys() -> CGEventFlags {
        let current = modifierState()
        let comparable: (CGEventFlags) -> CGEventFlags = { $0.intersection(Self.modifierMask).subtracting(.maskSecondaryFn) }
        guard let last = lastKeys.withLock({ $0 }), ContinuousClock.now - last.at < Self.echoWindow,
              comparable(current) == comparable(last.written),
              comparable(current) != comparable(last.handedBack) else { return current }
        return last.handedBack
    }

    /// Posts the flagsChanged events that give the modifier state back, tagged as the agent's like every event.
    private func handBackModifiers(posted: CGEventFlags, keyCode: CGKeyCode, before: CGEventFlags, source: CGEventSource) {
        lastKeys.withLock { $0 = (posted, before, ContinuousClock.now) }
        for change in Self.modifierHandBack(posted: posted, keyCode: keyCode, before: before) {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: change.keyCode, keyDown: false) else { continue }
            event.type = .flagsChanged
            event.flags = change.flags
            post(event)
        }
    }

    /// The `NX_KEYTYPE_*` of a combo whose key is a media key, or nil for an ordinary key.
    static func mediaKeyType(of combo: KeyCombo) -> Int32? {
        KeyName(rawValue: combo.key).flatMap(CGInputMapping.mediaKeyType(for:))
    }

    /// A system media key event (`NX_SYSDEFINED`, subtype 8 "aux control button"), the only form in which macOS
    /// accepts play/pause: it has no virtual key code. `data1` holds the key type in its upper 16 bits and the
    /// state in the next byte (0xA down, 0xB up); the modifier flags carry the same state, as the keyboard sends.
    static func mediaKeyEvent(type: Int32, down: Bool) -> CGEvent? {
        let state = down ? 0xA : 0xB
        return NSEvent.otherEvent(
            with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
            timestamp: 0, windowNumber: 0, context: nil, subtype: mediaKeySubtype,
            data1: (Int(type) << 16) | (state << 8), data2: -1
        )?.cgEvent
    }

    /// `NX_SUBTYPE_AUX_CONTROL_BUTTONS`: volume, brightness and media keys.
    static let mediaKeySubtype: Int16 = 8

    /// Marks `event` as the agent's own (`eventSourceUserData`), so the listening tap and the interrupt
    /// detector never take it for the person's input: an Esc sent to cancel a drag must not count as the
    /// first Esc of an "Esc×2". Every posted event, keys included, goes through here.
    func tagged(_ event: CGEvent) -> CGEvent {
        event.setIntegerValueField(.eventSourceUserData, value: agentTag)
        return event
    }

    public func pointerSurroundings() async -> PointerSurroundings {
        var count: UInt32 = 0
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        if CGGetActiveDisplayList(UInt32(displays.count), &displays, &count) != .success { count = 0 }
        let screens = displays.prefix(Int(count)).map { display in
            let bounds = CGDisplayBounds(display)
            return Rect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height)
        }
        let location = CGEvent(source: nil)?.location
        return PointerSurroundings(pointer: location.map { Point(x: $0.x, y: $0.y) }, screens: screens)
    }

    private func post(_ event: CGEvent) {
        sink(tagged(event))
    }

    /// The button whose drag event a move becomes, the primary one first when several are held.
    static func dragButton(holding held: Set<MouseButton>) -> MouseButton? {
        [.left, .right, .middle].first { held.contains($0) }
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

/// The waits inside one click: short enough not to be felt, long enough for controls that react to the press
/// and the release separately.
///
/// A press and its release posted in the same instant are missed by some controls (sliders, custom buttons in
/// web views); a double click whose two clicks arrive together can read as one. The values are those a quick
/// finger produces: ~28 ms held, ~80 ms between the clicks of a double click, well inside the system's
/// double-click interval (`NSEvent.doubleClickInterval`, 500 ms by default).
public enum ClickPacing {
    /// Between a button going down and coming back up.
    public static let pressHold: Duration = .milliseconds(28)
    /// Between the release of one click and the press of the next, in a double or triple click.
    public static let betweenClicks: Duration = .milliseconds(80)
    /// How late a wait may end. Without it the system may coalesce the timer and a 28 ms hold became ~55 ms
    /// (measured, 21/12/2026); `Clock.sleep(for:tolerance:)` asks for a tight one.
    public static let tolerance: Duration = .milliseconds(2)

    /// How long a click with `count` presses spends waiting, in all.
    public static func total(count: Int) -> Duration {
        guard count >= 1 else { return .zero }
        return pressHold * count + betweenClicks * (count - 1)
    }
}
