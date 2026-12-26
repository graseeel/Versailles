import CWinNative
import Foundation
import VersaillesRuntime
import WinSDK

/// The shortcut from the moment it goes down until its key comes up. Pure, so that tests drive it: it is told of each key.
///
/// - Its own key coming up is the release, as with a hot key of the Mac: whoever pressed Ctrl+Alt+Space may go on with only the
///   space bar down.
/// - Another key going down, or a modifier it does not have, cancels: the keys belonged to something else.
/// - The keys of the agent do neither: the person may hold the shortcut to answer while it types.
/// - Its key reaches no program until it comes up. With the modifiers up, Windows would write a row of spaces.
struct HeldShortcut {
    /// `isKept`: no program gets this key.
    struct Answer: Equatable {
        var phase: ShortcutPhase?
        var isKept = false
    }

    private static let modifiers: [UInt32: UInt32] = [
        UInt32(VK_CONTROL): WindowsShortcut.control, UInt32(VK_LCONTROL): WindowsShortcut.control, UInt32(VK_RCONTROL): WindowsShortcut.control,
        UInt32(VK_MENU): WindowsShortcut.alt, UInt32(VK_LMENU): WindowsShortcut.alt, UInt32(VK_RMENU): WindowsShortcut.alt,
        UInt32(VK_SHIFT): WindowsShortcut.shift, UInt32(VK_LSHIFT): WindowsShortcut.shift, UInt32(VK_RSHIFT): WindowsShortcut.shift,
        UInt32(VK_LWIN): WindowsShortcut.windows, UInt32(VK_RWIN): WindowsShortcut.windows,
    ]

    private static let sound = UInt32(VK_VOLUME_MUTE)...UInt32(VK_MEDIA_PLAY_PAUSE)

    let shortcut: WindowsShortcut
    /// Its key came up: there is nothing more to hear.
    private(set) var isOver = false
    private var isCancelled = false
    /// Ignore two checks after an artificial release of the same key. Never disable lost-release recovery indefinitely.
    private var skippedChecks = 0
    /// When the system first said that the key is up, with nobody having told of it.
    private var missedAt: UInt64?

    init(_ shortcut: WindowsShortcut) { self.shortcut = shortcut }

    mutating func wentDown(_ key: UInt32, byAgent: Bool) -> Answer {
        guard !isOver else { return Answer() }
        let isItsKey = key == shortcut.key
        if byAgent {
            if isItsKey { skippedChecks = 2 }
            return Answer()
        }
        if isItsKey {
            (skippedChecks, missedAt) = (0, nil)
            return Answer(isKept: true)
        }
        if let modifier = Self.modifiers[key], shortcut.modifiers & modifier != 0 { return Answer() }
        // The person turns the sound down to talk, and some laptops say 0xFF of what is no key at all.
        if Self.sound.contains(key) || key == 0xFF { return Answer() }
        defer { isCancelled = true }
        return Answer(phase: isCancelled ? nil : .cancelled)
    }

    mutating func cameUp(_ key: UInt32, byAgent: Bool) -> ShortcutPhase? {
        guard !isOver, key == shortcut.key else { return nil }
        guard !byAgent else {
            skippedChecks = 2
            return nil
        }
        return end()
    }

    /// It went down again, and nobody had told that it came up.
    mutating func end() -> ShortcutPhase? {
        isOver = true
        return isCancelled ? nil : .released
    }

    /// Now and then while it is held, in case Windows stopped telling: `isDown` is what the system says of its key. Twice in a row,
    /// as on the Mac, so that a release still on its way is never beaten to it. With when the key was first seen up.
    mutating func look(isDown: Bool, at moment: UInt64) -> (phase: ShortcutPhase?, at: UInt64) {
        guard !isOver, !isDown, skippedChecks == 0 else {
            if skippedChecks > 0 { skippedChecks -= 1 }
            missedAt = nil
            return (nil, moment)
        }
        guard let missedAt else {
            missedAt = moment
            return (nil, moment)
        }
        return (end(), missedAt)
    }
}

/// The shortcut that calls the app, on a thread and with a window of its own: Windows holds every key of the computer until who
/// listens to them answers, and what draws may be late.
final class WindowsGlobalShortcut: @unchecked Sendable {
    /// What the system says of a key.
    typealias IsDown = @Sendable (_ key: UInt32) -> Bool
    /// Where the press is, and when it got there, on the clock of ``WindowsAudioInput/hostTimeNanos()``. On the thread of the keys, and
    /// all of them wait: hand it on and return. After `.pressed`, false: the keys are not followed.
    typealias Told = @Sendable (WindowsShortcut, ShortcutPhase, UInt64) -> Bool

    private let agentTag: UInt
    private let isDown: IsDown
    private let told: Told
    /// Of the thread of the keys only.
    private var held: HeldShortcut?
    private var chord: WindowsModifierChord?
    private var chordShortcut: WindowsShortcut?
    /// Asked of Windows and not answered yet: written before the question, read once it said yes.
    private var offered: WindowsShortcut?

    init(agentTag: UInt = WindowsInputDriver.defaultAgentTag, isDown: @escaping IsDown = { GetAsyncKeyState(Int32($0)) < 0 },
         told: @escaping Told) {
        (self.agentTag, self.isDown, self.told) = (agentTag, isDown, told)
    }

    /// Selects a modifier-only chord. Nil returns to an ordinary hot key.
    func use(chord shortcut: WindowsShortcut?) {
        held = nil
        chordShortcut = shortcut
        chord = shortcut?.physicalModifiers.flatMap { WindowsModifierChord(flags: $0) }
    }

    /// What to follow if Windows takes the shortcut being asked for; nil for an ordinary hot key.
    func offer(chord shortcut: WindowsShortcut?) { offered = shortcut }

    /// On the thread of the keys, once Windows took it: a refused shortcut leaves the one before alone.
    static let accepted: versailles_win_shortcut_accepted_callback = { context in
        guard let context else { return }
        let listener = Unmanaged<WindowsGlobalShortcut>.fromOpaque(context).takeUnretainedValue()
        listener.use(chord: listener.offered)
    }

    /// The chord currently followed, for the test that a refused replacement changes nothing.
    var activeShortcut: WindowsShortcut? { chordShortcut }

    static let callback: versailles_win_keys_callback = { event, key, detail, at, context in
        guard let context else { return 0 }
        return Unmanaged<WindowsGlobalShortcut>.fromOpaque(context).takeUnretainedValue().hear(event, UInt32(key), detail: UInt(detail), at: at)
    }

    /// `versailles_win_keys_callback`.
    func hear(_ event: Int32, _ key: UInt32, detail: UInt, at moment: UInt64) -> Int32 {
        if chordShortcut != nil { return hearChord(event, key, detail: detail, at: moment) }
        switch Int(event) {
        case VERSAILLES_WIN_KEYS_SHORTCUT:
            tell(held?.end(), moment)
            let shortcut = WindowsShortcut(modifiers: UInt32(truncatingIfNeeded: detail), key: key)
            held = told(shortcut, .pressed, moment) ? HeldShortcut(shortcut) : nil
        case VERSAILLES_WIN_KEYS_DOWN:
            let answer = held?.wentDown(key, byAgent: detail == agentTag)
            tell(answer?.phase, moment)
            if answer?.isKept == true { return 2 }
        case VERSAILLES_WIN_KEYS_UP:
            tell(held?.cameUp(key, byAgent: detail == agentTag), moment)
        default:
            guard let key = held?.shortcut.key, let seen = held?.look(isDown: isDown(key), at: moment) else { return 0 }
            tell(seen.phase, seen.at)
        }
        if held?.isOver == true { held = nil }
        return held == nil ? 0 : 1
    }

    private func hearChord(_ event: Int32, _ key: UInt32, detail: UInt, at moment: UInt64) -> Int32 {
        guard var chord, let shortcut = chordShortcut else { return 0 }
        defer { self.chord = chord }
        switch Int(event) {
        case VERSAILLES_WIN_KEYS_MODIFIER:
            let signal = chord.hear(key: key, told: .init(detail), isDown: isDown)
            report(signal, shortcut: shortcut, at: moment)
            return chord.isPressed ? 1 : 0
        case VERSAILLES_WIN_KEYS_DOWN:
            guard detail != agentTag, WindowsModifierFlags(key: key).isEmpty else { return chord.isPressed ? 1 : 0 }
            report(chord.interrupt(), shortcut: shortcut, at: moment)
            return chord.isPressed ? 1 : 0
        case VERSAILLES_WIN_KEYS_LOOK:
            let seen = chord.look(told: .init(detail), isDown: isDown, at: moment)
            report(seen.signal, shortcut: shortcut, at: seen.at)
            return chord.isPressed ? 1 : 0
        default:
            return chord.isPressed ? 1 : 0
        }
    }

    private func report(_ signal: ModifierChordSignal, shortcut: WindowsShortcut, at moment: UInt64) {
        let phase: ShortcutPhase?
        switch signal {
        case .none: phase = nil
        case .pressed: phase = .pressed
        case .cancelled: phase = .cancelled
        case .fired: phase = .released
        }
        guard let phase else { return }
        _ = told(shortcut, phase, moment)
    }

    private func tell(_ phase: ShortcutPhase?, _ moment: UInt64) {
        guard let phase, let held else { return }
        _ = told(held.shortcut, phase, moment)
    }
}
