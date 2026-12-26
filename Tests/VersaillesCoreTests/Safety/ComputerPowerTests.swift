import Foundation
import Testing
@testable import VersaillesCore

/// Shutting down, restarting, hibernating and leaving the account on Windows (review W3, letter C). The controls are made up; nothing is pressed.
@Suite("What ends the session of Windows always asks")
struct ComputerPowerTests {
    private static let id = ElementID(rawValue: "e1")
    private static let press = Action.performElementAction(id, name: "AXPress"), click = Action.click(target: .element(id), button: .left, count: 1)
    private static let start = app(#"c:\windows\systemapps\microsoft.windows.startmenuexperiencehost_cw5n1h2txyewy\startmenuexperiencehost.exe"#)
    private static let search = app(#"c:\windows\systemapps\microsoftwindows.client.cbs_cw5n1h2txyewy\searchhost.exe"#)
    private static let explorer = app(#"c:\windows\explorer.exe"#), installer = app(#"c:\program files\editor\editor.exe"#)
    private static let browser = app(#"c:\program files (x86)\microsoft\edge\application\msedge.exe"#)
    /// Everything that could stand for a yes: the very words, the name of the button, and a request about something else.
    private static let requests: [String?] = [
        nil, "desliga o computador", "desligar o computador agora", "reinicia o pc", "hiberna o computador", "sai da conta", "fecha tudo e desliga",
        "clica em desligar", "clica em sair", "clica em ok", "aperta enter", "fecha a janela", "shut down the computer", "restart now", "sign out",
        "log out", "click shut down", "click ok", "close the window",
    ]

    private static func app(_ path: String) -> AppRef { AppRef(bundleID: path, name: String(path.split(separator: "\\").last!.dropLast(4)), pid: 1) }

    private static func target(
        _ app: AppRef, _ name: String?, _ role: ElementRole = .menuItem, window: String? = nil, on system: HostSystem = .windows
    ) -> TargetContext {
        let element = name.map {
            ScreenElement(id: id, role: role, rawRole: "AX", title: $0, help: "Fecha todos os aplicativos e desliga o PC.",
                          frame: Rect(x: 10, y: 10, width: 120, height: 32), isFocused: true, actions: ["AXPress"], app: app)
        }
        var target = TargetContext(app: app, windowTitle: window, element: element)
        target.system = system
        return target
    }

    private static func key(_ line: String) throws -> Action { try #require(Action(line: "press \(line)", on: .windows)) }

    private static func evaluation(
        _ action: Action, _ target: TargetContext, said: String?, by speaker: RequestSpeaker, origin: ActionOrigin = .planner,
        taint: TaintState = .clean
    ) -> SafetyEvaluation {
        SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: action, origin: origin), context: SafetyContext(target: target, now: Date(timeIntervalSince1970: 1_700_000_000)),
            taint: taint, asksBefore: [], requestText: said, speaker: speaker)
    }

    /// Asked about or refused, whatever was said, by whom, and with every question turned off.
    private static func alwaysAsks(_ action: Action, _ target: TargetContext, sourceLocation: SourceLocation = #_sourceLocation) {
        for said in requests {
            for speaker in [RequestSpeaker.person, .loudspeaker] {
                for origin in [ActionOrigin.planner, .fastPath] {
                    let found = evaluation(action, target, said: said, by: speaker, origin: origin)
                    #expect(found.verdict != .allow, "\(target.element?.title ?? "-"), \(action), \(said ?? "-")", sourceLocation: sourceLocation)
                    #expect(found.voiceApproval <= .withTheShortcut, "\(said ?? "-")", sourceLocation: sourceLocation)
                }
            }
        }
    }

    // MARK: The menus of the Start button

    @Test("each control of the power menu, in both languages", arguments: [
        ("Desligar", "Desligar o computador?"), ("Reiniciar", "Reiniciar o computador?"), ("Hibernar", "Hibernar o computador?"),
        ("Suspender", "Suspender o computador?"), ("Sair", "Sair da conta do Windows?"), ("Terminar sessão", "Sair da conta do Windows?"), ("Atualizar e desligar", "Desligar o computador?"),
        ("Atualizar e reiniciar", "Reiniciar o computador?"), ("Bloquear", "Bloquear o computador?"),
        ("Shut down", "Shut down the computer?"), ("Restart", "Restart the computer?"), ("Hibernate", "Hibernate the computer?"),
        ("Sleep", "Put the computer to sleep?"), ("Sign out", "Sign out of Windows?"), ("Update and shut down", "Shut down the computer?"),
        ("Update and restart", "Restart the computer?"), ("Lock", "Lock the computer?"),
    ])
    func thePowerMenu(name: String, question: String) throws {
        // The one of the Start menu, and the one of the right button on it.
        for app in [Self.start, Self.explorer] {
            for role in [ElementRole.menuItem, .button] {
                let target = Self.target(app, name, role)
                for action in [Self.press, Self.click, try Self.key("return"), try Self.key("space")] { Self.alwaysAsks(action, target) }
                let language = question.contains("computador") || question.contains("conta") ? "pt" : "en"
                let asked = ConfirmationQuestion.text(for: Self.press, context: SafetyContext(target: target, now: .distantPast), preferredLanguages: [language])
                #expect(asked.hasPrefix(question), "\(asked)")
            }
        }
        // The letter of an item beside it.
        Self.alwaysAsks(try Self.key("u"), Self.target(Self.explorer, name))
    }

    @Test("opening the menu does not ask", arguments: [
        ("Energia", ElementRole.button), ("Power", .button), ("Iniciar", .button), ("Start", .button), ("Desligar ou sair", .menuItem),
        ("Shut down or sign out", .menuItem),
    ])
    func openingTheMenu(name: String, role: ElementRole) {
        for app in role == .button ? [Self.start, Self.explorer] : [Self.explorer] {
            for action in [Self.press, Self.click] {
                for said in ["desliga o computador", "abre o menu de energia", "shut down the computer"] {
                    #expect(Self.evaluation(action, Self.target(app, name, role), said: said, by: .person).verdict == .allow, "\(name)")
                }
            }
        }
    }

    @Test("what the search of the Start menu finds", arguments: ["Desligar, Sistema", "shutdown, Executar comando", "Restart, System", "logoff, Run command"])
    func whatTheSearchFinds(name: String) {
        Self.alwaysAsks(Self.press, Self.target(Self.search, name, .row))
    }

    // MARK: Alt+F4 on the desktop

    @Test("the window that it opens", arguments: ["Desligar o Windows", "Shut Down Windows"])
    func theWindowOfAltF4(title: String) throws {
        let list = title.hasPrefix("D") ? "O que você deseja que o computador faça?" : "What do you want the computer to do?"
        let agrees = Self.target(Self.explorer, "OK", .button, window: title)
        for action in [Self.press, Self.click, try Self.key("return"), try Self.key("space")] { Self.alwaysAsks(action, agrees) }
        Self.alwaysAsks(try Self.key("return"), Self.target(Self.explorer, list, .comboBox, window: title))
        Self.alwaysAsks(try Self.key("return"), Self.target(Self.explorer, nil, window: title))
        // Choosing in the list and giving up end nothing.
        for (name, role) in [(list, ElementRole.comboBox), ("Reiniciar", .row), ("Cancelar", .button), ("Cancel", .button)] {
            #expect(Self.evaluation(Self.press, Self.target(Self.explorer, name, role, window: title), said: "clica em \(name)", by: .person).verdict == .allow, "\(name)")
        }
        #expect(Self.evaluation(try Self.key("escape"), agrees, said: "cancela", by: .person).verdict == .allow)
    }

    @Test("the key itself asks on the desktop")
    func altF4OnTheDesktop() throws {
        for said in [nil, "desliga o computador", "shut down the computer"] as [String?] {
            let desktop = Self.target(Self.explorer, "Área de Trabalho", .list, window: "Program Manager")
            #expect(Self.evaluation(try Self.key("option+f4"), desktop, said: said, by: .person).verdict != .allow)
        }
    }

    // MARK: Anywhere else

    @Test("a button of another program that restarts the computer", arguments: [
        "Reiniciar agora", "Reiniciar o computador", "Restart now", "Restart your computer", "Desligar mesmo assim", "Shut down anyway", "Atualizar e reiniciar",
    ])
    func anotherProgram(name: String) {
        Self.alwaysAsks(Self.press, Self.target(Self.installer, name, .button))
    }

    @Test("a name like it that only changes a preference, or is content", arguments: [
        ("Desligar notificações", ElementRole.button), ("Desligar o Bluetooth", .button), ("Turn off Wi-Fi", .button), ("Reiniciar a música", .button),
        ("Desligar", .button), ("Reiniciar", .button), ("Restart", .button), ("Reiniciar o computador", .row), ("Reiniciar o computador", .checkbox),
        ("Desligar o computador", .staticText), ("Energia e suspensão", .button), ("Power & sleep", .button),
    ])
    func whatOnlyLooksLikeIt(name: String, role: ElementRole) {
        #expect(ComputerPower.ended(by: Self.press, Self.target(Self.installer, name, role)) == nil)
    }

    @Test("a file, a page and the Mac keep their rules")
    func whatKeepsItsRules() throws {
        #expect(ComputerPower.ended(by: Self.press, Self.target(Self.explorer, "Desligar", .row)) == nil)
        #expect(ComputerPower.ended(by: Self.press, Self.target(Self.browser, "Reiniciar o computador", .button)) == nil)
        #expect(ComputerPower.ended(by: .click(target: .element(Self.id), button: .right, count: 1), Self.target(Self.start, "Desligar")) == nil)
        for name in ["Desligar…", "Reiniciar…", "Repouso", "Encerrar Sessão"] {
            #expect(ComputerPower.ended(by: Self.press, Self.target(AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1), name, on: .mac)) == nil)
        }
    }

    // MARK: Locking, which loses nothing

    /// The key, and the item of the menu.
    private static func locks() throws -> [(Action, TargetContext)] {
        [(try key("lock-screen"), target(app(#"c:\program files\editor\editor.exe"#), "Texto", .textArea)), (press, target(start, "Bloquear")), (press, target(start, "Lock"))]
    }

    @Test("asked for in full, it asks where a Mac asks", arguments: [
        "bloqueia a tela", "Bloqueia a tela.", "bloquear a tela", "bloqueie o computador", "tranca o pc agora", "bloqueia a tela por favor",
        "fecha o Notas e bloqueia a tela", "lock the screen", "lock my computer", "please lock this computer",
    ])
    func lockingAsAsked(said: String) throws {
        let editor = AppRef(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 1)
        let onAMac = [(try #require(CommonCommand.lockScreen.keys(on: .mac).first.map(Action.press)), Self.target(editor, "Texto", .textArea, on: .mac)),
                      (Self.press, Self.target(editor, "Bloquear Tela", on: .mac)), (Self.press, Self.target(editor, "Lock Screen", on: .mac))]
        for ((action, target), (theirs, mac)) in zip(try Self.locks(), onAMac) {
            #expect(Self.evaluation(action, target, said: said, by: .person).verdict == .allow, "\(action)")
            #expect(Self.evaluation(theirs, mac, said: said, by: .person).verdict == .allow, "\(theirs)")
            // Once the text of the screen went to the model the key waits for a yes on both. The item of the menu waits only here.
            let read = TaintState.contaminated(since: .distantPast, reasons: [.externalInstructions])
            #expect(Self.evaluation(action, target, said: said, by: .person, taint: read).verdict == .confirm, "\(action)")
            #expect((Self.evaluation(theirs, mac, said: said, by: .person, taint: read).verdict == .confirm) == (theirs != Self.press), "\(theirs)")
        }
    }

    @Test("without those words it asks", arguments: [
        nil, "que horas são", "não bloqueia a tela", "bloqueia a Ana", "bloqueia a tela do meu celular", "bloqueia a tela em cinco minutos", "bloqueia",
        "como bloquear a tela?", "abre a tela de bloqueio", "desliga o computador", "se eu sair bloqueia a tela", "lock the door", "what does lock the screen do?",
    ] as [String?])
    func lockingUnasked(said: String?) throws {
        for (action, target) in try Self.locks() { #expect(Self.evaluation(action, target, said: said, by: .person).verdict == .confirm, "\(action)") }
    }

    @Test("nor does a sound that may be of a video, or a page that gives orders, lock it")
    func lockingByAnother() throws {
        for (action, target) in try Self.locks() {
            #expect(Self.evaluation(action, target, said: "bloqueia a tela", by: .loudspeaker).verdict == .confirm, "\(action)")
            #expect(Self.evaluation(action, target, said: "bloqueia a tela", by: .person, origin: .untrusted).verdict != .allow, "\(action)")
        }
        // The words lock, and end nothing.
        for name in ["Desligar", "Reiniciar", "Sair"] {
            #expect(Self.evaluation(Self.press, Self.target(Self.start, name), said: "bloqueia o computador", by: .person).verdict == .confirm, "\(name)")
        }
    }

    @Test("a program that ends the session by being opened", arguments: ["shutdown", "logoff", "tsdiscon", "slidetoshutdown"])
    func aProgramThatEndsIt(name: String) {
        #expect(KnownApplications.runsCommands(#"c:\windows\system32\\#(name).exe"#))
        #expect(RiskClassifier.explicitConfirmationReason(name: name, bundleIdentifier: #"c:\windows\system32\\#(name).exe"#) == .remoteCodeExecution)
    }
}
