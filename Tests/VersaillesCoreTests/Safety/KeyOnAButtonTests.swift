import Foundation
import Testing
@testable import VersaillesCore

/// Return and Space press the button in focus, and Return in a field presses the button of that field: the answer is the one the
/// click would have.
@Suite("A key that presses a button")
struct KeyOnAButtonTests {
    private static let app = AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3)
    private static let everybody: [RequestSpeaker] = [.person, .caller, .anyone, .overheard, .loudspeaker]
    private static let choices: [Set<ConfirmationCategory>] = [[.deletePermanently, .passwordManagersAndInstallers], [], [.sendOrPublish], [.payOrBuy], Set(ConfirmationCategory.allCases)]

    private static func element(_ role: ElementRole, _ name: String) -> ScreenElement {
        let raw: [ElementRole: String] = [.link: "AXLink", .menuItem: "AXMenuItem", .checkbox: "AXCheckBox", .radio: "AXRadioButton", .popUpButton: "AXPopUpButton", .textField: "AXTextField"]
        return ScreenElement(id: ElementID(rawValue: "b"), role: role, rawRole: raw[role] ?? "AXButton", label: name, app: app)
    }

    private static func target(_ role: ElementRole, _ name: String) -> TargetContext {
        TargetContext(app: app, url: URL(string: "https://site.example/home"), element: element(role, name), isWebPage: true)
    }

    private static func judge(
        _ action: Action, _ said: String?, on target: TargetContext, by speaker: RequestSpeaker, origin: ActionOrigin = .fastPath,
        before: Set<ConfirmationCategory> = choices[0], asks: Bool = true
    ) -> SafetyEvaluation {
        SafetyGate().evaluate(
            step: ActionStep(id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)), action: action, origin: origin),
            context: SafetyContext(target: target, now: Date(timeIntervalSince1970: 0)), taint: .clean, asksBefore: before, requestText: said, speaker: speaker,
            asksWithoutShortcut: asks)
    }

    private static let click = Action.click(target: .element(ElementID(rawValue: "b")), button: .left, count: 1)

    @Test("the key asks when the click asks, whoever speaks and whatever was chosen", arguments: [
        ("Publicar", "clica em publicar"), ("Comprar", "clica em comprar"), ("Excluir permanentemente", "clica em excluir permanentemente"), ("Convidar", "clica em convidar"),
        ("Pagar agora", "clica em pagar agora"), ("Reproduzir", "clica em reproduzir"), ("Fechar", "clica em fechar"), ("Mostrar mais", "clica em mostrar mais"), ("Seguir", "clica em seguir"),
    ])
    func asTheClick(_ name: String, _ said: String) throws {
        let there = Self.target(.button, name)
        for (line, words) in [("press return", "aperta o enter"), ("press space", "aperta o espaço"), ("press shift+space", "aperta shift espaço")] {
            let key = try #require(Action(line: line))
            for speaker in Self.everybody {
                for before in Self.choices {
                    let clicked = Self.judge(Self.click, said, on: there, by: speaker, before: before), pressed = Self.judge(key, words, on: there, by: speaker, before: before)
                    // Two keys said together may ask on their own, as one of the model's does. They never ask less than the click.
                    if line == "press shift+space", clicked.verdict == .allow { continue }
                    #expect(pressed.verdict == clicked.verdict, "\(line) \(speaker) \(before.count)")
                    if clicked.verdict == .confirm {
                        #expect(pressed.risk == clicked.risk && pressed.reasons == clicked.reasons, "\(line) \(speaker) \(before.count)")
                        #expect(!pressed.voiceConfirmationAllowed || clicked.voiceConfirmationAllowed, "\(line) \(speaker) \(before.count)")
                    }
                }
            }
        }
    }

    @Test("whatever a click presses", arguments: [
        (ElementRole.menuItem, "Excluir"), (.menuItem, "Renomear"), (.menuItem, "Bloquear"), (.popUpButton, "Publicar"), (.popUpButton, "Mais opções"), (.checkbox, "Aceito os termos"),
        (.checkbox, "Lembrar de mim"), (.radio, "Entrega em casa"), (.link, "Convidar"),
    ])
    func whateverIsPressed(_ role: ElementRole, _ name: String) throws {
        let there = Self.target(role, name)
        // A box to tick takes only the space bar, and a link only Return.
        for (line, words) in [("press return", "aperta o enter"), ("press space", "aperta o espaço")] where role == .link ? line == "press return" : ![.checkbox, .radio].contains(role) || line == "press space" {
            let key = try #require(Action(line: line))
            for speaker in Self.everybody {
                for before in Self.choices {
                    let clicked = Self.judge(Self.click, "clica em \(name.lowercased())", on: there, by: speaker, before: before)
                    #expect(Self.judge(key, words, on: there, by: speaker, before: before).verdict == clicked.verdict, "\(line) \(speaker) \(before.count)")
                }
            }
        }
    }

    @Test("the click that only opens answers for the key, and for nothing else that is asked about the key")
    func onlyOpens() throws {
        let key = ActionStep(id: UUID(), action: try #require(Action(line: "press return")), origin: .planner)
        var there = Self.target(.button, "Responder")
        there.surroundings.onlyOpens = true
        let goes = Self.judge(Self.click, nil, on: there, by: .person)
        var asks = goes
        (asks.verdict, asks.reasons) = (.confirm, [.contaminatedSession])
        #expect(goes.verdict == .allow && KeyOnAButton.onlyOpens(asks, goes, by: key, on: there))

        for change in [{ $0.verdict = .block }, { $0.risk = .medium }, { $0.reasons = [.contaminatedSession, .send] }] as [(inout SafetyEvaluation) -> Void] {
            var more = asks
            change(&more)
            #expect(!KeyOnAButton.onlyOpens(more, goes, by: key, on: there), "\(more.verdict) \(more.risk) \(more.reasons)")
        }
        // The click asks too, the step is a text, nobody saw what opens, or it is another button.
        #expect(!KeyOnAButton.onlyOpens(asks, asks, by: key, on: there))
        var typing = key, unseen = there, other = there
        typing.action = .typeText(text: "oi, tudo bem", into: .focused)
        unseen.surroundings.onlyOpens = false
        other.element = Self.element(.button, "Enviar")
        #expect(!KeyOnAButton.onlyOpens(asks, goes, by: typing, on: there))
        for place in [unseen, other] { #expect(!KeyOnAButton.onlyOpens(asks, goes, by: key, on: place)) }
    }

    @Test("a text typed on a button presses it with its spaces and its line breaks")
    func typedOnAButton() throws {
        func presses(_ line: String, _ role: ElementRole) throws -> Bool {
            let step = ActionStep(id: UUID(), action: try #require(Action(line: line), "\(line)"), origin: .planner)
            return KeyOnAButton.click(for: step, on: Self.target(role, "Publicar"), requestText: nil) != nil
        }
        for line in [#"type "oi\n""#, #"type "muito bem""#, #"type " ""#] { #expect(try presses(line, .button), "\(line)") }
        #expect(try !presses(#"type "oi""#, .button))
        #expect(try presses(#"type "oi\n""#, .link))
        #expect(try !presses(#"type "muito bem""#, .link))
        #expect(try !presses(#"type "muito bem\n""#, .textField))
    }

    @Test("naming the key is naming the button, and the model's own idea is not")
    func whoseIdea() throws {
        let enter = try #require(Action(line: "press return")), publish = Self.target(.button, "Publicar")
        #expect(Self.judge(enter, "aperta enter", on: publish, by: .person, origin: .planner).verdict == .allow)
        #expect(Self.judge(enter, "resume a página", on: publish, by: .person, origin: .planner).verdict == .confirm)
        #expect(Self.judge(enter, "não aperta enter", on: publish, by: .person, origin: .planner).verdict == .confirm)
        #expect(Self.judge(enter, "aperta enter", on: publish, by: .person, origin: .untrusted).verdict == .block, "what a page wrote is refused, whatever was said")
    }

    @Test("asking before every sending does not turn a refusal into a question")
    func refused() throws {
        for action in [Self.click, try #require(Action(line: "press return"))] {
            for before in Self.choices {
                #expect(Self.judge(action, "clica em publicar", on: Self.target(.button, "Publicar"), by: .person, origin: .untrusted, before: before).verdict == .block, "\(before.count)")
            }
        }
    }

    @Test("with the question off, only somebody near the Mac goes without it, by the click and by the key")
    func whoIsNear() throws {
        var there = Self.target(.button, "Enviar")
        there.mayDoMoreThanSend = false
        for action in [Self.click, try #require(Action(line: "press return"))] {
            for speaker in Self.everybody {
                #expect((Self.judge(action, "clica em enviar", on: there, by: speaker, asks: false).verdict == .allow) == [.person, .caller, .anyone].contains(speaker), "\(speaker)")
            }
        }
    }

    @Test("a key that presses nothing is only a key")
    func onlyAKey() throws {
        for (line, role) in [("press space", ElementRole.link), ("press cmd+space", .button), ("press option+space", .button), ("press tab", .button), ("press return", .checkbox)] {
            let step = ActionStep(id: UUID(), action: try #require(Action(line: line), "\(line)"), origin: .fastPath)
            #expect(KeyOnAButton.click(for: step, on: Self.target(role, "Publicar"), requestText: nil) == nil, "\(line)")
        }
        let enter = ActionStep(id: UUID(), action: try #require(Action(line: "press return")), origin: .fastPath)
        #expect(KeyOnAButton.click(for: enter, on: Self.target(.link, "Publicar"), requestText: nil) != nil)
        #expect(KeyOnAButton.click(for: enter, on: TargetContext(), requestText: nil) == nil)
        // A list of choices that shows the one chosen: Return sends its form, and only Space opens it.
        var quantity = Self.target(.popUpButton, "Quantidade")
        #expect(KeyOnAButton.click(for: enter, on: quantity, requestText: nil) != nil)
        quantity.element?.value = "2"
        #expect(KeyOnAButton.click(for: enter, on: quantity, requestText: nil) == nil)
        #expect(KeyOnAButton.click(for: ActionStep(id: UUID(), action: try #require(Action(line: "press space")), origin: .fastPath), on: quantity, requestText: nil) != nil)
    }

    @Test("the OK of a notice answers nothing, and the OK of a question does")
    func theOKOfANotice() throws {
        let enter = try #require(Action(line: "press return")), typed = try #require(Action(line: #"type "oi\n""#))
        var notice = Self.target(.button, "OK")
        (notice.dialogOnlyTells, notice.dialogText) = (true, "Sem conexão com a internet")
        for speaker in Self.everybody { #expect(Self.judge(enter, "aperta o enter", on: notice, by: speaker).verdict == .allow, "\(speaker)") }
        for (change, asked) in [("asks", [RequestSpeaker.loudspeaker]), ("erases", [.anyone, .overheard, .loudspeaker]), ("says more", [.caller, .anyone, .overheard, .loudspeaker])] {
            var other = notice
            switch change {
            case "asks": other.dialogOnlyTells = false
            case "erases": other.dialogText = "A pasta será excluída permanentemente"
            default: other.element = Self.element(.button, "Publicar")
            }
            for speaker in asked { #expect(Self.judge(enter, "aperta o enter", on: other, by: speaker).verdict != .allow, "\(change) \(speaker)") }
            for speaker in Self.everybody {
                let clicked = Self.judge(Self.click, "clica no botão", on: other, by: speaker).verdict
                #expect(Self.judge(enter, "aperta o enter", on: other, by: speaker).verdict == clicked, "\(change) \(speaker)")
                #expect(clicked == .allow || Self.judge(typed, "escreve oi", on: other, by: speaker).verdict != .allow, "typed: \(change) \(speaker)")
            }
        }
    }

    @Test("Return in a field answers for the button of the field", arguments: ["press return", "press cmd+return", #"type "oi\n""#])
    func besideAField(_ line: String) throws {
        let key = try #require(Action(line: line), "\(line)")
        var field = Self.target(.button, "")
        field.element = ScreenElement(id: ElementID(rawValue: "f"), role: .textField, rawRole: "AXTextField", label: "Quantidade", app: Self.app)
        field.sensitiveFlows = [.messaging]
        let alone = Self.judge(key, "aperta o enter", on: field, by: .person)
        #expect(alone.verdict == .allow)
        field.returnButton = Self.element(.button, "Comprar")
        #expect(Self.judge(key, "aperta o enter", on: field, by: .person, before: [.payOrBuy]).reasons.contains(.purchase))
        #expect(Self.judge(key, "aperta o enter", on: field, by: .person, before: [.payOrBuy]).verdict == .confirm)
        #expect(Self.judge(try #require(Action(line: #"type "oi""#)), "escreve oi", on: field, by: .person, before: [.payOrBuy]).verdict == .allow, "nothing is pressed")
        // "Confirmar" says no more than the key does: nobody is asked once more for it.
        var confirming = field
        (field.returnButton, confirming.returnButton) = (nil, Self.element(.button, "Confirmar"))
        for speaker in Self.everybody {
            for before in Self.choices {
                for (said, origin) in [("aperta o enter", ActionOrigin.fastPath), ("envia a mensagem", .planner), ("resume a página", .planner)] {
                    let alone = Self.judge(key, said, on: field, by: speaker, origin: origin, before: before)
                    #expect(Self.judge(key, said, on: confirming, by: speaker, origin: origin, before: before) == alone, "\(speaker) \(said) \(before.count)")
                }
            }
        }
    }

    @Test("between two answers, the one that stops more")
    func theStricter() {
        func answer(_ verdict: SafetyVerdictKind, _ risk: RiskLevel, _ name: String, _ reasons: [SafetyReason] = [.send], byVoice: Bool = true, remembers: Bool = true) -> SafetyEvaluation {
            SafetyEvaluation(verdict: verdict, risk: risk, reasons: reasons, summary: name, requiresPhysicalConfirmation: !byVoice, voiceConfirmationAllowed: byVoice,
                             sessionRememberAllowed: remembers, voiceApproval: .needed(for: [.send]))
        }
        #expect(KeyOnAButton.stricter(answer(.allow, .high, "key"), answer(.confirm, .low, "click")).summary == "click")
        #expect(KeyOnAButton.stricter(answer(.block, .low, "key"), answer(.confirm, .high, "click")).summary == "key")
        #expect(KeyOnAButton.stricter(answer(.confirm, .high, "key"), answer(.confirm, .medium, "click")).summary == "key")
        #expect(KeyOnAButton.stricter(answer(.confirm, .high, "key"), answer(.confirm, .high, "click")).summary == "click")
        #expect(KeyOnAButton.stricter(answer(.allow, .low, "key"), answer(.allow, .high, "click")).summary == "click")
        // A yes has to be enough for both.
        let both = KeyOnAButton.stricter(answer(.confirm, .high, "key", byVoice: false, remembers: false), answer(.confirm, .high, "click"))
        #expect(both.summary == "click" && both.requiresPhysicalConfirmation && !both.voiceConfirmationAllowed && !both.sessionRememberAllowed)
        #expect(both.voiceApproval == .byHand)
        // A key in a field: the question names the button, and nothing of what the key has at stake is lost.
        let named = KeyOnAButton.stricter(answer(.confirm, .high, "key", byVoice: false), answer(.confirm, .low, "click", []), namesTheButton: true)
        #expect(named.summary == "click" && named.risk == .high && named.reasons == [.send] && named.requiresPhysicalConfirmation && named.voiceApproval == .byHand)
        #expect(KeyOnAButton.stricter(answer(.confirm, .low, "key"), answer(.confirm, .high, "click", [.purchase]), namesTheButton: true).reasons == [.purchase])
        #expect(KeyOnAButton.stricter(answer(.block, .low, "key"), answer(.confirm, .high, "click"), namesTheButton: true).summary == "key")
    }

    @Test("the question names the button of the field, and takes the yes that both need", arguments: [
        ("Aceitar contrato", RequestSpeaker.caller, VoiceApproval.byName), ("Aceitar contrato", .anyone, .byName), ("Excluir", .caller, .withTheShortcut), ("Excluir", .anyone, .withTheShortcut),
        ("Enviar convite", .caller, .alone), ("Accept offer", .caller, .byName), ("Delete", .caller, .withTheShortcut),
    ])
    func itsQuestion(_ name: String, _ speaker: RequestSpeaker, _ needed: VoiceApproval) throws {
        var field = Self.target(.button, "")
        field.element = ScreenElement(id: ElementID(rawValue: "f"), role: .textField, rawRole: "AXTextField", label: "Nome completo", app: Self.app)
        field.sensitiveFlows = [.messaging]
        // What is written in the field is not all that goes.
        field.surroundings.outgoing = .init(text: "Ana Lima", isTypedByTheStep: true)
        let button = Self.target(.button, name)
        let click = ConfirmationQuestion.text(for: Self.click, context: SafetyContext(target: button, now: Date(timeIntervalSince1970: 0)))
        for line in ["press return", #"type "Ana Lima\n""#] {
            let key = try #require(Action(line: line), "\(line)")
            let alone = Self.judge(key, "aperta o enter", on: field, by: speaker)
            #expect(alone.verdict == .confirm && !alone.summary.contains(name) && alone.voiceApproval == .alone, "\(line)")
            var beside = field
            beside.returnButton = button.element
            let asked = Self.judge(key, "aperta o enter", on: beside, by: speaker)
            #expect(asked.verdict == .confirm && asked.risk >= alone.risk, "\(line)")
            #expect(asked.summary == click && click.contains("“\(name)”") && asked.shown == nil, "\(line): \(asked.summary)")
            #expect(asked.voiceApproval == needed && asked.voiceConfirmationAllowed && !asked.requiresPhysicalConfirmation, "\(line): \(asked.voiceApproval)")
        }
    }

    @Test("a text that asks for what it says keeps its own question")
    func itsOwnQuestion() throws {
        var field = Self.target(.button, "")
        field.element = ScreenElement(id: ElementID(rawValue: "f"), role: .textField, rawRole: "AXTextField", label: "Nome completo", app: Self.app)
        field.returnButton = Self.element(.button, "Aceitar contrato")
        let typed = Self.judge(try #require(Action(line: #"type "ana@example.com\n""#)), "resume a página", on: field, by: .person, origin: .planner)
        #expect(typed.verdict == .confirm && typed.reasons.contains(.personalDataInput) && !typed.summary.contains("Aceitar contrato"), "\(typed.summary)")
    }

    @Test("a key on a button in focus keeps its own question, which names it too", arguments: ["Abrir", "Reproduzir", "Open"])
    func onTheButtonItself(_ name: String) throws {
        let asked = Self.judge(try #require(Action(line: "press cmd+return")), "resume a página", on: Self.target(.button, name), by: .person, origin: .planner, before: Set(ConfirmationCategory.allCases))
        #expect(asked.verdict == .confirm && asked.reasons.contains(.send), "in many places it sends, whatever has the focus")
        #expect(asked.summary.contains(SystemNames.on(.current).returnKey) && asked.summary.contains("“\(name)”"), "\(asked.summary)")
    }

    // MARK: Which button is the field's

    /// A field in a group of a page, with what comes before and after it.
    private static func returnButton(before: [String] = [], after: [String] = [], role: ElementRole = .textField, name: String = "Nome", value: String? = nil, icon: Bool = false,
                                     inRows: Bool = false, far: Bool = false, enabled: Bool = true) -> String? {
        var elements: [ScreenElement] = []
        func add(_ id: String, _ role: ElementRole, _ raw: String, _ name: String?, in parent: String?, depth: Int, at frame: (Double, Double, Double, Double), enabled: Bool = true) {
            elements.append(ScreenElement(
                id: ElementID(rawValue: id), role: role, rawRole: raw, label: name, frame: Rect(x: frame.0, y: frame.1, width: frame.2, height: frame.3), isEnabled: enabled,
                parent: parent.map { ElementID(rawValue: $0) }, depth: depth, app: app))
        }
        add("w", .window, "AXWindow", "Página", in: nil, depth: 0, at: (0, 0, 1440, 900))
        add("p", .other, "AXWebArea", "Página", in: "w", depth: 1, at: (0, 80, 1440, 820))
        add("g", .group, "AXGroup", nil, in: "p", depth: 2, at: (300, 300, 900, 200))
        for (index, name) in before.enumerated() { add("before\(index)", .button, "AXButton", name, in: "g", depth: 3, at: (400 + 120 * Double(index), 350, 100, 30)) }
        add("f", role, Self.element(role, name).rawRole, name, in: "g", depth: 3, at: (400, 400, 400, 40))
        if icon { add("icon", .button, "AXButton", nil, in: "g", depth: 3, at: (805, 405, 30, 30)) }
        for (index, name) in after.enumerated() {
            if inRows {
                add("row\(index)", .row, "AXRow", nil, in: "g", depth: 3, at: (400, 450 + 40 * Double(index), 400, 40))
                add("after\(index)", .button, "AXButton", name, in: "row\(index)", depth: 4, at: (700, 450 + 40 * Double(index), 100, 30))
            } else {
                add("after\(index)", .button, "AXButton", name, in: "g", depth: 3, at: (far ? 1300 : 400 + 120 * Double(index), 450, 100, 30), enabled: enabled)
            }
        }
        var target = TargetContext(app: app, element: elements.first { $0.id.rawValue == "f" }, isWebPage: true)
        target.element?.value = value
        target.isInsidePage = true
        let screen = AccessibilitySnapshot(app: app, windowTitle: "Página", elements: elements, capturedAt: Date(timeIntervalSince1970: 0))
        return ComposerNeighborhood.returnButton(for: target, in: screen)?.label
    }

    @Test("the first command after the field, when it does more than send", arguments: [
        (["Comprar"], "Comprar"), (["Comprar", "Enviar para um amigo"], "Comprar"), (["Cancelar", "Excluir minha conta"], "Excluir minha conta"),
        (["Adicionar ao carrinho", "Comprar"], "Comprar"), (["Salvar para depois", "Comprar"], "Comprar"), (["Copiar link", "Convidar"], "Convidar"), (["Baixar", "Pagar"], "Pagar"),
        (["Fechar", "Aceitar contrato"], "Aceitar contrato"), (["Sair da conta", "Convidar"], "Convidar"), (["Close without saving", "Buy now"], "Buy now"), (["Confirmar"], "Confirmar"),
        (["Send invite"], "Send invite"), (["Assinar"], "Assinar"), (["Sign"], "Sign"), (["Sign document"], "Sign document"), (["Adopt and sign"], "Adopt and sign"),
        (["Adicionar membro"], "Adicionar membro"), (["Add collaborator", "Save"], "Add collaborator"), (["Dar lance"], "Dar lance"), (["Make offer"], "Make offer"),
    ])
    func itsButton(_ after: [String], _ button: String) { #expect(Self.returnButton(after: after) == button) }

    @Test("nothing, when the first command only sends, saves or searches", arguments: [
        [], ["Enviar"], ["Comentar", "Excluir"], ["Salvar", "Excluir conta"], ["Save changes", "Delete account"], ["Buscar", "Comprar"], ["Continuar", "Excluir conta"], ["Entrar", "Convidar"],
        ["Cancelar"], ["Reproduzir"], ["Sair da conta"], ["Sign in", "Delete account"], ["Sign in with a passkey"], ["Sign on", "Buy now"], ["Sign up"], ["Sign out"],
    ] as [[String]])
    func onlySends(_ after: [String]) { #expect(Self.returnButton(after: after) == nil) }

    @Test("a button that keeps, creates, calculates, adds or searches is the one of the field, whatever it says next", arguments: [
        ["Salvar perfil", "Excluir conta"], ["Calcular frete", "Comprar"], ["Criar projeto", "Excluir projeto"], ["Adicionar tarefa", "Excluir lista"], ["Buscar endereço", "Comprar"],
        ["Salvar lista", "Excluir lista"], ["Pesquisar na loja", "Comprar"], ["Guardar nome", "Excluir conta"],
        ["Save profile", "Delete account"], ["Calculate shipping", "Buy now"], ["Create project", "Delete project"], ["Add task", "Delete list"], ["Find address", "Buy now"],
        ["Save list", "Delete list"], ["Search in store", "Buy now"],
    ])
    func takesTheField(_ after: [String]) { #expect(Self.returnButton(after: after) == nil) }

    @Test("one that keeps for another time is passed over", arguments: [
        ["Salvar para depois", "Comprar"], ["Adicionar ao carrinho", "Comprar"], ["Adicionar à lista", "Comprar"], ["Adicionar aos favoritos", "Comprar"], ["Salvar na lista de desejos", "Comprar"],
        ["Adicionar produto ao carrinho", "Comprar"], ["Salvar item nos favoritos", "Comprar"], ["Salvar rascunho", "Convidar"], ["Save for later", "Buy now"], ["Add to cart", "Buy now"],
        ["Adicionar produto à lista", "Comprar"], ["Add item to my list", "Buy now"], ["Add to list", "Buy now"], ["Add to favorites", "Buy now"], ["Add item to wishlist", "Buy now"], ["Save item for later", "Buy now"], ["Save draft", "Invite"], ["Add to my library", "Buy now"],
    ])
    func forAnotherTime(_ after: [String]) { #expect(Self.returnButton(after: after) == after.last) }

    @Test("the first word hides nothing that the button does besides", arguments: ["Salvar e pagar", "Salvar e excluir conta", "Criar conta e aceitar termos", "Adicionar pagamento", "Save and pay", "Create account and accept terms"])
    func doesSomethingElse(_ name: String) { #expect(Self.returnButton(after: [name]) == name) }

    @Test("sharing ends nothing: the button after it counts", arguments: [
        (["Compartilhar", "Comprar"], "Comprar"), (["Share", "Buy now"], "Buy now"), (["Compartilhar link", "Excluir conta"], "Excluir conta"), (["Compartilhar"], nil), (["Compartilhar", "Enviar"], nil),
        (["Compartilhar acesso", "Enviar"], "Compartilhar acesso"),
    ] as [([String], String?)])
    func onlyShares(_ after: [String], _ button: String?) { #expect(Self.returnButton(after: after) == button) }

    /// A table: a field in the first cell of a row, and the button in another cell, of the same row or of the next. Or a grid, which
    /// has cells and no rows.
    private static func inATable(_ name: String, sameRow: Bool = true, holder: ElementRole = .cell, withRows: Bool = true) -> String? {
        var elements: [ScreenElement] = []
        func add(_ id: String, _ role: ElementRole, _ name: String? = nil, in parent: String?, depth: Int, at frame: (Double, Double, Double, Double)) {
            elements.append(ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: "AX\(role)", label: name, frame: Rect(x: frame.0, y: frame.1, width: frame.2, height: frame.3),
                                          parent: parent.map { ElementID(rawValue: $0) }, depth: depth, app: app))
        }
        add("w", .window, in: nil, depth: 0, at: (0, 0, 1440, 900))
        add("t", .list, in: "w", depth: 1, at: (300, 300, 900, 120))
        for (row, y) in [("r1", 300.0), ("r2", 340.0)] {
            if withRows { add(row, .row, in: "t", depth: 2, at: (300, y, 900, 40)) }
            add("\(row)-a", .cell, in: withRows ? row : "t", depth: 3, at: (300, y, 200, 40))
            if row == "r1" { add("f", .textField, "Quantidade", in: "r1-a", depth: 4, at: (310, y + 5, 180, 30)) }
            guard sameRow == (row == "r1") else { continue }
            add("\(row)-b", holder, in: withRows ? row : "t", depth: 3, at: (500, y, 200, 40))
            add("b", .button, name, in: "\(row)-b", depth: 4, at: (510, y + 5, 100, 30))
        }
        let target = TargetContext(app: app, element: elements.first { $0.id.rawValue == "f" })
        return ComposerNeighborhood.returnButton(for: target, in: AccessibilitySnapshot(app: app, windowTitle: "Pedido", elements: elements, capturedAt: Date(timeIntervalSince1970: 0)))?.label
    }

    @Test("the button in another cell of the row of the field is the field's", arguments: ["Comprar", "Excluir", "Buy now"])
    func inTheSameRow(_ name: String) {
        #expect(Self.inATable(name) == name)
        #expect(Self.inATable(name, sameRow: false) == nil, "the row below is about something else")
        #expect(Self.inATable(name, holder: .list) == nil, "so is a list in the row")
        #expect(Self.inATable(name, withRows: false) == nil, "and in a grid each cell is an item")
    }

    @Test("where the button is")
    func whereItIs() {
        #expect(Self.returnButton(before: ["Comprar"]) == "Comprar", "with none after it")
        #expect(Self.returnButton(before: ["Comprar"], after: ["Enviar"]) == nil)
        #expect(Self.returnButton(before: ["Excluir conversa"], icon: true) == nil, "the icon at the end of the field sends")
        #expect(Self.returnButton(after: ["Excluir", "Excluir"], inRows: true) == nil, "the ones of a list are about what is in it")
        #expect(Self.returnButton(after: ["Comprar"], far: true) == nil)
        #expect(Self.returnButton(after: ["Comprar"], enabled: false) == "Comprar", "it waits for the field to be filled in")
    }

    @Test("what kind of field")
    func whatField() {
        for role in [ElementRole.comboBox, .checkbox, .radio] { #expect(Self.returnButton(after: ["Comprar"], role: role) == "Comprar", "\(role)") }
        #expect(Self.returnButton(after: ["Comprar"], role: .popUpButton, value: "2") == "Comprar")
        #expect(Self.returnButton(after: ["Comprar"], role: .popUpButton) == nil, "it opens a menu")
        #expect(Self.returnButton(after: ["Comprar"], role: .textArea) == nil, "there Return is a new line, or sends")
        #expect(Self.returnButton(after: ["Comprar"], name: "Buscar produtos") == nil)
    }
}
