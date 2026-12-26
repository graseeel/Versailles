import Foundation
import Testing
@testable import VersaillesCore

/// Questions about what does no harm, asked of somebody who had just asked for it: a key that only moves, a folder, a copy.
/// Each one runs for whoever is near the Mac, and beside it is the step that looks alike and still asks.
private enum Near {
    static let now = Date(timeIntervalSince1970: 1_700_000_000)
    static let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 1)
    static let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 2)
    static let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 3)
    static let terminal = AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 4)
    static let messages = AppRef(bundleID: "com.apple.MobileSMS", name: "Mensagens", pid: 5)
    static let editor = AppRef(bundleID: "com.example.editor", name: "Editor", pid: 6)

    /// Whoever asks from near the Mac: the shortcut or the keyboard, the name, the open window in silence or heard in the room.
    static let speakers: [RequestSpeaker] = [.person, .caller, .anyone]
    static let read = TaintState.contaminated(since: now, reasons: [.externalInstructions])

    static func element(_ title: String?, _ role: ElementRole = .textArea, in app: AppRef, subrole: String? = nil) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "e1"), role: role, rawRole: "AX", subrole: subrole, title: title,
                      frame: Rect(x: 10, y: 10, width: 300, height: 200), isEnabled: true, isFocused: true, actions: ["AXPress"], app: app)
    }

    static func key(_ key: String, _ modifiers: Set<Modifier> = []) throws -> Action {
        .press(try KeyCombo(key: key, modifiers: modifiers))
    }

    static let click = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)

    static func verdict(
        _ action: Action, on element: ScreenElement?, in app: AppRef, by speaker: RequestSpeaker, said: String? = nil,
        origin: ActionOrigin = .planner, taint: TaintState = read, injection: Double? = nil, clipboard: ClipboardAssessment? = nil,
        change: (inout TargetContext) -> Void = { _ in }
    ) -> SafetyVerdictKind {
        var target = TargetContext(app: app, element: element, isWebPage: app == safari)
        target.system = .mac
        change(&target)
        return SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: action, origin: origin),
            context: SafetyContext(target: target, clipboard: clipboard, injectionProbability: injection, now: now),
            taint: taint, asksBefore: [.deletePermanently, .passwordManagersAndInstallers], requestText: said, speaker: speaker).verdict
    }

    /// With a loudspeaker on, a sound nobody measured, a page that gives orders, or a step nobody asked for, it asks as ever.
    static func expectAsIfNothingChanged(
        _ action: Action, on element: ScreenElement?, in app: AppRef, said: String? = nil, clipboard: ClipboardAssessment? = nil,
        sourceLocation: SourceLocation = #_sourceLocation, change: (inout TargetContext) -> Void = { _ in }
    ) {
        for speaker in [RequestSpeaker.overheard, .loudspeaker] {
            #expect(verdict(action, on: element, in: app, by: speaker, said: said, clipboard: clipboard, change: change) != .allow,
                    "\(speaker)", sourceLocation: sourceLocation)
        }
        #expect(verdict(action, on: element, in: app, by: .person, said: said, origin: .untrusted, clipboard: clipboard, change: change) != .allow,
                "untrusted", sourceLocation: sourceLocation)
        for (taint, injection) in [(TaintState.contaminated(since: now, reasons: [.injectionScore]), Double?.none), (read, 0.6), (read, 0.9)] {
            #expect(verdict(action, on: element, in: app, by: .anyone, said: said, taint: taint, injection: injection, clipboard: clipboard,
                            change: change) != .allow, "\(taint) \(injection ?? 0)", sourceLocation: sourceLocation)
        }
    }
}

@Suite("Keys that only move do not ask")
struct KeysThatOnlyMoveTests {
    /// Home and End alone go for everybody, in a text, in a list or where nobody can tell what has the focus.
    @Test("the start and the end of what is in front", arguments: ["home", "end"], [Modifier.command, .control])
    func endsOfWhatIsInFront(key: String, modifier: Modifier) throws {
        let press = try Near.key(key, [modifier]), alone = try Near.key(key), said = "vai pro final"
        let note = Near.element("Editor de nota", in: Near.notes), list = Near.element("Lista de notas", .list, in: Near.notes)
        for (focus, app) in [(note, Near.notes), (list, Near.notes), (nil, Near.notes), (Near.element("Texto", in: Near.editor), Near.editor),
                             (Near.element("Página", .group, in: Near.safari), Near.safari), (list, Near.finder)] as [(ScreenElement?, AppRef)] {
            for speaker in Near.speakers + [.overheard] {
                #expect(Near.verdict(press, on: focus, in: app, by: speaker, said: said) == .allow, "\(speaker), \(focus?.title ?? "") in \(app.name)")
                #expect(Near.verdict(alone, on: focus, in: app, by: speaker, said: said) == .allow, "\(speaker), alone")
            }
            // Asked by a sound of the Mac, by the page, or with a page that gives orders, it asks as ever.
            #expect(Near.verdict(press, on: focus, in: app, by: .loudspeaker, said: said) == .confirm)
            #expect(Near.verdict(press, on: focus, in: app, by: .person, said: said, origin: .untrusted) != .allow)
            #expect(Near.verdict(press, on: focus, in: app, by: .overheard, said: said, injection: 0.9) != .allow)
            #expect(Near.verdict(press, on: focus, in: app, by: .anyone, said: said, taint: .contaminated(since: Near.now, reasons: [.injectionScore])) != .allow)
        }
        #expect(Near.verdict(press, on: Near.element("Mensagem", in: Near.messages), in: Near.messages, by: .overheard, said: said, change: { $0.sensitiveFlows = [.messaging] }) == .allow)
    }

    /// Where Home and End alone ask, these ask, and so do the same keys with another one pressed.
    @Test("and nowhere else", arguments: ["home", "end"], [Modifier.command, .control])
    func endsAskWhereTheKeysAloneAsk(key: String, modifier: Modifier) throws {
        let note = Near.element("Editor de nota", in: Near.notes)
        for change in [{ $0.sensitiveFlows = [.checkout] }, { $0.isSystemSettingsSurface = true }, { $0.isShellSurface = true }, { $0.isPasswordManagerSurface = true },
                       { $0.isFocusedElementSecure = true }] as [(inout TargetContext) -> Void] {
            for keys in [[], [modifier]] as [Set<Modifier>] {
                #expect(try Near.verdict(Near.key(key, keys), on: note, in: Near.notes, by: .person, change: change) != .allow)
            }
        }
        for more in [Modifier.option, modifier == .command ? .control : .command] {
            #expect(try Near.verdict(Near.key(key, [modifier, more]), on: note, in: Near.notes, by: .person) == .confirm, "\(more)")
        }
    }

    @Test("the folders of the Go menu, in the Finder", arguments: ["a", "c", "d", "f", "g", "h", "i", "k", "l", "o", "r", "s", "u"])
    func foldersOfTheFinder(key: String) throws {
        let press = try Near.key(key, [.command, .shift]), desktop = Near.element("Mesa", .list, in: Near.finder)
        for speaker in Near.speakers {
            #expect(Near.verdict(press, on: desktop, in: Near.finder, by: speaker, said: "abre a pasta") == .allow, "\(speaker)")
            #expect(Near.verdict(press, on: nil, in: Near.finder, by: speaker) == .allow, "\(speaker), focus unknown")
        }
    }

    @Test("the downloads folder")
    func downloads() throws {
        let press = try Near.key("l", [.command, .option]), desktop = Near.element("Mesa", .list, in: Near.finder)
        for speaker in Near.speakers {
            #expect(Near.verdict(press, on: desktop, in: Near.finder, by: speaker, said: "open my downloads folder") == .allow, "\(speaker)")
        }
        Near.expectAsIfNothingChanged(press, on: desktop, in: Near.finder, said: "open my downloads folder")
    }

    /// The same keys do something else anywhere else, and the Finder has keys that delete, eject and connect.
    @Test("only there, and only those")
    func otherKeys() throws {
        for (key, modifiers) in [("l", [.command, .option]), ("h", [.command, .shift]), ("d", [.command, .shift]), ("o", [.command, .shift])] as [(String, Set<Modifier>)] {
            for (app, focus) in [(Near.editor, Near.element("Texto", in: Near.editor)), (Near.safari, Near.element("Página", .group, in: Near.safari))] {
                #expect(try Near.verdict(Near.key(key, modifiers), on: focus, in: app, by: .person) == .confirm, "\(key) in \(app.name)")
            }
        }
        let desktop = Near.element("Mesa", .list, in: Near.finder)
        for (key, modifiers) in [("e", [.command]), ("k", [.command]), ("delete", [.command, .shift]), ("delete", [.command, .option]), ("v", [.command, .option]), ("l", [.command, .control])] as [(String, Set<Modifier>)] {
            #expect(try Near.verdict(Near.key(key, modifiers), on: desktop, in: Near.finder, by: .person) == .confirm, "\(key)")
        }
    }
}

@Suite("Copying and pasting what the words asked for do not ask")
struct CopyAndPasteAskedForTests {
    private static let line = ClipboardAssessment(isEmpty: false, textLength: 20, hasLineBreak: false)
    private static let lines = ClipboardAssessment(isEmpty: false, textLength: 20, hasLineBreak: true)

    @Test("a copy", arguments: ["Copia o título da página.", "copia isso", "copia o link", "Copy the headline.", "copy that"])
    func copy(said: String) throws {
        let press = try Near.key("c", [.command]), title = Near.element("Título", .staticText, in: Near.safari)
        let item = Near.element("Copiar Link", .menuItem, in: Near.safari)
        for speaker in Near.speakers {
            #expect(Near.verdict(press, on: title, in: Near.safari, by: speaker, said: said) == .allow, "\(speaker)")
            #expect(Near.verdict(Near.click, on: item, in: Near.safari, by: speaker, said: said) == .allow, "\(speaker), menu")
        }
        Near.expectAsIfNothingChanged(press, on: title, in: Near.safari, said: said)
        Near.expectAsIfNothingChanged(Near.click, on: item, in: Near.safari, said: said)
    }

    @Test("a paste", arguments: ["Cola na nota.", "cola aqui", "copia o título e cola na nota", "Paste it in the note.", "paste it here"])
    func paste(said: String) throws {
        let press = try Near.key("v", [.command]), note = Near.element("Editor de nota", in: Near.notes)
        for speaker in Near.speakers {
            for clipboard in [Self.line, Self.lines] {
                #expect(Near.verdict(press, on: note, in: Near.notes, by: speaker, said: said, clipboard: clipboard) == .allow, "\(speaker)")
            }
        }
        Near.expectAsIfNothingChanged(press, on: note, in: Near.notes, said: said, clipboard: Self.line)
    }

    @Test("the words must ask for that very thing", arguments: [
        ("copia o título", "v"), ("cola na nota", "c"), ("resume a página", "c"), ("resume a página", "v"), ("não copia isso", "c"),
        ("não cola nada", "v"), ("copy the headline", "v"), ("paste it here", "c"), ("cola", "x"), ("copia", "x"),
    ])
    func anotherThing(said: String, key: String) throws {
        let note = Near.element("Editor de nota", in: Near.notes)
        #expect(try Near.verdict(Near.key(key, [.command]), on: note, in: Near.notes, by: .anyone, said: said, clipboard: Self.line) == .confirm)
    }

    @Test("not in a terminal, nor near a password or a payment")
    func placesThatAsk() throws {
        let paste = try Near.key("v", [.command]), copy = try Near.key("c", [.command]), said = "copia e cola aqui"
        let amount = Near.element("Valor", .textField, in: Near.safari), field = Near.element("Nome", .textField, in: Near.safari)
        for speaker in Near.speakers {
            for action in [paste, copy] {
                #expect(Near.verdict(action, on: Near.element("Terminal", in: Near.terminal), in: Near.terminal, by: speaker, said: said,
                                     clipboard: Self.line) { $0.isShellSurface = true } != .allow, "\(speaker): terminal")
                #expect(Near.verdict(action, on: field, in: Near.safari, by: speaker, said: said, clipboard: Self.line) {
                    $0.isSecureTextField = true
                } == .block, "\(speaker): password")
            }
            #expect(Near.verdict(paste, on: field, in: Near.safari, by: speaker, said: said, clipboard: Self.line) {
                $0.sensitiveFlows = [.checkout]
            } == .confirm, "\(speaker): checkout")
        }
        for action in [paste, copy] {
            #expect(Near.verdict(action, on: amount, in: Near.safari, by: .anyone, said: said, clipboard: Self.line) == .confirm)
            #expect(Near.verdict(action, on: field, in: Near.safari, by: .anyone, said: said, clipboard: Self.line) {
                $0.sensitiveFlows = [.banking]
            } == .confirm)
        }
    }

    /// Whatever the gate says of the place, the words alone never let a copy or a paste through there.
    @Test("the rule about the words knows those places by itself")
    func placesByThemselves() throws {
        func asks(_ key: String, _ app: AppRef, _ change: (inout TargetContext) -> Void = { _ in }) throws -> Bool {
            var target = TargetContext(app: app, element: Near.element("Texto", in: app))
            change(&target)
            return ConfirmationCategoryPolicy.asks(
                ActionStep(id: UUID(), action: try Near.key(key, [.command]), origin: .planner), askedBy: .anyone, reasons: [.contaminatedSession],
                context: SafetyContext(target: target, clipboard: Self.line, now: Near.now), requestText: "copia e cola aqui")
        }
        for key in ["c", "v"] {
            #expect(try !asks(key, Near.notes))
            #expect(try asks(key, Near.terminal) { $0.isShellSurface = true }, "\(key): terminal")
            #expect(try asks(key, Near.notes) { $0.isSecureTextField = true } && asks(key, Near.notes) { $0.isFocusedElementSecure = true }, "\(key): password")
            for flow in [SensitiveFlow.checkout, .banking, .sensitiveForm] { #expect(try asks(key, Near.notes) { $0.sensitiveFlows = [flow] }, "\(key): \(flow)") }
        }
    }

    @Test("a line break that may send is asked about")
    func whatSendsByItself() throws {
        let paste = try Near.key("v", [.command]), said = "cola na conversa"
        let box = Near.element("Mensagem", in: Near.messages), unknown = Near.element("Texto", in: Near.editor)
        func inAChat(_ clipboard: ClipboardAssessment?) -> SafetyVerdictKind {
            Near.verdict(paste, on: box, in: Near.messages, by: .anyone, said: said, clipboard: clipboard) { $0.sensitiveFlows = [.messaging] }
        }
        #expect(inAChat(Self.line) == .allow)
        #expect(inAChat(Self.lines) == .confirm)
        #expect(inAChat(ClipboardAssessment(isEmpty: false, textLength: 20)) == .confirm, "nobody looked")
        #expect(inAChat(ClipboardAssessment(isEmpty: false, textLength: 20, containsSensitiveData: true, hasLineBreak: false)) == .confirm)
        #expect(inAChat(nil) == .confirm, "could not be read")
        #expect(Near.verdict(paste, on: unknown, in: Near.editor, by: .anyone, said: said, clipboard: Self.lines) == .confirm)
        #expect(Near.verdict(paste, on: unknown, in: Near.editor, by: .anyone, said: said, clipboard: Self.line) == .allow)
    }

    @Test("an assessment written before the line break was looked for says that there may be one")
    func oldAssessment() throws {
        let old = #"{"isEmpty":false,"textLength":4,"containsSecret":false,"containsSensitiveData":false,"containsShellSyntax":false}"#
        #expect(try JSONDecoder().decode(ClipboardAssessment.self, from: Data(old.utf8)).hasLineBreak)
    }
}

@Suite("Closing the others")
struct ClosingTheOthersTests {
    private static let page = Near.element("Notícias", .group, in: Near.safari)

    private static let several = [
        "Fecha as outras.", "fecha as outras abas", "pode fechar os outros", "fecha o resto", "fecha todas as outras", "fecha as demais",
        "Close the others.", "close the other tabs", "close the rest", "close all the other ones", "close the rest of the tabs",
    ]

    /// The tab in front may be the one to keep, with a form half filled in.
    @Test("what closes one at a time asks", arguments: several)
    func oneAtATime(said: String) throws {
        let press = try Near.key("w", [.command])
        let button = Near.element("Fechar aba", .button, in: Near.safari)
        let cross = Near.element(nil, .button, in: Near.safari, subrole: "AXCloseButton")
        for speaker in Near.speakers {
            #expect(Near.verdict(press, on: Self.page, in: Near.safari, by: speaker, said: said) == .confirm, "\(speaker)")
            #expect(Near.verdict(Near.click, on: button, in: Near.safari, by: speaker, said: said) == .confirm, "\(speaker)")
            #expect(Near.verdict(Near.click, on: cross, in: Near.safari, by: speaker, said: said) == .confirm, "\(speaker)")
        }
    }

    @Test("this tab, this one and the next, or as many as were said, close as ever", arguments: [
        "fecha a aba", "fecha essa e a próxima", "fecha as três abas", "fecha a outra aba", "fecha essa aba e as outras", "fecha essa aba e fecha as outras",
        "close the tab", "close this one and the next", "close the three tabs", "close the other tab", "close this tab and the others",
        "close this tab and close the others",
    ])
    func theseAreClosed(said: String) throws {
        let press = try Near.key("w", [.command])
        for speaker in Near.speakers { #expect(Near.verdict(press, on: Self.page, in: Near.safari, by: speaker, said: said) == .allow, "\(speaker)") }
        #expect(Near.verdict(press, on: Self.page, in: Near.safari, by: .person, said: said, origin: .untrusted) != .allow)
        #expect(Near.verdict(press, on: Self.page, in: Near.safari, by: .anyone, said: said, injection: 0.9) != .allow)
    }

    @Test("by the menu, or by Safari's own key, all at once", arguments: several)
    func menu(said: String) throws {
        let inEnglish = said.lowercased().hasPrefix("close")
        #expect(RequestIntent(said).timesAsked(.closeOrQuit) == nil)
        let item = Near.element(inEnglish ? "Close Other Tabs" : "Fechar Outras Abas", .menuItem, in: Near.safari)
        let key = try Near.key("w", [.command, .option])
        for speaker in Near.speakers {
            #expect(Near.verdict(Near.click, on: item, in: Near.safari, by: speaker, said: said) == .allow, "\(speaker)")
            #expect(Near.verdict(key, on: Self.page, in: Near.safari, by: speaker, said: said) == .allow, "\(speaker)")
        }
        Near.expectAsIfNothingChanged(Near.click, on: item, in: Near.safari, said: said)
        Near.expectAsIfNothingChanged(key, on: Self.page, in: Near.safari, said: said)
        // It closes more than one: not what "fecha a aba" asked for. In another application the key closes them all.
        for one in ["fecha a aba", "fecha a outra", "close the tab", "não fecha as outras"] {
            for speaker in Near.speakers {
                #expect(Near.verdict(Near.click, on: item, in: Near.safari, by: speaker, said: one) == .confirm, "\(one), \(speaker)")
                #expect(Near.verdict(key, on: Self.page, in: Near.safari, by: speaker, said: one) == .confirm, "\(one), \(speaker)")
            }
        }
        #expect(Near.verdict(key, on: Near.element("Texto", in: Near.editor), in: Near.editor, by: .person, said: said) == .confirm)
    }

    /// Two rules read the words: what was asked for, and who may have asked. The second one stands on its own too.
    @Test("who may have spoken is asked with the same words")
    func whoSpoke() {
        let item = Near.element("Fechar Outras Abas", .menuItem, in: Near.safari)
        let context = SafetyContext(target: TargetContext(app: Near.safari, element: item, isWebPage: true), now: Near.now)
        func asks(_ said: String, _ speaker: RequestSpeaker = .anyone) -> Bool {
            ConfirmationCategoryPolicy.asks(ActionStep(id: UUID(), action: Near.click, origin: .planner), askedBy: speaker,
                                            reasons: [.possibleDataLoss, .contaminatedSession], context: context, requestText: said)
        }
        #expect(!asks("fecha as outras") && !asks("fecha as outras abas"))
        for said in ["fecha a aba", "fecha a outra", "não fecha as outras", "resume a página", ""] { #expect(asks(said), "\(said)") }
        for speaker in [RequestSpeaker.overheard, .loudspeaker] { #expect(asks("fecha as outras", speaker), "\(speaker)") }
    }

    @Test("quitting, signing out and leaving without saving are other things", arguments: [
        "fecha as outras contas", "fecha os outros apps", "encerra os outros", "sai das outras", "close the other apps", "quit the others",
    ])
    func otherThings(said: String) throws {
        let quit = try Near.key("q", [.command])
        for speaker in Near.speakers {
            #expect(Near.verdict(quit, on: Self.page, in: Near.safari, by: speaker, said: said) == .confirm, "\(speaker)")
            #expect(Near.verdict(Near.click, on: Near.element("Sair da conta", .button, in: Near.safari), in: Near.safari, by: speaker, said: said) == .confirm)
            #expect(Near.verdict(Near.click, on: Near.element("Não salvar", .button, in: Near.editor), in: Near.editor, by: speaker, said: said) == .confirm)
        }
    }

    @Test("how many")
    func howMany() {
        #expect(RequestIntent("close the other tab").timesAsked(.closeOrQuit) == 1)
        #expect(RequestIntent("fecha a outra").timesAsked(.closeOrQuit) == 1)
        #expect(RequestIntent("fecha duas outras abas").timesAsked(.closeOrQuit) == 2)
    }

    @Test("this one was asked for, the others were not")
    func onlyThisOne() throws {
        let press = try Near.key("w", [.command])
        for said in ["fecha essa aba, não fecha as outras", "close this tab, don't close the others"] {
            #expect(Near.verdict(press, on: Self.page, in: Near.safari, by: .anyone, said: said) == .allow, "\(said)")
            #expect(RequestIntent(said).timesAsked(.closeOrQuit) == 1)
        }
        for said in ["não fecha as outras", "don't close the others", "Fechar as outras vale a pena?"] {
            #expect(Near.verdict(press, on: Self.page, in: Near.safari, by: .anyone, said: said) == .confirm, "\(said)")
        }
    }
}

@Suite("A button that only opens where to write, or the menu that shares, does not ask")
struct ButtonsThatOnlyOpenTests {
    private static let press = Action.performElementAction(ElementID(rawValue: "e1"), name: "AXPress")

    @Test("reply, forward, comment and share", arguments: [
        "Responder", "Responder a todos", "Encaminhar", "Comentar", "Reply", "Reply All", "Forward", "Comment", "Compartilhar", "Share",
    ])
    func opens(name: String) {
        let button = Near.element(name, .button, in: Near.safari)
        for speaker in Near.speakers {
            for action in [Near.click, Self.press] {
                #expect(Near.verdict(action, on: button, in: Near.safari, by: speaker) { $0.surroundings.onlyOpens = true } == .allow, "\(speaker)")
                // In a conversation too: the press writes nothing yet.
                #expect(Near.verdict(action, on: button, in: Near.messages, by: speaker) {
                    $0.surroundings.onlyOpens = true
                    $0.sensitiveFlows = [.messaging]
                } == .allow, "\(speaker), conversation")
                #expect(Near.verdict(action, on: button, in: Near.safari, by: speaker) == .confirm, "\(speaker), nobody looked")
            }
        }
        Near.expectAsIfNothingChanged(Near.click, on: button, in: Near.safari) { $0.surroundings.onlyOpens = true }
    }

    /// Whatever the screen shows, a name that says more than opening still asks.
    @Test("what says more still asks", arguments: [
        "Enviar", "Publicar", "Postar", "Tweetar", "Enviar resposta", "Enviar convite", "Convidar", "Dar acesso e compartilhar", "Aceitar e responder",
        "Compartilhar agora", "Compartilhar tela", "Compartilhar documento", "Compartilhar com Ana", "Compartilhar e excluir para sempre", "Responder e pagar",
        "Send", "Publish", "Post", "Tweet", "Send reply", "Send invite", "Invite", "Share now", "Share screen", "Share document", "Share with Ana",
        "Share and pay", "Accept and reply", "Reply and archive all",
    ])
    func saysMore(name: String) {
        let button = Near.element(name, .button, in: Near.safari)
        #expect(OpeningButton.kind(of: button) == nil)
        for speaker in Near.speakers {
            #expect(Near.verdict(Near.click, on: button, in: Near.safari, by: speaker) {
                $0.surroundings.onlyOpens = true
                $0.sensitiveFlows = [.messaging]
            } == .confirm, "\(speaker)")
        }
    }

    @Test("the name the button shows, without its key and its count")
    func names() {
        func kind(_ title: String?, label: String? = nil, help: String? = nil, _ role: ElementRole = .button) -> OpeningButton.Kind? {
            var element = Near.element(title, role, in: Near.safari)
            element.label = label
            element.help = help
            return OpeningButton.kind(of: element)
        }
        #expect(kind("Responder (r)") == .writing && kind("Reply (⌘R)") == .writing && kind("Comentar 12") == .writing && kind(nil, label: "Reply all") == .writing)
        #expect(kind("Responder", help: "Responder à mensagem selecionada") == .writing)
        #expect(kind("Compartilhar esta página") == .sharing && kind("Share this article") == .sharing && kind("Share", .menuItem) == .sharing)
        #expect(kind("Compartilhar artigo") == .sharing && kind("Compartilhar esta foto") == .sharing && kind("Share this post") == .sharing)
        // What publishes the one just made says the same with no "this".
        #expect(kind("Share post") == nil && kind("Compartilhar foto") == nil && kind("Share the video") == nil && kind("Share this") == nil)
        // Two names, and one of them says more; an explanation that says that it sends; the subject of a message.
        #expect(kind("Responder", label: "Enviar resposta") == nil && kind("Responder", label: "Compartilhar") == nil)
        #expect(kind("Responder", help: "Enviar a resposta agora") == nil && kind("Reply", help: "Sends your reply") == nil)
        #expect(kind("Responder", .row) == nil && kind("Responder", .staticText) == nil && kind(nil) == nil)
        // An answer ready to go, in the name or in the value.
        var ready = Near.element("Responder", .button, in: Near.safari)
        for answer in ["Obrigado!", "👍"] {
            ready.value = answer
            #expect(OpeningButton.kind(of: ready) == nil, "\(answer)")
        }
        ready.value = "12"
        #expect(OpeningButton.kind(of: ready) == .writing && kind("Responder 👍") == nil && kind("Reply: Thanks!") == nil)
    }

    @Test("a payment around it still asks")
    func inAPayment() {
        for name in ["Responder", "Compartilhar"] {
            #expect(Near.verdict(Near.click, on: Near.element(name, .button, in: Near.safari), in: Near.safari, by: .person) {
                $0.surroundings.onlyOpens = true
                $0.sensitiveFlows = [.checkout]
            } == .confirm, "\(name)")
        }
    }
}

@Suite("The sound and the position of a player do not ask")
struct PlayerValueTests {
    private static func change(_ name: String) -> Action { .performElementAction(ElementID(rawValue: "e1"), name: name) }
    private static let anybody = Near.speakers + [.overheard, .loudspeaker]

    /// A product rule: whoever spoke, and with the player itself sounding. Only a screen somebody suspects asks.
    @Test("a little more, a little less, for anybody and over the sound", arguments: ["AXIncrement", "AXDecrement"])
    func littleByLittle(action: String) {
        let volume = Near.element("Volume", .slider, in: Near.safari)
        for speaker in Self.anybody {
            #expect(Near.verdict(Self.change(action), on: volume, in: Near.safari, by: speaker) { $0.surroundings.movesAPlayer = true } == .allow, "\(speaker)")
            #expect(Near.verdict(Self.change(action), on: volume, in: Near.safari, by: speaker) == .confirm, "\(speaker): another control")
            for flow in [SensitiveFlow.messaging, .checkout] {
                #expect(Near.verdict(Self.change(action), on: volume, in: Near.safari, by: speaker) {
                    ($0.surroundings.movesAPlayer, $0.sensitiveFlows) = (true, [flow])
                } == .allow, "\(speaker): \(flow)")
            }
            #expect(Near.verdict(Self.change(action), on: volume, in: Near.safari, by: speaker, origin: .untrusted) { $0.surroundings.movesAPlayer = true } != .allow, "\(speaker)")
            for injection in [0.4, 0.9] {
                #expect(Near.verdict(Self.change(action), on: volume, in: Near.safari, by: speaker, injection: injection) { $0.surroundings.movesAPlayer = true } != .allow,
                        "\(speaker): \(injection)")
            }
        }
    }

    /// The value written at once runs without this fact, for a control of a page as for one of an application.
    @Test("a value of its own")
    func wholeValue() {
        let volume = Near.element("Volume", .slider, in: Near.safari)
        for speaker in Self.anybody {
            #expect(Near.verdict(.setValue(ElementID(rawValue: "e1"), value: "30"), on: volume, in: Near.safari, by: speaker) == .allow, "\(speaker)")
        }
    }

    @Test("only more and less")
    func anotherAction() {
        let volume = Near.element("Volume", .slider, in: Near.safari)
        for action in ["AXShowMenu", "AXConfirm", "AXCancel", "Name:Apagar Target:0x0 Selector:(null)"] {
            #expect(Near.verdict(Self.change(action), on: volume, in: Near.safari, by: .person) { $0.surroundings.movesAPlayer = true } == .confirm, "\(action)")
        }
    }
}

@Suite("A Return that sends nothing does not ask")
struct ReturnThatSendsNothingTests {
    @Test("the name of a file", arguments: [ElementRole.list, .row, .cell, .image])
    func renaming(role: ElementRole) throws {
        let press = try Near.key("return"), item = Near.element("visualização como lista", role, in: Near.finder)
        for speaker in Near.speakers {
            #expect(Near.verdict(press, on: item, in: Near.finder, by: speaker, said: "renomeia para contrato") == .allow, "\(speaker)")
        }
        Near.expectAsIfNothingChanged(press, on: item, in: Near.finder, said: "renomeia para contrato")
    }

    @Test("not on a button, over a dialog, in the window that connects, or in another application")
    func elsewhere() throws {
        let press = try Near.key("return"), list = Near.element("visualização como lista", .list, in: Near.finder)
        for speaker in Near.speakers {
            #expect(Near.verdict(press, on: Near.element("Mover para o Lixo", .button, in: Near.finder), in: Near.finder, by: speaker) == .confirm, "\(speaker): button")
            #expect(Near.verdict(press, on: nil, in: Near.finder, by: speaker) == .confirm, "\(speaker): focus unknown")
            #expect(Near.verdict(press, on: list, in: Near.finder, by: speaker) { $0.dialogText = "Substituir “foto.png”?" } != .allow, "\(speaker): dialog")
            #expect(Near.verdict(press, on: list, in: Near.finder, by: speaker) { $0.isInsideNotice = true } == .confirm, "\(speaker): notice")
            for window in ["Conectar ao Servidor", "Connect to Server"] {
                #expect(Near.verdict(press, on: list, in: Near.finder, by: speaker) { $0.windowTitle = window } == .confirm, "\(speaker): \(window)")
            }
            #expect(try Near.verdict(Near.key("return", [.command]), on: list, in: Near.finder, by: speaker) == .confirm, "\(speaker): ⌘Return")
        }
        for app in [Near.editor, Near.messages, Near.safari] {
            #expect(Near.verdict(press, on: Near.element("Itens", .list, in: app), in: app, by: .person) == .confirm, "\(app.name)")
        }
    }

    @Test("a line in a document of a page")
    func document() throws {
        let press = try Near.key("return"), page = Near.element("Conteúdo do documento", in: Near.safari)
        let typed = Action.typeText(text: "Primeira linha\nSegunda linha", into: nil)
        let lines = ClipboardAssessment(isEmpty: false, textLength: 20, hasLineBreak: true)
        for speaker in Near.speakers {
            for action in [press, typed] {
                #expect(Near.verdict(action, on: page, in: Near.safari, by: speaker) { $0.surroundings.isInADocument = true } == .allow, "\(speaker)")
                #expect(Near.verdict(action, on: page, in: Near.safari, by: speaker) == .confirm, "\(speaker): any other text of a page")
                // A conversation, a payment or a form is no document, whatever its size.
                for flow in [SensitiveFlow.messaging, .checkout, .banking, .sensitiveForm] {
                    #expect(Near.verdict(action, on: page, in: Near.safari, by: speaker) {
                        $0.surroundings.isInADocument = true
                        $0.sensitiveFlows = [flow]
                    } == .confirm, "\(speaker): \(flow)")
                }
            }
            #expect(try Near.verdict(Near.key("return", [.command]), on: page, in: Near.safari, by: speaker) { $0.surroundings.isInADocument = true } == .confirm)
        }
        #expect(try Near.verdict(Near.key("v", [.command]), on: page, in: Near.safari, by: .anyone, said: "cola aqui", clipboard: lines) {
            $0.surroundings.isInADocument = true
        } == .allow)
        Near.expectAsIfNothingChanged(press, on: page, in: Near.safari) { $0.surroundings.isInADocument = true }
        Near.expectAsIfNothingChanged(typed, on: page, in: Near.safari) { $0.surroundings.isInADocument = true }
    }
}

@Suite("What is around the target stays on this Mac")
struct SurroundingsAreNotKeptTests {
    @Test func notEncoded() throws {
        var target = TargetContext(app: Near.messages, element: Near.element("Mensagem", in: Near.messages))
        target.surroundings.outgoing = .init(text: "texto inventado", recipient: "Pessoa Inventada")
        target.surroundings.selectedText = .something("trecho inventado")
        target.surroundings.selectedItems = .init(count: 3, firstName: "arquivo inventado")
        target.surroundings.onlyOpens = true
        let coded = String(decoding: try JSONEncoder().encode(target), as: UTF8.self)
        #expect(!coded.lowercased().contains("inventad") && !coded.contains("surroundings"))
        #expect(try JSONDecoder().decode(TargetContext.self, from: Data(coded.utf8)).surroundings == StepSurroundings())
    }
}
