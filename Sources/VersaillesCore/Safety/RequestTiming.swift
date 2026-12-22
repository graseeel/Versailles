/// Whether a request is for later: "manda amanhã", "compra pra mim mais tarde", "send it tomorrow". It asks for nothing
/// now, so it releases no sending and no purchase.
///
/// The time must say **when to do it**. It may also be what is sent ("manda pra Ana que amanhã não vou", "manda o relatório
/// de amanhã") or what is bought ("compra ingresso pra amanhã"): those are for now. In doubt the answer is "later", and the
/// app asks once.
enum RequestTiming {
    /// What `RequestIntent.normalize` writes for a "depois" that closes the sentence or names a moment ("depois do almoço"),
    /// which joins no two requests. "Pra depois" is left alone: "deixa pra depois" is a refusal (`RequestRefusal`), and
    /// "manda pra depois" ends in "pra".
    static let afterwards = "maistarde"
    static let afterwardsPattern = #"(?<!pra )(?<!para )\b(depois|after|afterwards)\b(?=\s*(?:$|[.,;!?\n]|(?:d[oa]s? |the )?(?:almoco|janta|jantar|lunch|dinner|reuniao|meeting|aula|feriado|fim de semana|weekend|trabalho|work)\b|das \d|\d))"#

    /// - Parameters:
    ///   - words: the clause, normalized.
    ///   - head: the position of its verb.
    ///   - buys: the clause pays or buys. An hour then tells what is bought ("compra ingresso às 20h").
    static func isForLater(_ words: [String], head: Int, buys: Bool) -> Bool {
        guard head + 1 < words.count, now.isDisjoint(with: words), !booking.contains(words[head]) else { return false }
        if ["pra", "para"].contains(words[words.count - 1]) { return true }
        for index in (head + 1)..<words.count {
            // From here on it is what the message says.
            if contentMarkers.contains(words[index]) { return false }
            guard length(of: words, at: index, hours: !buys) > 0 else { continue }
            let before = words[index - 1]
            // "Manda pra amanhã" says when; "o convite pra amanhã" says which.
            if ["pra", "para", "for"].contains(before), index - 1 == head + 1 { return true }
            if !describing.contains(before) { return true }
        }
        return false
    }

    /// The clause is only a time: "só amanhã", "mais tarde".
    static func isOnlyLater(_ words: [String]) -> Bool {
        var index = 0
        var found = false
        while index < words.count {
            let length = length(of: words, at: index, hours: true)
            if length > 0 {
                found = true
                index += length
            } else if around.contains(words[index]) {
                index += 1
            } else {
                return false
            }
        }
        return found
    }

    /// How many words from `index` on name a later moment; 0 for none.
    private static func length(of words: [String], at index: Int, hours: Bool) -> Int {
        let word = words[index]
        if single.contains(word) { return 1 }
        let rest = words[index...]
        if let phrase = phrases.first(where: { rest.starts(with: $0) }) { return phrase.count }
        let next = index + 1 < words.count ? words[index + 1] : nil
        guard let next else { return 0 }
        // "Na segunda", "on Monday"; not "na segunda conversa".
        if ["na", "no", "on", "this"].contains(word), weekdays.contains(next) {
            guard index + 2 < words.count else { return 2 }
            return ["feira", "de", "as", "at", "pra", "pro", "para", "to"].contains(words[index + 2]) ? 2 : 0
        }
        // "Em 10 minutos", "in an hour".
        if ["em", "in"].contains(word), index + 2 < words.count, units.contains(words[index + 2]),
           next.allSatisfy(\.isNumber) || ["um", "uma", "a", "an", "one", "two", "dois", "duas"].contains(next) { return 3 }
        // "Às 18h", "at 6pm".
        if hours, ["as", "at"].contains(word), next.first?.isNumber == true { return 2 }
        return 0
    }

    private static let single: Set<String> = ["amanha", "tomorrow", "later", "tonight", afterwards]
    private static let phrases: [[String]] = [
        ["mais", "tarde"], ["a", "noite"], ["de", "noite"], ["outro", "dia"], ["outra", "hora"], ["another", "time"],
        ["daqui", "a"], ["semana", "que", "vem"], ["mes", "que", "vem"], ["ano", "que", "vem"], ["proxima", "semana"],
        ["proximo", "mes"], ["next", "week"], ["next", "month"],
    ]
    private static let weekdays: Set<String> = [
        "segunda", "terca", "quarta", "quinta", "sexta", "sabado", "domingo", "monday", "tuesday", "wednesday", "thursday",
        "friday", "saturday", "sunday",
    ]
    private static let units: Set<String> = [
        "minuto", "minutos", "min", "hora", "horas", "dia", "dias", "semana", "semanas", "minute", "minutes", "hour", "hours",
        "day", "days", "week", "weeks",
    ]
    private static let now: Set<String> = ["agora", "ja", "now", "imediatamente", "immediately"]
    /// Verbs whose time is what is booked: "reserva uma mesa amanhã".
    private static let booking: Set<String> = ActionVerbs.forms(["reservar"]).union(["book"])
    private static let contentMarkers: Set<String> = [
        "que", "dizendo", "falando", "perguntando", "avisando", "saying", "that", "asking", "telling",
    ]
    /// Words that make the time belong to a noun, or to a greeting: "de amanhã", "até amanhã", "see you later".
    private static let describing: Set<String> = [
        "de", "do", "da", "of", "for", "pra", "para", "ate", "until", "till", "by", "sobre", "about", "you",
    ]
    private static let around: Set<String> = [
        "so", "somente", "apenas", "only", "but", "la", "pra", "para", "pro", "de", "da", "do", "na", "no", "manha", "tarde",
        "noite", "cedo", "morning", "afternoon", "evening", "feira", "minuto", "minutos", "hora", "horas", "um", "uma", "por", "favor", "please",
    ]
}
