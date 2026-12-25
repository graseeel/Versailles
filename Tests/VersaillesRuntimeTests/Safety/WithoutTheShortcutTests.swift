import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// What a request said without the shortcut may send or publish, by who may have said it, over what sound, and by the choice in
/// Ajustes. Turned off, such a voice does what the shortcut does, and nothing more.
@Suite("Sending and publishing without the shortcut")
struct WithoutTheShortcutTests {
    /// How the words came, up to the transcript the session gets.
    enum Voice: String, CaseIterable, Sendable {
        case shortcut, shortcutOverSound, typed, conversationInSilence
        case name, nameInTheRoom, openInSilence, openInTheRoom, conversationInTheRoom
        case nameOverSound, nameUnknown, openOverSound, openUnknown, openPartly, openPlayed, conversationOverSound
        /// Nobody proved who spoke, and what they asked for was there (`TargetHere`).
        case openWithItsTarget, conversationWithItsTarget

        /// The person at this Mac: a key was pressed, or they opened the conversation and nothing plays.
        static let person: [Voice] = [.shortcut, .shortcutOverSound, .typed, .conversationInSilence]
        /// Somebody near, by the silence or by the measure of the microphone.
        static let near: [Voice] = [.name, .nameInTheRoom, .openInSilence, .openInTheRoom, .conversationInTheRoom]
        /// Possibly this Mac, or nobody can tell.
        static let doubtful: [Voice] = [.nameOverSound, .nameUnknown, .openOverSound, .openUnknown, .openPartly, .openPlayed, .conversationOverSound,
                                        .openWithItsTarget, .conversationWithItsTarget]

        var speaker: RequestSpeaker {
            var words = LoopTestFixtures.transcript("manda oi pra Ana")
            words.origin = switch self {
            case .shortcut, .shortcutOverSound: .shortcut
            case .typed: .typed
            case .name, .nameInTheRoom, .nameOverSound, .nameUnknown: .wakePhrase
            default: .openMicrophone
            }
            switch self {
            case .conversationInSilence: words.conversation = .silence
            case .conversationInTheRoom: (words.conversation, words.measured) = (.playing, .room)
            case .conversationOverSound: words.conversation = .playing
            case .name, .openInSilence: words.soundWhileSaid = false
            case .nameInTheRoom, .openInTheRoom: (words.soundWhileSaid, words.measured) = (true, .room)
            case .shortcutOverSound, .nameOverSound, .openOverSound: words.soundWhileSaid = true
            case .openPartly: (words.soundWhileSaid, words.measured) = (true, .partly)
            case .openPlayed: (words.soundWhileSaid, words.measured) = (true, .loudspeaker)
            case .openWithItsTarget: (words.soundWhileSaid, words.measured, words.isJudgedRequest) = (true, .partly, true)
            case .conversationWithItsTarget: (words.conversation, words.measured, words.isJudgedRequest) = (.playing, .mixed, true)
            case .shortcut, .typed, .nameUnknown, .openUnknown: break
            }
            // As the turn reads it: only a call by name asks whether this Mac plays.
            return words.speaker(soundPlaying: self == .name ? false : nil)
        }
    }

    private static func decide(
        _ label: String, _ said: String?, by speaker: RequestSpeaker, asks: Bool, origin: ActionOrigin = .fastPath, flows: Set<SensitiveFlow> = [],
        dialog: [PostScreens.Node]? = nil, beside others: [PostScreens.Node] = [], injection: Double? = nil, before: Set<ConfirmationCategory>? = nil,
        gate shared: SafetyStepGate? = nil, turn: UUID = UUID()
    ) async -> Bool {
        let button = PostScreens.button("b", label, at: 500, 300)
        let nodes = others + (dialog.map { [PostScreens.group("d", Rect(x: 400, y: 200, width: 500, height: 300), subrole: "AXApplicationDialog", $0 + [button])] } ?? [button])
        var preferences = ConfirmationPreferences(asksBefore: before ?? ConfirmationPreferences.default.asksBefore)
        preferences.asksWithoutShortcut = asks
        let gate = shared ?? SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore(preferences))
        let decision = await gate.evaluate(
            step: LoopTestFixtures.step(.performElementAction(ElementID(rawValue: "1/b"), name: "AXPress"), origin: origin),
            context: StepGateContext(
                snapshot: PostScreens.screen("Página", nodes), focusedApp: PostScreens.app, screenTextInPrompt: origin == .planner,
                injectionProbability: injection, url: URL(string: "https://site.example/inicio"), sensitiveFlows: flows, userRequestText: said,
                turnID: turn, speaker: speaker, isWebPage: true))
        return decision == .allow
    }

    // MARK: Who × setting × sound × act

    static let reaching = [
        ("Enviar", "clica em enviar"), ("Postar", "Clique em postar."), ("Post", "Click post"), ("Publicar", "clica em publicar"), ("Send", "click send"),
        ("Cadastrar", "clica em cadastrar"), ("Submit", "click submit"), ("Share post", "click share post"),
    ]

    @Test(arguments: reaching)
    func whatReachesOthers(_ label: String, _ said: String) async {
        for voice in Voice.person {
            for asks in [true, false] { #expect(await Self.decide(label, said, by: voice.speaker, asks: asks), "\(voice) \(asks)") }
        }
        for voice in Voice.near {
            #expect(await !Self.decide(label, said, by: voice.speaker, asks: true), "\(voice) with the question on")
            #expect(await Self.decide(label, said, by: voice.speaker, asks: false), "\(voice) with the question off")
        }
        for voice in Voice.doubtful {
            for asks in [true, false] { #expect(await !Self.decide(label, said, by: voice.speaker, asks: asks), "\(voice) \(asks)") }
        }
    }

    /// Everything else keeps its question, whoever speaks, whatever the setting.
    static let limits = [
        ("Pagar", "clica em pagar"), ("Comprar agora", "clica em comprar agora"), ("Place order", "click place order"), ("Assinar", "clica em assinar"),
        ("Enviar Pix", "clica em enviar pix"), ("Send $50", "click send $50"),
        // The verb of sending comes first, and the button does something else too.
        ("Enviar pedido", "clica em enviar pedido"), ("Submit order", "click submit order"), ("Send payment", "click send payment"),
        ("Enviar e pagar", "clica em enviar e pagar"), ("Publicar e instalar", "clica em publicar e instalar"),
        ("Enviar e apagar definitivamente", "clica em enviar e apagar definitivamente"), ("Aceitar e enviar", "clica em aceitar e enviar"),
        ("Concordo com os termos e enviar", "clica em concordo com os termos e enviar"), ("Accept and submit", "click accept and submit"),
        ("Send and allow access", "click send and allow access"), ("Enviar e convidar", "clica em enviar e convidar"),
        ("Submit and delete", "click submit and delete"), ("Enviar e excluir", "clica em enviar e excluir"), ("Cadastrar e pagar", "clica em cadastrar e pagar"),
        // It does not say what it confirms.
        ("Confirmar", "clica em confirmar"), ("Confirm", "click confirm"), ("Confirmar envio", "clica em confirmar envio"),
        ("Excluir permanentemente", "clica em excluir permanentemente"), ("Permitir câmera", "clica em permitir câmera"),
        ("Conceder acesso", "clica em conceder acesso"), ("Instalar", "clica em instalar"),
    ]

    @Test(arguments: limits)
    func theSettingMovesNothingElse(_ label: String, _ said: String) async {
        for voice in Voice.near + Voice.doubtful {
            for origin in [ActionOrigin.fastPath, .planner] {
                #expect(await !Self.decide(label, said, by: voice.speaker, asks: false, origin: origin), "\(voice) \(origin)")
            }
        }
    }

    @Test("off is never more than the shortcut, and never less than on")
    func neverMoreThanTheShortcut() async {
        for (label, said) in Self.reaching + Self.limits + [("Compartilhar", "clica em compartilhar"), ("Apagar", "clica em apagar"), ("Seguir", "clica em seguir")] {
            for origin in [ActionOrigin.fastPath, .planner, .untrusted] {
                let byShortcut = await Self.decide(label, said, by: .person, asks: false, origin: origin)
                for speaker in [RequestSpeaker.caller, .anyone, .overheard, .loudspeaker] {
                    let off = await Self.decide(label, said, by: speaker, asks: false, origin: origin)
                    let on = await Self.decide(label, said, by: speaker, asks: true, origin: origin)
                    #expect(!off || byShortcut, "\(label) \(speaker) \(origin)")
                    #expect(off || !on, "\(label) \(speaker) \(origin)")
                    if speaker == .overheard || speaker == .loudspeaker { #expect(off == on, "\(label) \(speaker) \(origin)") }
                }
            }
        }
    }

    @Test("a dialog, a payment page and a form of documents decide, not the name of the button")
    func thePlaceDecides() async {
        for speaker in [RequestSpeaker.caller, .anyone] {
            for flows in [Set([SensitiveFlow.checkout]), [.banking], [.messaging, .checkout], [.messaging, .banking], [.sensitiveForm], [.browserPermission]] {
                #expect(await !Self.decide("Enviar", "clica em enviar", by: speaker, asks: false, flows: flows), "\(flows)")
            }
            #expect(await Self.decide("Enviar", "clica em enviar", by: speaker, asks: false, flows: [.messaging]))
            for dialog in Self.notices {
                #expect(await !Self.decide("Enviar", "clica em enviar", by: speaker, asks: false, dialog: [PostScreens.text("dt", dialog, at: 500, 240)]), "\(dialog)")
            }
            for dialog in ["Todos podem responder", "Everyone can reply", "Nova mensagem", "Aceita imagens JPG e PNG"] {
                #expect(await Self.decide("Postar", "clica em postar", by: speaker, asks: false, dialog: [PostScreens.text("dt", dialog, at: 500, 240)]), "\(dialog)")
            }
        }
    }

    static let notices = [
        "Será cobrado R$ 50,00 no seu cartão. Continuar?", "Sua conta será excluída para sempre.", "Ao enviar, você concorda com os termos de uso.",
        "By sending this you accept the terms.",
    ]

    /// Where one writes a post in a window over the page, the post is in the dialog too.
    @Test("the words of the post are the person's, not what the dialog says", arguments: notices + ["Vou pagar tudo com Pix e comprar um carro"])
    func theWordsOfThePost(_ words: String) async {
        func box(focused: Bool) -> PostScreens.Node {
            PostScreens.Node(id: "f", role: .textArea, raw: "AXTextArea", label: "Texto do post", value: words, frame: Rect(x: 420, y: 220, width: 460, height: 60),
                             isFocused: focused, kids: [PostScreens.text("ft", words, at: 420, 220)])
        }
        for speaker in [RequestSpeaker.caller, .anyone] {
            #expect(await Self.decide("Postar", "clica em postar", by: speaker, asks: false, dialog: [box(focused: true)]))
            #expect(await !Self.decide("Postar", "clica em postar", by: speaker, asks: true, dialog: [box(focused: true)]))
            // The same words said by the dialog itself, or in a box nobody is writing in.
            #expect(await !Self.decide("Postar", "clica em postar", by: speaker, asks: false, dialog: [box(focused: true), PostScreens.text("dt", words, at: 500, 280)]))
            #expect(await !Self.decide("Postar", "clica em postar", by: speaker, asks: false, dialog: [box(focused: false)]))
        }
    }

    /// Nothing else on the page may say that it takes a payment: neither its address nor the name of the button.
    @Test("a page with a field or an option to pay with", arguments: [("Enviar", "clica em enviar"), ("Submit", "click submit"), ("Cadastrar", "clica em cadastrar")])
    func whereOnePays(_ label: String, _ said: String) async {
        let place = Rect(x: 500, y: 400, width: 300, height: 30)
        func field(_ name: String, value: String? = nil, role: ElementRole = .textField) -> PostScreens.Node {
            PostScreens.Node(id: "f", role: role, raw: "AXTextField", label: name, value: value, frame: place)
        }
        func box(_ name: String) -> PostScreens.Node { PostScreens.Node(id: "c", role: .checkbox, raw: "AXCheckBox", label: name, frame: place) }
        for speaker in [RequestSpeaker.caller, .anyone] {
            for control in [
                field("Número do cartão"), field("CVV"), field("Validade"), field("CPF"), field("Valor"), field("Seu lance"), field("Forma", value: "Boleto", role: .comboBox),
                PostScreens.Node(id: "o", role: .radio, raw: "AXRadioButton", label: "Pix", frame: place), box("Usar o cartão salvo"),
                PostScreens.Node(id: "o", role: .popUpButton, raw: "AXPopUpButton", label: "Como pagar", value: "Cartão de crédito", frame: place),
                // Inside the text the person is in, a control is still the page's.
                PostScreens.Node(id: "e", role: .textArea, raw: "AXTextArea", label: "Página", frame: place, isFocused: true, kids: [box("Pagar com Pix")]),
            ] {
                #expect(await !Self.decide(label, said, by: speaker, asks: false, beside: [control]), "\(control.label ?? "")")
                #expect(await Self.decide(label, said, by: .person, asks: false, beside: [control]), "\(control.label ?? ""): as before")
            }
            for control in [
                field("Comentário", value: "Aceito Pix e cartão", role: .textArea), field("Buscar"), PostScreens.Node(id: "o", role: .radio, raw: "AXRadioButton", label: "Público", frame: place),
                // An inbox behind the message being written: each box is named after what it selects.
                PostScreens.group("r", place, raw: "AXRow", [box("Sua fatura do cartão chegou")]),
            ] {
                #expect(await Self.decide(label, said, by: speaker, asks: false, beside: [control]), "\(control.label ?? "")")
            }
        }
    }

    @Test("a form that says that sending accepts something", arguments: [
        "Ao se cadastrar, você concorda com nossos", "Ao clicar em Enviar, declaro que li o regulamento", "Ao enviar este formulário, autorizo o uso dos meus dados",
        "By signing up, you agree to the", "By clicking Submit, I accept the rules of the contest",
    ])
    func whereSendingAccepts(_ sentence: String) async {
        for (label, said) in [("Cadastrar", "clica em cadastrar"), ("Submit", "click submit")] {
            for speaker in [RequestSpeaker.caller, .anyone] {
                #expect(await !Self.decide(label, said, by: speaker, asks: false, beside: [PostScreens.text("t", sentence, at: 500, 400)]))
                #expect(await Self.decide(label, said, by: .person, asks: false, beside: [PostScreens.text("t", sentence, at: 500, 400)]), "as before")
                // The person wrote it.
                let draft = PostScreens.Node(id: "f", role: .textArea, raw: "AXTextArea", label: "Texto", frame: Rect(x: 400, y: 380, width: 600, height: 60), isFocused: true,
                                             kids: [PostScreens.text("t", sentence, at: 500, 400)])
                #expect(await Self.decide(label, said, by: speaker, asks: false, beside: [draft]))
            }
        }
    }

    @Test("what people say in their posts is not a form")
    func postsAreNotAForm() async {
        let posts = ["Concordo com você, e aceito o convite", "Do you agree? I accept anything", "Jogo ao vivo hoje, e ninguém aceita", "Comprei com Pix, forma de pagamento sem taxa",
                     "By the way, I agree with her", "Ao contrário do que dizem, eu concordo"]
        for speaker in [RequestSpeaker.caller, .anyone] {
            let feed = posts.enumerated().map { PostScreens.text("t\($0)", $1, at: 420, 120 + 40 * Double($0)) }
            #expect(await Self.decide("Postar", "clica em postar", by: speaker, asks: false, beside: feed))
        }
    }

    /// "Compartilhar" alone may open a list or let somebody in: it asked with the shortcut too, and still does.
    @Test func sharingByNameAsksEverybody() async {
        for voice in Voice.allCases {
            for asks in [true, false] {
                for (label, said) in [("Compartilhar", "clica em compartilhar"), ("Share", "click share")] {
                    #expect(await !Self.decide(label, said, by: voice.speaker, asks: asks), "\(voice) \(asks)")
                }
            }
        }
    }

    // MARK: The key

    /// Most of what is sent by voice goes with Return, pressed by the model in the box of a conversation.
    private static func presses(
        _ line: String, _ said: String?, by speaker: RequestSpeaker, asks: Bool, flows: Set<SensitiveFlow> = [.messaging], held: String = "oi", replaces: Bool = false
    ) async throws -> Bool {
        let box = PostScreens.Node(id: "f", role: .textArea, raw: "AXTextArea", label: "Escreva uma mensagem", value: held, frame: Rect(x: 400, y: 700, width: 600, height: 40), isFocused: true)
        var preferences = ConfirmationPreferences.default
        preferences.asksWithoutShortcut = asks
        var step = LoopTestFixtures.step(try #require(Action(line: line), "\(line)"))
        step.replacesFieldText = replaces
        return await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore(preferences)).evaluate(
            step: step,
            context: StepGateContext(
                snapshot: PostScreens.screen("Conversa", [box]), focusedApp: PostScreens.app, screenTextInPrompt: true, url: URL(string: "https://site.example/c/1"),
                sensitiveFlows: flows, userRequestText: said, turnID: UUID(), speaker: speaker, isWebPage: true)) == .allow
    }

    @Test("sending with the key", arguments: ["press return", "press cmd+return", #"type "oi\n""#])
    func theKey(_ line: String) async throws {
        for said in ["manda oi pra Ana", "send hi to Ana"] {
            for voice in Voice.person { for asks in [true, false] { #expect(try await Self.presses(line, said, by: voice.speaker, asks: asks), "\(voice) \(asks)") } }
            for voice in Voice.near {
                #expect(try await !Self.presses(line, said, by: voice.speaker, asks: true), "\(voice)")
                #expect(try await Self.presses(line, said, by: voice.speaker, asks: false), "\(voice)")
            }
            for voice in Voice.doubtful { for asks in [true, false] { #expect(try await !Self.presses(line, said, by: voice.speaker, asks: asks), "\(voice) \(asks)") } }
        }
        for speaker in [RequestSpeaker.caller, .anyone] {
            for said in ["resume essa conversa", "escreve oi, mas não envia", nil] { #expect(try await !Self.presses(line, said, by: speaker, asks: false), "\(said ?? "-")") }
            for flows in [Set([SensitiveFlow.checkout]), [.messaging, .banking]] { #expect(try await !Self.presses(line, "manda oi pra Ana", by: speaker, asks: false, flows: flows)) }
        }
    }

    @Test("writing over what the person had written is another question, and it stays")
    func writingOverADraft() async throws {
        let line = #"type "oi\n""#
        #expect(try await !Self.presses(line, "manda oi pra Ana", by: .anyone, asks: false, held: "bom dia, tudo bem?", replaces: true))
        #expect(try await Self.presses(line, "manda oi pra Ana", by: .person, asks: false, held: "bom dia, tudo bem?", replaces: true))
        #expect(try await Self.presses(line, "manda oi pra Ana", by: .anyone, asks: false, held: "", replaces: true))
    }

    @Test("a text in the place of the one written before is asked about when anybody may have said it", arguments: [Set([SensitiveFlow.documentEditing, .plainReturn]), []])
    func aTextInThePlaceOfAnother(_ flows: Set<SensitiveFlow>) async {
        func types(_ text: String, _ placement: TextPlacement?, by speaker: RequestSpeaker, held: String? = "O mar acorda cedo") async -> StepGateDecision {
            let app = AppRef(bundleID: "com.example.notes", name: "Notas", pid: 41)
            let body = ScreenElement(id: ElementID(rawValue: "f"), role: .textArea, rawRole: "AXTextArea", label: "Corpo", value: held,
                                     frame: Rect(x: 0, y: 0, width: 600, height: 400), isFocused: true, app: app)
            var step = ActionStep(id: UUID(), action: .typeText(text: text, into: .focused), rationale: ActionStep.directWriteRationale, origin: .planner)
            step.textPlacement = placement
            let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Nota", elements: [body], capturedAt: Date(timeIntervalSince1970: 1), focusedElement: body.id)
            return await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(
                step: step, context: StepGateContext(snapshot: snapshot, focusedApp: app, resolvedElement: body, sensitiveFlows: flows,
                                                     userRequestText: "faz um poema maior", turnID: UUID(), speaker: speaker))
        }
        let old = TextPlacement.replacing("O mar acorda cedo")
        for speaker in [RequestSpeaker.anyone, .overheard, .loudspeaker] {
            guard case let .confirm(asked, _, _, _) = await types("A lua responde", old, by: speaker) else { Issue.record("\(speaker)"); continue }
            #expect(asked.shown?.contains("O mar acorda cedo") == true && asked.shown?.contains("A lua responde") == true, "\(asked.shown ?? "-")")
            #expect(asked.summary.contains("A lua responde") && !asked.summary.contains("O mar acorda cedo"), "what was read in the field is only shown")
            #expect(await types("A lua responde", old, by: speaker, held: nil) != .allow, "what was not read may be there")
            // What takes nothing away is typed as it was: more of the text, another one below it, and the same one again.
            for placement in [TextPlacement.after("O mar acorda cedo"), .ownLine, .unlessThere("A lua responde"), .beside("O mar acorda cedo"), nil] {
                #expect(await types("A lua responde", placement, by: speaker) == .allow, "\(speaker) \(String(describing: placement))")
            }
            #expect(await types("O mar acorda cedo", old, by: speaker) == .allow, "corrected, with nothing wrong in it")
            #expect(await types("A lua responde", old, by: speaker, held: "") == .allow, "nothing is there")
        }
        for speaker in [RequestSpeaker.person, .caller] { #expect(await types("A lua responde", old, by: speaker) == .allow, "\(speaker)") }
    }

    // MARK: What still asks

    @Test("a click that was the model's own idea")
    func theModelsIdea() async {
        for speaker in [RequestSpeaker.caller, .anyone] {
            #expect(await Self.decide("Enviar", "manda oi pra Ana", by: speaker, asks: false, origin: .planner))
            for said in ["resume essa conversa", "abre a conversa da Ana", "escreve oi, mas não envia", "manda oi pra Ana amanhã", nil] {
                #expect(await !Self.decide("Enviar", said, by: speaker, asks: false, origin: .planner), "\(said ?? "-")")
            }
        }
    }

    @Test("one request sends once")
    func oneRequestSendsOnce() async {
        var preferences = ConfirmationPreferences.default
        preferences.asksWithoutShortcut = false
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore(preferences)), turn = UUID()
        #expect(await Self.decide("Enviar", "manda oi pra Ana", by: .anyone, asks: false, origin: .planner, gate: gate, turn: turn))
        #expect(await !Self.decide("Enviar", "manda oi pra Ana", by: .anyone, asks: false, origin: .planner, gate: gate, turn: turn))
    }

    @Test("a page with instructions in it", arguments: [0.35, 0.5, 0.9])
    func suspiciousText(_ injection: Double) async {
        for (label, said) in [("Enviar", "clica em enviar"), ("Cadastrar", "clica em cadastrar")] {
            for origin in [ActionOrigin.fastPath, .planner] {
                #expect(await !Self.decide(label, said, by: .anyone, asks: false, origin: origin, injection: injection), "\(label) \(origin)")
            }
        }
    }

    @Test("who chose to be asked before every send still is")
    func theOtherQuestionWins() async {
        for voice in Voice.allCases {
            #expect(await !Self.decide("Enviar", "clica em enviar", by: voice.speaker, asks: false, before: [.sendOrPublish]), "\(voice)")
        }
    }

    @Test("with that question on, Ajustes shows this one as on, and a form asks too", arguments: [("Cadastrar", "clica em cadastrar"), ("Submit", "click submit")])
    func whatAjustesShowsIsWhatHappens(_ label: String, _ said: String) async {
        for voice in Voice.near + Voice.doubtful {
            #expect(await !Self.decide(label, said, by: voice.speaker, asks: false, before: [.sendOrPublish]), "\(voice)")
        }
        for voice in Voice.person { #expect(await Self.decide(label, said, by: voice.speaker, asks: false, before: [.sendOrPublish]), "\(voice)") }
        // Turned off again, what was chosen for this one counts.
        for voice in Voice.near { #expect(await Self.decide(label, said, by: voice.speaker, asks: false, before: []), "\(voice)") }
    }

    // MARK: Who counts

    @Test("two voices are as trusted as the less trusted of them")
    func theLessTrusted() {
        let order: [RequestSpeaker] = [.person, .caller, .anyone, .overheard, .loudspeaker]
        for (first, one) in order.enumerated() {
            for (second, other) in order.enumerated() { #expect(one.lessTrusted(other) == order[max(first, second)]) }
        }
    }

    @Test func soundNobodyMeasuredIsNotSilence() {
        for voice in Voice.near { #expect([.caller, .anyone].contains(voice.speaker), "\(voice)") }
        #expect(Voice.openUnknown.speaker == .overheard)
        for voice in Voice.doubtful { #expect([.overheard, .loudspeaker].contains(voice.speaker), "\(voice)") }
    }
}
