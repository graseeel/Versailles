import Carbon.HIToolbox
import Foundation
import VersaillesCore
import VersaillesRuntime

/// A single Carbon hot key. Release triggers once even with keyboard repeat.
@MainActor
public final class GlobalShortcut {
    private static var nextID: UInt32 = 0
    private static var actions: [UInt32: @MainActor () -> Void] = [:]
    private static var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private(set) var identifier: UInt32 = 0
    public private(set) var value: String?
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
        let code: UInt32
        let modifiers: UInt32

        init(_ value: String) throws {
            let parts = value.lowercased().split(separator: "+", omittingEmptySubsequences: false)
            guard OnboardingStateValidator.isValidGlobalShortcut(value),
                  let last = parts.last, let key = CGInputMapping.keyCode(forKey: String(last)),
                  last != "escape" else { throw ShortcutError.invalid }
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
            guard mask & UInt32(optionKey | cmdKey | controlKey) != 0 else { throw ShortcutError.invalid }
            code = UInt32(key)
            modifiers = mask
        }
    }

    enum ShortcutError: Error { case invalid, unavailable }

    /// Register first so an occupied replacement never drops the working shortcut.
    public func register(_ value: String) throws {
        let combo = try Combination(value)
        if let previous = self.value, (try? Combination(previous)) == combo {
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
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
            let status = InstallEventHandler(target, { _, event, _ in
                var key = EventHotKeyID()
                guard let event, GetEventParameter(event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                    key.signature == 0x5652534C else { return OSStatus(eventNotHandledErr) }
                let id = key.id
                Task { @MainActor in GlobalShortcut.actions[id]?() }
                return noErr
            }, 1, &spec, nil, &Self.handler)
            guard status == noErr else {
                UnregisterEventHotKey(reference)
                throw ShortcutError.unavailable
            }
        }
        if let registration { UnregisterEventHotKey(registration) }
        Self.actions[identifier] = nil
        registration = reference
        identifier = hotID.id
        Self.actions[identifier] = action
        self.value = value
    }

    public func unregister() {
        guard let registration else { return }
        UnregisterEventHotKey(registration)
        self.registration = nil
        value = nil
        Self.actions[identifier] = nil
        if Self.actions.isEmpty, let handler = Self.handler {
            RemoveEventHandler(handler)
            Self.handler = nil
        }
    }
}
