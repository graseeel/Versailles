import Foundation
import VersaillesRuntime
import WinSDK

/// The keys that open the bar.
struct WindowsShortcut: Equatable, Sendable {
    /// `MOD_*`.
    let modifiers: UInt32
    /// `VK_*`. None when only the modifiers reached the window: another program has the combination.
    let key: UInt32
    /// The physical keys of an explicitly chosen modifier-only chord. Nil keeps the legacy `key == 0` "taken" meaning.
    let physicalModifiers: WindowsModifierFlags?

    static let defaultsKey = "Versailles.hotkey"
    static let (alt, control, shift, windows) = (UInt32(1), UInt32(2), UInt32(4), UInt32(8))
    private static let (space, functions, f12) = (UInt32(VK_SPACE), UInt32(VK_F1)...UInt32(VK_F24), UInt32(VK_F12))

    /// The second is for when another program has the first (Claude, for one).
    static let factory = [WindowsShortcut(modifiers: control | alt, key: space), WindowsShortcut(modifiers: control | shift, key: space)]

    init(modifiers: UInt32, key: UInt32) {
        (self.modifiers, self.key, self.physicalModifiers) = (modifiers, key, nil)
    }

    init(chord: WindowsModifierFlags) {
        (self.modifiers, self.key, self.physicalModifiers) = (chord.modifiers, 0, chord)
    }

    /// As it is saved and as the window says it: "3,32". A chord has its physical mask in a third field: "3,0,5".
    init?(_ text: String) {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        let numbers = parts.map { UInt32($0) }
        guard (numbers.count == 2 || numbers.count == 3), let modifiers = numbers[0], let key = numbers[1],
              modifiers < 16, key < 255 else { return nil }
        if numbers.count == 3 {
            guard key == 0, let mask = numbers[2], mask > 0, mask <= WindowsModifierFlags.relevant.rawValue else { return nil }
            let chord = WindowsModifierFlags(rawValue: UInt16(mask))
            guard chord.modifiers == modifiers else { return nil }
            self.init(chord: chord)
        } else {
            self.init(modifiers: modifiers, key: key)
        }
    }

    var text: String {
        guard let physicalModifiers else { return "\(modifiers),\(key)" }
        return "\(modifiers),\(key),\(physicalModifiers.rawValue)"
    }

    enum Refusal: Equatable { case keys, types(String), taken, altGr, changesKeyboardLanguage }

    /// Why it cannot be the one, before Windows is asked. One modifier alone belongs to the programs (Ctrl+C, Alt+F4), the
    /// Windows key to the system and F12 to debuggers. `types`: what it writes, if anything.
    func refusal(types: (WindowsShortcut) -> String? = { $0.typed }) -> Refusal? {
        let held = modifiers.nonzeroBitCount
        if modifiers & Self.windows != 0 { return .keys }
        if let physicalModifiers {
            return switch physicalModifiers.refusal {
            case .some(.singleModifier), .some(.systemKey): .keys
            case .some(.altGr): .altGr
            case .some(.changesKeyboardLanguage): .changesKeyboardLanguage
            case .none: nil
            }
        }
        if key == 0 { return held > 1 ? .taken : .keys }
        let isShort = key == Self.space && (modifiers == Self.control || modifiers == Self.alt)
        guard held > 1 || isShort || held == 0 && Self.functions.contains(key), key != Self.f12, keyName([]) != nil else { return .keys }
        return types(self).map(Refusal.types)
    }

    /// What a program gets from it on one of the keyboards of this computer: Ctrl+Alt is the same as AltGr.
    var typed: String? {
        guard modifiers & (Self.control | Self.alt) == Self.control | Self.alt else { return nil }
        var state = [BYTE](repeating: 0, count: 256)
        (state[Int(VK_CONTROL)], state[Int(VK_MENU)], state[Int(VK_SHIFT)]) = (0x80, 0x80, modifiers & Self.shift != 0 ? 0x80 : 0)
        var keyboards = [HKL?](repeating: nil, count: Int(GetKeyboardLayoutList(0, nil)))
        GetKeyboardLayoutList(Int32(keyboards.count), &keyboards)
        for keyboard in keyboards {
            var text = [WCHAR](repeating: 0, count: 8)
            // 4: an accent the person has just typed goes on waiting for its letter. Less than 0: this one is an accent.
            let count = ToUnicodeEx(key, MapVirtualKeyExW(key, UINT(MAPVK_VK_TO_VSC), keyboard), state, &text, Int32(text.count), 4, keyboard)
            let typed = String(decoding: text.prefix(Int(abs(count))), as: UTF16.self)
            if typed.unicodeScalars.contains(where: { !$0.properties.isWhitespace && $0.properties.generalCategory != .control }) { return typed }
        }
        return nil
    }

    /// What is written on each key.
    func names(_ preferredLanguages: [String] = Locale.preferredLanguages) -> [String] {
        [(Self.windows, "Windows"), (Self.control, "Ctrl"), (Self.alt, "Alt"), (Self.shift, "Shift")].filter { modifiers & $0.0 != 0 }.map(\.1)
            + [keyName(preferredLanguages)].compactMap { $0 }
    }

    private func keyName(_ preferredLanguages: [String]) -> String? {
        if key == Self.space { return appText("Espaço", "Space", preferredLanguages: preferredLanguages) }
        if Self.functions.contains(key) { return "F\(key - Self.functions.lowerBound + 1)" }
        // The keys of the numeric pad have the characters of others: their names tell them apart.
        let isOnThePad = (UInt32(VK_NUMPAD0)...UInt32(VK_DIVIDE)).contains(key)
        if !isOnThePad, let character = Unicode.Scalar(MapVirtualKeyW(key, UINT(MAPVK_VK_TO_CHAR)) & 0xFFFF), character.value > 0x20 {
            return String(character).uppercased()
        }
        // Windows gives the ones for sound and for the browser the name of a letter.
        if (UInt32(VK_BROWSER_BACK)...UInt32(VK_LAUNCH_APP2)).contains(key) { return nil }
        let place = key == VK_PAUSE ? 0x45 : MapVirtualKeyW(key, UINT(MAPVK_VK_TO_VSC_EX))
        // Page Up to Delete share their places with the pad, and Windows answers with the ones there.
        let isExtended = place & 0xE000 != 0 || (UInt32(VK_PRIOR)...UInt32(VK_DELETE)).contains(key)
        var name = [WCHAR](repeating: 0, count: 64)
        let count = place == 0 ? 0 : GetKeyNameTextW(LONG(place & 0xFF) << 16 | (isExtended ? 1 << 24 : 0), &name, Int32(name.count))
        return count > 0 ? String(decoding: name.prefix(Int(count)), as: UTF16.self).capitalized : nil
    }
}
