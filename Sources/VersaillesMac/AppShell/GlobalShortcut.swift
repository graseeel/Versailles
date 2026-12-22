import AppKit
import Carbon.HIToolbox
import Foundation
import Observation
import VersaillesCore
import VersaillesRuntime

/// Where a press of the shortcut is. Hold to talk follows all three; a plain action only `released`.
public enum ShortcutPhase: Equatable, Sendable {
    /// Every key of the shortcut is down.
    case pressed
    /// They are all up again after a press (or the system says so after a release was lost).
    case released
    /// Another key, click or modifier joined in: the keys belonged to something else.
    case cancelled
}

/// A single global shortcut: a Carbon hot key, or a modifier monitor when there is no ordinary key.
/// Release triggers once even with keyboard repeat.
@MainActor
public final class GlobalShortcut {
    private static var nextID: UInt32 = 0
    private static var actions: [UInt32: @MainActor (Bool) -> Void] = [:]
    private static var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private var chord: ModifierChordMonitor?
    private var isInstalled: Bool { registration != nil || chord != nil }
    public var isObservingModifiers: Bool { chord != nil }
    private(set) var identifier: UInt32 = 0
    public private(set) var value: String?
    /// The shortcut as a sentence writes it: "Fn+Control".
    public var writtenValue: String? { value.map(ShortcutRules.written) }
    /// True while the recorder holds the hot key released. `value` is kept so the UI does not flicker.
    public private(set) var isSuspended = false
    @MainActor @Observable final class Feedback {
        private(set) var pressed = false
        @ObservationIgnored private var expiry: Task<Void, Never>?

        // Missing a release must never activate the shortcut or leave the drawing depressed.
        func update(_ down: Bool, lifetime: Duration = .seconds(2)) {
            expiry?.cancel()
            pressed = down
            guard down else { expiry = nil; return }
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: lifetime) } catch { return }
                self?.pressed = false
            }
        }
    }
    let feedback = Feedback()
    private let action: @MainActor () -> Void
    /// Set to follow press, release and cancel (hold to talk). Without it, `action` runs on release, as before.
    public var phaseHandler: (@MainActor (ShortcutPhase) -> Void)?

    public init(action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    isolated deinit { unregister() }

    /// Use the flow's short aliases when a long modifier sequence exceeds its token heuristic.
    static func spelling(_ value: String) -> String {
        guard !OnboardingStateValidator.isValidGlobalShortcut(value), value.count <= 64 else { return value }
        return value.split(separator: "+", omittingEmptySubsequences: false).map { part in
            switch part.lowercased() {
            case "control": return "Ctrl"
            case "command": return "Cmd"
            case "option": return "Opt"
            default: return String(part)
            }
        }.joined(separator: "+")
    }

    struct Combination: Equatable {
        /// `kVK_F1`...`kVK_F20`. `CGInputMapping` stops at F19, so F20 is added here.
        static let functionKeyCodes: [String: CGKeyCode] = [
            "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76, "f5": 0x60, "f6": 0x61, "f7": 0x62, "f8": 0x64,
            "f9": 0x65, "f10": 0x6D, "f11": 0x67, "f12": 0x6F, "f13": 0x69, "f14": 0x6B, "f15": 0x71,
            "f16": 0x6A, "f17": 0x40, "f18": 0x4F, "f19": 0x50, "f20": 0x5A,
        ]
        /// Nil when the shortcut is made only of modifiers.
        let code: UInt32?
        let modifiers: UInt32

        /// The same modifiers as event flags.
        var flags: NSEvent.ModifierFlags {
            var flags: NSEvent.ModifierFlags = []
            for (bit, flag) in [(optionKey, NSEvent.ModifierFlags.option), (cmdKey, .command), (controlKey, .control),
                                (shiftKey, .shift), (kEventKeyModifierFnMask, .function)]
            where modifiers & UInt32(bit) != 0 { flags.insert(flag) }
            return flags
        }

        init(_ value: String) throws {
            let parts = value.lowercased().split(separator: "+", omittingEmptySubsequences: false)
            guard OnboardingStateValidator.isValidGlobalShortcut(value),
                  let last = parts.last, last != "escape" else { throw ShortcutError.invalid }
            let onlyModifiers = Self.modifierBit(last) != nil
            var mask: UInt32 = 0
            for part in onlyModifiers ? parts[...] : parts.dropLast() {
                guard let bit = Self.modifierBit(part) else { throw ShortcutError.invalid }
                guard mask & bit == 0 else { throw ShortcutError.invalid }
                mask |= bit
            }
            modifiers = mask
            if onlyModifiers {
                // The grammar already requires two different modifiers.
                code = nil
                return
            }
            // Hot keys cannot see Fn.
            guard mask & UInt32(kEventKeyModifierFnMask) == 0,
                  let key = Self.functionKeyCodes[String(last)] ?? CGInputMapping.keyCode(forKey: String(last))
            else { throw ShortcutError.invalid }
            // F1...F20 may stand alone; every other key needs Command, Option or Control.
            guard mask & UInt32(optionKey | cmdKey | controlKey) != 0 || Self.functionKeyCodes[String(last)] != nil
            else { throw ShortcutError.invalid }
            code = UInt32(key)
        }

        private static func modifierBit(_ name: Substring) -> UInt32? {
            switch name {
            case "option", "opt", "alt": UInt32(optionKey)
            case "command", "cmd": UInt32(cmdKey)
            case "control", "ctrl": UInt32(controlKey)
            case "shift": UInt32(shiftKey)
            case "fn", "function": UInt32(kEventKeyModifierFnMask)
            default: nil
            }
        }
    }

    enum ShortcutError: Error { case invalid, unavailable, needsInputMonitoring }

    /// Register first so an occupied replacement never drops the working shortcut.
    public func register(_ value: String) throws {
        let combo = try Combination(value)
        if isSuspended {
            // The recorder owns the key. `resume()` installs this value.
            self.value = value
            return
        }
        if isInstalled, let previous = self.value, (try? Combination(previous)) == combo {
            self.value = value
            return
        }

        guard let code = combo.code else {
            let monitor = ModifierChordMonitor(target: combo.flags) { [weak self, feedback] signal in
                // A hold can last far longer than the drawing's safety expiry: keep it pressed while held.
                feedback.update(signal == .pressed, lifetime: signal == .pressed ? .seconds(600) : .seconds(2))
                let phase: ShortcutPhase? = switch signal {
                case .pressed: .pressed
                case .fired: .released
                case .cancelled: .cancelled
                case .none: nil
                }
                guard let phase else { return }
                if phase == .released { ShortcutTrace.log("shortcut fired (modifiers)") }
                self?.deliver(phase)
            }
            guard let monitor else {
                ShortcutTrace.log("shortcut not registered: modifier tap needs Input Monitoring", level: .warning)
                throw ShortcutError.needsInputMonitoring
            }
            release()
            chord = monitor
            self.value = value
            ShortcutTrace.log("shortcut registered: modifiers \(value)")
            return
        }

        let target = GetApplicationEventTarget()
        Self.nextID &+= 1
        let hotID = EventHotKeyID(signature: 0x5652534C, id: Self.nextID)
        var reference: EventHotKeyRef?
        guard RegisterEventHotKey(code, combo.modifiers, hotID, target, UInt32(kEventHotKeyExclusive), &reference) == noErr,
              let reference else {
            ShortcutTrace.log("shortcut not registered: hot key unavailable", level: .warning)
            throw ShortcutError.unavailable
        }
        if Self.handler == nil {
            var specs = [kEventHotKeyPressed, kEventHotKeyReleased].map {
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
            }
            let status = InstallEventHandler(target, { _, event, _ in
                var key = EventHotKeyID()
                guard let event, GetEventParameter(event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                    key.signature == 0x5652534C else { return OSStatus(eventNotHandledErr) }
                let id = key.id
                let pressed = GetEventKind(event) == kEventHotKeyPressed
                Task { @MainActor in GlobalShortcut.actions[id]?(pressed) }
                return noErr
            }, 2, &specs, nil, &Self.handler)
            guard status == noErr else {
                UnregisterEventHotKey(reference)
                throw ShortcutError.unavailable
            }
        }
        if let registration { UnregisterEventHotKey(registration) }
        Self.actions[identifier] = nil
        chord = nil
        registration = reference
        identifier = hotID.id
        feedback.update(false)
        Self.actions[identifier] = { [weak self, feedback] pressed in
            feedback.update(pressed, lifetime: pressed ? .seconds(600) : .seconds(2))
            if !pressed { ShortcutTrace.log("shortcut fired (hot key)") }
            self?.deliver(pressed ? .pressed : .released)
        }
        self.value = value
        ShortcutTrace.log("shortcut registered: hot key \(value)")
    }

    /// The phase to whoever follows them; otherwise the plain action on release.
    func deliver(_ phase: ShortcutPhase) {
        if let phaseHandler {
            phaseHandler(phase)
        } else if phase == .released {
            action()
        }
    }

    /// Cheap check at quiet moments (an invocation ended, the app became active): re-enables a modifier tap
    /// macOS switched off and drops modifiers whose release was lost. No timer runs for this.
    public func revalidate() {
        chord?.revalidate()
    }

    /// Release the hot key without forgetting it, so the recorder can see ⌥Espaço without starting a session.
    public func suspend() {
        guard !isSuspended, isInstalled else { return }
        release()
        isSuspended = true
        ShortcutTrace.log("shortcut suspended")
    }

    /// Install the remembered value again. A key another app took meanwhile leaves the shortcut unregistered.
    public func resume() throws {
        guard isSuspended else { return }
        isSuspended = false
        ShortcutTrace.log("shortcut resumed")
        guard let remembered = value else { return }
        value = nil
        try register(remembered)
    }

    private func release() {
        if chord != nil {
            chord = nil
            feedback.update(false)
        }
        guard let registration else { return }
        UnregisterEventHotKey(registration)
        self.registration = nil
        feedback.update(false)
        Self.actions[identifier] = nil
        if Self.actions.isEmpty, let handler = Self.handler {
            RemoveEventHandler(handler)
            Self.handler = nil
        }
    }

    public func unregister() {
        isSuspended = false
        release()
        value = nil
    }
}
