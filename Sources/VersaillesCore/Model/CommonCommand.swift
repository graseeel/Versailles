/// What a request asks for, where the key that does it is not the same on the two systems.
///
/// The rules say what to do, and this table says with which key: "refaz" is ⇧⌘Z on a Mac and Ctrl+Y on Windows, renaming a file is Return or F2,
/// and hiding an application is ⌘H or no key at all (`WindowsCommand`). What is the same key with Ctrl for ⌘ (copy, save, a new tab) is not here:
/// `KeyCombo.typedOnWindows` is enough for it. Nor does that table know these: a Ctrl+H that somebody wrote has to stay Ctrl+H.
///
/// What each of these keys may do is judged where it lands, as any other's (`KeyCombo.meaning`).
public enum CommonCommand: String, CaseIterable, Sendable {
    case redo, lineStart, lineEnd, previousWord, nextWord, deleteWord
    // The file chosen in the file manager.
    case renameFile, openItem, folderAround, duplicateFile, properties, previewFile, deleteItem, eraseItem
    // Windows and applications.
    case hideApp, minimizeWindow, maximizeWindow, windowLeft, windowRight, allWindows, desktopLeft, desktopRight, switchApp, forceQuit, lockScreen
    // The system.
    case search, captureArea, captureScreen, emoji
    case sendMail

    /// The keys, in the order they are pressed, by the names a step gives them.
    public func keys(on system: HostSystem = .current) -> [KeyCombo] {
        switch system {
        case .mac: [onAMac]
        case .windows: onWindows
        // Not full screen, as it is on the Mac: the window fills the screen and keeps its bar. The Mac's keys for "Fill".
        case .linux: [self == .maximizeWindow ? KeyCombo(.f, [.control, .function]) : onAMac]
        }
    }

    private var onAMac: KeyCombo {
        switch self {
        case .redo: KeyCombo(.z, [.command, .shift])
        case .lineStart: KeyCombo(.left, [.command])
        case .lineEnd: KeyCombo(.right, [.command])
        case .previousWord: KeyCombo(.left, [.option])
        case .nextWord: KeyCombo(.right, [.option])
        case .deleteWord: KeyCombo(.delete, [.option])
        case .renameFile: KeyCombo(.return)
        case .openItem: KeyCombo(.down, [.command])
        case .folderAround: KeyCombo(.up, [.command])
        case .duplicateFile: KeyCombo(.d, [.command])
        case .properties: KeyCombo(.i, [.command])
        case .previewFile: KeyCombo(.y, [.command])
        case .deleteItem: KeyCombo(.delete, [.command])
        case .eraseItem: KeyCombo(.delete, [.command, .option])
        case .hideApp: KeyCombo(.h, [.command])
        case .minimizeWindow: KeyCombo(.m, [.command])
        // The window fills the screen, which there is the full screen.
        case .maximizeWindow: KeyCombo(.f, [.command, .control])
        case .windowLeft: KeyCombo(.left, [.control, .function])
        case .windowRight: KeyCombo(.right, [.control, .function])
        case .allWindows: KeyCombo(.up, [.control])
        case .desktopLeft: KeyCombo(.left, [.control])
        case .desktopRight: KeyCombo(.right, [.control])
        case .switchApp: KeyCombo(.tab, [.command])
        case .forceQuit: KeyCombo(.escape, [.command, .option])
        case .lockScreen: KeyCombo(.q, [.command, .control])
        case .search: KeyCombo(.space, [.command])
        case .captureArea: KeyCombo(.four, [.command, .shift])
        case .captureScreen: KeyCombo(.three, [.command, .shift])
        case .emoji: KeyCombo(.space, [.command, .control])
        case .sendMail: KeyCombo(.d, [.command, .shift])
        }
    }

    private var onWindows: [KeyCombo] {
        switch self {
        case .redo: typed(.y, [.control])
        case .lineStart: typed(.home)
        case .lineEnd: typed(.end)
        case .previousWord: typed(.left, [.control])
        case .nextWord: typed(.right, [.control])
        case .deleteWord: typed(.delete, [.control])
        // Enter opens the file, and Ctrl+D throws it away.
        case .renameFile: typed(.f2)
        case .openItem: typed(.return)
        case .folderAround: typed(.up, [.option])
        case .duplicateFile: typed(.c, [.control]) + typed(.v, [.control])
        case .properties: typed(.return, [.option])
        case .previewFile: typed(.p, [.option])
        case .deleteItem: typed(.forwardDelete)
        case .eraseItem: typed(.forwardDelete, [.shift])
        case .hideApp: [KeyCombo(.hideApp)]
        case .minimizeWindow: [KeyCombo(.minimizeWindow)]
        case .maximizeWindow: [KeyCombo(.maximizeWindow)]
        case .windowLeft: [KeyCombo(.windowLeft)]
        case .windowRight: [KeyCombo(.windowRight)]
        case .allWindows: [KeyCombo(.allWindows)]
        case .desktopLeft: [KeyCombo(.desktopLeft)]
        case .desktopRight: [KeyCombo(.desktopRight)]
        case .switchApp: typed(.tab, [.option])
        case .forceQuit: typed(.escape, [.control, .shift])
        case .lockScreen: [KeyCombo(.lockScreen)]
        case .search: [KeyCombo(.searchWindows)]
        case .captureArea: [KeyCombo(.captureArea)]
        case .captureScreen: [KeyCombo(.printScreen)]
        case .emoji: [KeyCombo(.emojiPanel)]
        case .sendMail: typed(.return, [.control])
        }
    }

    /// A key of a PC, by the name a step gives it.
    private func typed(_ key: KeyName, _ modifiers: Set<Modifier> = []) -> [KeyCombo] { [KeyCombo(key, modifiers).fromWindows] }

    /// The command that `keys` are on a Mac, for a line written on Windows by a model that still thinks of one. Only what no keyboard of a PC has, ⌘
    /// or fn, says so: Ctrl+← there goes back a word. `app`: the one in front, for the keys that do something else in the Finder.
    package init?(macKeys keys: KeyCombo, in app: AppRef?) {
        guard !keys.modifiers.isDisjoint(with: [.command, .function]) else { return nil }
        let isInFiles = KnownApplications.isFileManager(app?.bundleID), isMail = KnownApplications.isMailOfWindows(app?.bundleID)
        let found = Self.allCases.first { command in
            switch command {
            // F11 is the full screen there too, and Del is what ⌘Delete is typed as.
            case .maximizeWindow, .deleteItem: return false
            case .openItem, .folderAround, .duplicateFile, .properties, .previewFile: guard isInFiles else { return false }
            case .sendMail: guard isMail else { return false }
            default: break
            }
            return command.onAMac == keys
        }
        guard let found else { return nil }
        self = found
    }
}
