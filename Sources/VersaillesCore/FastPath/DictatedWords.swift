import Foundation

/// What is said after "escreve", "digita", "write" and "type", told apart: the words to write, the place they go to, and what only tells how. That
/// is never typed: "pra ela que eu chego tarde", "isso do lado do total", "…, mas não manda".
enum DictatedWords: Equatable {
    /// In the field that has the focus: where the cursor is, on a line below it, or on one of its own after or before everything.
    enum Place: Equatable { case here, line, end, top }

    /// The words themselves. `at`: the place said before them, with a colon: "no canal: reunião às dez".
    case words(String, at: Place?)
    /// They say what to write and are not it, or name a place that only the screen has: whoever reads it writes them.
    case told

    /// `text`: all that came after the verb. `isWriting`: the verb may ask for something to be written ("escreve"), and not only for the very
    /// words ("digita"). `isPlace`: whether a name is of an application or of a site.
    static func read(_ text: String, isWriting: Bool, isPlace: (String) -> Bool = { _ in false }) -> DictatedWords {
        var said = LiveSpeechTokens(text)
        switch notToSend(said) {
        case let .from(start)?:
            said = LiveSpeechTokens(text[..<said.tokens[start].range.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-–—")))
        case .perhaps?: return .told
        case nil: break
        }
        guard closingQuote(of: said.text) == nil else { return .words(said.text, at: nil) }
        if let colon = colon(in: said), let found = place(before: colon.word, in: said, isPlace: isPlace) {
            guard case let .inTheField(place) = found else { return .told }
            return .words(String(said.text[colon.after...]).trimmingCharacters(in: .whitespaces), at: place)
        }
        return opensWithAPlace(said) || closesWithWhereOrHow(said) || sends(said) || tells(said, isWriting: isWriting) || points(said) ? .told : .words(said.text, at: nil)
    }

    /// Where the quote that opens `text` ends; nil when none does.
    private static func closingQuote(of text: String) -> String.Index? {
        let pairs: [Character: Character] = ["\"": "\"", "'": "'", "\u{201C}": "\u{201D}", "\u{2018}": "\u{2019}", "\u{AB}": "\u{BB}"]
        return text.first.flatMap { pairs[$0] }.map { text.lastIndex(of: $0) ?? text.startIndex }
    }

    /// Whether a comma, a stop or the like comes right before word `index`. A colon says that what follows is the text.
    private static func followsAPause(_ index: Int, in said: LiveSpeechTokens) -> Bool {
        guard index > 0 else { return false }
        let gap = said.text[said.tokens[index - 1].range.upperBound..<said.tokens[index].range.lowerBound]
        return gap.contains(where: ",;.!?\u{2026}-–—".contains) && !gap.contains(":") && gap.last?.isWhitespace == true
    }

    // MARK: - A place, and a colon

    private enum Found { case inTheField(Place), elsewhere }

    /// The first colon that something comes after, but the one of "10:30": the last word before it, and where the rest begins.
    private static func colon(in said: LiveSpeechTokens) -> (word: Int, after: String.Index)? {
        for index in said.tokens.indices.dropLast().prefix(8) {
            let gap = said.text[said.tokens[index].range.upperBound..<said.tokens[index + 1].range.lowerBound]
            guard let colon = gap.firstIndex(of: ":") else { continue }
            let after = said.text.index(after: colon), next = said.text[after]
            return next.isLetter || next.isNumber || next == "/" ? nil : (index, after)
        }
        return nil
    }

    /// "Embaixo", "no canal", "isso aqui", "no assunto": the words up to `last`, when all of them only say where. Nil: they are of the text, as in
    /// "lista: arroz e feijão" and "no sábado: praia".
    private static func place(before last: Int, in said: LiveSpeechTokens, isPlace: (String) -> Bool) -> Found? {
        var rest = said.words[...last]
        // "A seguinte frase", "essa mensagem": the words come next.
        if rest.count > 1, !following.isDisjoint(with: rest),
           rest.allSatisfy({ following.contains($0) || articles.contains($0) || WritingRequest.isText($0) || ["palavra", "palavras", "word", "words"].contains($0) }) { return .inTheField(.here) }
        let opening = introducing.first { rest.starts(with: $0) }?.count ?? 0
        rest = rest.dropFirst(opening).drop { there.contains($0) || ["bem", "logo", "mesmo", "right", "down", "over", "up"].contains($0) }
        guard let first = rest.first else { return .inTheField(.here) }
        if let place = ends(Array(rest)) { return .inTheField(place) }
        if isToSomebody(rest, in: said, isWriting: true) || besides.contains(where: { rest.starts(with: $0) }) { return .elsewhere }
        guard prepositions.contains(first) || ["depois", "antes", "after", "before"].contains(first) else { return nil }
        let name = rest.dropFirst().drop { articles.contains($0) || ["de", "do", "da"].contains($0) }, called = name.joined(separator: " ")
        if fields.contains(called) { return .inTheField(.here) }
        guard let thing = name.first else { return nil }
        if isPlace(called) || name.contains(where: ["linha", "line", "mail"].contains) { return .elsewhere }
        guard whens.isDisjoint(with: rest) else { return nil }
        return OpenMicrophoneFilter.screenThings.contains(thing) || WritingRequest.isText(thing) || FieldTypingRequest.thingsToLookUp.contains(thing)
            || ofAForm.contains(thing) || fields.contains(thing) ? .elsewhere : nil
    }

    /// "No chat tô chegando", "embaixo, ligar pro João": with no colon, nothing but the sense tells where the text begins. "No final, deu certo"
    /// is the text, and so is what says how that place is: "no grupo tem gente nova".
    private static func opensWithAPlace(_ said: LiveSpeechTokens) -> Bool {
        let words = said.words.drop(while: there.contains)
        guard let first = words.first else { return false }
        if let end = words.indices.dropFirst().prefix(4).first(where: { followsAPause($0, in: said) }), !WritingRequest.isOfATextEnd(words[..<end]), ends(Array(words[..<end])) != nil { return true }
        let next = words.dropFirst().first
        // "Embaixo ligar pro João". "Embaixo da mesa" and "below the bridge" are of the text.
        if ["embaixo", "abaixo", "below", "underneath"].contains(first), let next, !["de", "do", "da", "dos", "das", "the", "of"].contains(next) { return !thereIsBelow.contains(next) }
        let name = words.dropFirst().drop(while: articles.contains)
        // "In the chat", "in the message box".
        return prepositions.contains(first) && (1...2).contains {
            name.count > $0 && fields.contains(name.prefix($0).joined(separator: " ")) && !thereIs.contains(name[name.startIndex + $0])
        }
    }

    /// "Oi no chat", "reunião às dez no canal", "bom dia em inglês": said last, it is as much of the order as of the text. "A festa é no canal" and
    /// "te vejo no grupo" are all of it the text, and so is a long one.
    private static func closesWithWhereOrHow(_ said: LiveSpeechTokens) -> Bool {
        guard said.words.count <= 8, let last = said.words.last, chats.contains(last) || WritingRequest.isLanguage(last) else { return false }
        var lead = said.words.dropLast()
        if chats.contains(last), let article = lead.last, articles.contains(article) { lead.removeLast() }
        guard let first = lead.popLast(), chats.contains(last) ? prepositions.contains(first) : ["em", "in"].contains(first), !lead.isEmpty else { return false }
        // "Tô no grupo", "avisei no canal", "manda no chat". In "oi gente no grupo" they are called.
        if chats.contains(last), lead.first == "to" || lead.indices.contains(where: { speaking.contains(lead[$0]) && (lead[$0] != "gente" || lead[..<$0].last == "a") }) || lead.last.map({ $0.hasSuffix("ei") || CalledByName.isVerbOfAnOrder($0) }) == true { return false }
        return !isAVerb(lead.count - 1, in: said)
    }

    /// "Embaixo", "no fim do texto", "em cima", "numa linha nova", when that is all there is.
    private static func ends(_ words: [String]) -> Place? {
        if WritingRequest.atAnEnd(words) == 0 { return words.contains("cima") || WritingRequest.isAtTheTop(words) ? .top : .end }
        if words.count == 1 { return ["acima", "above"].contains(words[0]) ? .top : ["underneath", "beneath"].contains(words[0]) ? .end : nil }
        guard prepositions.contains(words[0]), words.contains(where: ["linha", "line"].contains) else { return nil }
        let which = words.filter { !prepositions.contains($0) && !articles.contains($0) && !["linha", "line", "de", "um", "uma", "an"].contains($0) }
        guard which.count == 1 else { return nil }
        if ["nova", "outra", "seguinte", "proxima", "baixo", "new", "next", "another"].contains(which[0]) { return .line }
        return ["ultima", "last"].contains(which[0]) ? .end : ["primeira", "first"].contains(which[0]) ? .top : nil
    }

    // MARK: - Told, and not dictated

    /// "Que eu chego tarde", "aí que eu topo", "pra ela que…", "dizendo que…", "her that I'm late", "him in the box that…": somebody is told
    /// something, and the words for it are others.
    private static func tells(_ said: LiveSpeechTokens, isWriting: Bool) -> Bool {
        let words = said.words
        if isToSomebody(words.drop(while: there.contains), in: said, isWriting: isWriting) { return true }
        guard let at = words.indices.prefix(10).first(where: { ["que", "that"].contains(words[$0]) || isTelling(words[$0...]) }) else { return false }
        // "Que pena" and "that sounds good" are the words, and so is what a message opens with: "lembrando que amanhã não tem aula".
        guard at > 0 else { return isTelling(words[...]) && !["lembrando", "confirmando", "confirming"].contains(words[0]) || WordsToWrite.withoutThat(said.text) != nil }
        // "Ana, que bom te ver".
        if words[at] == "que", isExclaimed(words[(at + 1)...]) { return false }
        // "Uma resposta curta dizendo que eu topo". "Um cara dizendo que chove" is of the text.
        if at <= 4, isTelling(words[at...]), words[..<at].contains(where: { WritingRequest.isText($0) || ofAForm.contains($0) }) { return true }
        return isOnlyWhereAndToWhom(words[..<at], in: said)
    }

    /// "Que saudade", "que bom te ver": said in those very words. "Que horas são" asks, and "que bom dia" is a greeting that is told.
    private static func isExclaimed(_ rest: ArraySlice<String>) -> Bool {
        rest.first.map(WordsToWrite.exclaimed.subtracting(["dia", "hora", "horas"]).contains) == true && !["dia", "tarde", "noite"].contains(rest.dropFirst().first)
    }

    /// What somebody is told, for when no model is there to put it in other words: "Eu chego tarde" of "pra ela que eu chego tarde".
    static func clause(of text: String) -> String? {
        var said = LiveSpeechTokens(text)
        if case let .from(start)? = notToSend(said) { said = LiveSpeechTokens(said.text(of: 0..<start)) }
        guard tells(said, isWriting: true), let at = said.words.firstIndex(where: ["que", "that"].contains), at + 1 < said.words.count else { return nil }
        return WordsToWrite.withTheSigns(WordsToWrite.capital(said.text(from: at + 1)))
    }

    /// "Dizendo que", "avisando a Ana", "asking if": a verb that tells what the text does. "Falando sério" is said of oneself.
    private static func isTelling(_ words: ArraySlice<String>) -> Bool {
        guard let first = words.first, let next = words.dropFirst().first else { return false }
        return telling.contains(first) || ["falando", "contando", "saying", "telling"].contains(first) && !["serio", "nisso", "nisto", "em", "of"].contains(next)
    }

    /// "Aí", "no chat", "pra minha mãe", "her", "my boss", "him in the box": nothing of a text.
    private static func isOnlyWhereAndToWhom(_ lead: ArraySlice<String>, in said: LiveSpeechTokens) -> Bool {
        var rest = lead
        while let first = rest.first {
            if ends(Array(rest)) != nil { return true }
            if rest.starts(with: ["de", "volta"]) { rest = rest.dropFirst(2); continue }
            if there.contains(first) || whom.contains(first) || ["isso", "isto", "por", "favor", "please", "embaixo", "abaixo", "below"].contains(first) { rest = rest.dropFirst(); continue }
            // To somebody, up to the "que": "para o pessoal da obra que". "Ana disse que vem" and "my friend said that" tell it themselves.
            let saysSo = rest.indices.dropFirst().contains { isAVerb($0, in: said) || shown.contains(said.words[$0]) || CalledByName.isVerbOfAnOrder(said.words[$0]) }
            if isTo(rest) || !saysSo && (["my", "our"].contains(first) && rest.count == 2 || isAName(rest.startIndex, in: said) && rest.count <= 3) { return true }
            let name = rest.dropFirst().drop(while: articles.contains)
            guard prepositions.contains(first), let thing = name.first, fields.contains(thing) || OpenMicrophoneFilter.screenThings.contains(thing) else { return false }
            rest = name.dropFirst().drop { fields.contains($0) || ["de", "texto", "mensagem"].contains($0) }
        }
        return true
    }

    /// "Pra ela", "to him", "pra minha mãe", "pro João": the text is for somebody, who is not of it. "Digita pra Ana" may ask for those very words.
    private static func isToSomebody(_ words: ArraySlice<String>, in said: LiveSpeechTokens, isWriting: Bool) -> Bool {
        guard isTo(words) else { return false }
        let person = words.dropFirst().drop(while: owners.contains)
        guard let first = person.first else { return false }
        // "Pra mim tá bom" and "pra mim tanto faz" are said.
        if ["mim", "me"].contains(first), person.indices.dropFirst().prefix(2).contains(where: { isAVerb($0, in: said) }) { return false }
        if whom.contains(first) { return isWriting || words.count == 2 }
        return isWriting && (OpenMicrophoneFilter.family.contains(first) || isAName(person.startIndex, in: said))
    }

    /// "Pra", "to", and the "à" of "à minha mãe". "Para de chorar", "pra semana que vem" and "to be" are the words.
    private static func isTo(_ words: ArraySlice<String>) -> Bool {
        guard let first = words.first, let next = words.dropFirst().first else { return false }
        if ["pra", "para", "pro", "pros", "pras", "to"].contains(first) { return !["de", "be", "do"].contains(next) && !whens.contains(next) }
        return ["a", "ao", "aos"].contains(first) && (whom.contains(next) || ["minha", "meu", "nossa", "nosso"].contains(next))
    }

    private static func isAName(_ index: Int, in said: LiveSpeechTokens) -> Bool {
        let token = said.tokens[index]
        return token.word.count > 1 && said.text[token.range].first?.isUppercase == true && !whens.contains(token.word)
    }

    // MARK: - Pointed at

    /// "Isso do lado do total", "essa conta", "o valor", "the total", "aquilo que eu falei": where the text is, and not the text. With a verb after
    /// them they are dictated: "isso não dá", "o valor subiu".
    private static func points(_ said: LiveSpeechTokens) -> Bool {
        var end = said.tokens.count
        while end > 1, ["por", "favor", "please", "agora", "now"].contains(said.words[end - 1]) { end -= 1 }
        let words = said.words[..<end]
        guard let first = words.first else { return false }
        // "Aqui o valor da luz".
        if there.contains(first), words.count > 1 { return points(LiveSpeechTokens(said.text(from: 1))) }
        // "O que eu copiei", "what I said"; "o que você quer jantar" and "what we need is time" are the words.
        for opening in [["o", "que"], ["aquele", "que"], ["aquela", "que"], ["what"]] where words.starts(with: opening) {
            return said.text.last != "?" && whereItWasShown(words, in: said) != nil
        }
        let isThis = ["this", "that"].contains(first) && (words.count == 1 || prepositions.contains(words[1]) || besides.contains { words.dropFirst().starts(with: $0) })
        if ["isso", "isto", "aquilo", "it"].contains(first) || isThis { return isOnlyWhich(words.dropFirst(), in: said) }
        // "Esta conta" is pointed at, and "está bom" is said.
        if demonstratives.contains(first), !isAVerb(0, in: said) { return isOnlyWhich(words.dropFirst(2), in: said) }
        // "Today's date", "the client's name". "It's text" is said.
        if let of = words.firstIndex(of: "s"), of + 2 == words.count, (1...3).contains(of), !["it", "that", "he", "she", "what", "who", "there", "here"].contains(words[of - 1]),
           toLookUp.contains(words[of + 1]) || FieldTypingRequest.thingsToLookUp.contains(words[of + 1]) { return true }
        guard words.count > 1, owners.contains(first) else { return false }
        // "A mesma coisa embaixo".
        if ["mesma", "same"].contains(words[1]), words.count > 2, ["coisa", "thing"].contains(words[2]) { return isOnlyWhich(words.dropFirst(3), in: said) }
        // "A frase que eu falei", "the link I copied", and not "minha irmã disse que vem".
        if words.count <= 8, let at = whereItWasShown(words[2...], in: said), words[2..<at].contains(where: ["que", "that", "i", "you", "he", "she"].contains) { return true }
        if words.dropFirst().starts(with: ["e", "mail"]) { return isOnlyWhich(words.dropFirst(3), in: said) }
        return (toLookUp.contains(words[1]) || FieldTypingRequest.thingsToLookUp.subtracting(["e", "que"]).contains(words[1])) && isOnlyWhich(words.dropFirst(2), in: said)
    }

    /// "Falei", "copied", "na tela": the word that says the thing was said, sent or is on the screen, when nothing is told of it after.
    private static func whereItWasShown(_ words: ArraySlice<String>, in said: LiveSpeechTokens) -> Int? {
        words.firstIndex(where: shown.contains).flatMap { at in words[(at + 1)...].indices.contains { isAVerb($0, in: said) } ? nil : at }
    }

    /// Whether `rest`, after the thing that is pointed at, only says which one it is or where to put it. "Esse fim de semana a gente se vê" goes on.
    private static func isOnlyWhich(_ rest: ArraySlice<String>, in said: LiveSpeechTokens) -> Bool {
        guard let next = rest.first else { return true }
        // "O link que você mandou não abre" is said of it.
        if ["que", "that"].contains(next) { return !rest.contains(where: shown.contains) || whereItWasShown(rest, in: said) != nil }
        guard !rest.indices.contains(where: { isAVerb($0, in: said) || speaking.contains(said.words[$0]) }) else { return false }
        return ["de", "do", "da", "dos", "das", "of", "dele", "dela", "deles", "delas", "ao", "from"].contains(next) || prepositions.contains(next) || there.contains(next)
            || besides.contains { rest.starts(with: $0) } || rest.count == 1 && ["total", "final", "inteiro", "inteira", "todo", "toda", "certo", "certa", "one", "amount"].contains(next)
    }

    /// One that a short sentence about something has. "É" is not the "e" that joins, nor "dá" the "da" of "o total da conta".
    private static func isAVerb(_ index: Int, in said: LiveSpeechTokens) -> Bool {
        let word = said.words[index], written = said.text[said.tokens[index].range]
        if ["e", "da", "esta"].contains(word) { return ["é", "dá", "está"].contains(written.lowercased()) }
        return (verbs.contains(word) || CalledByName.isPast(word)) && written.first?.isUppercase == false
    }

    // MARK: - What to do with it

    private enum End { case from(Int), perhaps }

    /// Where "…, não manda", "mas segura", "sem enviar" and "but don't send it" begin: an order that only keeps the text from being sent, with
    /// nothing after it. `perhaps`: more is said after it, or it may be told to somebody: "…, não precisa mandar".
    private static func notToSend(_ said: LiveSpeechTokens) -> End? {
        let words = said.words, closing = closingQuote(of: said.text)
        for start in words.indices.dropFirst() {
            // What is between quotes is the text.
            if let closing, said.tokens[start].range.lowerBound < closing { continue }
            var rest = words[start...].drop { ["mas", "porem", "so", "e", "but", "and", "just"].contains($0) }
            if rest.first == "que", rest.startIndex > start, words[rest.startIndex - 1] == "so" { rest = rest.dropFirst() }
            let isJoined = rest.startIndex > start, isBut = words[start..<rest.startIndex].contains { ["mas", "porem", "que", "but"].contains($0) }
            // "Deixa sem enviar", "leave it without sending".
            if let verb = rest.first, holding.contains(verb), let without = rest.prefix(4).firstIndex(where: ["sem", "without"].contains) { rest = rest[without...] }
            let isWithout = ["sem", "without"].contains(rest.first)
            guard isJoined || closing != nil || followsAPause(start, in: said) || isWithout else { continue }
            let isNot = isWithout || ["nao", "nunca", "dont"].contains(rest.first), isNotInTwo = [["don", "t"], ["do", "not"]].contains { rest.starts(with: $0) }
            guard isNot || isNotInTwo else {
                // "Mas segura". With no "mas" it may be what somebody is told: "tô indo, espera"; and "mas espera", "mas deixa" always may.
                guard isBut, let verb = rest.first, ["segura", "segure", "hold"].contains(verb) else { continue }
                return isNothingMore(rest.dropFirst(), in: said) ? .from(start) : .perhaps
            }
            rest = rest.dropFirst(isNot ? 1 : 2)
            let asked = rest.prefix { ["precisa", "precisava", "e", "era", "pra", "para", "quero", "que", "need", "want", "to", "you", "have"].contains($0) }
            rest = rest.dropFirst(asked.count).drop { ["me", "se", "o", "a", "ja", "da", "go", "and", "hit", "press", "click", "clica", "aperta", "em", "no", "on"].contains($0) }
            guard let verb = rest.first, sending.contains(verb) else { continue }
            if isNothingMore(rest.dropFirst(), in: said) { return asked.isEmpty ? .from(start) : .perhaps }
            return isWithout ? nil : .perhaps
        }
        return nil
    }

    /// "… e manda", "…, envia pra ela", "and send it": it is to be sent too, which is more than writing.
    private static func sends(_ said: LiveSpeechTokens) -> Bool {
        let words = said.words
        guard let verb = words.lastIndex(where: { ["manda", "mande", "envia", "envie", "send", "publica", "posta"].contains($0) }), verb > 0,
              followsAPause(verb, in: said) || verb > 1 && ["e", "and", "depois", "then"].contains(words[verb - 1]) else { return false }
        return isNothingMore(words[(verb + 1)...], in: said)
    }

    /// Whether `rest`, after an order to send or not to, adds nothing to it: "ainda", "isso pra ela", "it to anyone yet", "a mensagem".
    private static func isNothingMore(_ rest: ArraySlice<String>, in said: LiveSpeechTokens) -> Bool {
        var rest = rest
        while let next = rest.first {
            let after = rest.dropFirst()
            if closings.contains(next) { rest = after; continue }
            if ["o", "a", "the", "essa", "esse", "this"].contains(next), let thing = after.first, ["mensagem", "message", "email", "texto", "text", "resposta", "reply", "comentario", "post"].contains(thing) {
                rest = after.dropFirst()
            } else if ["pra", "para", "a", "to"].contains(next), let person = after.first, ["ninguem", "anyone", "anybody"].contains(person) {
                rest = after.dropFirst()
            } else {
                return isToSomebody(rest, in: said, isWriting: true) && rest.count <= 4
            }
        }
        return true
    }

    // MARK: - Words

    private static let there: Set<String> = ["aqui", "ai", "ali", "la", "here", "there", "back"]
    private static let introducing: [[String]] = [["isso"], ["isto"], ["o", "seguinte"], ["assim"], ["this"], ["that"], ["it"], ["the", "following"]]
    private static let following: Set<String> = ["seguinte", "seguintes", "following", "esse", "essa", "este", "esta", "this"]
    /// After a place, what says how it is there: "no grupo tem gente nova", "abaixo segue a lista".
    private static let thereIs: Set<String> = ["tem", "tinha", "ha", "has", "there"]
    private static let thereIsBelow = thereIs.union(["segue", "seguem", "vai", "vao", "ta", "esta", "estao", "assinado", "assinados", "is", "are"])
    private static let articles: Set<String> = ["o", "a", "os", "as", "the"]
    private static let owners: Set<String> = ["o", "a", "os", "as", "meu", "minha", "nosso", "nossa", "seu", "sua", "the", "my", "our", "your"]
    private static let demonstratives: Set<String> = [
        "esse", "essa", "esses", "essas", "este", "esta", "estes", "estas", "aquele", "aquela", "aqueles", "aquelas", "this", "that", "these", "those",
    ]
    private static let prepositions: Set<String> = [
        "em", "no", "na", "nos", "nas", "num", "numa", "nesse", "nessa", "neste", "nesta", "naquele", "naquela", "in", "into", "on", "at", "inside",
    ]
    private static let chats: Set<String> = ["canal", "chat", "conversa", "grupo", "thread", "channel", "conversation", "group"]
    /// What has the focus while somebody writes to others.
    private static let fields = chats.union([
        "campo", "caixa", "caixa de texto", "campo de texto", "caixa de mensagem", "campo de mensagem",
        "field", "box", "text box", "text field", "message box", "message field", "chat box",
    ])
    /// Beside something that only the screen has.
    private static let besides: [[String]] = [
        ["do", "lado"], ["ao", "lado"], ["embaixo"], ["abaixo"], ["acima"], ["em", "cima"], ["dentro"], ["perto"], ["junto"], ["entre", "o"], ["entre", "a"],
        ["next", "to"], ["beside"], ["below"], ["above"], ["under"], ["between", "the"], ["near"],
    ]
    private static let ofAForm: Set<String> = [
        "assunto", "corpo", "cabecalho", "rodape", "descricao", "comentario", "observacao", "observacoes", "resposta", "bio", "perfil", "subject", "body", "header", "footer", "description", "comment",
        "reply", "answer", "profile",
    ]
    private static let whens: Set<String> = SearchSites.days.union([
        "segunda", "terca", "quarta", "quinta", "sexta", "sabado", "domingo", "dia", "manha", "tarde", "noite", "semana", "mes", "ano", "hora", "hoje", "amanha", "janeiro", "fevereiro",
        "marco", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro", "natal", "day", "morning", "afternoon", "evening", "night", "week", "weekend",
        "month", "year",
    ])
    private static let whom: Set<String> = ["ela", "ele", "elas", "eles", "mim", "todos", "her", "him", "them", "me", "us", "everyone", "everybody"]
    private static let telling: Set<String> = [
        "dizendo", "avisando", "pedindo", "perguntando", "explicando", "respondendo", "confirmando", "agradecendo", "lembrando", "informando", "convidando", "desejando", "parabenizando",
        "asking", "explaining", "replying", "confirming", "thanking", "reminding", "informing", "inviting", "wishing", "congratulating",
    ]
    /// Who speaks and whom they speak to: with one of them it is a sentence of its own.
    private static let speaking: Set<String> = ["eu", "gente", "voce", "me", "te", "se", "i", "you", "we"]
    private static let shown: Set<String> = [
        "falei", "disse", "copiei", "selecionei", "mandou", "mandei", "falou", "aparece", "tela", "escrito", "escrita", "selecionado", "selecionada", "copiado", "copiada",
        "said", "copied", "selected", "sent", "screen", "written",
    ]
    private static let toLookUp: Set<String> = [
        "total", "subtotal", "preco", "soma", "saldo", "quantia", "quantidade", "resposta", "media", "horario", "hora", "time", "price", "sum", "amount", "balance", "answer", "average", "quantity",
    ]
    private static let verbs: Set<String> = [
        "eh", "era", "foi", "sao", "ta", "tava", "estava", "tao", "estao", "nao", "vai", "vem", "tem", "deu", "fica", "ficou", "subiu", "caiu", "mudou", "venceu", "vence", "chegou", "acabou",
        "faz", "fez", "pode", "precisa", "parece", "is", "are", "was", "were", "s", "isn", "not", "will", "has", "had", "looks", "sounds", "works", "went", "changed", "can", "does", "means",
    ]
    private static let sending = ActionVerbs.forms(["enviar", "mandar", "publicar", "postar", "disparar"]).union([
        "enviando", "mandando", "publicando", "postando", "enter", "return", "send", "sending", "post", "posting", "publish", "publishing", "submit", "submitting",
    ])
    private static let holding: Set<String> = ["segura", "segure", "espera", "espere", "aguarda", "aguarde", "deixa", "deixe", "hold", "wait", "leave", "keep"]
    /// After the order, what adds nothing to it.
    private static let closings: Set<String> = [
        "ainda", "agora", "isso", "isto", "nada", "por", "enquanto", "ta", "viu", "hein", "ok", "favor", "please", "yet", "it", "that", "anything", "for", "now", "just", "off", "la", "ai",
        "ali", "aqui", "there", "here", "mesmo", "antes", "primeiro", "first", "logo", "um", "pouco",
    ]
}
