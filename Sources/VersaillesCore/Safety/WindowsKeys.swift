import Foundation

/// What a key does on Windows, by the name of the key that does the same on the Mac.
///
/// The rules of the gate know a key by what it does on the Mac: ⌘W closes, ⌘Return sends, ⌘Delete puts an item in the Trash. On
/// Windows the same letters may do something else: Ctrl+D deletes a file in the Explorer, Alt+← leaves the page, Enter opens the
/// file that F2 renames. So the gate finds out first what the key does where it lands, once (`TargetContext.naming`), and there is
/// one copy of each rule. The step itself runs, and is shown, as it came.
extension KeyCombo {
    /// A Windows shortcut somebody wrote or said, by the Mac's name for the same command, which is how a step keeps it: the rest of the app
    /// knows only those, so `ctrl+v` or `alt+f4` would pass as other keys. `typedOnWindows` turns it back when it is typed. A key that would
    /// come back as another stays as it is, except `ctrl+q`, which closes the app where it does anything: it is judged, and typed, as `alt+f4`.
    public var fromWindows: KeyCombo {
        switch (key, modifiers) {
        case ("f4", [.option]): with("q", [.command])
        case ("f4", [.control]): with("w", [.command])
        // Shift+Del erases without the Recycle Bin, as Cmd+Opt+Delete does in the Finder.
        case ("forward-delete", [.shift]): with("delete", [.command, .option])
        case ("tab", _), ("up", _), ("down", _), ("left-bracket", _), ("right-bracket", _), ("delete", [.control]): self
        case (_, [.control]), (_, [.control, .shift]): with(key, modifiers.asCommand)
        default: self
        }
    }

    /// The same for one written on Linux. There ⌘M and ⌘H put the window away, and in an application Ctrl+M and Ctrl+H are other commands.
    package var fromLinux: KeyCombo { modifiers == [.control] && ["m", "h"].contains(key) ? self : fromWindows }

    /// Whether it may delete the item it lands on, for who does not know yet where that is: the delete keys, and on Windows Ctrl+D.
    package func mayDelete(on system: HostSystem = .current) -> Bool {
        if ["delete", "forward-delete"].contains(key) { return true }
        return system == .windows && key == "d" && !modifiers.isDisjoint(with: [.command, .control])
    }

    /// The key of the Mac that does what this one does at `target`; this one itself on the Mac.
    ///
    /// A key that does nothing known keeps its own name, and the gate asks about it as about any other. In doubt between two, the one
    /// that asks more.
    public func meaning(at target: TargetContext) -> KeyCombo {
        // The desktop, the Start menu and the sound have keys of their own, with no other name.
        guard target.system == .windows, !SuspiciousPagePolicy.isSystemKey(self) else { return self }
        let chord = typedOnWindows, app = target.app?.bundleID
        // ⌘ and Control are the same key there, and fn is none.
        var held = chord.modifiers.subtracting([.function])
        if held.remove(.command) != nil { held.insert(.control) }
        let isInText = RiskClassifier.isTextInput(target.element)
        let isInFiles = KnownApplications.isFileManager(app), isMail = KnownApplications.isMailOfWindows(app)

        switch (chord.key, held) {
        case ("f4", [.option]): return with("q", [.command])
        case ("f4", [.control]): return with("w", [.command])
        // The list of what is running, where it is ended.
        case ("escape", [.control, .shift]): return with("escape", [.command, .option])
        case ("tab", [.option]): return with("tab", [.command])
        case ("tab", [.option, .shift]): return with("tab", [.command, .shift])

        // What an item is deleted with. Whatever is gone from where deleted things stay has no way back.
        case ("forward-delete", []) where isInFiles && !isInText, ("d", [.control]) where isInFiles || isMail || target.isAnItemOfAList:
            return with("delete", AskedDeletion.isWhereDeletedThingsStay(target.windowTitle) ? [.command, .option] : [.command])
        case ("forward-delete", [.shift]): return isInText ? with("x", [.command]) : with("delete", [.command, .option])
        case ("forward-delete", [.control, .shift]): return with("delete", [.command, .shift])
        case ("forward-delete", [.control]): return isInText ? with("forward-delete", [.option]) : with("delete", [.command])
        case ("delete", [.control]): return isInText ? with("delete", [.option]) : with("delete", [.command])
        // The lines chosen in a spreadsheet, where it is not the size of the picture.
        case ("minus", [.control]) where !isInText && KnownApplications.isSpreadsheetOfWindows(app): return with("delete", [.command])

        // In the Explorer Backspace goes back, Alt+↑ goes to the folder around, Enter opens, Alt+Enter tells about the item, F2 lets its name be
        // written and Alt+P shows what is in it.
        case ("delete", []) where isInFiles && !isInText && target.element != nil: return with("left-bracket", [.command])
        case ("up", [.option]) where isInFiles: return with("up", [.command])
        case ("return", []) where isInFiles && target.isAnItemAlone: return with("o", [.command])
        case ("return", [.option]) where isInFiles && target.isAnItemAlone: return with("i", [.command])
        case ("f2", []) where isInFiles && target.isAnItemAlone: return with("return", [])
        case ("p", [.option]) where isInFiles && target.isAnItemAlone: return with("y", [.command])

        // Alt+← and Alt+→ go through the pages, from inside a field too.
        case ("left", [.option]): return with("left-bracket", [.command])
        case ("right", [.option]): return with("right-bracket", [.command])
        case ("page-up", [.control]): return with("left-bracket", [.command, .shift])
        case ("page-down", [.control]): return with("right-bracket", [.command, .shift])
        // Both ends of what is in front, and by the word or the paragraph; with Shift, selecting.
        case ("home", [.control]), ("end", [.control]): return with(chord.key, [.command])
        case ("home", [.control, .shift]): return with("up", [.command, .shift])
        case ("end", [.control, .shift]): return with("down", [.command, .shift])
        case ("left", [.control]), ("right", [.control]), ("up", [.control]), ("down", [.control]): return with(chord.key, [.option])
        case ("left", [.control, .shift]), ("right", [.control, .shift]), ("up", [.control, .shift]), ("down", [.control, .shift]):
            return with(chord.key, [.option, .shift])

        case ("f5", []) where target.isWebPage || KnownApplications.isBrowser(app), ("f5", [.control]) where target.isWebPage || KnownApplications.isBrowser(app):
            return with("r", [.command])
        case ("f11", []): return with("f", [.command, .control])
        case ("y", [.control]): return with("z", [.command, .shift])
        // Ctrl+Enter sends there too, by its own name.
        case ("s", [.option]) where isMail || target.sensitiveFlows.contains(.messaging): return with("return", [.command])

        // Ctrl+Tab goes through the tabs, as on the Mac. The others with a bracket or a grave accent are nothing that ⌘ does.
        case ("tab", _), ("left-bracket", _), ("right-bracket", _), ("grave", _): return with(chord.key, held)
        default: return with(chord.key, held.asCommand)
        }
    }

    private func with(_ key: String, _ modifiers: Set<Modifier>) -> KeyCombo {
        var combo = self
        (combo.key, combo.modifiers) = (key, modifiers)
        return combo
    }
}

private extension Set<Modifier> {
    /// These, with ⌘ for Control.
    var asCommand: Set<Modifier> { contains(.control) ? subtracting([.control]).union([.command]) : self }
}

extension TargetContext {
    /// `action` with its key by the name the rules know it by (`KeyCombo.meaning`). The one it came with is kept: the question shows it, and it
    /// is the one the person said. Only once for each step: the name of what a key does may be another key.
    mutating func naming(_ action: Action) -> Action {
        guard pressed == nil, case let .press(combo) = action else { return action }
        let meaning = combo.meaning(at: self)
        guard meaning != combo else { return action }
        pressed = combo
        return .press(meaning)
    }

    mutating func naming(_ step: ActionStep) -> ActionStep {
        var step = step
        step.action = naming(step.action)
        return step
    }

    /// Whether the person said the keys of `combo`, by the names they have on their keyboard.
    func isDictated(_ combo: KeyCombo, by intent: RequestIntent) -> Bool { intent.dictates(pressed ?? combo, on: system) }

    /// On Windows a letter by itself presses the button of a dialog or of an installer that has it underlined, or picks the command of an open
    /// menu; with Alt, from inside a field too. Nothing that was read says which one it is. In a list the letter goes to the name that starts with it.
    func answersToALetter(_ action: Action) -> Bool {
        guard system == .windows, !isInsidePage else { return false }
        let holdsAlt: Bool
        switch action {
        case let .press(combo):
            guard combo.key.count == 1, combo.modifiers.isSubset(of: [.shift, .option]) else { return false }
            holdsAlt = combo.modifiers.contains(.option)
        case let .typeText(text, _):
            guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
            holdsAlt = false
        default:
            return false
        }
        if [.menu, .menuItem, .menuBar].contains(element?.role) { return true }
        // One that only tells something has nothing but its OK.
        guard dialogText != nil && !dialogOnlyTells || isInsideNotice || RiskClassifier.isInstaller(app, window: windowTitle) || PermanentErasure.isAFormatWindow(self)
        else { return false }
        return holdsAlt || !RiskClassifier.isTextInput(element) && ![.list, .row, .cell].contains(element?.role)
    }

    /// An item of a list that may be deleted by itself: not a line of a page, nor a cell of a spreadsheet, where Ctrl+D copies the one above.
    fileprivate var isAnItemOfAList: Bool {
        [.row, .cell].contains(element?.role) && !isWebPage && !surroundings.isACellOfATable
            && !KnownApplications.isSpreadsheetOfWindows(app?.bundleID)
    }

    /// An item of the Explorer with nothing over it that takes the key for a button.
    fileprivate var isAnItemAlone: Bool {
        guard let role = element?.role else { return false }
        return [.list, .row, .cell, .image].contains(role) && sensitiveFlows.isEmpty && dialogText == nil && !isInsideNotice
    }
}

extension ActionStep {
    /// This step as the rules read it at `target`: a key by the name of what it does there. Never for a step that `SafetyGate` will judge,
    /// which reads it by itself.
    public func read(at target: TargetContext) -> ActionStep {
        var target = target
        return target.naming(self)
    }
}
