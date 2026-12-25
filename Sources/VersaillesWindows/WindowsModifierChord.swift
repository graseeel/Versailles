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

    let flags: WindowsModifierFlags
    private var state: ModifierChordState<WindowsModifierFlags>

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

    mutating func interrupt() -> Signal { state.interrupt() }
    mutating func releaseLost(current: WindowsModifierFlags) -> Signal { state.releaseLost(current: current) }

    /// The saved shortcut representation: MOD_* and no ordinary key, with the physical mask that tells AltGr apart.
    var shortcut: WindowsShortcut { WindowsShortcut(chord: flags) }
}
