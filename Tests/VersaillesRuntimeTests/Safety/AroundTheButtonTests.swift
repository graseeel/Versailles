import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// What the gate looks at around a button and a field before a sending goes with no question, and what it leaves alone: an ordinary
/// page is full of parts nobody reads, and most readings of one are cut short.
@Suite("Around the button that sends")
struct AroundTheButtonTests {
    typealias Node = PostScreens.Node

    private static let near: [RequestSpeaker] = [.caller, .anyone]
    private static let everybody: [RequestSpeaker] = [.person, .caller, .anyone, .overheard, .loudspeaker]
    private static let click = Action.performElementAction(ElementID(rawValue: "1/b"), name: "AXPress")

    private static func runs(
        _ action: Action, on screen: AccessibilitySnapshot, said: String?, by speaker: RequestSpeaker = .anyone, asks: Bool = false,
        before: Set<ConfirmationCategory> = ConfirmationPreferences.default.asksBefore, origin: ActionOrigin = .fastPath, flows: Set<SensitiveFlow> = [], isWeb: Bool = true, link: String? = nil,
        found: ScreenElement? = nil, readAround: (@Sendable (ScreenElement) async -> AccessibilitySnapshot?)? = nil
    ) async -> Bool {
        var context = StepGateContext(
            snapshot: screen, focusedApp: PostScreens.app, screenTextInPrompt: origin == .planner, url: URL(string: "https://site.example/inicio"), sensitiveFlows: flows,
            userRequestText: said, turnID: UUID(), speaker: speaker, isWebPage: isWeb)
        context.linkAddress = link.flatMap { URL(string: $0) }
        context.resolvedElement = found
        let store = InMemoryConfirmationPreferencesStore(ConfirmationPreferences(asksBefore: before, asksWithoutShortcut: asks))
        return await SafetyStepGate(preferencesStore: store, readAround: readAround).evaluate(step: LoopTestFixtures.step(action, origin: origin), context: context) == .allow
    }

    private static func field(_ role: ElementRole = .textArea, _ name: String = "Texto do post", at y: Double, focused: Bool = false, value: String? = nil) -> Node {
        Node(id: "f", role: role, raw: role == .textArea ? "AXTextArea" : "AXTextField", label: name, value: value, frame: Rect(x: 420, y: y, width: 400, height: 40), isFocused: focused)
    }

    /// A page inside the page, with nothing read in it.
    private static func frame(_ place: Rect, _ kids: [Node] = []) -> Node { PostScreens.group("s", place, raw: "AXWebArea", kids) }

    private static func dialog(_ kids: [Node]) -> Node { PostScreens.group("d", Rect(x: 380, y: 180, width: 640, height: 600), subrole: "AXApplicationDialog", kids) }

    // MARK: What was not read

    /// The button is at 300, at the end of a box of the height given.
    private static func post(height: Double = 200, inside: [Node] = [], beside: [Node] = []) -> AccessibilitySnapshot {
        PostScreens.screen("Página", [PostScreens.group("c", Rect(x: 400, y: 200, width: 600, height: height), [field(at: 210)] + inside + [PostScreens.button("b", "Postar", at: 900, 300)])] + beside)
    }

    @Test("a silent frame counts in the form of the button, and nowhere else on the page")
    func inTheForm() async {
        for speaker in Self.near {
            func posts(_ screen: AccessibilitySnapshot) async -> Bool { await Self.runs(Self.click, on: screen, said: "clica em postar", by: speaker) }
            #expect(await posts(Self.post()))
            // Advertisements: beside the box, over it and further down.
            for place in [Rect(x: 1_050, y: 200, width: 300, height: 250), Rect(x: 400, y: 100, width: 600, height: 90), Rect(x: 400, y: 700, width: 600, height: 200)] {
                #expect(await posts(Self.post(beside: [Self.frame(place)])), "\(place)")
                #expect(await posts(Self.post(beside: [PostScreens.group("ad", place, [Self.frame(place)])])), "\(place)")
            }
            #expect(await !posts(Self.post(inside: [Self.frame(Rect(x: 420, y: 260, width: 400, height: 60))])))
            #expect(await !posts(Self.post(height: 700, inside: [Self.frame(Rect(x: 420, y: 700, width: 400, height: 60))])), "far down, in the same form")
            // Taller than the window, it is the page by another name.
            #expect(await posts(Self.post(height: 5_000, inside: [Self.frame(Rect(x: 420, y: 700, width: 400, height: 60))])))
            #expect(await !posts(Self.post(height: 5_000, inside: [Self.frame(Rect(x: 420, y: 260, width: 400, height: 60))])))
            // One that only counts visits, and one with something in it.
            #expect(await posts(Self.post(inside: [Self.frame(Rect(x: 420, y: 260, width: 1, height: 1))])))
            #expect(await posts(Self.post(inside: [Self.frame(Rect(x: 420, y: 260, width: 400, height: 60), [PostScreens.text("st", "Pré-visualização", at: 420, 260)])])))
        }
    }

    @Test("with no field, a silent frame counts beside the button")
    func beside() async {
        func screen(_ place: Rect, sameGroup: Bool) -> AccessibilitySnapshot {
            let button = PostScreens.button("b", "Enviar", at: 900, 300), silent = Self.frame(place)
            return PostScreens.screen("Página", sameGroup ? [PostScreens.group("g", Rect(x: 400, y: 100, width: 600, height: 700), [silent, button])]
                : [PostScreens.group("g", Rect(x: 880, y: 280, width: 100, height: 70), [button]), PostScreens.group("h", place, [silent])])
        }
        let close = Rect(x: 420, y: 340, width: 400, height: 60), far = Rect(x: 420, y: 600, width: 400, height: 60)
        for speaker in Self.near {
            #expect(await !Self.runs(Self.click, on: screen(close, sameGroup: true), said: "clica em enviar", by: speaker))
            #expect(await Self.runs(Self.click, on: screen(far, sameGroup: true), said: "clica em enviar", by: speaker))
            #expect(await Self.runs(Self.click, on: screen(close, sameGroup: false), said: "clica em enviar", by: speaker))
        }
    }

    @Test("a silent frame counts anywhere in the dialog of the button")
    func inTheDialog() async {
        let kids = [Self.field(at: 210), PostScreens.button("b", "Postar", at: 900, 300)], place = Rect(x: 420, y: 700, width: 400, height: 60)
        let form = PostScreens.group("c", Rect(x: 400, y: 200, width: 600, height: 200), kids)
        for speaker in Self.near {
            #expect(await !Self.runs(Self.click, on: PostScreens.screen("Página", [Self.dialog([form, Self.frame(place)])]), said: "clica em postar", by: speaker))
            #expect(await Self.runs(Self.click, on: PostScreens.screen("Página", [Self.dialog([form]), Self.frame(place)]), said: "clica em postar", by: speaker))
        }
    }

    @Test("a button found by its place, and not in the reading: a silent frame anywhere may be beside it")
    func nowhere() async {
        let place = Rect(x: 900, y: 300, width: 60, height: 30), click = Action.click(target: .point(Point(x: 930, y: 315)), button: .left, count: 1)
        let found = ScreenElement(id: ElementID(rawValue: "hit"), role: .button, rawRole: "AXButton", label: "Postar", frame: place, app: PostScreens.app)
        for speaker in Self.near {
            func posts(_ nodes: [Node]) async -> Bool { await Self.runs(click, on: PostScreens.screen("Página", [Self.field(at: 210)] + nodes), said: "clica em postar", by: speaker, found: found) }
            #expect(await posts([]), "\(speaker)")
            #expect(await !posts([Self.frame(Rect(x: 420, y: 700, width: 400, height: 60))]), "\(speaker)")
        }
    }

    private actor Asked {
        var ids: [String] = []
        func add(_ element: ScreenElement) { ids.append(element.id.rawValue) }
    }

    private static func cut(_ screen: AccessibilitySnapshot) -> AccessibilitySnapshot {
        var screen = screen
        screen.truncated = true
        return screen
    }

    @Test("in a reading cut short, what is around the button is read again, and only that decides")
    func aCutReading() async {
        let screen = Self.post(), cutShort = Self.cut(screen), terms = PostScreens.text("t", "Ao postar, você aceita o regulamento", at: 420, 270)
        for speaker in Self.near {
            func posts(_ piece: AccessibilitySnapshot?) async -> Bool { await Self.runs(Self.click, on: cutShort, said: "clica em postar", by: speaker, readAround: { _ in piece }) }
            #expect(await posts(screen))
            #expect(await !posts(nil), "it could not be read")
            #expect(await !posts(cutShort), "cut again")
            #expect(await !posts(Self.post(inside: [terms])))
            #expect(await !posts(Self.post(inside: [Self.frame(Rect(x: 420, y: 260, width: 400, height: 60))])))
        }
    }

    @Test("it is read again only when it may change the answer")
    func onlyWhenItMatters() async {
        func asked(_ screen: AccessibilitySnapshot, _ said: String = "clica em postar", by speaker: RequestSpeaker = .anyone, asks: Bool = false) async -> [String] {
            let asked = Asked()
            _ = await Self.runs(Self.click, on: screen, said: said, by: speaker, asks: asks, readAround: { await asked.add($0); return nil })
            return await asked.ids
        }
        #expect(await asked(Self.cut(Self.post())) == ["1/b"])
        #expect(await asked(Self.post()).isEmpty, "the reading is whole")
        #expect(await asked(Self.cut(Self.post()), asks: true).isEmpty, "it asks anyway")
        #expect(await asked(Self.cut(Self.post()), by: .person).isEmpty)
        for speaker in [RequestSpeaker.overheard, .loudspeaker] { #expect(await asked(Self.cut(Self.post()), by: speaker).isEmpty, "\(speaker)") }
        #expect(await asked(Self.cut(Self.post(inside: [PostScreens.text("t", "Ao postar, você aceita o regulamento", at: 420, 270)]))).isEmpty, "what was read is enough")
        let other = PostScreens.screen("Página", [PostScreens.button("b", "Curtir", at: 900, 300)])
        #expect(await asked(Self.cut(other), "clica em curtir").isEmpty, "it sends nothing")
    }

    @Test("Return in a reading cut short")
    func returnInACutReading() async throws {
        let enter = try #require(Action(line: "press return"))
        func screen(_ button: String?) -> AccessibilitySnapshot {
            PostScreens.screen("Página", [PostScreens.group("g", Rect(x: 400, y: 280, width: 600, height: 80), [Self.field(.textField, "Quantidade", at: 300, focused: true, value: "1")]
                + (button.map { [PostScreens.button("b", $0, at: 840, 300)] } ?? []))])
        }
        for speaker in Self.near {
            for (button, isFree) in [("Comprar", false), ("Convidar", false), ("Comentar", true)] {
                let piece = screen(button)
                #expect(await Self.runs(enter, on: Self.cut(screen(nil)), said: "aperta o enter", by: speaker, readAround: { _ in piece }) == isFree, "\(button) \(speaker)")
                #expect(await Self.runs(enter, on: piece, said: "aperta o enter", by: speaker) == isFree, "\(button) \(speaker), read at once")
            }
        }
    }

    private static func leftOut(_ screen: AccessibilitySnapshot) -> AccessibilitySnapshot {
        var screen = screen
        screen.offscreenLeftOut = true
        return screen
    }

    @Test("a part out of sight that was not read: what is around the button is read again, and asks only for what is there")
    func outOfSight() async {
        let screen = Self.post(), unseen = Self.leftOut(screen), accepting = Self.post(inside: [PostScreens.text("t", "Ao postar, você aceita o regulamento", at: 420, 270)])
        for speaker in Self.near {
            func posts(_ piece: AccessibilitySnapshot?, on reading: AccessibilitySnapshot) async -> Bool { await Self.runs(Self.click, on: reading, said: "clica em postar", by: speaker, readAround: { _ in piece }) }
            #expect(await posts(screen, on: unseen))
            for piece in [accepting, Self.cut(accepting), Self.leftOut(accepting)] { #expect(await !posts(piece, on: unseen), "what was read of it is enough") }
            // A heavy page may never come whole, and the person chose not to be asked.
            for piece in [nil, Self.cut(screen), Self.leftOut(screen)] { #expect(await posts(piece, on: unseen)) }
            // Something in sight was not read either: in doubt it asks.
            for piece in [nil, Self.cut(screen)] { #expect(await !posts(piece, on: Self.cut(unseen))) }
        }
    }

    /// A line of text in focus, and a button beside it.
    private static func line(_ button: String?, name: String = "Quantidade", role: ElementRole = .textField) -> AccessibilitySnapshot {
        PostScreens.screen("Página", [PostScreens.group("g", Rect(x: 400, y: 280, width: 600, height: 80), [field(role, name, at: 300, focused: true, value: "1")]
            + (button.map { [PostScreens.button("b", $0, at: 840, 300)] } ?? []))])
    }

    @Test("the button of the field was left out of the reading: whoever speaks, it is looked for again and judged")
    func theButtonLeftOut() async throws {
        let enter = try #require(Action(line: "press return"))
        for reading in [Self.cut(Self.line(nil)), Self.leftOut(Self.line(nil))] {
            for (button, before) in [("Excluir permanentemente", ConfirmationPreferences.default.asksBefore), ("Comprar", [.payOrBuy])] {
                for speaker in Self.everybody {
                    for asks in [true, false] {
                        #expect(await !Self.runs(enter, on: reading, said: "aperta o enter", by: speaker, asks: asks, before: before, readAround: { _ in Self.line(button) }), "\(button) \(speaker) \(asks)")
                    }
                }
                #expect(await !Self.runs(enter, on: reading, said: "aperta o enter", by: .person, before: before, readAround: { _ in Self.cut(Self.line(button)) }), "\(button), in a piece cut too")
            }
            // Nothing found, or nothing read: the shortcut is not asked, as before.
            for piece in [Self.line("Salvar"), Self.line("Enviar"), Self.line(nil), Self.cut(Self.line(nil)), nil] {
                for asks in [true, false] { #expect(await Self.runs(enter, on: reading, said: "aperta o enter", by: .person, asks: asks, readAround: { _ in piece }), "\(asks)") }
            }
        }
    }

    @Test("the button is looked for once, and only for a key that may press one")
    func onlyForItsField() async throws {
        let enter = try #require(Action(line: "press return")), typing = try #require(Action(line: #"type "oi""#))
        func asked(_ action: Action, _ screen: AccessibilitySnapshot, by speaker: RequestSpeaker = .person, asks: Bool = true) async -> [String] {
            let asked = Asked()
            _ = await Self.runs(action, on: screen, said: "aperta o enter", by: speaker, asks: asks, readAround: { await asked.add($0); return nil })
            return await asked.ids
        }
        for speaker in Self.everybody {
            for asks in [true, false] {
                #expect(await asked(enter, Self.cut(Self.line(nil)), by: speaker, asks: asks) == ["1/f"], "\(speaker) \(asks)")
                #expect(await asked(enter, Self.leftOut(Self.line(nil)), by: speaker, asks: asks) == ["1/f"], "\(speaker) \(asks)")
            }
        }
        #expect(await asked(enter, Self.line(nil)).isEmpty, "the reading is whole")
        #expect(await asked(enter, Self.cut(Self.line("Comprar"))).isEmpty, "it was found")
        #expect(await asked(typing, Self.cut(Self.line(nil))).isEmpty, "nothing is pressed")
        #expect(await asked(enter, Self.cut(Self.line(nil, name: "Buscar produtos"))).isEmpty, "a search")
        #expect(await asked(enter, Self.cut(Self.line(nil, name: "Mensagem", role: .textArea))).isEmpty, "there Return is a new line, or sends")
    }

    /// Publishing, an e-mail, a search, a profile and a chat, with what else is beside each.
    private static var everyDay: [(name: String, nodes: [Node], button: String)] {
        func write(_ name: String, focused: Bool = true) -> Node { field(.textArea, name, at: 300, focused: focused, value: "oi") }
        func line(_ name: String, at y: Double = 260, focused: Bool = true) -> Node { field(.textField, name, at: y, focused: focused, value: "Ana") }
        func buttons(_ names: [String]) -> [Node] { names.enumerated().map { PostScreens.button("b\($0)", $1, at: 440 + 100 * Double($0), 360) } }
        return [
            ("publicar", [write("No que você está pensando?")] + buttons(["Postar", "Salvar rascunho"]), "Postar"), ("post", [write("What is on your mind?")] + buttons(["Post", "Save draft"]), "Post"),
            ("correio", [line("Para", at: 220, focused: false), line("Assunto"), write("Texto", focused: false)] + buttons(["Enviar", "Excluir rascunho"]), "Enviar"),
            ("mail", [line("To", at: 220, focused: false), line("Subject"), write("Body", focused: false)] + buttons(["Send", "Delete draft"]), "Send"),
            ("busca", [line("Buscar produtos")] + buttons(["Buscar", "Comprar"]), "Buscar"), ("search", [line("Search products")] + buttons(["Search", "Buy now"]), "Search"),
            ("perfil", [line("Nome")] + buttons(["Salvar perfil", "Excluir conta"]), "Salvar perfil"), ("profile", [line("Name")] + buttons(["Save profile", "Delete account"]), "Save profile"),
            ("conversa", [write("Mensagem")] + buttons(["Enviar", "Excluir conversa"]), "Enviar"), ("chat", [write("Message")] + buttons(["Send", "Delete chat"]), "Send"),
        ]
    }

    @Test("what is done all day long goes with no question, by the key and by the click")
    func allDayLong() async throws {
        let enter = try #require(Action(line: "press return")), click = Action.performElementAction(ElementID(rawValue: "1/b0"), name: "AXPress")
        for (name, nodes, button) in Self.everyDay {
            let whole = PostScreens.screen("Página", [PostScreens.group("g", Rect(x: 400, y: 200, width: 600, height: 220), nodes)])
            for screen in [whole, Self.leftOut(whole)] {
                for (speaker, asks) in [(RequestSpeaker.person, true), (.person, false), (.caller, false), (.anyone, false)] {
                    #expect(await Self.runs(enter, on: screen, said: "aperta o enter", by: speaker, asks: asks), "\(name) \(speaker) \(asks): the key")
                    #expect(await Self.runs(click, on: screen, said: "clica em \(button.lowercased())", by: speaker, asks: asks), "\(name) \(speaker) \(asks): the click")
                }
            }
        }
    }

    @Test("a text sent to the button goes when the click goes, with the question off too")
    func typedOnTheButton() async {
        let typing = Action.typeText(text: "oi", into: .element(ElementID(rawValue: "1/b")))
        let terms = PostScreens.text("t", "Ao postar, você aceita o regulamento", at: 420, 270)
        for screen in [Self.post(), Self.post(inside: [terms]), Self.cut(Self.post())] {
            for speaker in Self.everybody {
                for asks in [true, false] {
                    func goes(_ action: Action) async -> Bool { await Self.runs(action, on: screen, said: "clica em postar", by: speaker, asks: asks, readAround: { _ in Self.post() }) }
                    #expect(await goes(typing) == goes(Self.click), "\(speaker) \(asks)")
                }
            }
        }
        for speaker in Self.near { #expect(await Self.runs(typing, on: Self.post(), said: "clica em postar", by: speaker)) }
    }

    // MARK: What the dialog says

    @Test("a dialog where one writes is not one that lets somebody in")
    func whereOneWrites() async {
        let button = PostScreens.button("b", "Postar", at: 900, 300), write = Self.field(at: 210)
        for speaker in Self.near {
            for title in ["Compartilhe suas ideias", "Share your thoughts", "Criar publicação"] {
                let screen = PostScreens.screen("Página", [Self.dialog([PostScreens.text("t", title, at: 420, 190), write, button])])
                #expect(await Self.runs(Self.click, on: screen, said: "clica em postar", by: speaker), "\(title)")
            }
            // What other people wrote, in the dialog too: the post answered, the messages of a chat, a list.
            for words in ["Chegou o convite da festa", "Quem tem acesso ao grupo?"] {
                let text = PostScreens.text("t", words, at: 420, 400), place = Rect(x: 400, y: 390, width: 600, height: 60)
                for holder in [
                    PostScreens.group("h", place, subrole: "AXDocumentArticle", [text]), PostScreens.group("h", place, subrole: "AXApplicationLog", [text]),
                    PostScreens.group("h", place, raw: "AXList", [PostScreens.group("i", place, [text])]), PostScreens.group("h", place, raw: "AXTable", [PostScreens.group("i", place, [text])]),
                    Node(id: "h", role: .button, raw: "AXButton", label: "Mais", frame: place, kids: [text]),
                ] {
                    #expect(await Self.runs(Self.click, on: PostScreens.screen("Página", [Self.dialog([write, holder, button])]), said: "clica em postar", by: speaker), "\(holder.raw) \(holder.subrole ?? "")")
                }
                // Said by the dialog itself.
                #expect(await !Self.runs(Self.click, on: PostScreens.screen("Página", [Self.dialog([write, text, button])]), said: "clica em postar", by: speaker), "\(words)")
            }
            // An e-mail is a window named after its subject.
            let subject = Node(id: "s", role: .textField, raw: "AXTextField", label: "Assunto", value: "Convite", frame: Rect(x: 420, y: 250, width: 400, height: 30))
            let mail = PostScreens.screen("Correio", [Self.dialog([PostScreens.text("t", "Convite", at: 420, 190), subject, write, PostScreens.button("b", "Enviar", at: 900, 300)])])
            #expect(await Self.runs(Self.click, on: mail, said: "clica em enviar", by: speaker))
        }
    }

    // MARK: A key on a button

    private static func inFocus(_ name: String, role: ElementRole = .button) -> Node {
        Node(id: "b", role: role, raw: role == .link ? "AXLink" : "AXButton", label: name, frame: Rect(x: 900, y: 300, width: 60, height: 30), isFocused: true)
    }

    @Test("the OK of a notice, for every voice", arguments: [("press return", "aperta o enter"), ("press space", "aperta o espaço")])
    func theOKOfANotice(_ line: String, _ said: String) async throws {
        let key = try #require(Action(line: line)), close = Node(id: "x", role: .button, raw: "AXButton", label: "Fechar", subrole: "AXCloseButton", frame: Rect(x: 390, y: 190, width: 14, height: 14))
        func answers(_ words: String, _ others: [Node] = [], by speaker: RequestSpeaker, clicking: Bool = false) async -> Bool {
            let screen = PostScreens.screen("Página", [Self.dialog([PostScreens.text("t", words, at: 420, 220)] + others + [Self.inFocus("OK")])])
            return await Self.runs(clicking ? Self.click : key, on: screen, said: clicking ? "clica em ok" : said, by: speaker, asks: true)
        }
        for speaker in Self.everybody {
            #expect(await answers("Sem conexão com a internet", by: speaker), "\(speaker)")
            #expect(await answers("Arquivo salvo", [close], by: speaker), "\(speaker)")
        }
        let field = Self.field(.textField, "Nome", at: 260), cancel = PostScreens.button("c", "Cancelar", at: 700, 300)
        // The OK of anything else is an answer: the key is the click on it, and what plays on the Mac has to ask.
        for (words, others) in [
            ("Trocar a senha da conta?", []), ("A conta será desligada", [cancel]), ("Novo nome da conta", [field]), ("Ao continuar, você aceita o contrato", []),
            ("Pessoas com acesso", []),
        ] as [(String, [Node])] {
            #expect(await !answers(words, others, by: .loudspeaker), "\(words)")
            for speaker in Self.everybody { #expect(await answers(words, others, by: speaker) == answers(words, others, by: speaker, clicking: true), "\(words) \(speaker)") }
        }
    }

    @Test("the person who holds the shortcut names the key and is not asked")
    func theKeyOfThePerson() async throws {
        let enter = try #require(Action(line: "press return")), screen = PostScreens.screen("Página", [Self.inFocus("Enviar")])
        for asks in [true, false] {
            #expect(await Self.runs(enter, on: screen, said: "aperta o enter", by: .person, asks: asks))
            #expect(await !Self.runs(enter, on: screen, said: "aperta o enter", by: .person, asks: asks, before: [.sendOrPublish]), "unless every sending asks")
            // The words let no message go, so a key that the model wrote still waits.
            for said in ["aperta o enter", "resume a página"] { #expect(await !Self.runs(enter, on: screen, said: said, by: .person, asks: asks, origin: .planner), "\(said)") }
        }
        // With the question off, somebody near does what the shortcut does.
        for speaker in Self.near {
            #expect(await Self.runs(enter, on: PostScreens.screen("Página", [Self.inFocus("Postar")]), said: "aperta o enter", by: speaker), "\(speaker)")
            #expect(await !Self.runs(enter, on: PostScreens.screen("Página", [Self.inFocus("Comprar")]), said: "aperta o enter", by: speaker), "\(speaker)")
        }
    }

    @Test("a link in focus is followed by Return, and only scrolled by the space bar")
    func aLinkInFocus() async throws {
        let enter = try #require(Action(line: "press return")), space = try #require(Action(line: "press space"))
        let screen = PostScreens.screen("Página", [Self.inFocus("Postar", role: .link)])
        #expect(await Self.runs(enter, on: screen, said: "aperta o enter", asks: true, link: "https://site.example/compose/post"), "it opens where to write")
        #expect(await !Self.runs(enter, on: screen, said: "aperta o enter", asks: true, link: "https://site.example/posts/12/publish"))
        #expect(await !Self.runs(enter, on: screen, said: "aperta o enter", asks: true), "nobody knows where it goes")
        for speaker in Self.everybody { #expect(await Self.runs(space, on: screen, said: "aperta o espaço", by: speaker, asks: true), "\(speaker)") }
    }

    // MARK: Return beside a button

    @Test("whoever holds the shortcut is asked about the key as about the click", arguments: ["Excluir minha conta", "Convidar", "Comprar", "Aceitar contrato", "Assinar", "Enviar", "Confirmar"])
    func asTheClickOfThePerson(_ name: String) async throws {
        let enter = try #require(Action(line: "press return"))
        let screen = PostScreens.screen("Página", [PostScreens.group("g", Rect(x: 400, y: 280, width: 600, height: 80), [
            Self.field(.textField, "Nome", at: 300, focused: true, value: "Ana"), PostScreens.button("b", name, at: 840, 300),
        ])])
        for before in [ConfirmationPreferences.default.asksBefore, [], [.payOrBuy], [.sendOrPublish]] {
            let clicked = await Self.runs(Self.click, on: screen, said: "clica em \(name.lowercased())", by: .person, before: before)
            let pressed = await Self.runs(enter, on: screen, said: "aperta o enter", by: .person, before: before)
            #expect(pressed == clicked || before == [.sendOrPublish] && !pressed, "\(before.map(\.rawValue))")
        }
    }

    @Test("what is written in the field, and what the field is called, is not what the key does")
    func whatIsInTheField() async throws {
        let enter = try #require(Action(line: "press return"))
        for speaker in Self.near {
            for (name, value) in [("Mensagem", "segue o convite, com a proposta"), ("Texto do convite", "sábado às 20h"), ("Message", "I sent the offer")] {
                let screen = PostScreens.screen("Conversa", [Self.field(.textArea, name, at: 300, focused: true, value: value)])
                #expect(await Self.runs(enter, on: screen, said: "aperta o enter", by: speaker), "\(name) \(speaker)")
            }
        }
    }

    @Test("where the key is known to send nothing, no button is its own")
    func whereReturnOnlyWrites() async throws {
        let enter = try #require(Action(line: "press return"))
        let screen = PostScreens.screen("Planilha", [PostScreens.group("g", Rect(x: 400, y: 280, width: 600, height: 80), [
            Self.field(.textField, "Fórmula", at: 300, focused: true, value: "1"), PostScreens.button("b", "Excluir permanentemente", at: 840, 300),
        ])])
        for speaker in Self.everybody {
            #expect(await Self.runs(enter, on: screen, said: "aperta o enter", by: speaker, asks: true, flows: [.plainReturn], isWeb: false), "\(speaker)")
            #expect(await !Self.runs(enter, on: screen, said: "aperta o enter", by: speaker, asks: true, isWeb: false), "\(speaker)")
        }
    }

    @Test("Return on a box to tick, or on a list of choices, sends its form as in a field of it", arguments: [(ElementRole.checkbox, "AXCheckBox"), (.radio, "AXRadioButton"), (.popUpButton, "AXPopUpButton")])
    func onABoxToTick(_ role: ElementRole, _ raw: String) async throws {
        let enter = try #require(Action(line: "press return")), space = try #require(Action(line: "press space"))
        func runs(_ action: Action, beside button: String, by speaker: RequestSpeaker = .anyone, asks: Bool = false, name: String = "Lembrar") async -> Bool {
            let box = Node(id: "f", role: role, raw: raw, label: name, value: "0", frame: Rect(x: 420, y: 300, width: 200, height: 20), isFocused: true)
            let screen = PostScreens.screen("Página", [PostScreens.group("g", Rect(x: 400, y: 280, width: 600, height: 80), [box, PostScreens.button("b", button, at: 700, 300)])])
            return await Self.runs(action, on: screen, said: action == space ? "aperta o espaço" : "aperta o enter", by: speaker, asks: asks)
        }
        for speaker in Self.near {
            for button in ["Comprar", "Excluir minha conta", "Aceitar contrato", "Convidar"] {
                // In a list Return is also how an option is chosen: only the click on the button counts.
                let isFree = role == .popUpButton ? await runs(Self.click, beside: button, by: speaker) : false
                #expect(await runs(enter, beside: button, by: speaker) == isFree, "\(button) \(speaker)")
            }
            #expect(await runs(enter, beside: "Enviar", by: speaker), "\(speaker)")
            #expect(await runs(enter, beside: "Enviar", by: speaker, asks: true) == (role == .popUpButton), "\(speaker)")
        }
        #expect(await !runs(enter, beside: "Comprar", by: .loudspeaker))
        #expect(await runs(enter, beside: "Enviar", by: .person, asks: true))
        if role != .popUpButton { #expect(await !runs(enter, beside: "Enviar", by: .loudspeaker)) }
        // The space bar only ticks it.
        for asks in [true, false] {
            #expect(await runs(space, beside: "Comprar", asks: asks))
            #expect(await runs(space, beside: "Comprar", by: .person, asks: asks, name: "Aceito os termos"))
        }
    }

    // MARK: Every sending asks

    @Test("with that chosen, what sends asks by any road, and what sends nothing does not")
    func everySending() async throws {
        let enter = try #require(Action(line: "press return"))
        func runs(_ action: Action, _ name: String, _ said: String, flows: Set<SensitiveFlow> = [], focused: Node? = nil) async -> Bool {
            let nodes = [PostScreens.button("b", name, at: 900, 300)] + (focused.map { [$0] } ?? [])
            return await Self.runs(action, on: PostScreens.screen("Página", nodes), said: said, by: .person, before: [.sendOrPublish], flows: flows)
        }
        #expect(await !runs(Self.click, "Enviar", "clica em enviar"))
        #expect(await !runs(Self.click, "Enviar e fechar", "clica em enviar e fechar"), "it does something else too")
        #expect(await !runs(enter, "Curtir", "aperta o enter", flows: [.messaging], focused: Self.field(at: 400, focused: true, value: "oi")))
        #expect(await !runs(try #require(Action(line: #"type "oi\n""#)), "Curtir", "escreve oi e envia", flows: [.messaging], focused: Self.field(at: 400, focused: true)))
        // In a conversation, what is not the sending.
        for (name, said) in [("Curtir", "clica em curtir"), ("Reproduzir", "clica em reproduzir"), ("Mostrar mais", "clica em mostrar mais")] {
            #expect(await runs(Self.click, name, said, flows: [.messaging]), "\(name)")
        }
        #expect(await runs(try #require(Action(line: #"type "oi""#)), "Curtir", "escreve oi", flows: [.messaging], focused: Self.field(at: 400, focused: true)))
    }

    @Test("a name near one that commits", arguments: [("Sign up", "click sign up"), ("Cadastrar", "clica em cadastrar"), ("Enviar resposta", "clica em enviar resposta"), ("Send message", "click send message")])
    func onlySends(_ name: String, _ said: String) async {
        for speaker in Self.near { #expect(await Self.runs(Self.click, on: PostScreens.screen("Página", [PostScreens.button("b", name, at: 900, 300)]), said: said, by: speaker), "\(speaker)") }
    }

    @Test("a tab may be called after an invitation")
    func aTab() async {
        for name in ["Convites", "Ofertas", "Acesso"] {
            var tab = PostScreens.button("b", name, at: 900, 300)
            (tab.role, tab.raw, tab.subrole) = (.tab, "AXRadioButton", "AXTabButton")
            for asks in [true, false] {
                for node in [tab, PostScreens.link("b", name, at: 900, 300)] {
                    #expect(await Self.runs(Self.click, on: PostScreens.screen("Página", [node]), said: "clica em \(name.lowercased())", asks: asks), "\(name) \(node.raw) \(asks)")
                }
            }
        }
    }
}
