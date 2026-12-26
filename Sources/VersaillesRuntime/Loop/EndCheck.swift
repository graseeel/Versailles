import Foundation
import VersaillesCore

/// How the model ended a request, held against what the loop saw. The end is often written in the same answer as the last
/// step, before the screen that step leaves: `done` after a copy that copied nothing or with the save sheet still open, "I
/// cannot" about an application that had not opened yet, "shall I…?" about what was just asked.
///
/// The model is told so and has one more round, one for the whole request. After it the end stands, and what the loop can see
/// was not done is said to the person (`Doubt.message`). A right end costs nothing: no round, no reading, no wait.
enum EndCheck {
    enum End {
        case done, ask(String), cannot(String), answer(String)

        /// Nil for a step, and for `done`, which is judged when the whole answer is over.
        init?(_ step: PlannedStep) {
            switch step {
            case let .control(.ask(question)): self = .ask(question)
            case let .control(.cannot(reason)): self = .cannot(reason)
            case let .control(.answer(answer)): self = .answer(answer.text)
            default: return nil
            }
        }
    }

    /// What one request keeps from round to round, and whether its one new round was spent.
    struct Watch {
        let request: String
        /// How many times something had been copied when it began; nil when nobody can tell.
        let copiesBefore: Int?
        /// The system the new round is told in: its keys, not the other one's.
        let system: HostSystem
        private let goesOn: Bool
        private(set) var isSpent = false
        private var doubted: PlannedStep?
        private var round = 0
        /// The screen each answer was asked on.
        private var planned: [Int: AccessibilitySnapshot] = [:]
        private var first: [Int32: AccessibilitySnapshot] = [:]

        init(request: String, copiesBefore: Int?, after earlier: RecentConversation.Exchange? = nil, system: HostSystem = .current) {
            self.request = request
            self.copiesBefore = copiesBefore
            self.system = system
            goesOn = EndCheck.goesOn(request, after: earlier)
        }

        mutating func asked(round: Int, on screen: AccessibilitySnapshot?) {
            self.round = round
            planned[round] = screen
            if let screen, first[screen.app.pid] == nil { first[screen.app.pid] = screen }
        }

        func doubt(_ end: End, now: AccessibilitySnapshot?, worked: [RepeatedStepGuard.Worked], copies: Int?) -> Doubt? {
            EndCheck.doubt(end, of: request, seen: Seen(
                planned: planned[round], first: now.flatMap { first[$0.app.pid] }, beforeWriting: EndCheck.writing(worked).flatMap { planned[$0.round] },
                now: now, worked: worked, round: round, copied: copiesBefore.flatMap { before in copies.map { $0 != before } }, goesOn: goesOn
            ))
        }

        /// The note the new round is asked with, in the place of `end`.
        mutating func spend(on doubt: Doubt, of end: PlannedStep) -> String {
            isSpent = true
            doubted = end
            return doubt.note(on: system)
        }

        /// The end, once, when there is no model to ask again: it stands as it was written.
        mutating func takeBack() -> PlannedStep? {
            defer { doubted = nil }
            return doubted
        }
    }

    /// What the loop saw of the request.
    struct Seen {
        /// The screen the answer being ended was asked on.
        var planned: AccessibilitySnapshot?
        /// The first screen of the application now in front.
        var first: AccessibilitySnapshot?
        /// The screen the last text sent to the cursor was asked on (`writing`).
        var beforeWriting: AccessibilitySnapshot?
        var now: AccessibilitySnapshot?
        /// Every step that acted, in order.
        var worked: [RepeatedStepGuard.Worked] = []
        /// The answer being ended.
        var round = 0
        /// Whether something was copied since the request began; nil when nobody can tell.
        var copied: Bool?
        /// Whether it asks for more of what was just done (`EndCheck.goesOn`).
        var goesOn = false
    }

    enum Doubt: Equatable, Sendable {
        case nothingCopied, saveStillAsked, nothingChanged, noTimeOnReminder
        /// Pasted, or typed, with no field to take it.
        case nothingWritten(pasted: Bool)
        /// It was written before the screen it is about was there.
        case unseen
        /// It asks whether to do what was asked, or says who else does it.
        case offered(String)
        /// It asks whether to do more of what was just done, and the request goes on from it (`goesOn`).
        case offeredMore(String)

        /// Seen on the screen, which may be a moment behind: it is read again before it is held against the end.
        var isReadOnTheScreen: Bool {
            switch self {
            case .nothingWritten, .saveStillAsked, .nothingChanged, .noTimeOnReminder: true
            case .nothingCopied, .unseen, .offered, .offeredMore: false
            }
        }
    }

    static func doubt(_ end: End, of request: String, seen: Seen) -> Doubt? {
        let words = RequestHints.words(request)
        let actedJustNow = seen.worked.last.map { $0.byModel && $0.round == seen.round } == true
        // Before something is deleted or paid for, and about what is never typed here, a question or a refusal may be right.
        var mayStop: Bool {
            !ConfirmationCategoryPolicy.requestedCategories(in: request).isDisjoint(with: [.payOrBuy, .deleteRecoverably, .deletePermanently])
                || WithheldRequestData.isNamed(in: Set(words))
        }
        // What the model offers may cost, lose or reach more than the request says: the yes to that is the person's, however it is asked. A promise
        // is no question: "vou comprar o livro" is held to what was asked.
        func isTheirs(_ text: String) -> Bool {
            let made = offersMade(in: text)
            let names = [seen.first?.app.name, seen.planned?.app.name, seen.now?.app.name].compactMap { $0 } + opened(seen)
            if mayStop, !signsUp(words), !OfferedAct.onlyLook(made) { return true }
            return OfferedAct.isForThePerson(made.isEmpty ? promises(in: text) : made, isPromise: made.isEmpty, in: text, of: request, applications: names)
        }
        // What is written is replaced only when the person says so (`ExistingTextProtection`): else the new text goes below it.
        func rewrites(_ text: String) -> Bool {
            matches([#"\b(?:reescrev|substitu|rewrit|replac)"#], text) && !ExistingTextProtection.requestAllowsReplacing(request)
        }
        switch end {
        case .done:
            if leftUncopied(words, seen) { return .nothingCopied }
            if let pasted = wroteNothing(seen) { return .nothingWritten(pasted: pasted) }
            if !savingWords.isDisjoint(with: words), asksToSave(seen.now) { return .saveStillAsked }
            if RequestHints.asksForAReminderInTime(words), !showsTheTime(words, seen) { return .noTimeOnReminder }
            if asksToBeTold(words) || onlyOpenedTheWay(words, seen) || leftUnanswered(words, seen) || leftUntold(request, words, seen) || leftBlank(words, seen)
                || leftUnwritten(request, seen) { return .unseen }
            return changedNothing(seen) ? .nothingChanged : nil
        case let .answer(text):
            if leftUncopied(words, seen) { return .nothingCopied }
            if isTheirs(text) { return nil }
            // "Marca o segundo e me diz o que falta" is answered from the same page; what the next page says is not.
            if actedJustNow, leftForAnotherScreen(seen) { return .unseen }
            if rewrites(text) { return nil }
            guard offers(text) || matches(promising, text) else {
                // "It is not in this part of the page; scroll to see it", unless how to do it is what was asked.
                let sendsBack = seen.worked.isEmpty && matches(refusing, text) && sends(text) && !asksTheWay(words)
                return sendsBack && !mayStop ? .offered(text) : nil
            }
            if seen.goesOn, seen.worked.isEmpty { return .offeredMore(text) }
            // What was asked to be said is said, whatever is offered after it.
            let asksToDo = CalledByName.opensWithAnOrder(request) && !telling.contains(verb(words) ?? "")
            return matches(refusing, text) || seen.worked.isEmpty && asksToDo ? .offered(text) : nil
        case let .ask(text):
            if isTheirs(text) { return nil }
            if actedJustNow { return .unseen }
            guard !mayStop, !rewrites(text), offers(text) else { return nil }
            // To someone who only talks it is a real question.
            return seen.goesOn ? .offeredMore(text) : CalledByName.isClearOrder(request) || request.contains("?") ? .offered(text) : nil
        case let .cannot(text):
            if isTheirs(text) { return nil }
            if actedJustNow { return .unseen }
            if rewrites(text) { return nil }
            // "No such control here", before anything was tried, tells only what is in front. "I can't make coffee" is the answer.
            let isOfThisScreen = seen.worked.isEmpty && !onThisScreen.isDisjoint(with: RequestHints.words(text))
            return offers(text) || isOfThisScreen && !mayStop ? .offered(text) : nil
        }
    }

    // MARK: - Copying, pasting and saving

    /// The keys that put what is selected in the clipboard.
    static func copies(_ action: Action) -> Bool { isCommand(["c", "x"], action) }

    private static func isCommand(_ keys: Set<String>, _ action: Action) -> Bool {
        guard case let .press(combo) = action else { return false }
        return combo.modifiers == [.command] && keys.contains(combo.key)
    }

    /// Asked to copy, and the clipboard is as it was: the keys took nothing, or nothing was even tried. A text typed by hand
    /// where it was wanted, or a file copied another way, is not told as lost.
    private static func leftUncopied(_ words: [String], _ seen: Seen) -> Bool {
        guard seen.copied == false, RequestHints.copies(words) else { return false }
        let last = seen.worked.last { worked in
            if case .typeText = worked.action { true } else { copies(worked.action) }
        }
        return last.map { copies($0.action) } ?? seen.worked.isEmpty
    }

    /// The last step that sends text to wherever the cursor is, and not to a field it names.
    static func writing(_ worked: [RepeatedStepGuard.Worked]) -> RepeatedStepGuard.Worked? {
        worked.last { step in
            switch step.action {
            case .typeText(_, nil), .typeText(_, .focused): step.byModel
            default: step.byModel && isCommand(["v"], step.action)
            }
        }
    }

    /// Whether a text sent to the cursor went nowhere: no field has it, and the screen says what it said before. True when it was
    /// pasted, false when it was typed, nil when it was written.
    private static func wroteNothing(_ seen: Seen) -> Bool? {
        guard let step = writing(seen.worked), let before = seen.beforeWriting, let now = seen.now,
              // The file manager pastes files, needs no field for them and shows them a moment later.
              !isCommand(["v"], step.action) || !KnownApplications.isFileManager(now.app.bundleID),
              // A small part of the picture changed: it may be the text, where the application draws it and no element says so.
              let change = step.pictureChange, change == 0 || change >= 0.5,
              !now.elements.contains(where: { ($0.isFocused || $0.id == now.focusedElement) && FieldFinder.isTextField($0) }),
              ContinuousScreenChange.fingerprint(before) == ContinuousScreenChange.fingerprint(now) else { return nil }
        return isCommand(["v"], step.action)
    }

    /// To save, and what may stop to ask about it: to close and to export.
    private static let savingWords: Set<String> = [
        "salva", "salve", "salvar", "guarda", "guarde", "guardar", "exporta", "exporte", "exportar", "fecha", "feche", "fechar", "encerra", "encerre",
        "save", "export", "close", "quit",
    ]

    /// A sheet, a popover or an alert with a button to save in it.
    private static func asksToSave(_ screen: AccessibilitySnapshot?) -> Bool {
        guard let screen, screen.elements.contains(where: DialogText.isDialog) else { return false }
        return screen.elements.contains { element in
            element.role == .button && ["salvar", "guardar", "save"].contains(RequestHints.words(element.label ?? element.title ?? "").first ?? "")
                && DialogText.holds(element, in: screen)
        }
    }

    // MARK: - Reminders

    /// Whether the screen says when, somewhere it did not when this application was first seen: not in a menu still open, nor
    /// in what was typed. "Amanhã" typed in a title warns nobody.
    private static func showsTheTime(_ words: [String], _ seen: Seen) -> Bool {
        guard let now = seen.now else { return true }
        guard let first = seen.first else { return false }
        let before = Set(texts(on: first))
        let typed = seen.worked.compactMap { worked -> String? in
            switch worked.action {
            case let .typeText(text, _), let .setValue(_, text): plain(text).trimmingCharacters(in: .whitespacesAndNewlines)
            default: nil
            }
        }.filter { !$0.isEmpty }
        let pattern = RequestHints.saysTheHour(words) ? hour : hour + "|" + day
        return texts(on: now).contains { text in
            !before.contains(text) && typed.reduce(text) { $0.replacingOccurrences(of: $1, with: " ") }
                .range(of: pattern, options: .regularExpression) != nil
        }
    }

    private static let hour = #"\b\d{1,2}[:h]\d{2}\b|\b\d{1,2} ?(?:am|pm)\b"#
    private static let day = #"\b(?:hoje|amanha|today|tomorrow|(?:segunda|terca|quarta|quinta|sexta)(?:-feira)?|sabado|domingo|(?:mon|tues|wednes|thurs|fri|satur|sun)day)\b|\b\d{1,2}[/.-]\d{1,2}\b|\b\d{1,2} (?:de )?(?:jan|fev|feb|mar|abr|apr|mai|may|jun|jul|ago|aug|set|sep|out|oct|nov|dez|dec)|\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]* \d{1,2}\b"#

    private static func texts(on screen: AccessibilitySnapshot) -> [String] {
        screen.elements.filter { $0.role != .menuItem }.flatMap { [$0.label, $0.title, $0.value] }.compactMap { $0.map(plain) }
    }

    private static func plain(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    // MARK: - An end written too early

    /// Another page, another application or another window than the one the answer was asked on.
    private static func leftForAnotherScreen(_ seen: Seen) -> Bool {
        guard let planned = seen.planned, let now = seen.now else { return false }
        return now.isAnotherPage(than: planned) || OnePressRequest.isAnotherWindow(now, than: planned)
    }

    /// "Entra no primeiro e me diz o preço": `done` never says it, `answer` does. "Responde e diz que vou" is to be written.
    private static func asksToBeTold(_ words: [String]) -> Bool {
        let said = " " + words.joined(separator: " ") + " "
        return said.range(of: #" (?:e|and|then|depois) (?:me (?:diz|diga|fala|fale|conta|conte|explica|explique|le|leia|resume)|(?:diz|diga|fala|fale|conta|conte) (?:me|pra mim|para mim)|tell me) "#,
                          options: .regularExpression) != nil
            || writingVerbs.isDisjoint(with: words)
            && said.range(of: #" (?:e|and|then|depois) (?:le|leia|resume|resuma|explica|explique|qual|quais|quanto|quantos|quantas|quanta|quem|read|summarize|explain|what|which|how|who) "#,
                          options: .regularExpression) != nil
    }

    /// "Qual é a mais barata?", "o que diz a primeira?", and it ended in clicks, with nothing said. A page opened to look for it may be the
    /// answer, and so may what was clicked, when what was asked is how or where to do it.
    private static func leftUnanswered(_ words: [String], _ seen: Seen) -> Bool {
        words.joined(separator: " ").range(of: #"^(?:e |and )?(?:(?:qual|quais|quem|quant[oa]s?|o que|por que|que (?:horas|dia)|what(?! about)|which|who|why|how (?:much|many|long))\b|"#
                                               + #"(?:quando|onde|como|when|where|how) (?:e|foi|foram|era|sera|fica|ficou|esta|estao|ta|tao|sai|chega|comeca|termina|vence|is|are|was|were|does|did|will)\b)"#,
                                           options: .regularExpression) != nil
            && seen.worked.contains { $0.byModel && AfterStep.isClick($0.action) }
            && seen.worked.allSatisfy { if case .wait = $0.action { true } else { AfterStep.isClick($0.action) } }
    }

    /// "Me explica o segundo", "vê se já saiu", and nothing was said. What was written or copied may be it, and so may an address, or a button that
    /// says the same: "traduz a página" is done by one. With no step at all the person is told that nothing was done.
    private static func leftUntold(_ request: String, _ words: [String], _ seen: Seen) -> Bool {
        let verbs = LongerSentence.verbsForWords(in: request).filter(onlyTold.contains)
        guard !verbs.isEmpty, !seen.worked.isEmpty, writingVerbs.isDisjoint(with: words) else { return false }
        return !seen.worked.contains { worked in
            if case .openURL = worked.action { return true }
            let button = RequestHints.words(worked.scene.targetName ?? "").first ?? ""
            return writes(worked.action) || copies(worked.action) || button == "ler" || verbs.contains { $0.count > 3 && button.hasPrefix($0.prefix(4)) }
        }
    }

    /// Of the orders that words fulfil, those that no click does.
    private static let onlyTold: Set<String> = [
        "diz", "diga", "dizer", "conta", "conte", "contar", "fala", "fale", "falar", "le", "leia", "ler", "explica", "explique", "explicar", "resume", "resuma", "resumir",
        "traduz", "traduza", "traduzir", "mostra", "mostre", "ve", "veja", "olha", "olhe", "confere", "confira", "checa", "cheque",
        "tell", "read", "explain", "summarize", "summarise", "sum", "translate", "show", "see", "look", "check",
    ]

    /// "Abre o Notas e escreve comprar pão", "marca lá: dentista às três", and no step wrote it, nor is it on the screen.
    private static func leftUnwritten(_ request: String, _ seen: Seen) -> Bool {
        guard !seen.worked.isEmpty, let now = seen.now, let text = textToWrite(request) else { return false }
        let wanted = RequestHints.words(text).filter { $0.count > 2 }.prefix(3)
        guard let first = wanted.first else { return false }
        let isWritten = seen.worked.contains { worked in
            switch worked.action {
            // Keys may type it one by one, an address may carry it, and a button may say it.
            case let .press(combo) where combo.modifiers.isEmpty && combo.key.count == 1: true
            case let .openURL(url): plain(url.absoluteString.removingPercentEncoding ?? url.absoluteString).contains(first)
            default: writes(worked.action) || RequestHints.words(worked.scene.targetName ?? "").contains(first)
            }
        }
        return !isWritten && !Set(texts(on: now).flatMap(RequestHints.words)).isSuperset(of: wanted)
    }

    /// The words of `request` to be written as they were said. Nil when it only tells what the text is ("escreve um poema", "digita o endereço") or
    /// whom it is for, and for a number, which the buttons of a calculator write too.
    static func textToWrite(_ request: String) -> String? {
        let said = plain(request)
        return toWrite.lazy.compactMap { said.range(of: $0, options: .regularExpression).map { String(said[$0.upperBound...]) } }.first { $0.first?.isLetter == true }
    }

    private static let toWrite: [String] = {
        let verb = #"\b(?:digit[ae]|escrev[ae]|anot[ae]|type|write|jot)\b"#, there = #"(?: (?:ai|la|aqui|nel[ae]|down|there|here))?"#
        let told = #"(?!(?:que|o|a|os|as|uma?|uns|umas|meus?|minhas?|seus?|suas?|iss?to|isso|ess[ae]s?|est[ae]s?|el[ae]s?|n[oa]s?|em|de|d[oa]s?|e|ou|pr[ao]s?|para|ao|com|sobre|mais|menos|"#
            + #"melhor|outr[oa]s?|algo|algu\w+|tudo|ai|la|aqui|the|an|my|your|it|this|that|these|in|into|on|at|to|for|back|up|down|out|about|and|or|some\w*|any\w*|another|with|"#
            + #"again|over|better|shorter|longer|more|less|here|there)\b)"#
        return [
            // "Marca lá: dentista às três", and not "às 10:30".
            #"\b(?:digit[ae]|escrev[ae]|anot[ae]|preench[ae]|marca|marque|coloca|coloque|poe|ponha|bot[ae]|type|write|note|jot|put|add|fill)\b[^:.!?]{0,30}:\s+"#,
            // "Write that in the notes" points at something.
            verb + there + #" (?:que|that) (?!(?:in|into|on|at|to|for|down|up|here|there|again|and|or|please)\b)"#,
            verb + there + " " + told,
            // "Preenche o nome com Ana Souza".
            #"\b(?:preench[ae]|fill)\b[^:.!?]{1,40}? (?:com|with) "# + told,
        ]
    }()

    /// "Encaminha pra Beatriz", and nothing was written: the message is open, with the cursor in an empty field.
    private static func leftBlank(_ words: [String], _ seen: Seen) -> Bool {
        guard RequestHints.writesToSomeone(words) || RequestHints.makesAMail(words), !Set(words).isDisjoint(with: ["pra", "pro", "pras", "pros", "para", "ao", "to", "for"]),
              let now = seen.now, seen.worked.last?.byModel == true, !seen.worked.contains(where: { writes($0.action) }) else { return false }
        return now.elements.contains { ($0.isFocused || $0.id == now.focusedElement) && FieldFinder.isTextField($0) && ($0.value ?? "").isEmpty }
    }

    private static func writes(_ action: Action) -> Bool {
        switch action {
        case .typeText, .setValue: true
        default: isCommand(["v"], action)
        }
    }

    private static let writingVerbs: Set<String> = [
        "escreve", "escreva", "escrever", "responde", "responda", "responder", "manda", "mande", "mandar", "envia", "envie", "enviar", "comenta",
        "comente", "comentar", "digita", "digite", "anota", "anote", "write", "reply", "respond", "send", "post", "comment", "type", "draft", "message",
    ]
    /// To say something, or to look and say, which an answer does.
    private static let telling = LongerSentence.telling.union([
        "mostra", "mostre", "ve", "veja", "confere", "confira", "checa", "cheque", "olha", "olhe", "calcula", "calcule", "show", "see", "check", "look", "calculate", "give",
    ])

    /// "Põe um timer de dez minutos", and all that was done is to open the application that has one.
    private static func onlyOpenedTheWay(_ words: [String], _ seen: Seen) -> Bool {
        var names = [seen.now?.app.name].compactMap { $0 }
        for worked in seen.worked {
            switch worked.action {
            case let .openApplication(name): names.append(name)
            case let .activate(app): names.append(app.name)
            default: return false
            }
        }
        guard seen.worked.last?.byModel == true, let verb = verb(words), making.contains(verb) || RequestHints.later(words) != nil else { return false }
        // "Coloca o Spotify": the application is what was asked.
        return !names.map(RequestHints.words).contains { name in !name.isEmpty && words.indices.contains { words[$0...].starts(with: name) } }
    }

    /// The applications the steps opened, by name.
    private static func opened(_ seen: Seen) -> [String] {
        seen.worked.compactMap { worked in
            switch worked.action {
            case let .openApplication(name): name
            case let .activate(app): app.name
            default: nil
            }
        }
    }

    /// "Me inscreve no canal" may pay or only follow: what the offer adds to it decides (`OfferedAct`).
    private static func signsUp(_ words: [String]) -> Bool {
        !Set(words).isDisjoint(with: ["assina", "assine", "assinar", "inscreve", "inscreva", "inscrever", "subscribe"])
    }

    private static func verb(_ words: [String]) -> String? { words.first { !courtesy.contains($0) } }

    private static let courtesy: Set<String> = ["me", "por", "favor", "please", "agora", "now", "e", "and", "can", "could", "you", "pode"]
    /// What is made, set or started inside an application, and never by opening it.
    private static let making: Set<String> = [
        "poe", "ponha", "coloca", "coloque", "bota", "bote", "cria", "crie", "faz", "faca", "marca", "marque", "conta", "conte", "inicia", "inicie",
        "comeca", "comece", "programa", "programe", "agenda", "agende", "adiciona", "adicione", "lembra", "lembre", "acorda", "acorde",
        "set", "start", "create", "make", "add", "put", "count", "schedule", "remind", "wake",
    ]

    /// Only clicks, nothing copied, and the screen the same after every one: its picture, and what is written on it now.
    private static func changedNothing(_ seen: Seen) -> Bool {
        guard seen.copied != true, seen.worked.last?.pictureChange == 0, let planned = seen.planned, let now = seen.now else { return false }
        return seen.worked.allSatisfy { $0.byModel && !$0.changedScreen && AfterStep.isClick($0.action) }
            && ContinuousScreenChange.fingerprint(planned) == ContinuousScreenChange.fingerprint(now)
    }

    // MARK: - Asking instead of doing

    /// "E que a luz do corredor queimou", right after "anota aí que…" was done: it is no talk, it asks for the same again.
    static func goesOn(_ request: String, after earlier: RecentConversation.Exchange?) -> Bool {
        guard let earlier, case .did = earlier.outcome, CalledByName.opensWithAnOrder(earlier.said), !request.contains("?") else { return false }
        let words = RequestHints.words(request)
        guard words.count > 2, ["e", "and", "tambem", "also", "mais"].contains(words[0]) else { return false }
        return words[1...2].joined(separator: " ").range(of: "^" + interrogative, options: .regularExpression) == nil
    }

    /// Whether the words offer to do it, ask whether to, or send the person to do it. "Which one do you want me to open?" and
    /// "do you want this one or that one?" ask for what only the person can tell.
    static func offers(_ text: String) -> Bool { !offersMade(in: text).isEmpty }

    /// What each offer says, from its first word: "quer que eu envie para a ana".
    static func offersMade(in text: String) -> [String] {
        text.split(whereSeparator: ".!\n".contains).flatMap { sentence in
            let parts = sentence.split(separator: "?", omittingEmptySubsequences: false)
            return parts.indices.compactMap { index in
                let said = TextNormalizer.normalize(String(parts[index])), isQuestion = index < parts.count - 1
                let starts = offering.compactMap { pattern -> String.Index? in
                    guard let offer = said.range(of: pattern, options: .regularExpression) else { return nil }
                    let stands = !isQuestion || said[..<offer.lowerBound].range(of: asking, options: .regularExpression) == nil
                        && said[offer.upperBound...].range(of: #"\b(?:ou|or)\b"#, options: .regularExpression) == nil
                    return stands ? offer.lowerBound : nil
                }
                return starts.min().map { String(said[$0...]) }
            }
        }
    }

    /// What the words say they will do, the same way.
    private static func promises(in text: String) -> [String] {
        let said = TextNormalizer.normalize(text)
        return promising.compactMap { said.range(of: $0, options: .regularExpression).map { String(said[$0.lowerBound...]) } }
    }

    /// "Como eu mudo a origem?", "how do I change it?": the way is the answer. "How much is it?" asks for no way.
    private static func asksTheWay(_ words: [String]) -> Bool {
        words.indices.contains { index in
            ["como", "onde", "where"].contains(words[index])
                || words[index] == "how" && index + 1 < words.count && ["do", "to", "can", "could", "should", "would", "i"].contains(words[index + 1])
        }
    }

    /// Whether a part of the words tells the person to do it.
    private static func sends(_ text: String) -> Bool {
        text.split(whereSeparator: ".!?;:,\n".contains).contains { matches(sending, String($0)) }
    }

    private static func matches(_ patterns: [String], _ text: String) -> Bool {
        let text = TextNormalizer.normalize(text)
        return patterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    private static let interrogative = #"\b(?:qual|quais|quem|quando|onde|aonde|quant[oa]s?|o que|what|which|who|when|where|how)\b"#
    private static let asking = interrogative + #"|^que\b"#
    private static let offering = [
        // "Quer que eu…?", "quer um timer de…?", "quer aumentar…?", and not "quer dizer".
        #"\b(?:quer|deseja|gostaria|prefere) (?:de )?(?:que eu|um|uma|(?!dizer)\w+[aei]r)\b"#,
        #"\bposso\b.{0,80}\b(?:pra|para|se) voce\b"#, #"\bposso\b.{0,80}\bse (?:quiser|preferir)\b"#, #"\bse (?:voce )?(?:quiser|preferir)\b.{0,30}\bposso\b"#,
        #"^posso\b"#, #"\bdevo \w+[aei]r\b"#, #"\bconfirm(?:a|e|ar)\b"#,
        #"\b(?:use|usar|abra|abrir) (?:o|a) (?:app|aplicativo|siri)\b"#, #"\bpelo (?:app|aplicativo)\b"#,
        #"\b(?:do|would) you (?:want|like|prefer)\b"#, #"\bwant me to\b"#, #"\b(?:should|shall) i\b"#,
        #"\bi (?:can|could)\b.{0,80}\bif you\b"#, #"\bif you\b.{0,30}\bi (?:can|could)\b"#, #"\bi (?:can|could)\b.{0,80}\bfor you\b"#, #"\bconfirm\b"#,
        #"\b(?:use|open|try) (?:the )?(?:\w+ ){1,2}app\b"#, #"\buse siri\b"#,
    ]
    /// "Então vou pesquisar…", "let me open it": said in an answer, which ends there, it is never done.
    private static let promising = [#"(?<!\bnao )\bvou \w+[aei]r\b"#, #"\b(?:i ll|i will|let me) (?!know\b|be\b)\w+\b"#]
    /// Held only against words that also offer something, or send the person to do it.
    private static let refusing = [
        #"\b(?:mas )?nao (?:consigo|consegui|posso|da|encontrei|achei|vejo|ha|tem|tenho|e possivel|foi possivel|aparece|aparecem|mostra|mostram)\b"#,
        #"\bmas nao\b"#, #"\bi (?:can|could|do|did) ?(?:not|n t|t)\b"#, #"\bi m (?:not able|unable)\b"#, #"\bthere (?:is|s) no\b"#, #"\bnot possible\b"#,
        #"\bbut not\b"#, #"\b(?:is|are|does|do) ?(?:not|n t) (?:shown|visible|listed|here|on this|in this|appear|show)\b"#,
    ]
    /// Whether an answer still being written says, in its first sentence, that it cannot or that it did not find it; or is at the words that
    /// say so, with the next one still to come. Shown at once, it would be on screen while the rest of it takes it back (`Doubt.offered`).
    static func mayRefuse(_ text: String) -> Bool {
        // "Desculpe. Não encontrei…": the next one is the sentence.
        let text = text.replacingOccurrences(of: #"^\W*(?:desculp[ea]|lamento|sinto muito|(?:i[’']m )?sorry)[.!…]\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
        guard let end = text.range(of: sentenceEnd, options: .regularExpression) else { return matches(refusing + beginningToRefuse, text) }
        return matches(refusing, String(text[..<end.lowerBound]))
    }
    private static let sentenceEnd = #"[.!?…](?=\s)|\n"#
    private static let beginningToRefuse = [
        #"^(?:desculp[ea]|infelizmente|lamento|sinto muito|sorry|unfortunately|i m sorry)\b"#,
        #"(?:^|\W)(?:nao(?: foi| e)?|not?|cannot|i(?: m| am)?|i (?:can|could|do|did)(?: ?n)?|(?:is|are|does|do)(?: ?n)?|there(?: is| s)?)(?: \w*)?$"#,
    ]
    /// Whether the last thing `text` says is what it is about to do, which nobody then does.
    static func endsInAPromise(_ text: String) -> Bool {
        var last = text.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        while let end = last.range(of: sentenceEnd, options: .regularExpression) { last = last[end.upperBound...] }
        return matches(promising, String(last))
    }
    /// What the person would do on this very screen, and the application can.
    private static let sending = [
        #"\b(?:role|desca|suba|altere|troque|mude|clique|selecione|busque|pesquise|procure|acesse|abra)\b"#,
        // "A loja abre às nove", "entre os dois" and "o toque do celular" send nobody.
        #"^(?:(?:entao|e|ou|por favor|para (?:ver|ler|saber)(?: \w+){0,3}) )?abre (?:o|a|os|as|ess[ae]|el[ae])\b"#, #"\b(?:entre|toque) (?:n[oa]s?|nel[ae]|em)\b"#,
        #"\bvoce (?:pode|precisa|teria que|tem que) \w+[aei]r\b"#,
        #"(?:^|\b(?:you (?:can|could|need to|have to|ll need to)|please|try|and|or) )(?:scroll|change|switch|click|select|search|open|check)(?:ing)?\b"#,
    ]
    private static let onThisScreen: Set<String> = [
        "tela", "janela", "pagina", "aba", "lista", "listado", "listada", "controle", "botao", "campo", "caixa", "menu",
        "screen", "window", "page", "tab", "list", "listed", "control", "button", "field", "box", "menu",
    ]
}

extension EndCheck.Doubt {
    /// What the next round is told, in this system's keys. The model's own words go back to it, cut to one line, as in `answeredQuestionNote`.
    func note(on system: HostSystem = .current) -> String {
        let selectAll = system == .windows ? "ctrl+a" : "cmd+a"
        let copy = system == .windows ? "ctrl+c" : "cmd+c"
        let paste = system == .windows ? "ctrl+v" : "cmd+v"
        return switch self {
        case .nothingCopied:
            "Nothing was copied: the clipboard is as it was, because one click or two select no whole text. x3 may be written too, and does: "
                + "click @eN x3 on the text (or \(selectAll) in its field), press \(copy), then go on."
        case let .nothingWritten(pasted):
            pasted
                ? "\(paste) went to the app in front, where no text field has the cursor: nothing was pasted. Another window seen in the image is not in "
                    + "front. First open the app it goes to (open \"NAME\"), then press \(paste)."
                : "What was typed went to the app in front, where no text field has the cursor: nothing was written. First press the field, or the "
                    + "button that opens it, then type it there."
        case .saveStillAsked:
            "This is not done: the window that asks about saving is still open. Fill in what it asks and press its save button. If the request says "
                + "not to save, press the one that does not; if it says neither, ask."
        case .nothingChanged:
            "Your click changed nothing on the screen. A switch may already be as asked: look before pressing it again. Else do what was asked "
                + "another way."
        case .noTimeOnReminder:
            "The reminder shows no day or hour on this screen yet. Set what the request says in its date and time controls and see it there. If it "
                + "is there, write only done."
        case .unseen:
            "Your last answer ended before you saw the screen its steps left. This is it: go on with what the request still asks for, and what it "
                + "asks to be told goes in answer. Ask only for a fact the person alone has. If nothing is left, write only done."
        case let .offered(text):
            "Your last answer did nothing and said: \"\(PlannerRoundPolicy.oneLine(text))\" The person already asked for it, so the answer is yes: do "
                + "it now, from this screen, in the steps you had in mind. "
                + "Do nothing the request does not ask for. Ask only for a fact the person alone has."
        case let .offeredMore(text):
            "Your last answer did nothing and said: \"\(PlannerRoundPolicy.oneLine(text))\" The request goes on from the one just done, so the "
                + "answer is yes: do the same again with it now, in the same place, after what is already there. Add nothing of your own, and do "
                + "nothing the request does not ask for."
        }
    }

    /// What the person is told when it is still so after that round; nil when the end stands as the model wrote it.
    var message: String? {
        switch self {
        case .nothingCopied:
            appText("Não consegui copiar: nada ficou selecionado.", "I could not copy it: nothing was selected.")
        case let .nothingWritten(pasted):
            pasted ? appText("Não consegui colar: nenhum campo de texto estava com o cursor.", "I could not paste it: no text field had the cursor.")
                : appText("Não consegui escrever: nenhum campo de texto estava com o cursor.", "I could not write it: no text field had the cursor.")
        case .saveStillAsked:
            appText("Não terminei: a janela que pergunta sobre salvar continua aberta.", "I did not finish: the window that asks about saving is still open.")
        case .nothingChanged:
            appText("Cliquei, mas nada mudou na tela.", "I clicked, but nothing changed on the screen.")
        case .noTimeOnReminder:
            appText("Não vi a data no lembrete. Confira se ela ficou marcada.", "I did not see the date on the reminder. Check that it was set.")
        case .unseen, .offered, .offeredMore:
            nil
        }
    }

    /// For the log: which one, never the words.
    var name: String {
        switch self {
        case .nothingCopied: "nothing-copied"
        case let .nothingWritten(pasted): pasted ? "nothing-pasted" : "nothing-typed"
        case .saveStillAsked: "save-still-asked"
        case .nothingChanged: "nothing-changed"
        case .noTimeOnReminder: "no-time-on-reminder"
        case .unseen: "unseen"
        case .offered: "offered"
        case .offeredMore: "offered-more"
        }
    }
}
