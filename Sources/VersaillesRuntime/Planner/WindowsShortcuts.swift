import VersaillesCore

extension KeyCombo {
    /// A Windows shortcut the model wrote, by the Mac's name for the same command: the safety gate and the rest of the
    /// app know only those, so `ctrl+v` or `alt+f4` would pass as harmless keys. `WindowsInputDriver.windowsChord` turns
    /// it back when it is typed. A key that would come back as another stays as it is, except `ctrl+q`, which closes the
    /// app where it does anything: it is judged, and typed, as `alt+f4`.
    var fromWindows: KeyCombo {
        let mac: KeyCombo?
        switch (key, modifiers) {
        case ("f4", [.option]): mac = try? KeyCombo(key: "q", modifiers: [.command])
        case ("f4", [.control]): mac = try? KeyCombo(key: "w", modifiers: [.command])
        // Shift+Del erases without the Recycle Bin, as Cmd+Opt+Delete does in the Finder.
        case ("forward-delete", [.shift]): mac = try? KeyCombo(key: "delete", modifiers: [.command, .option])
        // The start and the end of the whole text. Under their own names they are no command of the Mac, and were asked about.
        case ("home", [.control]): mac = try? KeyCombo(key: "up", modifiers: [.command])
        case ("end", [.control]): mac = try? KeyCombo(key: "down", modifiers: [.command])
        // On the Mac these put the window or the app away, and here they do in the driver. In a Windows app they are other commands.
        case ("m", [.control]), ("h", [.control]): mac = nil
        case ("tab", _), ("up", _), ("down", _), ("left-bracket", _), ("right-bracket", _): mac = nil
        case (_, [.control]): mac = try? KeyCombo(key: key, modifiers: [.command])
        case (_, [.control, .shift]): mac = try? KeyCombo(key: key, modifiers: [.command, .shift])
        default: mac = nil
        }
        return mac ?? self
    }
}
