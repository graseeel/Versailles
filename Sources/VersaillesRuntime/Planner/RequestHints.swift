import Foundation
import VersaillesCore

/// What the planner is told only when the request needs it: that a click selects nothing to copy, that a name is enough in
/// To, where a reminder keeps its hour, how to say the way of a scroll. It goes in the `<runtime>` block, after the request,
/// so the fixed text stays the bytes the cache holds, and a request that needs none of it costs nothing more.
///
/// Fixed words and the clock, chosen by the verbs of the person's own words: never what they said, nor anything of the screen.
enum RequestHints {
    static func note(for request: String, now: Date, calendar: Calendar) -> String? {
        let words = words(request)
        var hints: [String] = []
        if keepsAnAddress(words) { hints.append(keepingTheAddress) } else if copies(words) { hints.append(copying) }
        if writesToSomeone(words) { hints.append(addressing) }
        if callsToAnEvent(request, words) { hints.append(inviting) }
        if asksForAReminderInTime(words) {
            hints.append(clock(now, calendar) + reminding)
        } else if asksForAnEventInTime(words) {
            hints.append(scheduling)
        }
        if scrolls(words) { hints.append(scrolling) }
        if writesAtTheStart(words) { hints.append(atTheStart) }
        return hints.isEmpty ? nil : hints.joined(separator: "\n")
    }

    // MARK: - Copying

    private static let copying = "cmd+c copies only what is selected, and one click or two select no whole text. x3 may be written too, and does: "
        + "click @eN x3 on the text, then press cmd+c. For the address of the page: press cmd+l, then press cmd+c."
    private static let keepingTheAddress = "A link to this page is its address, gone once another app is in front: first press cmd+l "
        + "and press cmd+c, then open the app to keep it in and stop without done, to paste it there."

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

    private static let addressing = "A name is enough in To and Cc: type it there, the \(SystemNames.computer) completes it. Never ask for an address. "
        + "A new message opens with fields of its own: stop without done to see them, then type each text into its own @eN, never with "
        + "tab (it may go to Cc). To write or forward is not to send: once it is filled in, write done, unless the request says to send."
    private static let inviting = "To call or invite someone, with an event open on the screen, type the name in its invitees field, "
        + "though no such name is listed: the \(SystemNames.computer) completes it. Never ask for an address."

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

    /// Whether the request is a reminder for a day or an hour.
    static func asksForAReminderInTime(_ words: [String]) -> Bool {
        let said = Set(words)
        guard !said.isDisjoint(with: ["lembra", "lembre", "lembrar", "lembrete", "remind", "reminder"]) else { return false }
        return !said.isDisjoint(with: days.union(hours)) || saysTheHour(words)
    }

    /// Whether it says more than the day.
    static func saysTheHour(_ words: [String]) -> Bool {
        if !Set(words).isDisjoint(with: hours) || has(["meio", "dia"], words) { return true }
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
    private static let units: Set<String> = ["minuto", "minutos", "hora", "horas", "h", "minute", "minutes", "hour", "hours", "am", "pm"]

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

    private static let reminding = "A reminder keeps its day and hour in its own date and time controls, never in the title; they show while its "
        + "title is being typed, so do not press return: stop without done to see them. Tomorrow with no hour is tomorrow at 09:00; tonight is "
        + "today at 20:00, or an hour from now when that is past. Write done only when this screen shows them on the reminder."
    /// Without the clock, which `reminding` needs: told the date, the model writes it too, after the day the person said.
    private static let scheduling = "A new event must end with the title, the day and the hour asked for: open it, stop without done to see its "
        + "fields, then fill them in. If it shows a single field, type the three in it once, in the words of the request, and press return."

    private static func clock(_ now: Date, _ calendar: Calendar) -> String {
        let at = calendar.dateComponents([.year, .month, .day, .weekday, .hour, .minute], from: now)
        let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        func two(_ number: Int?) -> String { (number ?? 0) < 10 ? "0\(number ?? 0)" : "\(number ?? 0)" }
        let day = weekdays[max(0, min(6, (at.weekday ?? 1) - 1))]
        return "Now it is \(day) \(at.year ?? 0)-\(two(at.month))-\(two(at.day)), \(two(at.hour)):\(two(at.minute)). "
    }

    // MARK: - Places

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

    private static let atTheStart = "type writes at the cursor. To write at the start of a text: press cmd+up, then type."

    private static func writesAtTheStart(_ words: [String]) -> Bool {
        let there = [["no", "comeco"], ["no", "inicio"], ["no", "topo"], ["at", "the", "start"], ["at", "the", "beginning"], ["at", "the", "top"]]
        return there.contains { has($0, words) } && !Set(words).isDisjoint(with: [
            "poe", "ponha", "por", "coloca", "coloque", "colocar", "bota", "bote", "botar", "escreve", "escreva", "escrever", "adiciona", "adicione",
            "adicionar", "acrescenta", "acrescente", "acrescentar", "insere", "insira", "inserir", "digita", "digite", "digitar",
            "put", "add", "write", "insert", "type",
        ])
    }

    // MARK: - Words

    private static let courtesy: Set<String> = ["me", "por", "favor", "please", "agora", "now", "e", "and", "can", "you", "could", "pode"]

    static func words(_ text: String) -> [String] { TextNormalizer.words(TextNormalizer.normalize(text)) }

    private static func has(_ sequence: [String], _ words: [String]) -> Bool {
        words.indices.contains { words[$0...].starts(with: sequence) }
    }
}
