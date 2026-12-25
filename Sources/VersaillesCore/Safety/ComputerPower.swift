import Foundation

/// What ends the work on a computer with Windows: shutting it down, restarting it, putting it to sleep, leaving the account.
///
/// The menus of the Start button do it at once and close what is open, where the Mac opens a question of its own. So the step that does it is
/// always asked about, whoever asked for it and in whatever words; what only opens the menu, or changes a preference, is not one.
enum ComputerPower: CaseIterable {
    case shutDown, restart, hibernate, sleep, signOut, lock
    /// The window that Alt+F4 opens on the desktop does what is chosen in it.
    case asChosen

    /// What `action` does to the computer by what it presses, or nil when it ends nothing.
    static func ended(by action: Action, _ target: TargetContext) -> ComputerPower? {
        guard isOfWindows(target), !target.isWebPage, !target.isInsidePage, !KnownApplications.isBrowser(target.app?.bundleID) else { return nil }
        let isLetter: Bool
        switch action {
        case let .click(_, button, _) where button == .left: isLetter = false
        case let .performElementAction(_, name) where ["axpress", "axconfirm", "axpick"].contains(name.lowercased()): isLetter = false
        case let .press(combo) where combo.modifiers.isEmpty && ["return", "space"].contains(combo.key): isLetter = false
        // In an open menu a letter presses the item that has it, which may be any of the ones beside this.
        case let .press(combo) where combo.modifiers.isEmpty && combo.key.count == 1: isLetter = true
        default: return nil
        }
        let element = target.element
        if isItsWindow(target) {
            if case let .press(combo) = action, combo.key == "return" { return element.map(leavesItsWindow) == true ? nil : .asChosen }
            guard !isLetter, element.map({ leavesItsWindow($0) || choosing.contains($0.role) }) != true else { return nil }
            return .asChosen
        }
        guard let element, !choosing.subtracting([.row, .cell, .staticText]).contains(element.role) else { return nil }
        let isInTheStartMenu = target.app.map { KnownApplications.isExecutable($0, in: startMenu, on: .windows) } == true
        // A file, a message or a text called "Desligar" is content.
        guard isInTheStartMenu || ![.row, .cell, .staticText].contains(element.role) else { return nil }
        let isOfTheSystem = isInTheStartMenu || KnownApplications.isExplorer(target.app?.bundleID)
        guard !isLetter || isOfTheSystem && element.role == .menuItem else { return nil }
        // The search says after a comma what each thing found is ("shutdown, Executar comando").
        let name = (element.title.flatMap { $0.isEmpty ? nil : $0 } ?? element.label ?? "").split(whereSeparator: { ",\t\n".contains($0) }).first
        return name.flatMap { named(String($0), byItself: isOfTheSystem) }
    }

    /// Whether `action` only locks it: nothing closes, and the person opens it again with their password.
    static func isLocked(by action: Action, _ target: TargetContext) -> Bool {
        if case let .press(combo) = action, combo.windowsCommand == .lockScreen { return true }
        return ended(by: action, target) == .lock
    }

    /// A program with a path of Windows is one of Windows on any machine.
    private static func isOfWindows(_ target: TargetContext) -> Bool {
        target.system == .windows || target.app?.bundleID.map(KnownApplications.isOfWindows) == true
    }

    /// "Desligar ou sair", in the menu of the right button on the Start button, opens the menu with each of them.
    static func onlyOpensItsMenu(_ target: TargetContext) -> Bool {
        isOfWindows(target) && KnownApplications.isExplorer(target.app?.bundleID) && target.element?.role == .menuItem
            && ["desligar ou sair", "shut down or sign out"].contains(SafetyTextAnalysis.normalized(target.element?.title ?? ""))
    }

    /// - Parameter byItself: In the menus of Windows the verb is enough; anywhere else "Desligar" may end a call, and "Reiniciar" a game.
    private static func named(_ name: String, byItself: Bool) -> ComputerPower? {
        let words = RequestIntent.words(SafetyTextAnalysis.normalized(name))
        let verb = words.filter { !computer.contains($0) && !insisting.contains($0) && !updating.contains($0) && !joining.contains($0) }
        guard let power = allCases.first(where: { $0.verbs.contains(verb.joined(separator: " ")) }) else { return nil }
        if byItself || !computer.isDisjoint(with: words) { return power }
        return [.shutDown, .restart, .hibernate].contains(power) && !insisting.union(updating).isDisjoint(with: words) ? power : nil
    }

    private var verbs: Set<String> {
        switch self {
        case .shutDown: ["desligar", "encerrar", "shut down", "shutdown", "power off", "turn off"]
        case .restart: ["reiniciar", "restart", "reboot"]
        case .hibernate: ["hibernar", "hibernate"]
        case .sleep: ["suspender", "sleep", "suspend"]
        case .signOut: ["sair", "sign out", "log out", "log off", "logoff", "logout", "encerrar sessao", "terminar sessao", "fazer logoff"]
        case .lock: ["bloquear", "lock"]
        case .asChosen: []
        }
    }

    private static func isItsWindow(_ target: TargetContext) -> Bool {
        KnownApplications.isExplorer(target.app?.bundleID)
            && ["desligar o windows", "encerrar o windows", "shut down windows"].contains(SafetyTextAnalysis.normalized(target.windowTitle ?? ""))
    }

    private static func leavesItsWindow(_ element: ScreenElement) -> Bool {
        element.subrole == "AXCloseButton" || element.role == .button
            && ["cancelar", "cancel", "ajuda", "help", "fechar", "close"].contains(SafetyTextAnalysis.normalized(element.title ?? element.label ?? ""))
    }

    /// Pressing one of these chooses, writes or turns a preference on, and ends nothing.
    private static let choosing: Set<ElementRole> = [
        .comboBox, .popUpButton, .row, .cell, .staticText, .checkbox, .radio, .slider, .textField, .textArea, .tab,
    ]
    private static let startMenu: Set<String> = ["startmenuexperiencehost", "searchhost", "searchapp", "shellexperiencehost", "shellhost"]
    private static let computer: Set<String> = [
        "computador", "computer", "pc", "windows", "notebook", "laptop", "maquina", "machine", "dispositivo", "device",
    ]
    private static let insisting: Set<String> = ["agora", "now", "mesmo", "assim", "anyway"]
    private static let updating: Set<String> = ["atualizar", "update"]
    private static let joining: Set<String> = ["o", "a", "do", "da", "de", "este", "esse", "seu", "e", "and", "the", "this", "your", "of"]

    // MARK: The question

    /// "Desligar o computador? O que não foi salvo pode se perder."
    func question(english: Bool) -> String {
        let asked = switch self {
        case .shutDown: english ? "Shut down the computer?" : "Desligar o computador?"
        case .restart: english ? "Restart the computer?" : "Reiniciar o computador?"
        case .hibernate: english ? "Hibernate the computer?" : "Hibernar o computador?"
        case .sleep: english ? "Put the computer to sleep?" : "Suspender o computador?"
        case .signOut: english ? "Sign out of Windows?" : "Sair da conta do Windows?"
        case .lock: english ? "Lock the computer?" : "Bloquear o computador?"
        case .asChosen: english ? "Shut down, restart or sign out, as chosen in the window?" : "Desligar, reiniciar ou sair, como está escolhido na janela?"
        }
        return losesWhatIsOpen ? asked + (english ? " Unsaved work may be lost." : " O que não foi salvo pode se perder.") : asked
    }

    private var losesWhatIsOpen: Bool { ![.hibernate, .sleep, .lock].contains(self) }
}
