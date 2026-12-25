import Foundation

/// The operations a chord needs from a set of modifier flags. Kept small so the same state machine can use
/// AppKit flags on a Mac and left/right Windows virtual keys elsewhere.
public protocol ModifierFlagSet: Equatable, Sendable {
    init()
    var isEmpty: Bool { get }
    func contains(_ other: Self) -> Bool
    func intersection(_ other: Self) -> Self
    func union(_ other: Self) -> Self
    func subtracting(_ other: Self) -> Self
    func isSubset(of other: Self) -> Bool
    func isSuperset(of other: Self) -> Bool
}

public enum ModifierChordSignal: Equatable, Sendable {
    case none, pressed, cancelled, fired
}

/// Follows a shortcut made only of modifiers. The system-specific type supplies the flags and says which flag
/// the changed key owns; this type owns only the rule, with no clock and no system framework.
public struct ModifierChordState<Flags: ModifierFlagSet>: Sendable {
    public let target: Flags
    public let relevant: Flags
    private var held: Flags
    public var isHolding: Bool { !held.isEmpty }
    private var armed = false
    private var spoiled: Bool
    private var heldIsTheStartRead: Bool
    private var correctedStartRead: Flags?

    /// `held` are the modifiers already down, which do not count as a press of this chord.
    public init(target: Flags, relevant: Flags, held: Flags = Flags()) {
        self.target = target
        self.relevant = relevant
        self.held = held.intersection(relevant)
        spoiled = !self.held.isEmpty
        heldIsTheStartRead = !self.held.isEmpty
    }

    public var isPressed: Bool { armed }

    public mutating func takeCorrectedStartRead() -> Flags? {
        defer { correctedStartRead = nil }
        return correctedStartRead
    }

    /// A key, a click or a scroll came in while the modifiers were down.
    public mutating func interrupt() -> ModifierChordSignal {
        guard !held.isEmpty else { return .none }
        spoiled = true
        defer { armed = false }
        return armed ? .cancelled : .none
    }

    public func isReleaseEcho(sinceFlagsChange: Duration, window: Duration) -> Bool {
        armed && !held.isEmpty && held != target && held.isSubset(of: target) && sinceFlagsChange < window
    }

    public mutating func releaseLost(current raw: Flags) -> ModifierChordSignal {
        let current = raw.intersection(relevant)
        guard armed, !current.isSuperset(of: target) else { return .none }
        armed = false
        spoiled = false
        held = current
        return .fired
    }

    /// `key` is the flag owned by the modifier that changed, or nil for an event that owns no modifier.
    public mutating func update(flags raw: Flags, key: Flags?) -> ModifierChordSignal {
        let flags = raw.intersection(relevant)
        if heldIsTheStartRead, let key {
            heldIsTheStartRead = false
            // Down just before this event: its own key the other way round, every other modifier as it is now.
            let before = flags.contains(key) ? flags.subtracting(key) : flags.union(key)
            let notDown = held.subtracting(before)
            if !notDown.isEmpty {
                held = before
                spoiled = !before.isEmpty
                correctedStartRead = notDown
            }
        }
        let wasArmed = armed
        // A key that is down cannot have made the set shrink: a release was missed, so start over.
        if flags != held, flags.isSubset(of: held), let key, flags.contains(key) {
            held = Flags()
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
