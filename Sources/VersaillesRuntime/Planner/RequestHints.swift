import Foundation
import VersaillesCore

/// What the planner is told only when the request needs it: that a click selects nothing to copy, that a name is enough in
/// To, where a reminder keeps its hour, what time it is, how to say the way of a scroll. It goes in the `<runtime>` block, after the request,
/// so the fixed text stays the bytes the cache holds, and a request that needs none of it costs nothing more.
///
/// Fixed words and the clock, chosen by the verbs of the person's own words: never what they said, nor anything of the screen.
enum RequestHints {
    // PORT: Linux is told of the Mac's applications and keys (Finder, Maps, Reminders, Return to rename) until it has its own words here.

    /// `isInAField`: whether a field that takes text has the focus on the screen. `system`: the words are of this
    /// system — its keys, the application that keeps a reminder, a timer, an alarm and the person's own things, and
    /// how a file is renamed there (F2 on Windows, where Return opens the file).
    static func note(for request: String, isInAField: Bool = true, on system: HostSystem = .current, now: Date, calendar: Calendar) -> String? {
        let words = words(request)
        var hints: [String] = []
        if keepsAnAddress(words) { hints.append(keepingTheAddress(on: system)) } else if copies(words) { hints.append(copying(on: system)) }
        if writesToSomeone(words) || makesAMail(words) { hints.append(addressing(on: system)) }
        if callsToAnEvent(request, words) { hints.append(inviting(on: system)) }
        let later = later(words), isEvent = later == nil && asksForAnEventInTime(words)
        switch later {
        case .reminder(inTime: true): hints.append(clock(now, calendar) + inReminders(on: system) + reminding(on: system) + (saysAnotherDay(words) ? "" : dayAsked(words, now, calendar) ?? ""))
        case .reminder(inTime: false): hints.append(inReminders(on: system) + "Never say you cannot.")
        case .timer: hints.append("This is a timer" + inTheClock)
        case .alarm: hints.append("This is an alarm" + inTheClock)
        case nil: if isEvent { hints.append(scheduling) }
        }
        if later != nil || isEvent {
            if correctsTheTime(request, words) { hints.append(lastOneCounts) }
        } else {
            let isTheirs = UncertainAnswer.isOfThePerson(request), isToBeTold = isToBeTold(request), isKnownHere = isToBeTold && !isTheirs && lookedUp.isDisjoint(with: words.filter { !courtesy.contains($0) }.dropFirst())
            if isTheirs, isToBeTold { hints.append(theirThings(on: system)) }
            if asksWhatTimeOrDay(words) { hints.append(clock(now, calendar) + (isKnownHere ? tellingTheTime(words, now, calendar) : "")) }
            if !isTheirs, asksTheWay(words) { hints.append(directions(on: system)) }
        }
        if later == nil, !isEvent, asksForAText(request, words), let asSaid = datesAsSaid(in: request, now: now, calendar: calendar) { hints.append(asSaid) }
        if renamesAFile(words) { hints.append(renaming(on: system)) }
        if scrolls(words) { hints.append(scrolling) }
        if writesAtTheStart(words) { hints.append(atTheStart(on: system)) }
        if WritingRequest.keepsAnAnswer(request) {
            hints.append(isInAField ? answering(on: system) : answering(on: system) + inNoField(on: system))
        } else if later == nil, WritingRequest.saysWhatToWrite(request) {
            hints.append(writing + (isInAField ? inTheField : inNoField(on: system)))
        }
        return hints.isEmpty ? nil : hints.joined(separator: "\n")
    }

    /// Whether what the request is about is asked, looked for or read ("procura o e-mail da Ana", "me diz que horas são"), and not only named in an
    /// order to do something else: "abre o link que a Ana me mandou", "avisa a Ana que a nossa reunião acabou", "escreve a data de hoje aqui".
    private static func isToBeTold(_ request: String) -> Bool {
        let words = words(FastPathEngine().withoutTheCall(request))
        guard let at = words.firstIndex(where: { !courtesy.contains($0) && !leadingUp.contains($0) }), CalledByName.isVerbOfAnOrder(words[at]) else { return true }
        return lookingFor.contains(words[at])
            || telling.contains(words[at]) && (words[..<at].contains("me") || !matches(words[at...].joined(separator: " "), tellingSomebody))
    }
    private static let telling: Set<String> = ["diz", "diga", "fala", "fale", "conta", "conte", "tell", "say", "give"]
    /// "Diz pra Ana que", "fala à minha mãe que", "tell Mark that"; "diz pra mim", "fala a data" and "tell us" ask.
    private static let tellingSomebody = #"^\w+(?: ai)? (?:(?:pra|para|pros?|pras|aos?)\b(?! (?:mim|(?:a )?gente|nos)\b)|a (?:el[ea]s?|\w+(?: \w+)? (?:que|se))\b)|^(?:tell|give)\b(?! (?:me|us|what|when|if|how)\b)|^say that\b"#
    private static let lookingFor: Set<String> = [
        "procura", "procure", "procurar", "busca", "busque", "buscar", "acha", "ache", "achar", "encontra", "encontre", "encontrar", "localiza", "localize", "le", "leia", "ler",
        "ve", "veja", "ver", "olha", "olhe", "mostra", "mostre", "mostrar", "lista", "liste", "listar", "confere", "confira", "checa", "cheque", "verifica", "verifique", "resume", "resuma",
        "calcula", "calcule", "calculate", "count", "find", "locate", "look", "read", "see", "show", "list", "check", "summarize",
    ]

    // MARK: - Copying

    private static func copying(on system: HostSystem) -> String {
        let copy = system == .windows ? "ctrl+c" : "cmd+c", address = system == .windows ? "ctrl+l" : "cmd+l"
        return "\(copy) copies only what is selected, and one click or two select no whole text. x3 may be written too, and does: "
            + "click @eN x3 on the text, then press \(copy). For the address of the page: press \(address), then press \(copy)."
    }

    private static func keepingTheAddress(on system: HostSystem) -> String {
        let copy = system == .windows ? "ctrl+c" : "cmd+c", address = system == .windows ? "ctrl+l" : "cmd+l"
        return "A link to this page is its address, gone once another app is in front: first press \(address) "
            + "and press \(copy), then open the app to keep it in and stop without done, to paste it there."
    }

    /// "Copia o título", not "põe a Ana em cópia" nor "make a copy of the file".
    static func copies(_ words: [String]) -> Bool {
        words.indices.contains { index in
            ["copia", "copie", "copiar", "copy"].contains(words[index])
                && !(index > 0 && ["em", "com", "uma", "a", "an", "the", "another", "outra", "nova"].contains(words[index - 1]))
        }
    }

    /// "Save the link in my notes": the address is on this page, and gone once the other app is in front.
    private static func keepsAnAddress(_ words: [String]) -> Bool {
        !Set(words).isDisjoint(with: ["link", "url"]) && !Set(words).isDisjoint(with: [
            "salva", "salve", "salvar", "guarda", "guarde", "guardar", "anota", "anote", "anotar", "manda", "mande", "mandar", "envia", "envie",
            "enviar", "cola", "cole", "colar", "save", "keep", "send", "share", "paste", "note",
        ])
    }

    // MARK: - People

    private static func addressing(on system: HostSystem) -> String {
        let completes = system == .windows ? "the app completes it" : "the Mac completes it"
        return "A name is enough in To and Cc: type it there, \(completes). Never ask for an address. "
            + "A new message opens with fields of its own: stop without done to see them, then type each text into its own @eN, never with "
            + "tab (it may go to Cc). To write or forward is not to send: once it is filled in, write done, unless the request says to send."
    }

    private static func inviting(on system: HostSystem) -> String {
        let completes = system == .windows ? "the app completes it" : "the Mac completes it"
        return "To call or invite someone, with an event open on the screen, type the name in its invitees field, "
            + "though no such name is listed: \(completes). Never ask for an address."
    }

    /// A message to be written or passed on, not one to be found or read.
    static func writesToSomeone(_ words: [String]) -> Bool {
        let said = Set(words)
        if !said.isDisjoint(with: ["encaminha", "encaminhe", "encaminhar", "forward", "cc", "cco", "bcc"]) { return true }
        if has(["em", "copia"], words) { return true }
        let isMail = !said.isDisjoint(with: ["email", "emails"]) || has(["e", "mail"], words)
        return isMail && !said.isDisjoint(with: [
            "escreve", "escreva", "escrever", "manda", "mande", "mandar", "envia", "envie", "enviar", "cria", "crie", "criar", "redige", "redija",
            "responde", "responda", "responder", "write", "send", "draft", "compose", "create", "reply",
        ]) || ["email", "mail"].contains(words.first(where: { !courtesy.contains($0) }) ?? "")
    }

    /// "Faz um e-mail pro Rafael", "put together an email to Sam", and not "make this email shorter" nor "faz um resumo do e-mail". Only for
    /// the hint: whether the person asked to send something is told by `writesToSomeone` alone (`OfferedAct`).
    static func makesAMail(_ words: [String]) -> Bool {
        let words = words.joined(separator: " ").replacingOccurrences(of: "e mail", with: "email").split(separator: " ").map(String.init)
        return words.indices.contains { index in
            let isNew = ["novo", "new"].contains(words[index]) && !words[..<index].contains { !courtesy.contains($0) }
            guard isNew || making.contains(words[index]) || words[index...].starts(with: ["put", "together"]),
                  let mail = words[(index + 1)...].prefix(isNew ? 2 : 6).firstIndex(where: { ["email", "mail"].contains($0) }) else { return false }
            let between = Set(words[(index + 1)..<mail]), next = mail + 1 < words.count ? words[mail + 1] : ""
            return between.isDisjoint(with: ofAnother) && !["account", "signature", "filter", "rule", "list"].contains(next)
                && (isNew || !between.isDisjoint(with: ["um", "outro", "novo", "a", "an", "another", "new"]) || ["pra", "pro", "para", "to", "for"].contains(next))
        }
    }
    private static let making: Set<String> = [
        "faz", "faca", "fazer", "monta", "monte", "montar", "prepara", "prepare", "preparar", "elabora", "elabore", "gera", "gere", "comeca", "comece",
        "rascunha", "rascunhe", "make", "start", "generate",
    ]
    /// What is made is something else, of or in the mail.
    private static let ofAnother: Set<String> = [
        "de", "do", "da", "no", "na", "com", "esse", "este", "desse", "deste", "of", "from", "in", "with", "this", "that", "my", "meu",
    ]

    /// "Convida a Luísa", "invite Sam", and "chama o Diego", which is said with a name.
    private static func callsToAnEvent(_ request: String, _ words: [String]) -> Bool {
        if !Set(words).isDisjoint(with: ["convida", "convide", "convidar", "invite"]) { return true }
        let written = request.split(whereSeparator: \.isWhitespace).map(String.init)
        return written.indices.contains { index in
            index + 2 < written.count && ["chama", "chame"].contains(written[index].lowercased()) && ["o", "a"].contains(written[index + 1])
                && written[index + 2].first?.isUppercase == true
        }
    }

    // MARK: - Reminders and events

    /// What somebody who wants to be told later asks for, in whatever words.
    enum Later: Hashable {
        /// `inTime`: for a day or an hour.
        case reminder(inTime: Bool)
        /// So many minutes from now, with nothing said to remember then.
        case timer
        /// To be woken at an hour.
        case alarm
    }

    static func later(_ words: [String]) -> Later? {
        let isTimed = saysWhen(words), text = words.joined(separator: " "), isCount = matches(text, fromNow), isNamed = !Set(words).isDisjoint(with: ["lembrete", "reminder"])
        // "Escreve me avisa às cinco que eu desço": somebody else is to read it.
        let opening = words.lazy.filter { !courtesy.contains($0) }.prefix(2)
        guard isNamed || !opening.contains(where: ["escreve", "escreva", "digita", "digite", "responde", "responda", "write", "type", "reply"].contains) else { return nil }
        if let (before, after) = split(text, at: waking), isTimed, isAsked(before), !hasACondition(after) { return isCount ? .timer : .alarm }
        if let (before, _) = split(text, at: notForgetting), isAsked(before) { return .reminder(inTime: isTimed) }
        if let (before, after) = split(text, at: calling), isTimed, isAsked(before), !hasACondition(after),
           goesOnToTheTime(after, isCall: text.contains("me cham") || text.contains("call me")) {
            return isCount && !saysWhatFor(words) ? .timer : .reminder(inTime: true)
        }
        guard isNamed || !Set(words).isDisjoint(with: ["lembra", "lembre", "lembrar", "remind"]),
              !isNamed || !finding.contains(words.first { !courtesy.contains($0) } ?? "") else { return nil }
        if isTimed { return isCount && !isNamed && !saysWhatFor(words) ? .timer : .reminder(inTime: true) }
        // With no time it may be told, and not asked for: "essa música me lembra a praia", "me lembra quem é o autor".
        if isNamed { return matches(text, newReminder) ? .reminder(inTime: false) : nil }
        guard let (before, after) = split(text, at: reminded), isAsked(before) else { return nil }
        return matches(after.joined(separator: " "), toBeDone) ? .reminder(inTime: false) : nil
    }

    private static let waking = #"\b(?:me (?:acord(?:a|e|ar)|despert(?:a|e|ar))|(?:acord[ae]|despert[ae]) me|wake me(?: up)?)\b"#
    private static let notForgetting = #"\bnao (?:me )?deix(?:a|e|ar)(?: eu| que eu)? (?:esquecer|esqueca|perder a hora)\b|\bnao (?:posso|quero) (?:me )?esquecer\b|"#
        + #"\b(?:don ?t|do not) let me forget\b|\bi (?:can ?t|cannot|must ?n ?t|must not) forget\b"#
    /// These are also said of what is not a reminder ("me avisa quando terminar", "me chama de Ana"): only with the time right after, or before.
    private static let calling = #"\bme (?:avis(?:a|e|ar)|alert(?:a|e|ar)|cutu(?:ca|que|car)|cham(?:a|e|ar)|(?:da|de|dar|manda|mande|mandar) um (?:toque|alo|grito|aviso|alerta|sinal|salve))\b|"#
        + #"\b(?:avis[ae]|cham[ae]) me\b|\b(?:alert|ping|nudge|notify|buzz|call) me\b|\blet me know\b|\bgive me a (?:nudge|shout|ping|buzz|call|ring|heads up)\b"#
    private static let reminded = #"\bme lembr(?:a|e|ar)\b|\blembr[ae] me\b|\b(?:preciso|tenho que|tenho de) lembrar\b|\bremind me\b"#
    private static let toBeDone = #"^(?:(?:daqui a pouco|mais tarde|depois|later) )?(?:de (?:me |te |nao )?\w+r\b|que (?!horas?\b|dia\b)|(?:pra|para) \w+r\b|to |that |about )"#
    private static let newReminder = #"^(?:\w+ ){0,2}(?:lembrete|reminder)\b|\b(?:um|outro|novo|a|another|new) (?:\w+ )?(?:lembrete|reminder)\b"#
    /// A reminder that is there, to be seen or taken out.
    private static let finding: Set<String> = [
        "apaga", "apague", "exclui", "exclua", "deleta", "delete", "remove", "remova", "tira", "tire", "cancela", "cancele", "cancel", "conclui", "conclua",
        "abre", "abra", "mostra", "mostre", "le", "leia", "ve", "veja", "lista", "liste", "qual", "que", "tem", "tenho", "open", "show", "read", "what", "which", "do", "is",
    ]

    /// How long, said with its unit: "20 minutinhos", "meia hora", "half an hour".
    private static let span = #"(?:\d+ ?|(?:um|uma|meia|a|an|half an?|a few|a couple of|poucos|alguns) )"#
        + #"(?:h|min|mins|hrs?|segund(?:os|inhos)|minut(?:o|os|inho|inhos)|hor(?:a|as|inha|inhas)|seconds?|minutes?|hours?)"#
    /// "Daqui a 3 dias", "mês que vem", "on March 3": a day, with none named.
    private static let laterDay = #"\b(?:daqui|dentro de|em|in|within)(?: a)? (?:\d+|um|uma|uns|umas|alguns|algumas|a|one|a few|a couple of) (?:dias?|semanas?|mes|meses|days?|weeks?|months?)\b"#
        + #"|\b(?:mes|ano) que vem\b|\bproximo (?:mes|ano)\b|\bnext (?:month|year)\b|\b(?:em|de|in|on) "# + monthName + #"\b"#
    private static let months = [
        "janeiro": 1, "fevereiro": 2, "marco": 3, "abril": 4, "maio": 5, "junho": 6, "julho": 7, "agosto": 8, "setembro": 9, "outubro": 10, "novembro": 11,
        "dezembro": 12, "january": 1, "february": 2, "march": 3, "april": 4, "may": 5, "june": 6, "july": 7, "august": 8, "september": 9, "october": 10,
        "november": 11, "december": 12,
    ]
    private static let monthName = "(?:" + months.keys.sorted().joined(separator: "|") + ")"

    /// "Daqui a 20 minutos", and not "20 minutos antes da reunião".
    private static let fromNow = #"\b(?:daqui|dentro de|em|in|within)(?: (?:a|uns|umas|about))* "# + span + #"\b(?! antes| before)|\b"# + span + " from now"

    private static func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }

    /// The words before and after the first place `pattern` has in `text`.
    private static func split(_ text: String, at pattern: String) -> (before: [String], after: [String])? {
        guard let place = text.range(of: pattern, options: .regularExpression) else { return nil }
        return (text[..<place.lowerBound].split(separator: " ").map(String.init), text[place.upperBound...].split(separator: " ").map(String.init))
    }

    /// Whether what comes next is asked of the assistant: "amanhã às 6 me avisa", "quero que você me avise", and not "ela me avisa", "não me
    /// avisa", "pede pra Ana me avisar". One word before may be the assistant's name, with "oi" or none.
    private static func isAsked(_ before: [String]) -> Bool {
        guard let last = before.last else { return true }
        let one = before.dropLast().last
        switch last {
        case "que": return ["quero", "queria", "preciso", "gostaria"].contains(one ?? "")
        case "to": return one == "you"
        case "pra", "para": return one == "da"
        case "como": return one == "tem"
        case let last where courtesy.contains(last) || isOfATime(last) || leadingUp.contains(last): return true
        default: return one.map(leadingUp.contains) != false && !others.contains(last)
        }
    }
    private static let leadingUp: Set<String> = [
        "voce", "consegue", "poderia", "eu", "i", "ai", "entao", "tambem", "depois", "so", "oi", "ola", "ei", "ok", "then", "also", "just", "hey", "hi", "would",
    ]
    private static let others: Set<String> = [
        "nao", "ela", "ele", "eles", "elas", "quem", "isso", "ninguem", "she", "he", "they", "it", "this", "who", "don", "toca", "play",
    ]

    /// "Quando terminar", "se chover", "hoje se ela ligar": something is waited for, unless it is the clock ("quando der 6 horas").
    private static func hasACondition(_ after: [String]) -> Bool {
        for (index, word) in after.enumerated() {
            if ["se", "caso", "if", "unless", "once", "until", "enquanto", "sempre", "whenever"].contains(word) { return true }
            if ["quando", "when", "assim", "soon"].contains(word) {
                return !matches(after[(index + 1)...].joined(separator: " "), #"^(?:que )?(?:der|derem|for|forem|bater|baterem|it s|it is|passar|passarem) (?:as )?(?:\d|mei[ao] |uma hora)"#)
            }
            if purposes.contains(word), index + 1 < after.count, !isOfATime(after[index + 1]) { return false }
        }
        return false
    }
    private static let purposes: Set<String> = ["de", "do", "da", "dos", "das", "que", "pra", "pro", "para", "to", "that", "about", "so"]

    /// What follows "me avisa" is when, or what for: not "me avisa o placar de hoje", "let me know what time it starts tomorrow". After "me chama"
    /// a "de" is a name.
    private static func goesOnToTheTime(_ after: [String], isCall: Bool) -> Bool {
        let after = Array(after.drop { ["ai", "la", "por", "favor", "please", "so"].contains($0) })
        guard let first = after.first else { return true }
        let next = after.count > 1 ? after[1] : ""
        if isOfATime(first) || ["quando", "when", "assim", "later"].contains(first) || matches(after.joined(separator: " "), "^(?:no |na )?(?:" + laterDay + ")") { return true }
        if onTheDay.contains(first) { return isOfATime(next) || ["proxima", "proximo", "next"].contains(next) }
        if around.contains(first) { return after.dropFirst().prefix(3).contains(where: isOfATime) }
        return ["que", "pra", "pro", "para", "to", "that", "about"].contains(first) && !["hora", "horas"].contains(next)
            || !isCall && ["de", "do", "da", "dos", "das"].contains(first)
    }
    private static let onTheDay: Set<String> = [
        "as", "a", "ao", "at", "by", "na", "no", "nesta", "nessa", "neste", "nesse", "on", "this", "next", "every", "todo", "toda",
    ]
    private static let around: Set<String> = [
        "daqui", "em", "dentro", "depois", "mais", "pelas", "volta", "antes", "in", "around", "within", "after", "before",
    ]

    /// Something to do or to remember, besides the time: "… pra ver o forno", "… to call Ann".
    private static func saysWhatFor(_ words: [String]) -> Bool {
        words.indices.dropFirst().contains { index in
            guard purposes.contains(words[index]), words[index - 1] != "me", index + 1 < words.count else { return false }
            let next = words[index + 1]
            return !isOfATime(next) && !courtesy.contains(next) && !["voce", "mim", "daqui", "dentro", "uns", "umas"].contains(next)
        }
    }

    private static func isOfATime(_ word: String) -> Bool {
        word.first?.isNumber == true || days.contains(word) || hours.contains(word) || units.contains(word) || ["meia", "meio"].contains(word)
    }

    /// "Às 5, não, às 6", "at 3, no, make it 4". Not "às 5 e não às 6" nor "na segunda, não na terça", where the first is the one.
    private static func correctsTheTime(_ request: String, _ words: [String]) -> Bool {
        !matches(request.lowercased(), #"[,;.] *n[ãa]o +[^ ,;.]"#) && words.indices.contains { index in
            guard isOfATime(words[index]) else { return false }
            let rest = words[(index + 1)...].drop { isOfATime($0) || ["da", "de", "em", "ponto", "in", "the", "o", "clock"].contains($0) }
            guard let turn = turns.first(where: { rest.starts(with: $0) }) else { return false }
            return rest.dropFirst(turn.count).prefix(4).contains(where: isOfATime)
        }
    }
    private static let turns: [[String]] = [
        ["nao"], ["digo"], ["alias"], ["quer", "dizer"], ["ou", "melhor"], ["melhor"], ["na", "verdade"], ["desculpa"],
        ["no"], ["wait"], ["actually"], ["sorry"], ["i", "mean"], ["make", "it"], ["make", "that"], ["or", "rather"],
    ]

    /// "Me lembra amanhã de pagar o boleto do dia 15": the day with a number is of what is to be remembered, and not of the reminder.
    private static func saysAnotherDay(_ words: [String]) -> Bool {
        // "Na segunda, dia 28" is one day.
        words.indices.contains { days.subtracting(["dia", "semana", "week"]).contains(words[$0]) && !["dia", "the"].contains(words.dropFirst($0 + 1).first) } || has(["do", "dia"], words) || has(["from", "the"], words) || has(["of", "the"], words)
    }

    /// Whether the request is a reminder for a day or an hour.
    static func asksForAReminderInTime(_ words: [String]) -> Bool { later(words) == .reminder(inTime: true) }

    private static func saysWhen(_ words: [String]) -> Bool {
        !Set(words).isDisjoint(with: days.union(hours)) || saysTheHour(words) || matches(words.joined(separator: " "), laterDay)
    }

    /// Whether it says more than the day.
    static func saysTheHour(_ words: [String]) -> Bool {
        if !Set(words).isDisjoint(with: hours) || has(["meio", "dia"], words) || matches(words.joined(separator: " "), fromNow) { return true }
        // "às 9", "at 9", "daqui a 20 minutos".
        return words.indices.dropFirst().contains { index in
            words[index].first?.isNumber == true
                && (["as", "at", "by"].contains(words[index - 1]) || index + 1 < words.count && units.contains(words[index + 1]))
        }
    }

    private static let days: Set<String> = [
        "hoje", "amanha", "segunda", "terca", "quarta", "quinta", "sexta", "sabado", "domingo", "semana", "dia",
        "today", "tomorrow", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "week",
    ]
    private static let hours: Set<String> = ["noite", "manha", "tarde", "tonight", "morning", "afternoon", "evening", "noon", "midnight"]
    private static let units: Set<String> = [
        "minuto", "minutos", "minutinho", "minutinhos", "hora", "horas", "horinha", "horinhas", "h", "minute", "minutes", "hour", "hours", "am", "pm",
    ]

    /// "Marca dentista na sexta às três", "create a meeting tomorrow at ten". "Marca a segunda como lida" has no day, and an
    /// alarm is no event.
    private static func asksForAnEventInTime(_ words: [String]) -> Bool {
        guard let verb = words.first(where: { !courtesy.contains($0) }) else { return false }
        let isEvent = ["marca", "marque", "marcar", "agenda", "agende", "agendar", "schedule", "book"].contains(verb)
            || ["cria", "crie", "criar", "coloca", "coloque", "poe", "ponha", "bota", "bote", "adiciona", "adicione", "create", "add", "make", "put", "set"].contains(verb)
            && !Set(words).isDisjoint(with: ["evento", "reuniao", "compromisso", "consulta", "encontro", "event", "meeting", "appointment"])
        let saysTheDay = words.indices.dropFirst().contains { index in
            ["hoje", "amanha", "today", "tomorrow"].contains(words[index])
                || days.contains(words[index]) && ["na", "no", "pra", "para", "de", "nesta", "nessa", "proxima", "proximo", "on", "this", "next", "for"].contains(words[index - 1])
        }
        return isEvent && (saysTheDay || saysTheHour(words))
    }

    private static func inReminders(on system: HostSystem) -> String {
        system == .windows
            ? "This is a reminder, made in the Microsoft To Do app: open it, never a site. "
            : "This is a reminder, made in the Reminders app: open it, never a site. "
    }

    private static func reminding(on system: HostSystem) -> String {
        let confirm = system == .windows ? "enter" : "return"
        return "It keeps its day and hour in its own date and time controls, never in the title; they show while its "
            + "title is being typed, so do not press \(confirm): stop without done to see them. Tomorrow with no hour is tomorrow at 09:00; tonight is "
            + "today at 20:00, or an hour from now when that is past. Write done only when this screen shows them on the reminder."
    }
    private static let inTheClock = " of the Clock app: open it, never a site, and stop without done to see where to set it. Write done once it is set."
    private static let lastOneCounts = "They take back an hour or a day and say another: only the last one counts."
    /// Without the clock, which `reminding` needs: told the date, the model writes it too, after the day the person said.
    private static let scheduling = "A new event must end with the title, the day and the hour asked for: open it, stop without done to see its "
        + "fields, then fill them in. If it shows a single field, type the three in it once, in the words of the request, and press return."

    private static func clock(_ now: Date, _ calendar: Calendar) -> String {
        let zone = calendar.timeZone, minutes = zone.secondsFromGMT(for: now) / 60, (weekday, date, time) = parts(of: now, in: zone)
        let offset = "UTC\(minutes < 0 ? "-" : "+")\(abs(minutes) / 60)" + (minutes % 60 == 0 ? "" : ":\(two(abs(minutes) % 60))")
        return "Now it is \(weekday) \(date), \(time), \(zone.identifier), \(offset). "
    }

    // MARK: - A text with a day in it

    /// What goes with a text to be written that names a day, a month or an hour: which day today is, and that what they said is what is written.
    /// Told nothing, the model finds a day for "na quinta" by itself, and a notice asked for on a Thursday came out "amanhã, quinta-feira".
    /// Told the date alone, it writes that too. Nil when `request` names none.
    static func datesAsSaid(in request: String, now: Date, calendar: Calendar) -> String? {
        guard saysADate(words(request)) else { return nil }
        let (weekday, date, _) = parts(of: now, in: calendar.timeZone)
        return "Today is \(weekday) \(date), for you to know and not to write. The text names days, dates and hours only as the user did: never add "
            + "\"today\", \"tomorrow\", a weekday or a date of your own. Work one out only when they ask for the date itself."
    }

    /// Whether the words ask for a text: to write, to send or to answer with, at once or after another step ("abre as notas e escreve um aviso").
    private static func asksForAText(_ request: String, _ words: [String]) -> Bool {
        if writesToSomeone(words) || makesAMail(words) || WritingRequest.saysWhatToWrite(request) { return true }
        let said = RequestHints.words(FastPathEngine().withoutTheCall(request))
        let first = said.firstIndex { $0.count > 1 && !courtesy.contains($0) && !leadingUp.contains($0) }
        return said.indices.contains { index in
            let verb = said[index], next = said.dropFirst(index + 1)
            if ["escreve", "escreva", "escrever", "redige", "redija", "redigir", "write", "compose"].contains(verb) { return true }
            // Anywhere else "text", "post" and "manda" may be of what is there already.
            guard index == first || index > 0 && ["e", "and", "then", "depois", "quero", "queria", "preciso", "to"].contains(said[index - 1]) else { return false }
            // "Diz pra Ana que", and not "me diz"; "let Sam know", and not "let me know".
            if telling.contains(verb) { return index == first && !isToBeTold(request) }
            if verb == "let" { return !["me", "us", "s"].contains(next.first ?? "me") }
            return texting.contains(verb) || (making.contains(verb) || putting.contains(verb)) && !Set(next.prefix(5)).isDisjoint(with: texts)
        }
    }
    private static let texting: Set<String> = [
        "digita", "digite", "digitar", "anota", "anote", "anotar", "responde", "responda", "responder", "avisa", "avise", "avisar", "manda", "mande", "mandar", "envia", "envie", "enviar",
        "posta", "poste", "postar", "publica", "publique", "publicar", "draft", "type", "jot", "reply", "respond", "answer", "send", "text", "message", "post",
    ]
    private static let putting: Set<String> = ["bota", "bote", "poe", "ponha", "coloca", "coloque", "deixa", "deixe", "cria", "crie", "put", "leave", "create"]
    private static let texts: Set<String> = [
        "aviso", "texto", "textinho", "recado", "bilhete", "mensagem", "convite", "comunicado", "carta", "legenda", "post", "nota", "anuncio", "cartaz", "resposta", "lista",
        "notice", "message", "note", "invitation", "letter", "caption", "announcement", "sign", "poster", "reply", "text", "list", "memo",
    ]

    /// A day of the week, today and the ones beside it, a month with something that makes it one ("em março", "3 de maio", "May 3"), or an hour.
    static func saysADate(_ words: [String]) -> Bool {
        // "Mais tarde" is no hour.
        let words = words.indices.filter { words[$0] != "tarde" || $0 == 0 || !["mais", "muito", "tao", "ja"].contains(words[$0 - 1]) }.map { words[$0] }
        return !Set(words).isDisjoint(with: namedDays) || saysTheHour(words) || matches(words.joined(separator: " "), inAMonth)
    }
    private static let namedDays = days.subtracting(["semana", "dia", "week"]).union(["ontem", "anteontem", "yesterday"])
    private static let inAMonth = #"\b(?:\d{1,2}(?:st|nd|rd|th)?|em|de|do|ate|desde|in|on|of|by|until|since|this|next|last) "# + monthName + #"\b|\b"# + monthName + #" \d{1,4}(?:st|nd|rd|th)?\b|\b\d{1,2} ?h(?:\d{2})?\b"#

    /// In the year of the model's calendar, whatever this Mac shows.
    private static func parts(of now: Date, in zone: TimeZone) -> (weekday: String, date: String, time: String) {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = zone
        let at = gregorian.dateComponents([.year, .month, .day, .weekday, .hour, .minute], from: now)
        let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        return (weekdays[max(0, min(6, (at.weekday ?? 1) - 1))], "\(at.year ?? 0)-\(two(at.month))-\(two(at.day))", "\(two(at.hour)):\(two(at.minute))")
    }

    private static func two(_ number: Int?) -> String { (number ?? 0) < 10 ? "0\(number ?? 0)" : "\(number ?? 0)" }

    // MARK: - The hour and the date

    private static func tellingTheTime(_ words: [String], _ now: Date, _ calendar: Calendar) -> String {
        let (weekday, _, time) = parts(of: now, in: .gmt)
        // The hour in UTC too: measured without it, the model took one offset from the other and told a wrong hour.
        let elsewhere = Set(words).isDisjoint(with: ["hora", "horas", "tarde", "cedo", "fuso", "time", "late", "early", "zone"]) ? ""
            : " The hour of another place is \(weekday) \(time) UTC plus its own offset today."
        return "So you know the hour and the day, and what counts from them: tell it with answer, with no search." + elsewhere + (dayAsked(words, now, calendar) ?? "")
    }

    /// The day the request counts to ("daqui a 10 dias", "3 days ago") or names ("15 de março", "dia 15"), with its weekday: the model counts it one off.
    private static func dayAsked(_ words: [String], _ now: Date, _ calendar: Calendar) -> String? {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        func shown(_ date: Date) -> String {
            let day = parts(of: date, in: calendar.timeZone)
            return "\(day.weekday) \(day.date)."
        }
        let isPast = !Set(words).isDisjoint(with: ["foi", "caiu", "era", "was", "did"])
        for (index, word) in words.enumerated() {
            let before = Array(words[..<index].suffix(2)), after = Array(words[(index + 1)...].prefix(3))
            if let count = Int(word) ?? (["um", "uma", "a", "one"].contains(word) ? 1 : nil), count < 4000, let unit = after.first.flatMap({ lengths[$0] }) {
                let next = after.count > 1 ? after[1] : "", isAgo = ["ha", "faz"].contains(before.last) || ["atras", "ago"].contains(next)
                let isAhead = ["em", "in", "within"].contains(before.last) || before.contains("daqui") || before == ["dentro", "de"] || next == "from"
                if isAgo || isAhead, let day = gregorian.date(byAdding: .day, value: count * unit * (isAgo ? -1 : 1), to: now) {
                    return isAgo ? " \(count * unit) days ago it was " + shown(day) : " In \(count * unit) days it is " + shown(day)
                }
            }
            let month = months[word], isAfterTheDay = month != nil && before.count == 2 && before[1] == "de"
            // "15 de março de 2027", "March 15th 2027", "dia 15", "the 15th".
            guard month != nil || word == "dia" && !(after.count > 2 && months[after[2]] != nil) || word == "the" else { continue }
            let said = isAfterTheDay ? before[0] : after.first ?? "", rest = isAfterTheDay ? after.filter { $0 != "de" } : Array(after.dropFirst())
            guard matches(said, word == "the" ? #"^\d{1,2}(?:st|nd|rd|th)$"# : #"^(?:primeiro|\d{1,2}(?:st|nd|rd|th)?)$"#) else { continue }
            let day = Int(said.prefix { $0.isNumber }) ?? 1, year = month == nil ? nil : rest.first.flatMap { $0.count == 4 ? Int($0) : nil }
            let asked = DateComponents(year: year, month: month, day: day, hour: 12)
            let found = year != nil ? gregorian.date(from: asked)
                : gregorian.nextDate(after: isPast ? now : gregorian.startOfDay(for: now), matching: asked, matchingPolicy: .strict, direction: isPast ? .backward : .forward)
            // No 31 February.
            if let found, gregorian.component(.day, from: found) == day { return " That day is " + shown(found) }
        }
        return nil
    }
    private static let lengths = ["dia": 1, "dias": 1, "day": 1, "days": 1, "semana": 7, "semanas": 7, "week": 7, "weeks": 7]

    /// "Quanto falta pro ano novo?", "já passou das 3?", "is it too late to call Tokyo?". Not when something is ("que horas é o jogo").
    static func asksWhatTimeOrDay(_ words: [String]) -> Bool {
        let text = words.joined(separator: " ")
        return matches(text, asking) && Set(words).isDisjoint(with: [
            "video", "filme", "episodio", "musica", "download", "upload", "instalacao", "atualizacao", "bateria", "foto", "imagem", "movie", "episode", "song", "game", "update",
            "battery", "photo", "picture",
        ])
    }
    /// When they are is not counted from the clock: it has to be looked up.
    private static let lookedUp: Set<String> = ["jogo", "partida", "show", "voo", "reuniao", "carnaval", "pascoa", "match", "concert", "flight", "meeting", "easter"]
    private static let dayName = #"(?:segunda|terca|quarta|quinta|sexta|sabado|domingo|feriado|dia util|fim de semana)"#
    private static let asking = [
        #"\bque horas? (?:que )?(?:sao|e|eram|seriam|vao ser|serao)(?: (?:agora|mesmo|ai|la))*(?:$| (?:em|no|na|nos|nas) )"#, #"\bqual (?:e )?a (?:hora|data)(?:$| (?:certa|exata|atual|agora|em|no|na|de hoje)\b)"#,
        #"\b(?:data|dia) de hoje\b"#, #"\bfuso\b"#, #"\bem que (?:dia|mes|ano|semana) (?:estamos|a gente)\b"#,
        #"\bque (?:dia|data)(?: da semana| do mes)? (?:e|foi|era|sera|vai ser)(?:$| (?:hoje|amanha|ontem|depois|daqui|agora|mesmo|ha|o dia|dia|\d+)\b)"#, #"\bque dia(?: da semana)? (?:cai|caiu|vai cair)\b|\b(?:cai|caiu|cair) em que dia\b"#,
        #"\bdaqui a .*\bque dia\b"#, #"\bquanto(?: tempo)? (?:ainda )?falta (?:ainda )?(?:pra|pro|pras|pros|para|ate)\b(?! (?!dar\b|ser\b)\w{2,}[aei]r\b)"#, #"\bfaltam? (?:quant[oa]s? \w+|quanto tempo|muito) (?:pra|pro|pras|pros|para|ate)\b"#,
        #"\bquant[oa]s (?:dias|semanas|meses|horas|minutos)(?: que)? (?:faltam?|ate|faz|fazem|pro|pra|tem ate|se passaram)\b"#,
        #"\b(?:ja|ainda) (?:e|ta|esta|sao|passou|passa|passaram|deu|deram|da)\b.*\b(?:tarde|cedo|tempo|horas?|meio dia|meia noite|d[ao]s \d+|\d+ e meia|"# + dayName + #")\b"#,
        #"\b(?:muito tarde|muito cedo|tarde demais|cedo demais)\b"#, #"^(?:hoje|amanha|ontem) (?:ja )?(?:e|foi|vai ser|sera|cai) (?:"# + dayName + #"|que dia)\b"#,
        #"\bwhat time (?:is it|it is|was it|will it be)\b"#, #"\bwhat (?:is|s) the (?:(?:current|local|exact) )?time\b(?! of| for)"#, #"\btime (?:zone|difference)\b"#,
        #"\bwhat (?:day|date) (?:is|was|will)(?: it| today| tomorrow| the day|$| \w+ be)"#, #"\bday of the (?:week|month) (?:is|was|does|did|will)\b"#, #"\bwhat day (?:does|did|will) .*\bfall\b"#,
        #"\bwhat day (?:is|was) (?:the \d+(?:st|nd|rd|th)|"# + monthName + #")\b"#,
        #"\b(?:today s|todays) date\b|\b(?:what is|what s|tell me) the date\b(?! of| for)"#, #"\bwhat (?:year|month) is it\b"#, #"\bhow (?:long|many (?:days|weeks|months|hours|minutes))\b.*\b(?:until|till|til|since|ago|from now)\b"#,
        #"\bhow many (?:days|weeks|months|hours|minutes)(?: \w+)? (?:left|to go)\b"#, #"\bis it (?:(?:already|still|too|really|almost) )*(?:late|early|past|after|before|noon|midnight|\d+|\w+day|the weekend)\b"#,
        #"\bis (?:today|tomorrow) (?!s\b)(?:a )?\w+"#,
    ].joined(separator: "|")

    // MARK: - What is the person's own

    /// `UncertainAnswer` drops such a search anyway: this has the model look where the answer is.
    private static func theirThings(on system: HostSystem) -> String {
        let apps = system == .windows
            ? "Mail, Microsoft To Do, Photos, File Explorer"
            : "Mail, Messages, Reminders, Notes, Photos, Finder"
        return "This is about the user's own things, which the web does not have: never search there. If this screen shows it, answer. If not, "
            + "the whole plan is one line and no answer, open \"Calendar\" (or \(apps): the app that keeps it), to look there "
            + "next. With that app in front already, look inside it, and only then answer that you did not find it."
    }

    // MARK: - Places

    private static func directions(on system: HostSystem) -> String {
        system == .windows
            ? "Google Maps shows the way to a place, from where the user is: open-url https://www.google.com/maps/dir/?api=1&destination=NAME+OF+PLACE (&origin=FROM "
                + "only if they say from where). Never ask where they are, never search the web."
            : "Maps shows the way to a place, from where the user is: open-url https://maps.apple.com/?daddr=NAME+OF+PLACE (&saddr=FROM "
                + "only if they say from where). Never ask where they are, never search the web."
    }

    /// "Como eu chego na rodoviária?", "how do I get to the station?". Not the way inside an app, nor to a conclusion, to sleep or to Christmas.
    static func asksTheWay(_ words: [String]) -> Bool {
        matches(words.joined(separator: " "), way) && Set(words).isDisjoint(with: [
            // Another map was named.
            "google", "waze", "uber",
            "configuracoes", "configuracao", "ajustes", "menu", "tela", "pagina", "aba", "site", "pasta", "arquivo", "janela", "nivel", "fase", "fim", "final", "topo", "inicio",
            "comeco", "video", "perfil", "link", "documento", "opcao", "botao", "app", "aplicativo", "youtube", "modo", "versao", "proximo", "proxima", "anterior", "copia", "copie",
            "conclusao", "acordo", "resultado", "peso", "meta", "valor", "seguidores", "sucesso", "natal", "ano", "carnaval", "pascoa", "ferias", "aniversario",
            "settings", "preferences", "screen", "page", "tab", "folder", "file", "window", "level", "inbox", "website", "end", "top", "bottom", "profile", "document", "option",
            "button", "mode", "version", "next", "previous", "copy", "conclusion", "followers", "christmas", "year",
            "parte", "trecho", "secao", "coluna", "planilha", "lixeira", "carrinho", "conta", "comentarios", "fotos", "mensagens",
            "part", "section", "column", "spreadsheet", "trash", "cart", "checkout", "account", "comments", "photos", "messages", "desktop",
        ])
    }
    private static let toAPlace = #"(?:there\b|home\b|to\b(?! (?:\d|(?:sleep|know|be|see|meet|play|do|have|use|make|talk|speak|learn)\b)))"#
    private static let way = [
        #"\bcomo (?:e que )?(?:(?:eu|a gente|se|que eu) )?(?:(?:faco|faz|fazer) )?(?:(?:pra|para) )?(?:(?:chego|chega|chegar) (?:em|no|na|nos|nas|ao|a|ate|pro|pra|para|la|de)|(?:volto|voltar) (?:pra|para) casa)\b(?! \d)"#,
        #"\bcomo (?:e que )?(?:(?:eu|a gente|se|que eu) )?(?:(?:faco|faz|fazer) )?(?:(?:pra|para) )?(?:vou|vai|ir) (?:daqui|de casa|de carro|de onibus|de metro|a pe|ate|pro|pra|para o|para a|ao)\b"#,
        #"\b(?:rota|trajeto|itinerario|caminho)(?: \w+){0,3}? (?:pra|pro|para|ate|daqui|de casa)\b(?! (?:\w{2,}[aei]r|ver|ler|ter|dar|ser)\b)"#, #"\bquanto tempo\b.*\b(?:daqui|de casa|de carro|a pe|de onibus|de metro)\b"#,
        #"\bhow (?:do|can|would|should) (?:i|we) (?:get|go|drive|walk) (?:from .+ )?"# + toAPlace, #"\bhow to get "# + toAPlace,
        #"\b(?:directions?|route) (?:from .+ )?(?:to|home)\b"#,
        #"\b(?:fastest|quickest|shortest|best) way (?:home|there|to (?:the|my))\b|\b(?:show|tell|find) me the way (?:home|there|to)\b"#, #"\bhow (?:far|long)\b.*\b(?:from here|get to|drive to|walk to|by car|by bus)\b"#,
    ].joined(separator: "|")

    private static func renaming(on system: HostSystem) -> String {
        system == .windows
            ? "To rename a file: click it, press f2, type only the new name, with no extension (File Explorer keeps it), press enter."
            : "To rename a file: click it, press return, type only the new name, with no extension (the Finder keeps it), press return."
    }

    /// "Renomeia o contrato", "troca o nome da foto", and not of what is no file ("o nome do grupo"), nor of the extension itself.
    static func renamesAFile(_ words: [String]) -> Bool {
        let text = words.joined(separator: " ")
        return !words.contains { ["extensao", "extension"].contains($0) } && (matches(text, renamed) || matches(text, #"\bchange (?!my name\b)(?:\w+ )+?name to\b"#))
    }
    private static let renamed = #"\b(?:renomei[ae]|renomear|rename|(?:troc(?:a|ar)|troque|mud(?:a|e|ar)|alter(?:a|e|ar)) (?:o )?nome d(?:[aeo]s?|ess[ae]|est[ae])|change the (?:file ?)?name of)"#
        + #"(?:$| (?!(?:(?:[ao]s?|ess[ae]s?|est[ae]s?|aquel[ae]s?|meus?|minhas?|the|this|that|these|my) )?(?:(?:titulos?|grupos?|conversas?|playlists?|contatos?|perfil|variavel|funcao|canal"#
        + #"|aba|usuario|title|heading|groups?|chats?|conversations?|contacts?|profile|variable|function|channel|tab|user|branch)\b|(?:notas?|listas?|notes?|lists?)(?:$| (?:pra|pro|para|to|as|d[aeo]s?)\b))))"#

    /// The numbers of the grammar do not say which sign goes down, and the model guesses it.
    private static let scrolling = "In a scroll line write a word in the place of DX,DY: scroll TARGET down, up, top or bottom. down shows what "
        + "comes next on the page."

    /// "Desce até a tabela", "go back to the top". Down a page, or up it: "sobe o volume" is told too, at no harm.
    private static func scrolls(_ words: [String]) -> Bool {
        let said = Set(words)
        return !said.isDisjoint(with: ["desce", "desca", "descer", "sobe", "suba", "subir", "rola", "role", "rolar", "scroll"])
            || !said.isDisjoint(with: ["volta", "volte", "voltar", "vai", "va", "ir", "go", "back", "jump"])
            && !said.isDisjoint(with: ["comeco", "inicio", "topo", "fim", "final", "top", "bottom", "beginning", "end"])
            || has(["go", "down"], words) || has(["go", "up"], words)
    }

    private static func atTheStart(on system: HostSystem) -> String {
        let top = system == .windows ? "ctrl+home" : "cmd+up"
        return "type writes at the cursor. To write at the start of a text: press \(top), then type."
    }

    private static func writesAtTheStart(_ words: [String]) -> Bool {
        let there = [["no", "comeco"], ["no", "inicio"], ["no", "topo"], ["at", "the", "start"], ["at", "the", "beginning"], ["at", "the", "top"]]
        return there.contains { has($0, words) } && !Set(words).isDisjoint(with: [
            "poe", "ponha", "por", "coloca", "coloque", "colocar", "bota", "bote", "botar", "escreve", "escreva", "escrever", "adiciona", "adicione",
            "adicionar", "acrescenta", "acrescente", "acrescentar", "insere", "insira", "inserir", "digita", "digite", "digitar",
            "put", "add", "write", "insert", "type",
        ])
    }

    // MARK: - What is made on this Mac

    /// Done on this Mac, whatever it is about: a message, a reminder, an event, the name of a file.
    static func isMadeHere(_ words: [String]) -> Bool {
        writesToSomeone(words) || makesAMail(words) || later(words) != nil || asksForAnEventInTime(words) || renamesAFile(words)
    }

    /// "Anota quanto custa a obra", "jot down when it starts".
    private static func answering(on system: HostSystem) -> String {
        let newNote = system == .windows
            ? "open Notepad (or the note app already open, such as OneNote) and press ctrl+n."
            : "open the notes app and press cmd+n."
        return "<user> asks for something to be written down, and not told: never write answer, nor a # screen line. What is typed is the "
            + "answer, never the question. Find it on this screen (scroll to it if it is not here) and put it in the first line, \"# write: …\", for it is gone once "
            + "another app is in front. Then type it where they say, else in a new note: \(newNote)"
    }
    /// "Escreve pra ela que eu chego tarde", "write the total", and "escreve oi" with no field to take it.
    private static let writing = "<user> says what to write. What they would tell somebody (\"that I'm late\", \"que eu topo\"), write as they would say it to them; "
        + "what is shown here (\"the total\"), write as it is shown. An order about it (\"mas não manda\", \"don't send it\") is for you, and is never typed. To "
        + "write is not to send: once it is typed write done, unless they say to send."
    private static let inTheField = " With no place said it goes in the field with the focus: ask nothing."
    private static func inNoField(on system: HostSystem) -> String {
        let newNote = system == .windows
            ? "open Notepad (or the note app already open, such as OneNote) and press ctrl+n, then type."
            : "open the notes app and press cmd+n, then type."
        return " No listed field has the focus, and with nothing to take them letters are commands: never type first. An open document takes "
            + "them as it is; else click the field it is for, then type; with neither on this screen, \(newNote)"
    }

    // MARK: - Words

    private static let courtesy: Set<String> = ["me", "por", "favor", "please", "agora", "now", "e", "and", "can", "you", "could", "pode"]

    static func words(_ text: String) -> [String] { TextNormalizer.words(TextNormalizer.normalize(text)) }

    private static func has(_ sequence: [String], _ words: [String]) -> Bool {
        words.indices.contains { words[$0...].starts(with: sequence) }
    }
}
