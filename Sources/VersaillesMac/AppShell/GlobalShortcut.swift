import Carbon.HIToolbox
import Foundation
import Observation
import VersaillesCore
import VersaillesRuntime

/// A single Carbon hot key. Release triggers once even with keyboard repeat.
@MainActor
public final class GlobalShortcut {
    private static var nextID: UInt32 = 0
    private static var actions: [UInt32: @MainActor (Bool) -> Void] = [:]
    private static var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private(set) var identifier: UInt32 = 0
    public private(set) var value: String?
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
        let code: UInt32
        let modifiers: UInt32

        init(_ value: String) throws {
            let parts = value.lowercased().split(separator: "+", omittingEmptySubsequences: false)
            guard OnboardingStateValidator.isValidGlobalShortcut(value),
                  let last = parts.last, last != "escape",
                  let key = Self.functionKeyCodes[String(last)] ?? CGInputMapping.keyCode(forKey: String(last))
            else { throw ShortcutError.invalid }
            var mask: UInt32 = 0
            for part in parts.dropLast() {
                let bit: UInt32
                switch part {
                case "option", "opt", "alt": bit = UInt32(optionKey)
                case "command", "cmd": bit = UInt32(cmdKey)
                case "control", "ctrl": bit = UInt32(controlKey)
                case "shift": bit = UInt32(shiftKey)
                default: throw ShortcutError.invalid
                }
                guard mask & bit == 0 else { throw ShortcutError.invalid }
                mask |= bit
            }
            // F1...F20 may stand alone; every other key needs Command, Option or Control.
            guard mask & UInt32(optionKey | cmdKey | controlKey) != 0 || Self.functionKeyCodes[String(last)] != nil
            else { throw ShortcutError.invalid }
            code = UInt32(key)
            modifiers = mask
        }
    }

    enum ShortcutError: Error { case invalid, unavailable }

    /// Register first so an occupied replacement never drops the working shortcut.
    public func register(_ value: String) throws {
        let combo = try Combination(value)
        if isSuspended {
            // The recorder owns the key. `resume()` installs this value.
            self.value = value
            return
        }
        if registration != nil, let previous = self.value, (try? Combination(previous)) == combo {
            self.value = value
            return
        }

        let target = GetApplicationEventTarget()
        Self.nextID &+= 1
        let hotID = EventHotKeyID(signature: 0x5652534C, id: Self.nextID)
        var reference: EventHotKeyRef?
        guard RegisterEventHotKey(combo.code, combo.modifiers, hotID, target, UInt32(kEventHotKeyExclusive), &reference) == noErr,
              let reference else { throw ShortcutError.unavailable }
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
        registration = reference
        identifier = hotID.id
        feedback.update(false)
        Self.actions[identifier] = { [feedback, action] pressed in
            feedback.update(pressed)
            if !pressed { action() }
        }
        self.value = value
    }

    /// Release the hot key without forgetting it, so the recorder can see ⌥Espaço without starting a session.
    public func suspend() {
        guard !isSuspended, registration != nil else { return }
        release()
        isSuspended = true
    }

    /// Install the remembered value again. A key another app took meanwhile leaves the shortcut unregistered.
    public func resume() throws {
        guard isSuspended else { return }
        isSuspended = false
        guard let remembered = value else { return }
        value = nil
        try register(remembered)
    }

    private func release() {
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
        guard registration != nil else { value = nil; return }
        release()
        value = nil
    }
}
