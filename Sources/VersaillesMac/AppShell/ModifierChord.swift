import AppKit

/// Follows a shortcut made only of modifiers, such as Fn + Control. Pure, so tests can drive it.
///
/// `.pressed` when exactly its keys are down, `.fired` when every key is up again after that: the app holds to
/// talk between the two, and a short press is a tap (see `ShortcutHold`).
/// A key, a click or an extra modifier in between means the keys belonged to something else (⌃⌥V, ⌃⌥-click).
struct ModifierChord {
    enum Signal: Equatable { case none, pressed, cancelled, fired }

    static let relevant: NSEvent.ModifierFlags = [.function, .control, .option, .shift, .command]

    /// Modifier names only, for diagnostics: "Fn+Control". Never an ordinary key.
    static func names(_ flags: NSEvent.ModifierFlags) -> String {
        let named: [(NSEvent.ModifierFlags, String)] = [(.function, "Fn"), (.control, "Control"), (.option, "Option"),
                                                        (.shift, "Shift"), (.command, "Command")]
        let parts = named.filter { flags.contains($0.0) }.map(\.1)
        return parts.isEmpty ? "none" : parts.joined(separator: "+")
    }

    /// The modifier a `flagsChanged` key code belongs to, or nil (not a modifier key).
    static func modifier(forKeyCode keyCode: UInt16) -> NSEvent.ModifierFlags? { flagForKey[keyCode] }

    /// `kVK_*` codes of the modifier keys, left and right.
    private static let flagForKey: [UInt16: NSEvent.ModifierFlags] = [
        0x3F: .function, 0x3B: .control, 0x3E: .control, 0x3A: .option, 0x3D: .option,
        0x38: .shift, 0x3C: .shift, 0x37: .command, 0x36: .command,
    ]

    let target: NSEvent.ModifierFlags
    private var held: NSEvent.ModifierFlags
    /// Some modifier is down, as far as the events seen so far tell.
    var isHolding: Bool { !held.isEmpty }
    private var armed = false
    /// Something else joined in. Nothing counts until every modifier is up.
    private var spoiled: Bool
    /// `held` is still what the system said at the start, not what the events said. macOS keeps the flags of the
    /// last key event as its modifier state, a synthetic one from another app included (its ⌘W), until the next
    /// real modifier change, so that read can name a modifier nobody holds (round 7d: "Command" at launch spoiled
    /// the first tap). The first modifier event tells what was really down before it.
    private var heldIsTheStartRead: Bool
    /// Modifiers the start read named that the first modifier event showed were not down, until taken (log).
    private var correctedStartRead: NSEvent.ModifierFlags?

    /// `held` are the modifiers already down, which do not count as a press of this chord.
    init(target: NSEvent.ModifierFlags, held: NSEvent.ModifierFlags = []) {
        self.target = target
        self.held = held.intersection(Self.relevant)
        spoiled = !self.held.isEmpty
        heldIsTheStartRead = !self.held.isEmpty
    }

    /// The modifiers of the start read that were not down, once, after the event that showed it.
    mutating func takeCorrectedStartRead() -> NSEvent.ModifierFlags? {
        defer { correctedStartRead = nil }
        return correctedStartRead
    }

    /// A key, a click or a scroll came in while the modifiers were down.
    mutating func interrupt() -> Signal {
        guard !held.isEmpty else { return .none }
        spoiled = true
        defer { armed = false }
        return armed ? .cancelled : .none
    }

    /// Held to talk: the chord is down while the person speaks. While it is, the monitor asks the system now and
    /// then whether its keys are still down. When they are not and no release came (the tap was off, secure input
    /// swallowed it), the release is taken as having happened: `.fired`, once.
    var isPressed: Bool { armed }

    /// Letting go of Fn before Control: macOS sends a key event in the same instant (20/12/2026, twice in a row:
    /// "flagsChanged modifier=Fn flags=Control" then "chord interrupted by key" 0 ms later). That event is part of the
    /// release, not another key joining the chord, so it must not cancel. Only right after the chord started coming up.
    func isReleaseEcho(sinceFlagsChange: Duration) -> Bool {
        armed && !held.isEmpty && held != target && held.isSubset(of: target) && sinceFlagsChange < Self.releaseEchoWindow
    }

    static let releaseEchoWindow: Duration = .milliseconds(40)

    mutating func releaseLost(current raw: NSEvent.ModifierFlags) -> Signal {
        let current = raw.intersection(Self.relevant)
        guard armed, !current.isSuperset(of: target) else { return .none }
        armed = false
        spoiled = false
        held = current
        return .fired
    }

    mutating func update(flags raw: NSEvent.ModifierFlags, keyCode: UInt16) -> Signal {
        let flags = raw.intersection(Self.relevant)
        if heldIsTheStartRead, let key = Self.flagForKey[keyCode] {
            heldIsTheStartRead = false
            // Down just before this event: its own key the other way round, every other modifier as it is now.
            let before = flags.contains(key) ? flags.subtracting(key) : flags.union(key)
            let notDown = held.subtracting(before)
            if !notDown.isEmpty {
                // A modifier really down at the start still spoils this press; one that was only read does not.
                held = before
                spoiled = !before.isEmpty
                correctedStartRead = notDown
            }
        }
        let wasArmed = armed
        // A key that is down cannot have made the set shrink: a release was missed (secure input), so start over.
        if flags != held, flags.isSubset(of: held), let key = Self.flagForKey[keyCode], flags.contains(key) {
            held = []
        }
        if held.isEmpty {
            armed = false
            spoiled = false
        }
        held = flags
        if !flags.isSubset(of: target) { spoiled = true }
        if spoiled {
            armed = false
        } else if flags == target {
            armed = true
        } else if flags.isEmpty, armed {
            armed = false
            return .fired
        }
        if armed == wasArmed { return .none }
        return armed ? .pressed : .cancelled
    }
}

/// A listen-only event tap on the main run loop. It needs Input Monitoring, which Versailles already requires
/// before the shortcut step, and it never delays or changes an event. Nothing runs between events.
@MainActor
final class InputTap {
    private let handler: @MainActor (CGEventType, CGEvent) -> Void
    private var port: CFMachPort?
    private var source: CFRunLoopSource?

    /// Nil when macOS refuses the tap, which means Input Monitoring is missing.
    init?(types: [CGEventType], handler: @escaping @MainActor (CGEventType, CGEvent) -> Void) {
        self.handler = handler
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        let callback: CGEventTapCallBack = { _, type, event, context in
            if let context {
                let tap = Unmanaged<InputTap>.fromOpaque(context).takeUnretainedValue()
                nonisolated(unsafe) let event = event
                // The source is on the main run loop, so this already runs on the main thread.
                MainActor.assumeIsolated { tap.receive(type, event) }
            }
            return Unmanaged.passUnretained(event)
        }
        // Unretained is safe: `deinit` runs on the same thread as the callback and invalidates the port first.
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            ShortcutTrace.log("input tap refused (Input Monitoring missing?)", level: .warning)
            return nil
        }
        self.port = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        ShortcutTrace.log("input tap installed enabled=\(CGEvent.tapIsEnabled(tap: port)) "
            + "listenAccess=\(CGPreflightListenEventAccess()) accessibility=\(AXIsProcessTrusted())")
    }

    isolated deinit {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMachPortInvalidate(port) }
    }

    /// macOS turns a tap off when its callback is too slow (a busy main thread) and says so with
    /// `tapDisabledByTimeout`. Checked again at cheap moments in case that notice never came.
    /// True when the tap had been off.
    func reenableIfNeeded() -> Bool {
        guard let port, !CGEvent.tapIsEnabled(tap: port) else { return false }
        CGEvent.tapEnable(tap: port, enable: true)
        ShortcutTrace.log("input tap was off; re-enabled=\(CGEvent.tapIsEnabled(tap: port))", level: .warning)
        return true
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput, let port {
            CGEvent.tapEnable(tap: port, enable: true)
            ShortcutTrace.log("input tap disabled by \(type == .tapDisabledByTimeout ? "timeout" : "user input"); "
                + "re-enabled=\(CGEvent.tapIsEnabled(tap: port))", level: .warning)
        }
        handler(type, event)
    }
}

/// Watches the whole system for one chord.
///
/// Carbon's `RegisterEventHotKey` accepts a modifier-only combination and then never fires it. An `NSEvent` monitor
/// sees modifiers but not keys another app's shortcut consumed, so ⌃⌥V would look like ⌃⌥. One tap sees both, in order.
@MainActor
final class ModifierChordMonitor {
    /// `NX_SYSDEFINED`: volume, brightness and media keys.
    private static let systemDefined = CGEventType(rawValue: 14)
    private static let mediaKeySubtype: Int16 = 8

    private var chord: ModifierChord
    private var tap: InputTap?
    private let report: @MainActor (ModifierChord.Signal) -> Void
    /// Runs only while the chord is pressed (held to talk). Nothing runs at rest.
    private var releaseWatch: Task<Void, Never>?
    /// When the last modifier changed, to tell the key event macOS sends with a release from a real key.
    private var lastFlagsChange = ContinuousClock.now
    /// How often a press asks the system whether its keys are still down.
    static let releaseCheckInterval: Duration = .milliseconds(250)
    private let checkInterval: Duration
    /// The modifiers the system says are down (`NSEvent.modifierFlags` in the app).
    private let systemModifiers: @MainActor () -> NSEvent.ModifierFlags
    /// The mouse buttons down on this Mac, one bit each (`NSEvent.pressedMouseButtons` in the app).
    private let pressedMouseButtons: @MainActor () -> Int

    convenience init?(target: NSEvent.ModifierFlags, report: @escaping @MainActor (ModifierChord.Signal) -> Void) {
        self.init(target: target, systemModifiers: { NSEvent.modifierFlags },
                  pressedMouseButtons: { NSEvent.pressedMouseButtons }, report: report)
        let types: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        tap = InputTap(types: types + [Self.systemDefined].compactMap { $0 }) { [weak self] type, event in
            self?.receive(type, event)
        }
        guard tap != nil else { return nil }
    }

    /// Without a tap: a test hands `receive` the events and says what the system reports, the mouse buttons included.
    /// Neither has a default: somebody may be using the Mac that runs the tests.
    init(target: NSEvent.ModifierFlags, systemModifiers: @escaping @MainActor () -> NSEvent.ModifierFlags,
         pressedMouseButtons: @escaping @MainActor () -> Int,
         releaseCheckInterval: Duration = ModifierChordMonitor.releaseCheckInterval,
         report: @escaping @MainActor (ModifierChord.Signal) -> Void) {
        self.systemModifiers = systemModifiers
        self.pressedMouseButtons = pressedMouseButtons
        checkInterval = releaseCheckInterval
        let atStart = systemModifiers().intersection(ModifierChord.relevant)
        chord = ModifierChord(target: target, held: atStart)
        if !atStart.isEmpty { ShortcutTrace.log("chord start: the system says \(ModifierChord.names(atStart)) is down") }
        self.report = report
    }

    isolated deinit { releaseWatch?.cancel() }

    /// The modifiers of the agent's own last key event (its Cmd+N: Command). macOS makes them the modifier state
    /// of the whole system, `NSEvent.modifierFlags`, both `CGEventSource` tables and the key table alike, until the
    /// person's next real modifier change (measured on the test Mac, 20/12/2026). While the system reports exactly
    /// these, it tells nothing about the person's keys. Nil again after a real modifier event.
    private var agentModifiers: NSEvent.ModifierFlags?
    /// The last "hold kept" line, so a burst of the agent's events writes it once.
    private var lastAgentLog: (action: String, at: ContinuousClock.Instant)?

    func receive(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // Events were lost, so whatever is held now cannot be trusted.
            ShortcutTrace.log("chord reset: events lost while the tap was off")
            let signal = chord.interrupt()
            chord = ModifierChord(target: chord.target, held: personModifiers() ?? [])
            send(signal, reason: "tap-off")
        // The agent's own input neither invokes Versailles nor gets in the way of stopping it.
        case _ where event.getIntegerValueField(.eventSourceUserData) == CGInputMapping.defaultAgentEventTag:
            agentEvent(type, event)
        case .flagsChanged:
            let flags = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))
            let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            // Modifier names only; a key code that is not a modifier is never written.
            // "modifier=", not "key=": the log redactor takes `key=<value>` for a secret and hides it.
            ShortcutTrace.log("flagsChanged modifier=\(ModifierChord.modifier(forKeyCode: keyCode).map(ModifierChord.names) ?? "other") "
                + "flags=\(ModifierChord.names(flags.intersection(ModifierChord.relevant)))", level: .debug)
            lastFlagsChange = ContinuousClock.now
            // A real modifier event: the system's modifier state is the person's again.
            agentModifiers = nil
            let signal = chord.update(flags: flags, keyCode: keyCode)
            if let notDown = chord.takeCorrectedStartRead() {
                ShortcutTrace.log("chord start state corrected: \(ModifierChord.names(notDown)) was not down "
                    + "(the system's modifier state was stale)")
            }
            send(signal, reason: "keys")
            // Adjusting a drag that was already under way.
            if pressedMouseButtons() != 0 { interrupt(because: "drag") }
        case .scrollWheel where event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0:
            return
        // A finger resting on the trackpad sends scroll events that move nothing (phase "may begin").
        case .scrollWheel where event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 0
            && event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 0:
            return
        // The agent's own play/pause ("pausa o vídeo"): sent by this process. A system media event may not keep
        // the agent's tag, so the sending process tells it apart from the person's key.
        case _ where type == Self.systemDefined
            && event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(ProcessInfo.processInfo.processIdentifier):
            return
        case _ where type == Self.systemDefined:
            if NSEvent(cgEvent: event)?.subtype.rawValue == Self.mediaKeySubtype { interrupt(because: "media key") }
        case .keyDown where chord.isReleaseEcho(sinceFlagsChange: ContinuousClock.now - lastFlagsChange):
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            ShortcutTrace.log("key event with the release ignored fnCode=\(code == 63 || code == 179)", level: .debug)
        default:
            interrupt(because: type == .keyDown ? "key" : type == .scrollWheel ? "scroll" : "click")
        }
    }

    /// Logs only while a modifier is down, so ordinary typing writes nothing.
    private func interrupt(because reason: String) {
        if chord.isHolding { ShortcutTrace.log("chord interrupted by \(reason)", level: .debug) }
        send(chord.interrupt(), reason: reason)
    }

    /// The agent's own event never presses, cancels or releases the chord. A key event of its own rewrites the
    /// system's modifier state, so the release check stops trusting that state until a real modifier event.
    private func agentEvent(_ type: CGEventType, _ event: CGEvent) {
        // Measured: a mouse event of the agent leaves the modifier state alone; a key event writes its flags into it.
        if type == .keyDown || type == .flagsChanged {
            agentModifiers = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue)).intersection(ModifierChord.relevant)
        }
        guard chord.isPressed else { return }
        // The flagsChanged that hands the person's modifiers back belongs to the press before it: no line of its own.
        let action: String? = switch type {
        case .keyDown: "press"
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: "click"
        case .scrollWheel: "scroll"
        default: nil
        }
        guard let action else { return }
        let now = ContinuousClock.now
        if let last = lastAgentLog, last.action == action, now - last.at < .seconds(1) { return }
        lastAgentLog = (action, now)
        ShortcutTrace.log("hold kept during agent action=\(action)")
    }

    /// What the system says about the person's modifiers, or nil while it only echoes the agent's own key event.
    private func personModifiers() -> NSEvent.ModifierFlags? {
        let current = systemModifiers().intersection(ModifierChord.relevant)
        if let agentModifiers, current == agentModifiers { return nil }
        return current
    }

    /// Re-enables a tap macOS switched off and forgets modifiers whose release may have been lost.
    func revalidate() {
        guard let tap else { return }
        let wasOff = tap.reenableIfNeeded()
        let stuck = chord.isHolding && personModifiers()?.isEmpty == true
        guard wasOff || stuck else { return }
        let signal = chord.interrupt()
        chord = ModifierChord(target: chord.target, held: personModifiers() ?? [])
        ShortcutTrace.log("chord state reset after revalidation")
        send(signal, reason: "revalidation")
    }

    /// `reason` says why, for the log: "keys" (the person's own modifier keys), "release-lost", or what cancelled it.
    private func send(_ signal: ModifierChord.Signal, reason: String) {
        guard signal != .none else { return }
        ShortcutTrace.log(signal == .pressed ? "chord pressed" : "chord \(signal) reason=\(reason)")
        releaseWatch?.cancel()
        releaseWatch = nil
        if signal == .pressed { watchForLostRelease() }
        report(signal)
    }

    /// Two checks in a row with the keys up (half a second), so a release still on its way through the tap is
    /// never beaten to it. A state that is only the agent's own key event counts as neither: the person's keys
    /// are unknown then, and only their real release (the tap), or a state of their own, can end the hold.
    private func watchForLostRelease() {
        releaseWatch = Task { [weak self, checkInterval] in
            var misses = 0
            var waitingForThePerson = false
            while !Task.isCancelled {
                do { try await Task.sleep(for: checkInterval) } catch { return }
                guard let self, chord.isPressed else { return }
                guard let current = personModifiers() else {
                    misses = 0
                    if !waitingForThePerson {
                        waitingForThePerson = true
                        ShortcutTrace.log("release check: the modifier state is the agent's own key event; "
                            + "waiting for the person's keys", level: .debug)
                    }
                    continue
                }
                waitingForThePerson = false
                misses = current.isSuperset(of: chord.target) ? 0 : misses + 1
                guard misses >= 2 else { continue }
                ShortcutTrace.log("chord release lost; the keys are up, taken as released", level: .warning)
                let signal = chord.releaseLost(current: current)
                releaseWatch = nil
                guard signal != .none else { return }
                ShortcutTrace.log("chord \(signal) reason=release-lost")
                report(signal)
                return
            }
        }
    }
}
