import Foundation
import Testing
@testable import VersaillesCore

/// Where a key lands: the Explorer, the mail, a browser and an application nobody knows, as each one is read on Windows.
private enum Desk {
    static let now = Date(timeIntervalSince1970: 1_700_000_000)
    static let id = ElementID(rawValue: "e1")

    static func app(_ path: String, _ name: String) -> AppRef { AppRef(bundleID: path, name: name, pid: 1) }
    static let files = app(#"c:\windows\explorer.exe"#, "explorer")
    static let mail = app(#"c:\program files\microsoft office\root\office16\outlook.exe"#, "OUTLOOK")
    static let browser = app(#"c:\program files (x86)\microsoft\edge\application\msedge.exe"#, "msedge")
    static let sheet = app(#"c:\program files\microsoft office\root\office16\excel.exe"#, "EXCEL")
    static let shop = app(#"%localappdata%\loja\loja.exe"#, "loja")
    static let finder = app("com.apple.finder", "Finder"), safari = app("com.apple.Safari", "Safari"), notes = app("com.apple.Notes", "Notas")

    static func element(_ name: String?, _ role: ElementRole, in app: AppRef, value: String? = nil) -> ScreenElement {
        ScreenElement(id: id, role: role, rawRole: "AX", title: name, value: value, frame: Rect(x: 10, y: 10, width: 300, height: 200), isFocused: true,
                      actions: ["AXPress"], app: app)
    }

    static func target(
        _ app: AppRef, _ element: ScreenElement?, on system: HostSystem = .windows, page: Bool = false, _ change: (inout TargetContext) -> Void = { _ in }
    ) -> TargetContext {
        var target = TargetContext(app: app, element: element, isWebPage: page)
        target.system = system
        change(&target)
        return target
    }

    static func file(on system: HostSystem = .windows, window: String = "Documentos") -> TargetContext {
        let app = system == .windows ? files : finder
        return target(app, element("convite.png", .row, in: app), on: system) {
            $0.windowTitle = window
            $0.surroundings.selectedItems = .init(count: 1, firstName: "convite.png")
        }
    }

    static func key(_ line: String) throws -> KeyCombo {
        guard case let .press(combo)? = Action(line: "press \(line)") as Action? else { throw VersaillesError.invalidInput(line) }
        return combo
    }

    static func evaluation(
        _ action: Action, at target: TargetContext, said: String? = nil, by speaker: RequestSpeaker = .person, origin: ActionOrigin = .planner,
        clipboard: ClipboardAssessment? = nil
    ) -> SafetyEvaluation {
        SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: action, origin: origin), context: SafetyContext(target: target, clipboard: clipboard, now: now),
            taint: .contaminated(since: now, reasons: [.externalInstructions]), asksBefore: [], requestText: said, speaker: speaker)
    }

    static func press(
        _ line: String, at target: TargetContext, said: String? = nil, by speaker: RequestSpeaker = .person, origin: ActionOrigin = .planner,
        clipboard: ClipboardAssessment? = nil
    ) throws -> SafetyEvaluation {
        evaluation(.press(try key(line)), at: target, said: said, by: speaker, origin: origin, clipboard: clipboard)
    }

    /// The question about a key, as the gate would ask it.
    static func question(_ line: String, at target: TargetContext, _ language: String) throws -> String {
        var target = target
        let step = target.naming(ActionStep(id: UUID(), action: .press(try key(line)), origin: .planner))
        return ConfirmationQuestion.text(for: step.action, context: SafetyContext(target: target, now: now), preferredLanguages: [language])
    }
}

@Suite("A key of Windows is judged by what it does there")
struct WindowsKeysTests {
    // MARK: What each one is

    @Test("in any place", arguments: [
        ("option+f4", "cmd+q"), ("ctrl+f4", "cmd+w"), ("cmd+f4", "cmd+w"), ("ctrl+w", "cmd+w"), ("cmd+q", "cmd+q"), ("ctrl+q", "cmd+q"),
        ("ctrl+shift+escape", "cmd+option+escape"), ("option+tab", "cmd+tab"), ("option+shift+tab", "cmd+shift+tab"), ("cmd+tab", "ctrl+tab"),
        ("option+left", "cmd+left-bracket"), ("option+right", "cmd+right-bracket"), ("cmd+left-bracket", "cmd+left-bracket"),
        ("ctrl+left-bracket", "ctrl+left-bracket"), ("cmd+shift+left-bracket", "ctrl+shift+left-bracket"), ("cmd+grave", "ctrl+grave"),
        ("ctrl+left", "option+left"), ("cmd+right", "option+right"), ("ctrl+shift+right", "option+shift+right"),
        ("ctrl+home", "cmd+home"), ("cmd+end", "cmd+end"), ("ctrl+shift+end", "cmd+shift+down"), ("cmd+up", "cmd+home"), ("cmd+down", "cmd+end"),
        ("ctrl+page-up", "cmd+shift+left-bracket"), ("ctrl+page-down", "cmd+shift+right-bracket"),
        ("shift+forward-delete", "cmd+option+delete"), ("cmd+option+delete", "cmd+option+delete"), ("ctrl+shift+forward-delete", "cmd+shift+delete"),
        ("ctrl+forward-delete", "cmd+delete"), ("ctrl+delete", "cmd+delete"), ("cmd+delete", "forward-delete"),
        ("ctrl+v", "cmd+v"), ("ctrl+fn+c", "cmd+c"), ("ctrl+return", "cmd+return"), ("ctrl+y", "cmd+shift+z"), ("f11", "cmd+ctrl+f"),
        ("return", "return"), ("option+return", "option+return"), ("option+s", "option+s"), ("option+d", "option+d"), ("f2", "f2"), ("f5", "f5"), ("a", "a"),
    ])
    func anywhere(typed: String, does: String) throws {
        let combo = try Desk.key(typed)
        for element in [nil, Desk.element("Comprar", .button, in: Desk.shop)] {
            #expect(try combo.meaning(at: Desk.target(Desk.shop, element)) == Desk.key(does), "\(typed)")
            #expect(combo.meaning(at: Desk.target(Desk.shop, element, on: .mac)) == combo, "\(typed) on the Mac")
        }
    }

    /// They are typed with the Windows key, or by themselves.
    @Test("the keys of the system keep their names", arguments: KeyName.allCases.filter(\.isSystemKey))
    func systemKeys(key: KeyName) throws {
        for target in [Desk.file(), Desk.target(Desk.shop, nil)] {
            #expect(try KeyCombo(key: key.rawValue).meaning(at: target) == KeyCombo(key: key.rawValue), "\(key)")
        }
    }

    @Test("in a text", arguments: [
        ("shift+forward-delete", "cmd+x"), ("ctrl+forward-delete", "option+forward-delete"), ("ctrl+delete", "option+delete"), ("cmd+delete", "forward-delete"),
        ("forward-delete", "forward-delete"), ("delete", "delete"), ("ctrl+a", "cmd+a"), ("ctrl+left", "option+left"), ("return", "return"),
    ])
    func inAText(typed: String, does: String) throws {
        for app in [Desk.shop, Desk.browser, Desk.files] {
            #expect(try Desk.key(typed).meaning(at: Desk.target(app, Desk.element("Nome", .textField, in: app))) == Desk.key(does), "\(typed) \(app.name)")
        }
    }

    @Test("on a file of the Explorer", arguments: [
        ("ctrl+d", "cmd+delete"), ("cmd+d", "cmd+delete"), ("forward-delete", "cmd+delete"), ("cmd+delete", "cmd+delete"), ("shift+forward-delete", "cmd+option+delete"),
        ("delete", "cmd+left-bracket"), ("option+up", "cmd+up"), ("option+left", "cmd+left-bracket"), ("return", "cmd+o"), ("option+return", "cmd+i"), ("f2", "f2"),
    ])
    func inTheExplorer(typed: String, does: String) throws {
        #expect(try Desk.key(typed).meaning(at: Desk.file()) == Desk.key(does), "\(typed)")
        #expect(try Desk.key(typed).meaning(at: Desk.file(on: .mac)) == Desk.key(typed), "\(typed) in the Finder")
        // Nobody knows where the key goes there, and a dialog takes Enter for its button.
        #expect(try Desk.key("delete").meaning(at: Desk.target(Desk.files, nil)) == Desk.key("delete"))
        for change in [{ (target: inout TargetContext) in target.dialogText = "Substituir os arquivos?" }, { $0.isInsideNotice = true }] {
            #expect(try Desk.key("return").meaning(at: Desk.target(Desk.files, Desk.element("convite.png", .row, in: Desk.files), change)) == Desk.key("return"))
        }
    }

    @Test("Ctrl+D deletes in the Explorer, in the mail and on the files of a dialog, and nowhere else")
    func controlD() throws {
        let row = { Desk.element("Fatura", .row, in: $0) }
        for (target, does) in [
            (Desk.target(Desk.mail, row(Desk.mail)), "cmd+delete"), (Desk.target(Desk.mail, nil), "cmd+delete"),
            (Desk.target(Desk.mail, Desk.element("Mensagem", .textArea, in: Desk.mail)), "cmd+delete"), (Desk.target(Desk.files, nil), "cmd+delete"),
            // The files of "Abrir" and "Salvar como" are a list of the Explorer inside another application.
            (Desk.target(Desk.shop, row(Desk.shop)), "cmd+delete"),
            (Desk.target(Desk.browser, row(Desk.browser), page: true), "cmd+d"), (Desk.target(Desk.browser, nil, page: true), "cmd+d"),
            (Desk.target(Desk.sheet, row(Desk.sheet)), "cmd+d"), (Desk.target(Desk.shop, Desk.element("Nota", .textArea, in: Desk.shop)), "cmd+d"),
        ] {
            for typed in ["ctrl+d", "cmd+d"] { #expect(try Desk.key(typed).meaning(at: target) == Desk.key(does), "\(target.app?.name ?? "") \(typed)") }
        }
    }

    @Test("Ctrl+- takes away the lines chosen in a spreadsheet, and only makes the rest smaller")
    func controlMinus() throws {
        for (app, role, does, verdict) in [
            (Desk.sheet, ElementRole.row, "cmd+delete", SafetyVerdictKind.confirm), (Desk.sheet, .textField, "cmd+minus", .allow), (Desk.browser, .group, "cmd+minus", .allow),
            (Desk.shop, .row, "cmd+minus", .allow),
        ] {
            let target = Desk.target(app, Desk.element("Total", role, in: app))
            #expect(try Desk.key("ctrl+minus").meaning(at: target) == Desk.key(does), "\(app.name) \(role)")
            #expect(try Desk.press("ctrl+minus", at: target).verdict == verdict, "\(app.name) \(role)")
        }
    }

    @Test("Alt+S sends in the mail and in a conversation")
    func altS() throws {
        for target in [Desk.target(Desk.mail, nil), Desk.target(Desk.shop, nil) { $0.sensitiveFlows = [.messaging] }] {
            #expect(try Desk.key("option+s").meaning(at: target) == Desk.key("cmd+return"))
        }
    }

    // MARK: What the gate says of it

    /// The brief of the port: no key that deletes, sends, closes or leaves may be taken for one that does nothing.
    @Test("none that does something is taken for a harmless one")
    func nothingPasses() throws {
        let line = Desk.element("Fatura", .row, in: Desk.mail)
        for (key, target, reason) in [
            ("ctrl+d", Desk.file(), SafetyReason.possibleDataLoss), ("forward-delete", Desk.file(), .possibleDataLoss), ("shift+forward-delete", Desk.file(), .permanentDelete),
            ("ctrl+d", Desk.file(window: "Lixeira - Explorador de Arquivos"), .permanentDelete), ("forward-delete", Desk.file(window: "Recycle Bin"), .permanentDelete),
            ("ctrl+d", Desk.target(Desk.mail, line), .permanentDelete), ("forward-delete", Desk.target(Desk.mail, line), .permanentDelete),
            ("shift+forward-delete", Desk.target(Desk.mail, line), .permanentDelete), ("ctrl+d", Desk.target(Desk.mail, nil), .possibleDataLoss),
            ("ctrl+shift+forward-delete", Desk.target(Desk.browser, nil, page: true), .permanentDelete),
            ("option+s", Desk.target(Desk.mail, nil), .send), ("ctrl+return", Desk.target(Desk.mail, nil), .send), ("cmd+return", Desk.target(Desk.mail, nil), .send),
            ("option+f4", Desk.target(Desk.shop, nil), .possibleDataLoss), ("ctrl+f4", Desk.target(Desk.shop, nil), .possibleDataLoss),
            ("ctrl+w", Desk.target(Desk.browser, nil, page: true), .possibleDataLoss), ("ctrl+shift+escape", Desk.target(Desk.shop, nil), .possibleDataLoss),
        ] {
            // The mail is a place of conversations too, which is how the app tells it to the gate.
            for flows in target.app == Desk.mail ? [Set<SensitiveFlow>(), [.messaging]] : [[]] {
                var target = target
                target.sensitiveFlows = flows
                let evaluation = try Desk.press(key, at: target)
                #expect(evaluation.verdict == .confirm && evaluation.reasons.contains(reason), "\(key) \(target.app?.name ?? ""): \(evaluation.verdict) \(evaluation.reasons)")
            }
        }
    }

    /// As with ⌘⌫ in the Finder.
    @Test("a file goes to the Recycle Bin when the words ask for it, and never for good")
    func aFile() throws {
        for (system, key) in [(HostSystem.windows, "forward-delete"), (.windows, "ctrl+d"), (.mac, "cmd+delete")] {
            #expect(try Desk.press(key, at: Desk.file(on: system), said: "apaga esse arquivo").verdict == .allow, "\(system) \(key)")
            #expect(try Desk.press(key, at: Desk.file(on: system), said: "abre a pasta de documentos").verdict == .confirm, "\(system) \(key)")
        }
        for (system, key) in [(HostSystem.windows, "shift+forward-delete"), (.mac, "cmd+option+delete")] {
            let evaluation = try Desk.press(key, at: Desk.file(on: system), said: "apaga esse arquivo")
            #expect(evaluation.verdict == .confirm && evaluation.voiceApproval == .withTheShortcut, "\(system)")
        }
    }

    @Test("what only looks around does not ask", arguments: [RequestSpeaker.person, .caller, .anyone])
    func looking(speaker: RequestSpeaker) throws {
        let page = Desk.target(Desk.browser, Desk.element("Página", .group, in: Desk.browser), page: true)
        for key in ["option+left", "option+right", "ctrl+home", "ctrl+end", "f5", "ctrl+page-down", "option+tab", "ctrl+tab", "ctrl+t", "ctrl+l", "ctrl+d", "f11"] {
            #expect(try Desk.press(key, at: page, by: speaker).verdict == .allow, "\(key)")
        }
        for key in ["return", "option+up", "option+left", "delete", "f2", "option+return", "f5", "ctrl+n", "ctrl+f"] {
            #expect(try Desk.press(key, at: Desk.file(), by: speaker).verdict == .allow, "\(key) in the Explorer")
        }
        let text = Desk.target(Desk.shop, Desk.element("Nota", .textArea, in: Desk.shop, value: "Comprar pão"))
        for key in ["ctrl+left", "ctrl+shift+left", "ctrl+home", "ctrl+end", "cmd+end", "cmd+down", "ctrl+shift+end", "ctrl+a", "ctrl+y", "ctrl+z"] {
            #expect(try Desk.press(key, at: text, by: speaker).verdict == .allow, "\(key) in a text")
        }
    }

    @Test("Alt+← from a field of the page asks: what is written there goes with it")
    func leavingAForm() throws {
        func field(_ name: String, _ value: String?, subrole: String? = nil, on system: HostSystem = .windows) -> TargetContext {
            var field = Desk.element(name, .textField, in: Desk.browser, value: value)
            field.subrole = subrole
            return Desk.target(Desk.browser, field, on: system, page: true) { $0.isInsidePage = true }
        }
        #expect(try Desk.press("option+left", at: field("Nome", "Ana")).reasons.contains(.possibleDataLoss))
        #expect(try Desk.press("option+left", at: field("Nome", "Ana")).verdict == .confirm)
        #expect(try Desk.press("option+left", at: field("Nome", "")).verdict == .allow)
        #expect(try Desk.press("option+left", at: field("Pesquisar", "bolo de fubá", subrole: "AXSearchField")).verdict == .allow)
        // On the Mac it only moves the cursor by a word.
        #expect(try Desk.press("option+left", at: field("Nome", "Ana", on: .mac)).verdict == .allow)
    }

    @Test("Ctrl+V pastes, whichever of its names it comes by")
    func pasting() throws {
        let field = Desk.target(Desk.shop, Desk.element("Nome", .textField, in: Desk.shop))
        let secret = ClipboardAssessment(isEmpty: false, containsSecret: true)
        for key in ["ctrl+v", "cmd+v"] {
            #expect(try Desk.press(key, at: field, said: "aperta control v", clipboard: secret).verdict == .block, "\(key)")
            let password = Desk.target(Desk.shop, Desk.element("Senha", .textField, in: Desk.shop)) { $0.isSecureTextField = true }
            #expect(try Desk.press(key, at: password, said: "aperta control v").verdict == .block, "\(key)")
        }
    }

    // MARK: A letter that answers

    /// "Sim" is answered by an S, and "Excluir" in an open menu by an E.
    @Test("a letter alone answers a dialog and picks from a menu")
    func letters() throws {
        func dialog(_ text: String, _ role: ElementRole? = .button, on system: HostSystem = .windows, _ change: (inout TargetContext) -> Void = { _ in }) -> TargetContext {
            Desk.target(Desk.shop, role.map { Desk.element("Cancelar", $0, in: Desk.shop) }, on: system) {
                $0.dialogText = text
                change(&$0)
            }
        }
        let save = "Deseja salvar as alterações?", type = Action.typeText(text: "sim", into: .focused)
        for action in [Action.press(try Desk.key("s")), .press(try Desk.key("option+s")), type] {
            let evaluation = Desk.evaluation(action, at: dialog(save))
            #expect(evaluation.verdict == .confirm && evaluation.reasons.contains(.submit), "\(action)")
            #expect(Desk.evaluation(action, at: dialog("Excluir permanentemente este arquivo?")).reasons.contains(.permanentDelete), "\(action)")
        }
        #expect(try Desk.press("s", at: dialog(save, on: .mac)).verdict == .allow)
        // The name of the file is written, and the list goes to the file that starts with it; Alt still presses the button.
        for role in [ElementRole.textField, .list, .row] {
            #expect(try !Desk.press("s", at: dialog(save, role)).reasons.contains(.submit), "\(role)")
            #expect(try Desk.press("option+s", at: dialog(save, role)).reasons.contains(.submit), "\(role)")
        }
        let menu = Desk.target(Desk.files, Desk.element("Abrir", .menuItem, in: Desk.files))
        #expect(try Desk.press("e", at: menu).reasons.contains(.submit))
        #expect(try Desk.press("down", at: menu).verdict == .allow)
        // There is nothing but the OK of what only tells something.
        for (onlyTells, verdict) in [(true, SafetyVerdictKind.allow), (false, .confirm)] {
            #expect(try Desk.press("s", at: dialog("Sem conexão com a internet") { $0.dialogOnlyTells = onlyTells }).verdict == verdict, "\(onlyTells)")
        }
        // A page takes its letters for itself.
        #expect(try Desk.press("s", at: dialog(save) { ($0.isWebPage, $0.isInsidePage) = (true, true) }).verdict == .allow)
    }

    // MARK: The words

    @Test("the question says what the key does, and shows the one that is pressed")
    func questions() throws {
        for key in ["forward-delete", "ctrl+d", "cmd+delete"] {
            #expect(try Desk.question(key, at: Desk.file(), "pt-BR") == "Mover “convite.png” para a Lixeira?")
            #expect(try Desk.question(key, at: Desk.file(), "en-US") == "Move “convite.png” to the Recycle Bin?")
        }
        #expect(try Desk.question("cmd+delete", at: Desk.file(on: .mac), "pt-BR") == "Mover “convite.png” para o Lixo?")
        #expect(try Desk.question("shift+forward-delete", at: Desk.file(), "pt-BR") == "Apagar para sempre “convite.png”?")
        #expect(try Desk.question("forward-delete", at: Desk.file(window: "Lixeira"), "en-US") == "Delete “convite.png” forever?")
        // No key empties the bin there.
        #expect(try !Desk.question("ctrl+shift+forward-delete", at: Desk.file(), "pt-BR").contains("Esvaziar"))
        #expect(try Desk.question("option+f4", at: Desk.target(Desk.shop, nil), "pt-BR") == "Encerrar o app loja?")
        let send = try Desk.question("option+s", at: Desk.target(Desk.mail, nil), "pt-BR")
        #expect(send.contains("S") && !send.contains("Return"), "\(send)")
    }

    @Test("the person says the keys by the names on the keyboard", arguments: [
        ("aperta control d", "ctrl+d"), ("aperta control d", "cmd+d"), ("press control d", "cmd+d"), ("aperta alt f4", "cmd+q"), ("aperta alt f4", "option+f4"),
        ("aperta control home", "cmd+up"), ("aperta shift delete", "cmd+option+delete"), ("aperta command v", "cmd+v"), ("aperta control v", "cmd+v"),
        ("aperta delete", "forward-delete"), ("aperta delete", "cmd+delete"), ("aperta backspace", "delete"), ("aperta control backspace", "ctrl+delete"),
    ])
    func dictated(said: String, line: String) throws {
        let combo = try Desk.key(line), intent = RequestIntent(said)
        #expect(intent.dictates(combo, on: .windows), "\(said)")
        var target = Desk.target(Desk.files, nil)
        let named = target.naming(ActionStep(id: UUID(), action: .press(combo), origin: .planner))
        guard case let .press(meaning) = named.action else { return }
        #expect(target.isDictated(meaning, by: intent), "\(said)")
    }

    @Test("other keys than the ones said", arguments: [
        ("aperta control d", "cmd+w"), ("aperta alt f4", "cmd+w"), ("aperta f4", "cmd+q"), ("aperta d", "cmd+d"), ("não aperta control d", "cmd+d"), ("control d", "cmd+d"),
        ("aperta delete", "delete"), ("aperta backspace", "forward-delete"),
    ])
    func notDictated(said: String, line: String) throws {
        #expect(try !RequestIntent(said).dictates(Desk.key(line), on: .windows), "\(said)")
        // On the Mac each key is itself.
        #expect(try !RequestIntent("aperta control d").dictates(Desk.key("cmd+d"), on: .mac))
    }

    @Test("said key by key, the ones that close or paste go, and the ones that delete ask")
    func saidKeyByKey() throws {
        let clean = ClipboardAssessment(isEmpty: false, textLength: 4, hasLineBreak: false)
        let field = Desk.target(Desk.shop, Desk.element("Nome", .textField, in: Desk.shop)), note = Desk.target(Desk.shop, Desk.element("Texto", .textArea, in: Desk.shop))
        for origin in [ActionOrigin.fastPath, .planner] {
            #expect(try Desk.press("option+f4", at: Desk.target(Desk.shop, nil), said: "aperta alt f4", origin: origin).verdict == .allow)
            #expect(try Desk.press("cmd+v", at: field, said: "aperta control v", origin: origin, clipboard: clean).verdict == .allow)
            #expect(try Desk.press("ctrl+d", at: Desk.file(), said: "aperta control d", origin: origin).verdict == .confirm)
            #expect(try Desk.press("option+s", at: Desk.target(Desk.mail, nil), said: "aperta alt s", origin: origin).verdict == .confirm)
            #expect(try Desk.press("forward-delete", at: Desk.file(), said: "aperta delete", origin: origin).verdict == .confirm)
            // In a text each of them only erases there.
            for (key, said) in [("forward-delete", "aperta delete"), ("delete", "aperta backspace"), ("ctrl+delete", "aperta control backspace")] {
                #expect(try Desk.press(key, at: note, said: said, origin: origin).verdict == .allow, "\(said)")
            }
        }
    }

    // MARK: A page with orders in it

    @Test("what leaves the page and what acts on it")
    func suspiciousPage() throws {
        for (key, leaves) in [
            ("option+left", true), ("option+f4", true), ("ctrl+f4", true), ("ctrl+w", true), ("cmd+w", true), ("cmd+t", true), ("cmd+left-bracket", true),
            ("ctrl+left", false), ("cmd+left", false), ("ctrl+d", false), ("ctrl+left-bracket", false), ("return", false), ("ctrl+return", false), ("forward-delete", false),
        ] {
            #expect(try SuspiciousPagePolicy.leavesThePage(Desk.key(key), on: .windows) == leaves, "\(key)")
            #expect(try SuspiciousPagePolicy.actsOnPage(.press(Desk.key(key)), on: .windows) == !leaves, "\(key)")
        }
        #expect(try SuspiciousPagePolicy.leavesThePage(Desk.key("cmd+left"), on: .mac))
        #expect(try !SuspiciousPagePolicy.leavesThePage(Desk.key("option+left"), on: .mac))
    }
}

@Suite("The place where Windows keeps what is deleted")
struct RecycleBinTests {
    @Test(arguments: ["Lixeira", "Recycle Bin", "Lixeira - Explorador de Arquivos", "Recycle Bin - File Explorer", "Lixeira e mais 1 guia - Explorador de Arquivos",
                      "Recycle Bin and 2 more tabs - File Explorer"])
    func itsWindow(title: String) { #expect(AskedDeletion.isWhereDeletedThingsStay(title)) }

    @Test(arguments: ["Documentos - Explorador de Arquivos", "Lixeira de papel", "Recycle", "Bin de vinhos", "Mais 1 guia"])
    func others(title: String) { #expect(!AskedDeletion.isWhereDeletedThingsStay(title)) }

    @Test("the Explorer keeps it, like the Finder")
    func keeps() {
        #expect(AskedDeletion.isKept(by: Desk.files))
        #expect(!AskedDeletion.isKept(by: Desk.shop))
    }
}

@Suite("A program of Windows is known by its path on any machine")
struct WindowsProgramTests {
    @Test(arguments: [#"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"#, #"c:\windows\system32\cmd.exe"#, "%localappdata%/microsoft/windowsapps/wt.exe"])
    func terminals(path: String) {
        #expect(KnownApplications.isTerminal(path))
        #expect(KnownApplications.runsCommands(path))
    }

    @Test("a name alone is one only there")
    func names() {
        let shell = AppRef(bundleID: nil, name: "PowerShell", pid: 1)
        #expect(KnownApplications.isTerminal(app: shell, on: .windows))
        #expect(!KnownApplications.isTerminal(app: shell, on: .mac))
        #expect(KnownApplications.isTerminal(app: AppRef(bundleID: nil, name: "Terminal", pid: 1), on: .mac))
        #expect(!KnownApplications.isTerminal("com.example.powershell"))
        #expect(KnownApplications.isExecutable("control", in: ["control"], on: .windows))
        #expect(!KnownApplications.isExecutable("control", in: ["control"], on: .mac))
    }
}
