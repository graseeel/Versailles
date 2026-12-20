import AppKit

/// Decides when a shortcut made only of modifiers, such as Fn + Control, was tapped. Pure, so tests can drive it.
///
/// It completes when every key is up again, so the shortcut never opens while a modifier is still held.
/// A key, a click or an extra modifier in between means the keys belonged to something else (⌃⌥V, ⌃⌥-click).
struct ModifierChord {
    enum Signal: Equatable { case none, pressed, cancelled, fired }

    static let relevant: NSEvent.ModifierFlags = [.function, .control, .option, .shift, .command]

    /// `kVK_*` codes of the modifier keys, left and right.
    private static let flagForKey: [UInt16: NSEvent.ModifierFlags] = [
        0x3F: .function, 0x3B: .control, 0x3E: .control, 0x3A: .option, 0x3D: .option,
        0x38: .shift, 0x3C: .shift, 0x37: .command, 0x36: .command,
    ]

    let target: NSEvent.ModifierFlags
    private var held: NSEvent.ModifierFlags
    private var armed = false
    /// Something else joined in. Nothing counts until every modifier is up.
    private var spoiled: Bool

    /// `held` are the modifiers already down, which do not count as a press of this chord.
    init(target: NSEvent.ModifierFlags, held: NSEvent.ModifierFlags = []) {
        self.target = target
        self.held = held.intersection(Self.relevant)
        spoiled = !self.held.isEmpty
    }

    /// A key, a click or a scroll came in while the modifiers were down.
    mutating func interrupt() -> Signal {
        guard !held.isEmpty else { return .none }
        spoiled = true
        defer { armed = false }
        return armed ? .cancelled : .none
    }

    mutating func update(flags raw: NSEvent.ModifierFlags, keyCode: UInt16) -> Signal {
        let flags = raw.intersection(Self.relevant)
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
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return nil }
        self.port = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    isolated deinit {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMachPortInvalidate(port) }
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput, let port {
            CGEvent.tapEnable(tap: port, enable: true)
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

    init?(target: NSEvent.ModifierFlags, report: @escaping @MainActor (ModifierChord.Signal) -> Void) {
        chord = ModifierChord(target: target, held: NSEvent.modifierFlags)
        self.report = report
        let types: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        tap = InputTap(types: types + [Self.systemDefined].compactMap { $0 }) { [weak self] type, event in
            self?.receive(type, event)
        }
        guard tap != nil else { return nil }
    }

    func receive(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // Events were lost, so whatever is held now cannot be trusted.
            let signal = chord.interrupt()
            chord = ModifierChord(target: chord.target, held: NSEvent.modifierFlags)
            send(signal)
        // The agent's own input neither invokes Versailles nor gets in the way of stopping it.
        case _ where event.getIntegerValueField(.eventSourceUserData) == CGInputMapping.defaultAgentEventTag:
            return
        case .flagsChanged:
            send(chord.update(flags: NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue)),
                              keyCode: UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))))
            // Adjusting a drag that was already under way.
            if NSEvent.pressedMouseButtons != 0 { send(chord.interrupt()) }
        case .scrollWheel where event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0:
            return
        case _ where type == Self.systemDefined:
            if NSEvent(cgEvent: event)?.subtype.rawValue == Self.mediaKeySubtype { send(chord.interrupt()) }
        default:
            send(chord.interrupt())
        }
    }

    private func send(_ signal: ModifierChord.Signal) {
        if signal != .none { report(signal) }
    }
}
