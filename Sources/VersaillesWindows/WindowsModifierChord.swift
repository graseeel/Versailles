import Foundation
import VersaillesRuntime
import WinSDK

/// The physical modifier keys of a Windows keyboard. Left and right stay apart so AltGr can be told from Ctrl+Alt.
struct WindowsModifierFlags: OptionSet, ModifierFlagSet {
    let rawValue: UInt16

    init(rawValue: UInt16) { self.rawValue = rawValue }
    init() { self.init(rawValue: 0) }

    static let leftControl = Self(rawValue: 1 << 0)
    static let rightControl = Self(rawValue: 1 << 1)
    static let leftAlt = Self(rawValue: 1 << 2)
    static let rightAlt = Self(rawValue: 1 << 3)
    static let leftShift = Self(rawValue: 1 << 4)
    static let rightShift = Self(rawValue: 1 << 5)
    static let leftWindows = Self(rawValue: 1 << 6)
    static let rightWindows = Self(rawValue: 1 << 7)

    static let control: Self = [.leftControl, .rightControl]
    static let alt: Self = [.leftAlt, .rightAlt]
    static let shift: Self = [.leftShift, .rightShift]
    static let windows: Self = [.leftWindows, .rightWindows]
    static let relevant: Self = [.control, .alt, .shift, .windows]

    init(key: UInt32) {
        switch key {
        case UInt32(VK_LCONTROL): self = .leftControl
        case UInt32(VK_RCONTROL): self = .rightControl
        case UInt32(VK_LMENU): self = .leftAlt
        case UInt32(VK_RMENU): self = .rightAlt
        case UInt32(VK_LSHIFT): self = .leftShift
        case UInt32(VK_RSHIFT): self = .rightShift
        case UInt32(VK_LWIN): self = .leftWindows
        case UInt32(VK_RWIN): self = .rightWindows
        default: self = []
        }
    }

    /// The ones Windows says are down now.
    static func down(_ isDown: (UInt32) -> Bool) -> Self {
        [VK_LCONTROL, VK_RCONTROL, VK_LMENU, VK_RMENU, VK_LSHIFT, VK_RSHIFT, VK_LWIN, VK_RWIN].map { UInt32($0) }
            .filter(isDown).reduce(into: Self()) { $0.formUnion(Self(key: $1)) }
    }

    init(modifiers: UInt32) {
        var flags = Self()
        if modifiers & WindowsShortcut.control != 0 { flags.formUnion(.control) }
        if modifiers & WindowsShortcut.alt != 0 { flags.formUnion(.alt) }
        if modifiers & WindowsShortcut.shift != 0 { flags.formUnion(.shift) }
        if modifiers & WindowsShortcut.windows != 0 { flags.formUnion(.windows) }
        self = flags
    }

    var modifiers: UInt32 {
        var modifiers: UInt32 = 0
        if !intersection(.control).isEmpty { modifiers |= WindowsShortcut.control }
        if !intersection(.alt).isEmpty { modifiers |= WindowsShortcut.alt }
        if !intersection(.shift).isEmpty { modifiers |= WindowsShortcut.shift }
        if !intersection(.windows).isEmpty { modifiers |= WindowsShortcut.windows }
        return modifiers
    }

    var keyCount: Int { rawValue.nonzeroBitCount }

    /// AltGr arrives as left Ctrl and right Alt. It types characters and must never call the app.
    var isAltGr: Bool { contains(.leftControl) && contains(.rightAlt) }

    /// These chords change the input language when Windows has more than one keyboard layout.
    var changesKeyboardLanguage: Bool {
        (!intersection(.alt).isEmpty && !intersection(.shift).isEmpty)
            || (!intersection(.control).isEmpty && !intersection(.shift).isEmpty)
    }

    enum Refusal: Equatable {
        case singleModifier
        case systemKey
        case altGr
        case changesKeyboardLanguage
    }

    /// Why this cannot be a modifier-only shortcut. Nil when it can.
    var refusal: Refusal? {
        if keyCount < 2 { return .singleModifier }
        if !intersection(.windows).isEmpty { return .systemKey }
        if isAltGr { return .altGr }
        if changesKeyboardLanguage { return .changesKeyboardLanguage }
        return nil
    }

    /// V9: what the person needs to know when the chosen chord also changes the keyboard language.
    func notice(preferredLanguages: [String] = Locale.preferredLanguages) -> String? {
        guard changesKeyboardLanguage, refusal == .changesKeyboardLanguage else { return nil }
        return appText("Esse atalho também troca o idioma do teclado no Windows. Se isso atrapalhar, escolha outra combinação.",
                       "This shortcut also changes the keyboard language in Windows. If that gets in your way, choose another combination.",
                       preferredLanguages: preferredLanguages)
    }

    func names(preferredLanguages: [String] = Locale.preferredLanguages) -> [String] {
        var names: [String] = []
        if contains(.leftControl) { names.append(appText("Ctrl esquerdo", "Left Ctrl", preferredLanguages: preferredLanguages)) }
        if contains(.rightControl) { names.append(appText("Ctrl direito", "Right Ctrl", preferredLanguages: preferredLanguages)) }
        if contains(.leftAlt) { names.append(appText("Alt esquerdo", "Left Alt", preferredLanguages: preferredLanguages)) }
        if contains(.rightAlt) { names.append(appText("Alt direito", "Right Alt", preferredLanguages: preferredLanguages)) }
        if contains(.leftShift) { names.append(appText("Shift esquerdo", "Left Shift", preferredLanguages: preferredLanguages)) }
        if contains(.rightShift) { names.append(appText("Shift direito", "Right Shift", preferredLanguages: preferredLanguages)) }
        if contains(.leftWindows) { names.append(appText("Windows esquerdo", "Left Windows", preferredLanguages: preferredLanguages)) }
        if contains(.rightWindows) { names.append(appText("Windows direito", "Right Windows", preferredLanguages: preferredLanguages)) }
        return names
    }
}

/// A modifier-only shortcut, following the same state machine as the Mac.
struct WindowsModifierChord {
    typealias Signal = ModifierChordSignal

    /// What the thread of the keys knows (`detail` in `versailles_win_keys.h`).
    struct Told {
        /// It was told that these went down, and not that they came up: wrong once Windows stops telling.
        let down: WindowsModifierFlags
        /// Of those, the ones the agent let go to act. Windows has them up, and only the person's hand knows.
        let letGoByAgent: WindowsModifierFlags

        init(_ detail: UInt) {
            down = WindowsModifierFlags(rawValue: UInt16(detail & 0xFF))
            letGoByAgent = WindowsModifierFlags(rawValue: UInt16(detail >> 8 & 0xFF))
        }
    }

    /// Checks in a row, five seconds of them, that the agent may keep the keys up. Longer than anything it does with the mouse,
    /// and not for ever: a lost release would leave the microphone open.
    static let patience = 20

    let flags: WindowsModifierFlags
    private var state: ModifierChordState<WindowsModifierFlags>
    /// When Windows first said that a key of the chord is up, with nobody having told of it.
    private var missedAt: UInt64?
    private var looksWithTheAgent = 0

    init?(flags: WindowsModifierFlags, held: WindowsModifierFlags = []) {
        guard flags.refusal == nil else { return nil }
        self.flags = flags
        state = ModifierChordState(target: flags, relevant: .relevant, held: held)
    }

    var isHolding: Bool { state.isHolding }
    var isPressed: Bool { state.isPressed }

    mutating func update(key: UInt32, flags raw: WindowsModifierFlags) -> Signal {
        state.update(flags: raw, key: WindowsModifierFlags(key: key).isEmpty ? nil : WindowsModifierFlags(key: key))
    }

    /// `key` changed. Another whose release was told to nobody is no part of a press: Ctrl let go in a window of an
    /// administrator, and then Alt alone, would open the microphone.
    mutating func hear(key: UInt32, told: Told, isDown: (UInt32) -> Bool) -> Signal {
        let own = WindowsModifierFlags(key: key)
        // While it is held, `look` is who says so: it asks twice, and a key on its way back from the agent is no release.
        let stale = isPressed ? [] : told.down.subtracting(own).subtracting(told.letGoByAgent).subtracting(.down(isDown))
        let signal = update(key: key, flags: told.down.subtracting(stale))
        if signal == .pressed { (missedAt, looksWithTheAgent) = (nil, 0) }
        return signal
    }

    /// Now and then while it is held, in case Windows stopped telling: a permission window, or the one of an administrator, hides
    /// the release. Asks Windows, and takes two answers in a row, as `HeldShortcut` and the Mac. With when it was first seen up.
    mutating func look(told: Told, isDown: (UInt32) -> Bool, at moment: UInt64) -> (signal: Signal, at: UInt64) {
        let down = WindowsModifierFlags.down(isDown)
        guard isPressed, !down.isSuperset(of: flags) else {
            (missedAt, looksWithTheAgent) = (nil, 0)
            return (.none, moment)
        }
        if down.union(told.letGoByAgent).isSuperset(of: flags), looksWithTheAgent < Self.patience {
            looksWithTheAgent += 1
            missedAt = nil
            return (.none, moment)
        }
        guard let missedAt else {
            missedAt = moment
            return (.none, moment)
        }
        self.missedAt = nil
        return (releaseLost(current: down), missedAt)
    }

    mutating func interrupt() -> Signal { state.interrupt() }
    mutating func releaseLost(current: WindowsModifierFlags) -> Signal { state.releaseLost(current: current) }

    /// The saved shortcut representation: MOD_* and no ordinary key, with the physical mask that tells AltGr apart.
    var shortcut: WindowsShortcut { WindowsShortcut(chord: flags) }
}
