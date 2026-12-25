import Foundation
import VersaillesRuntime

/// The keys that open the bar.
struct LinuxShortcut: Equatable, Sendable {
    let modifiers: UInt32
    /// The symbol of X11 the key gives, in lowercase.
    let key: UInt32

    static let defaultsKey = "Versailles.hotkey"
    static let (alt, control, shift, windows) = (UInt32(1), UInt32(2), UInt32(4), UInt32(8))
    private static let (space, functions, f12) = (UInt32(0x20), UInt32(0xFFBE)...UInt32(0xFFD5), UInt32(0xFFC9))

    /// The second is for when another program has the first.
    static let factory = [LinuxShortcut(modifiers: control | alt, key: space), LinuxShortcut(modifiers: control | shift, key: space)]

    init(modifiers: UInt32, key: UInt32) { (self.modifiers, self.key) = (modifiers, key) }

    /// As it is saved and as the window says it: "3,32".
    init?(_ text: String) {
        let numbers = text.split(separator: ",", omittingEmptySubsequences: false).map { UInt32($0) }
        guard numbers.count == 2, let modifiers = numbers[0], let key = numbers[1], modifiers < 16, key < 0x0200_0000 else { return nil }
        self.init(modifiers: modifiers, key: key)
    }

    var text: String { "\(modifiers),\(key)" }

    enum Refusal: Equatable { case keys, types(String), taken }

    /// Why it cannot be the one, before the shell is asked. One modifier alone belongs to the programs (Ctrl+C, Alt+F4), the
    /// Super key to the system, and Ctrl+Alt with F1 to F12 leaves the desktop.
    func refusal() -> Refusal? {
        let held = modifiers.nonzeroBitCount
        if modifiers & Self.windows != 0 { return .keys }
        if key == 0 { return held > 1 ? .taken : .keys }
        let isFunction = Self.functions.contains(key)
        if isFunction, modifiers & (Self.control | Self.alt) == Self.control | Self.alt { return .keys }
        let isShort = key == Self.space && (modifiers == Self.control || modifiers == Self.alt)
        guard held > 1 || isShort || held == 0 && isFunction, key != Self.f12, keyName([]) != nil else { return .keys }
        return nil
    }

    private static let named: [UInt32: (symbol: String, portuguese: String, english: String)] = [
        0x20: ("space", "Espaço", "Space"), 0xFF50: ("Home", "Home", "Home"), 0xFF57: ("End", "End", "End"),
        0xFF55: ("Page_Up", "Page Up", "Page Up"), 0xFF56: ("Page_Down", "Page Down", "Page Down"), 0xFF63: ("Insert", "Insert", "Insert"),
        0xFFFF: ("Delete", "Delete", "Delete"), 0xFF0D: ("Return", "Enter", "Enter"), 0xFF08: ("BackSpace", "Backspace", "Backspace"),
        0xFF51: ("Left", "Seta para a esquerda", "Left arrow"), 0xFF52: ("Up", "Seta para cima", "Up arrow"),
        0xFF53: ("Right", "Seta para a direita", "Right arrow"), 0xFF54: ("Down", "Seta para baixo", "Down arrow"), 0xFF13: ("Pause", "Pause", "Pause"),
    ]

    private var letter: Character? {
        // A letter of another alphabet has its number in Unicode after this one.
        guard let scalar = Unicode.Scalar(key > 0x0100_0000 ? key - 0x0100_0000 : key), key > 0x20, key < 0xFF || key > 0x0100_0000,
              !scalar.properties.isWhitespace, scalar.properties.generalCategory != .control else { return nil }
        return Character(scalar)
    }

    /// As the shell reads it: "<Control><Alt>space".
    var accelerator: String? {
        let held = [(Self.control, "<Control>"), (Self.alt, "<Alt>"), (Self.shift, "<Shift>"), (Self.windows, "<Super>")].filter { modifiers & $0.0 != 0 }.map(\.1).joined()
        if let name = Self.named[key]?.symbol { return held + name }
        if Self.functions.contains(key) { return held + "F\(key - Self.functions.lowerBound + 1)" }
        return letter.flatMap { $0.unicodeScalars.first }.map { held + "U" + String($0.value, radix: 16, uppercase: true) }
    }

    /// What is written on each key.
    func names(_ preferredLanguages: [String] = Locale.preferredLanguages) -> [String] {
        [(Self.windows, "Super"), (Self.control, "Ctrl"), (Self.alt, "Alt"), (Self.shift, "Shift")].filter { modifiers & $0.0 != 0 }.map(\.1)
            + [keyName(preferredLanguages)].compactMap { $0 }
    }

    private func keyName(_ preferredLanguages: [String]) -> String? {
        if let name = Self.named[key] { return appText(name.portuguese, name.english, preferredLanguages: preferredLanguages) }
        if Self.functions.contains(key) { return "F\(key - Self.functions.lowerBound + 1)" }
        return letter.map { String($0).uppercased() }
    }
}
