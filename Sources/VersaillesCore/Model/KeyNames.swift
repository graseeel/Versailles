import Foundation

extension KeyCombo {
    /// What is typed on Windows for a command named in the Mac's words, as the rest of the app and the safety gate name it:
    /// `cmd+q` is Alt+F4 there. One table for the keyboard and for what a question says will be pressed.
    ///
    /// What only the Windows key does is told by the key that goes with it (`WindowsCommand.pressedWithTheWindowsKey`).
    package var typedOnWindows: (key: String, modifiers: Set<Modifier>) {
        if let pressed = windowsCommand?.pressedWithTheWindowsKey { return pressed }
        return switch (key, modifiers) {
        case ("f", [.command, .control]): ("f11", [])
        case ("q", [.command]): ("f4", [.option])
        // The key that throws a file away: "delete" is Backspace there, which goes back a folder, or takes a word with Ctrl.
        case ("delete", [.command]): ("forward-delete", [])
        case ("delete", [.command, .option]): ("forward-delete", [.shift])
        case ("up", [.command]): ("home", [.control])
        case ("down", [.command]): ("end", [.control])
        case ("left-bracket", [.command]): ("left", [.option])
        case ("right-bracket", [.command]): ("right", [.option])
        default: (key, modifiers)
        }
    }

    /// The keys as they are written on the person's keyboard: "⇧⌘S" on a Mac, "Ctrl+Shift+S" on Windows.
    package func written(on system: HostSystem = .current, english: Bool) -> String {
        switch system {
        case .mac: writtenOnAMac(english: english)
        case .windows: writtenOnWindows(english: english)
        case .linux: writtenOnLinux(english: english)
        }
    }

    private func writtenOnAMac(english: Bool) -> String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("⌃") }
        if modifiers.contains(.option) { parts.append("⌥") }
        if modifiers.contains(.shift) { parts.append("⇧") }
        if modifiers.contains(.command) { parts.append("⌘") }
        return parts.joined() + keyWrittenOnAMac(english: english)
    }

    private func keyWrittenOnAMac(english: Bool) -> String {
        let names: [String: String] = [
            "return": "Return", "enter": "Enter", "delete": "Delete", "forward-delete": english ? "Forward Delete" : "Delete para a frente",
            "escape": "Esc", "tab": "Tab", "space": english ? "Space" : "Espaço", "up": "↑", "down": "↓", "left": "←", "right": "→",
            "home": "Home", "end": "End", "page-up": "Page Up", "page-down": "Page Down",
        ]
        return names[key] ?? key.uppercased()
    }

    /// What is on the keys there: Command is typed as Ctrl.
    private func writtenOnLinux(english: Bool) -> String {
        var parts: [String] = []
        if !modifiers.isDisjoint(with: [.control, .command]) { parts.append("Ctrl+") }
        if modifiers.contains(.option) { parts.append("Alt+") }
        if modifiers.contains(.shift) { parts.append("Shift+") }
        // The keyboard is the one of a PC: the key called "delete" here is the one that erases to the left.
        let names = ["return": "Enter", "delete": "Backspace", "forward-delete": "Delete", "print-screen": "Print Screen", "start-menu": "Super"]
        return parts.joined() + (names[key] ?? keyWrittenOnAMac(english: english))
    }

    private func writtenOnWindows(english: Bool) -> String {
        if let command = windowsCommand, command.isDoneWithoutKeys { return command.told(english: english) }
        let typed = typedOnWindows
        var parts: [String] = windowsCommand.map { $0 != .startMenu } == true ? ["Windows"] : []
        // Cmd is Ctrl there, and there is no fn.
        if typed.modifiers.contains(.control) || typed.modifiers.contains(.command) { parts.append("Ctrl") }
        if typed.modifiers.contains(.option) { parts.append("Alt") }
        if typed.modifiers.contains(.shift) { parts.append("Shift") }
        let names: [String: String] = [
            // The key called "delete" here is the one that erases to the left.
            "return": "Enter", "delete": "Backspace", "forward-delete": "Delete", "escape": "Esc", "tab": "Tab",
            "space": english ? "Space" : "Espaço", "up": "↑", "down": "↓", "left": "←", "right": "→",
            "home": "Home", "end": "End", "page-up": "Page Up", "page-down": "Page Down",
            "comma": ",", "period": ".", "slash": "/", "backslash": "\\", "minus": "-", "equal": "=",
            "left-bracket": "[", "right-bracket": "]", "semicolon": ";", "quote": "'", "grave": "`",
            "print-screen": "Print Screen", "start-menu": "Windows",
        ]
        parts.append(names[typed.key] ?? typed.key.uppercased())
        return parts.joined(separator: "+")
    }
}
