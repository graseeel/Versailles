import Foundation

/// A request as people say it, put back as the grammar reads it: the sounds of somebody thinking are taken from its start
/// ("ó, abre o YouTube", "let me see, go back"), and what the recognizer wrote for a verb and the article after it is
/// written as the order it was ("Resumo que está escrito nesta página" is "Resume o que está…", "Ele cria uma nota" was
/// "É… cria uma nota", "A nota comprar leite" is "Anota comprar leite").
///
/// Closed classes of words and forms of verbs, never sentences. It only proposes: words that ask for nothing on the screen
/// are left as they were. A verb with a consequence (send, delete, buy, pay, quit) is never written for another word, nor
/// read as an order after "ele"; after a sound it is the one the person said, and only when they called. Closing after a
/// sound also counts in the window, for a tab or for what the grammar knows by its name.
enum SaidRequest {
    struct Reading: Hashable {
        var text: String
        /// The words alone show it: an order, about something on a screen. Otherwise it counts only when the grammar reads
        /// the whole of it as one order.
        var isCertain: Bool
    }

    /// `called`: the person called the assistant for these words. With no call, what somebody tells about their day
    /// ("leio o e-mail depois") is left alone, and nothing is closed. `pastToo`: "leu o texto" may be "lê o texto"; not
    /// right after the name, where the past tells about it.
    static func reading(_ text: String, called: Bool, pastToo: Bool = false) -> Reading? {
        guard mayOpen(text) else { return nil }
        let all = LiveSpeechTokens(text).tokens
        let start = hesitation(all)
        let tokens = all[start...]
        if let note = noted(tokens, in: text, called: called) { return note }
        if let asked = unmarked(tokens, in: text, called: called) ?? conjugated(tokens, in: text, called: called, pastToo: pastToo) { return asked }
        guard start > 0, called || !withConsequence.contains(tokens[start].word) && !isOfAWindow(tokens) else { return nil }
        let rest = String(text[tokens[start].range.lowerBound...])
        let isOrder = CalledByName.opensWithAnOrder(rest)
        return Reading(text: rest, isCertain: isOrder && (called || !closes(tokens[start].word) && namesTheScreen(tokens.dropFirst())))
    }

    /// Whether the first word is one of those read here. Most sentences start with none, and nothing else of them is read.
    static func mayOpen(_ text: String) -> Bool {
        let opening = text.drop { !$0.isLetter && !$0.isNumber }.prefix { $0.isLetter || $0.isNumber }
        guard !opening.isEmpty, opening.count <= longest else { return false }
        return openings.contains(opening.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil))
    }

    private static let openings: Set<String> = sounds.union(subjects).union(present.keys).union(past.keys).union(thinking.map { $0[0] })
        .union(taking.map { $0.heard[0] })
    private static let longest = openings.map(\.count).max() ?? 0

    static func closes(_ verb: String) -> Bool { ActionVerbs.close.contains(verb) }
    static let tabs: Set<String> = ["aba", "abas", "tab", "tabs"]

    // MARK: - Thinking aloud

    /// How many words at the start are only somebody thinking, each with a pause after it: "ó,", "deixa eu ver,". With no
    /// pause they are part of the sentence ("deixa eu ver o vídeo").
    private static func hesitation(_ tokens: [LiveSpeechToken]) -> Int {
        var start = 0
        while start < tokens.count {
            let rest = tokens[start...]
            let length = thinking.first { rest.map(\.word).starts(with: $0) }?.count ?? (sounds.contains(tokens[start].word) ? 1 : 0)
            guard length > 0, start + length < tokens.count, tokens[start + length - 1].punctuationAfter,
                  !tokens[start..<(start + length - 1)].contains(where: \.punctuationAfter) else { break }
            start += length
        }
        return start
    }

    /// As the recognizer writes them; "1" is "um".
    private static let sounds: Set<String> = [
        "o", "oh", "ah", "a", "ha", "an", "am", "ahn", "ham", "hum", "hm", "hmm", "um", "1", "uh", "uhm", "umm", "er", "erm", "eh", "e",
    ]
    private static let thinking: [[String]] = [
        ["deixa", "eu", "ver"], ["deixa", "eu", "pensar"], ["deixa", "ver"], ["let", "me", "see"], ["let", "me", "think"], ["let", "s", "see"],
    ]

    // MARK: - Words to keep

    /// How a request to keep some words is heard, and how it is written. "Anota" alone is right already: only the colon after
    /// it is missing.
    private static let taking: [(heard: [String], written: String?)] = [
        (["a", "nota"], "Anota"), (["a", "note"], "Anote"), (["a", "noti"], "Anote"), (["anota"], nil), (["anote"], nil), (["toma", "nota"], nil),
        (["take", "a", "note"], nil), (["make", "a", "note"], nil),
    ]

    /// "A nota comprar leite", "A nota da minha lista de compras, comprar leite": "anota", what may stand between, and the
    /// words to keep, which open with what is to be done, or come after the list they go to. The recognizer writes a comma
    /// for the colon people say, and with it "anota, comprar leite" would read as an order to buy: the colon is put back.
    ///
    /// "A nota da prova saiu", "a nota do João", "a nota de 100 reais": a noun, and what is told of it.
    private static func noted(_ tokens: ArraySlice<LiveSpeechToken>, in text: String, called: Bool) -> Reading? {
        let words = tokens.map(\.word), tokens = Array(tokens)
        guard let opening = taking.first(where: { words.starts(with: $0.heard) }) else { return nil }
        let isMisheard = opening.written != nil
        // "À nota" is no article.
        if isMisheard, tokens[0].punctuationAfter || text[tokens[0].range].lowercased() != "a" || text.contains("?") { return nil }
        var index = opening.heard.count
        while index < words.count {
            if ["pra", "para"].contains(words[index]), index + 1 < words.count, words[index + 1] == "mim" { index += 2 } else if ["ai", "aqui"].contains(words[index]) {
                index += 1
            } else { break }
        }
        var order = opening.written ?? String(text[tokens[0].range.lowerBound..<tokens[opening.heard.count - 1].range.upperBound])
        if opening.heard.count < index { order += " " + written(of: tokens[opening.heard.count..<index], in: text) }
        let list = endOfList(tokens, from: index)
        var isToDo = false
        if let list {
            // People get grades for lists, and talk about them: with no call, "da lista de exercícios, …" is no place to write.
            isToDo = called || words[index].hasPrefix("n") || tokens[index..<list].contains { toDo.contains($0.word) }
            // "Da minha lista" is "na minha lista": where they go.
            order += (words[index].hasSuffix("o") ? " no " : " na ") + written(of: tokens[(index + 1)..<list], in: text)
            index = list
        }
        guard index < words.count else { return nil }
        let isPaused = tokens[index - 1].punctuationAfter, kept = tokens[index...], first = words[index]
        guard isMisheard || isPaused else { return nil }
        // "A nota que eu escrevi hoje, apaga" is one that exists.
        if isMisheard, asksForTheNote(kept) { return nil }
        // "…, preciso dela": whatever comes after the pause is of that note.
        if isMisheard, first == "que", kept.dropLast().contains(where: \.punctuationAfter) { return nil }
        let rest = String(text[kept[index].range.lowerBound...])
        func reading() -> Reading { Reading(text: order + (isPaused ? ": " : " ") + rest, isCertain: true) }
        if !isMisheard { return list != nil || opening.heard.contains("a") || isInfinitive(first) ? reading() : nil }
        if called {
            if isInfinitive(first) || text[kept[index].range].lowercased() == "pôr" { return reading() }
            if kept.count == 1, ["isso", "isto"].contains(first) { return reading() }
            // "A nota que a professora deu" is one, too: only when the assistant was called.
            if !isPaused, first == "que" { return reading() }
        }
        guard !tellsOfTheNote(kept, in: text) else { return nil }
        // Any verb may be said of a note: "a nota vencer amanhã", "a nota tocar mais forte". Nobody says these of one.
        if !called, tasks.contains(first), !kept.contains(where: { judging.contains($0.word) || text[$0.range].lowercased() == "dá" }) { return reading() }
        // "A nota da lista de exercícios, oito e meio" is a grade.
        if isToDo, isPaused, called || !determiners.contains(first) && !OpenMicrophoneFilter.vocatives.contains(first), !kept.allSatisfy({ $0.word.first?.isNumber == true || ["e", "meio", "ponto", "virgula"].contains($0.word) }) { return reading() }
        return called && !isPaused && list == nil && ["o", "os", "um", "uma"].contains(first) && !words[index...].starts(with: ["um", "pouco"]) ? reading() : nil
    }

    /// An order for the note itself, after a pause or at the end: "…, abre", "…, resume pra mim", "… encontra ela".
    private static func asksForTheNote(_ tokens: ArraySlice<LiveSpeechToken>) -> Bool {
        let last = tokens.last { !["pra", "para", "mim", "ai", "ela", "por", "favor", "agora"].contains($0.word) }
        if let last, toANote.contains(last.word) { return true }
        return tokens.indices.dropFirst().contains { index in
            guard tokens[index - 1].punctuationAfter else { return false }
            return toANote.contains(tokens[index].word) || ofANote.contains(tokens[index].word) || tokens[index].word == "me" && index + 1 < tokens.endIndex && toANote.contains(tokens[index + 1].word)
        }
    }

    /// The same, and what is asked about it, which are also words of what is written down ("comprar uma muda"): only after a pause.
    private static let ofANote: Set<String> = [
        "risca", "risque", "marca", "marque", "muda", "mude", "cade", "quero", "queria", "onde",
    ]
    /// What people ask to be done with a note that exists.
    private static let toANote: Set<String> = [
        "abre", "abra", "apaga", "apague", "exclui", "exclua", "deleta", "delete", "resume", "resuma", "procura", "procure", "encontra", "encontre",
        "acha", "ache", "mostra", "mostre", "le", "leia", "traduz", "traduza", "edita", "edite", "corrige", "corrija", "copia", "copie",
        "fecha", "feche", "manda", "mande", "envia", "envie", "compartilha", "compartilhe", "imprime", "imprima", "renomeia", "renomeie",
    ]

    private static func written(of tokens: ArraySlice<LiveSpeechToken>, in text: String) -> String {
        guard let first = tokens.first, let last = tokens.last else { return "" }
        return String(text[first.range.lowerBound..<last.range.upperBound])
    }

    /// Where "na minha lista de compras" ends, from its preposition: at the pause after it, or at what is to be done.
    private static func endOfList(_ tokens: [LiveSpeechToken], from start: Int) -> Int? {
        guard start < tokens.count, ["na", "no", "da", "do"].contains(tokens[start].word) else { return nil }
        var index = start + 1
        while index < tokens.count, ["minha", "nossa", "a", "essa", "esta"].contains(tokens[index].word) { index += 1 }
        guard index < tokens.count, tokens[index].word == "lista" else { return nil }
        index += 1
        guard index < tokens.count, !tokens[index - 1].punctuationAfter, !isInfinitive(tokens[index].word) else { return index }
        guard ["de", "do", "da", "dos", "das"].contains(tokens[index].word) else { return nil }
        for end in (index + 2)..<max(index + 3, min(tokens.count, index + 6)) where end < tokens.count {
            if tokens[end - 1].punctuationAfter || isInfinitive(tokens[end].word) { return end }
        }
        return nil
    }

    /// "Comprar", "ligar", "ir": what is to be done, in Portuguese.
    private static func isInfinitive(_ word: String) -> Bool {
        ["ir", "ler", "ver", "dar"].contains(word)
            || word.count > 3 && ["ar", "er", "ir"].contains(where: word.hasSuffix) && !notInfinitive.contains(word)
    }

    static let notInfinitive: Set<String> = [
        "escolar", "regular", "popular", "particular", "similar", "familiar", "singular", "preliminar", "militar", "auxiliar", "lugar", "celular",
        "mulher", "qualquer", "talher", "super", "circular", "after", "over", "under", "other", "another", "paper", "never", "ever", "number", "teacher",
        "remember", "later", "dinner", "letter", "order", "answer", "either", "rather", "water", "whatever", "together",
    ]
    /// What people write down to do, and no note does.
    private static let tasks: Set<String> = [
        "comprar", "ligar", "pagar", "buscar", "pegar", "levar", "trazer", "marcar", "agendar", "reservar", "lembrar", "responder", "estudar", "renovar",
        "consertar", "arrumar", "limpar", "lavar", "devolver", "telefonar",
    ]
    /// What is said of it after that: "a nota comprar tempo ajuda".
    private static let judging: Set<String> = [
        "complica", "resolve", "ajuda", "atrapalha", "irrita", "basta", "facilita", "piora", "melhora", "muda", "demora", "custa", "adianta", "funciona",
        "acontece", "parece", "precisa", "pode", "deve", "quer", "faz", "vale", "depende", "estraga", "vem", "sai", "cai", "sobe", "fica", "cansa",
        "compensa", "preocupa", "importa", "interessa", "garante", "salva", "some", "nao",
    ]
    /// The lists things are added to.
    private static let toDo: Set<String> = ["compras", "mercado", "supermercado", "feira", "tarefas", "afazeres", "pendencias", "desejos"]

    /// A verb that says something of it: "saiu", "está", "foi", "é".
    private static func tellsOfTheNote(_ tokens: ArraySlice<LiveSpeechToken>, in text: String) -> Bool {
        tokens.contains { token in
            states.contains(token.word) || text[token.range].lowercased() == "é" || ["sera", "seria", "vai", "vao", "tem", "tinha", "cade"].contains(token.word)
                || token.word != "pneu" && CalledByName.isPast(token.word)
        }
    }

    // MARK: - A subject nobody said

    private static let subjects: Set<String> = ["ele", "ela", "eu"]

    /// "Ele abre o YouTube": the sound before the order was written as its subject. Told of somebody, the sentence goes on
    /// with when, why or whom, or is about something that is on no screen. "É…" is heard as "ele", never as "ela" or "eu":
    /// those need the call.
    private static func unmarked(_ tokens: ArraySlice<LiveSpeechToken>, in text: String, called: Bool) -> Reading? {
        guard tokens.count > 2, let subject = tokens.first, subjects.contains(subject.word), !text.contains("?") else { return nil }
        let rest = tokens.dropFirst(), verb = rest[rest.startIndex]
        guard CalledByName.imperatives.contains(verb.word), !withConsequence.contains(verb.word),
              called || subject.word == "ele" && !closes(verb.word) && !isTold(verb.word, of: rest.dropFirst()), !tells(rest, in: text)
        else { return nil }
        let order = String(text[verb.range.lowerBound...])
        return Reading(text: order, isCertain: called && CalledByName.opensWithAnOrder(order) && namesTheScreen(rest.dropFirst()))
    }

    /// Said of what somebody did as much as asked for, short as it is: "ele pausa a música", "ele cria a apresentação". What
    /// is asked for is a new one of something: "cria uma nova nota".
    private static func isTold(_ verb: String, of rest: ArraySlice<LiveSpeechToken>) -> Bool {
        if ["cria", "crie", "create"].contains(verb) { return !["um", "uma"].contains(rest.first?.word) }
        return keeping.contains(verb) || playing.contains(verb)
    }
    private static let keeping: Set<String> = ["salva", "salve", "save", "seleciona", "selecione", "select"]
    private static let playing: Set<String> = ["pausa", "pause", "despausa", "despause", "toca", "toque", "play", "continua", "continue", "para", "pare", "stop",
                                               "pula", "pule", "skip"]

    // MARK: - An order written as what somebody does

    private static func conjugated(_ tokens: ArraySlice<LiveSpeechToken>, in text: String, called: Bool, pastToo: Bool) -> Reading? {
        guard let verb = tokens.first, !verb.punctuationAfter, let next = tokens.dropFirst().first, !text.contains("?") else { return nil }
        let isPast = present[verb.word] == nil
        let isNamed = determiners.contains(next.word) || !isPast && onScreen.contains(next.word)
        guard let order = present[verb.word] ?? (pastToo ? past[verb.word] : nil) else { return nil }
        let rest = tokens.dropFirst()
        if goesOnAboutSomethingElse(rest, in: text) { return nil }
        if !called, keeping.contains(order) || order == "cria" && isTold(order, of: rest) { return nil }
        let lostItsArticle = next.word == "que" && saysWhereItIs(rest.dropFirst(), in: text)
        // "Resumo da ópera" is a noun; "leu que ela vem" goes on otherwise.
        guard lostItsArticle || isNamed || order == "abre" && !joining.contains(next.word) else { return nil }
        // What was read may be asked for; what was done to the player is told.
        if isPast, !lostItsArticle, !onlyRead.contains(order) { return nil }
        // People also say what they do with things of the screen ("copio a lista de compras"): with no call, nothing else may
        // be named, but for what is opened, which the grammar has to know by its whole name.
        guard called || (lostItsArticle || order == "abre" ? !tells(rest, in: text) : isOnlyAboutTheScreen(rest)) else { return nil }
        let isCapital = text[verb.range].first?.isUppercase == true
        let written = (isCapital ? order.prefix(1).uppercased() + order.dropFirst() : order) + (lostItsArticle ? " o" : "")
        return Reading(text: written + text[verb.range.upperBound...],
                       isCertain: lostItsArticle ? namesTheScreen(rest) || rest.contains { shown.contains($0.word) }
                           : isNamed && namesTheScreen(rest) && (called || isOnlyAboutTheScreen(rest)))
    }

    /// "Pauso o vídeo e a tela fica preta, por quê": what the person does, what comes of it, and a question. "Resumo o texto e
    /// a tabela" and "resumo a página e copia" are still requests.
    private static func goesOnAboutSomethingElse(_ tokens: ArraySlice<LiveSpeechToken>, in text: String) -> Bool {
        if tokens.suffix(2).map(\.word) == ["por", "que"] { return true }
        return tokens.indices.dropLast().contains { index in
            let next = tokens[index + 1], after = tokens[(index + 1)...]
            if tokens[index].punctuationAfter, asking.contains(next.word) || after.prefix(2).map(\.word) == ["o", "que"]
                || after.prefix(2).map(\.word) == ["por", "que"] { return true }
            if tokens[index].word == "mas" { return true }
            guard text[tokens[index].range].lowercased() == "e", !CalledByName.imperatives.contains(next.word), present[next.word] == nil else { return false }
            let end = after.firstIndex(where: \.punctuationAfter) ?? after.endIndex - 1
            return !isOnlyAboutTheScreen(after[...end])
        }
    }
    private static let asking: Set<String> = ["porque", "como", "qual", "quando", "cade", "onde"]

    /// "(que) está escrito nesta página", "(que) tem na tela": what is somewhere, and nothing said of it after.
    private static func saysWhereItIs(_ tokens: ArraySlice<LiveSpeechToken>, in text: String) -> Bool {
        guard let verb = tokens.first, let next = tokens.dropFirst().first, ["esta", "ta", "tem"].contains(verb.word) else { return false }
        guard shown.contains(next.word) || ["na", "no", "nas", "nos", "em", "nesta", "neste", "nessa", "nesse", "aqui", "ai"].contains(next.word)
        else { return false }
        return !tokens.dropFirst().contains { states.contains($0.word) || text[$0.range].lowercased() == "é" }
    }

    private static let shown: Set<String> = ["escrito", "escrita", "selecionado", "aparecendo"]
    private static let states: Set<String> = ["esta", "ta", "foi", "era", "ficou", "sao", "eram", "veio", "sumiu"]
    private static let determiners: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "este", "esta", "esse", "essa", "estes", "estas", "esses", "essas", "isso", "isto",
    ]
    private static let joining: Set<String> = ["de", "do", "da", "dos", "das", "e", "que", "em", "no", "na", "mao", "para", "pra", "com"]
    private static let onlyRead: Set<String> = ["lê", "resume", "traduz", "explica"]

    /// What the recognizer writes for an order with "o" after it, and the order. Only verbs that show, read or move what is
    /// on the screen: none sends, deletes, pays, closes or types. Left out: "baixo", which is where the volume goes
    /// too, and what people do all day ("toco uma música", "organizo a reunião", "busco o documento").
    private static let forms: [(present: String, past: String, order: String)] = {
        let first = ["aumentar", "avancar", "colocar", "copiar", "criar", "explicar", "listar", "maximizar", "minimizar", "mostrar",
                     "pausar", "pesquisar", "procurar", "pular", "recarregar", "rolar", "salvar", "selecionar", "silenciar", "verificar"].map { verb in
            let stem = String(verb.dropLast(2))
            return (stem + "o", stem + "ou", stem + "a")
        }
        return first + [
            ("abro", "abriu", "abre"), ("resumo", "resumiu", "resume"), ("traduzo", "traduziu", "traduz"), ("leio", "leu", "lê"),
            ("corrijo", "corrigiu", "corrige"), ("desco", "desceu", "desce"), ("subo", "subiu", "sobe"), ("diminuo", "diminuiu", "diminui"),
        ]
    }()
    static let present = Dictionary(uniqueKeysWithValues: forms.map { ($0.present, $0.order) })
    static let past = Dictionary(uniqueKeysWithValues: forms.map { ($0.past, $0.order) })

    // MARK: - Somebody telling

    private static let onScreen = OpenMicrophoneFilter.screenThings.union(["anuncio", "anuncios", "ad", "ads"])

    private static func namesTheScreen(_ tokens: ArraySlice<LiveSpeechToken>) -> Bool {
        tokens.contains { onScreen.contains($0.word) }
    }

    /// Of the house as much as of the screen: "abro a janela".
    private static let alsoInTheRoom: Set<String> = ["janela", "janelas", "window", "windows"]

    private static func isOfAWindow(_ tokens: ArraySlice<LiveSpeechToken>) -> Bool {
        let verb = tokens[tokens.startIndex].word
        return (["abre", "abra", "open"].contains(verb) || closes(verb)) && tokens.contains { alsoInTheRoom.contains($0.word) }
    }

    /// Every word is a thing of the screen, or says which one or where on it: "o texto da página para inglês".
    private static func isOnlyAboutTheScreen(_ tokens: ArraySlice<LiveSpeechToken>) -> Bool {
        tokens.allSatisfy { token in
            let word = token.word
            guard !alsoInTheRoom.contains(word), !meetings.contains(word) else { return false }
            return onScreen.contains(word) || determiners.contains(word) || places.contains(word) || which.contains(word)
        } && !tokens.dropLast().contains(where: \.punctuationAfter)
    }

    /// On the calendar, and where people show and read things to each other.
    private static let meetings: Set<String> = ["reuniao", "meeting", "evento", "event"]
    private static let which: Set<String> = [
        "de", "do", "da", "dos", "das", "em", "na", "no", "para", "pra", "pro", "primeiro", "primeira", "segundo", "segunda", "ultimo", "ultima", "novo",
        "nova", "cheia", "inteiro", "inteira", "aqui", "ai", "desta", "deste", "dessa", "desse", "nesta", "neste", "nessa", "nesse",
    ]

    /// Said of somebody's day, not asked for: when, how often, why, where, with or for whom, or more than one thing.
    private static func tells(_ tokens: ArraySlice<LiveSpeechToken>, in text: String) -> Bool {
        if tokens.dropLast().contains(where: \.punctuationAfter) { return true }
        if tokens.contains(where: { telling.contains($0.word) || alsoInTheRoom.contains($0.word) || text[$0.range].lowercased() == "às" }) { return true }
        for index in tokens.indices where ["pra", "pro", "para", "pros", "pras", "com", "na", "no", "nas", "nos", "ao", "aos"].contains(tokens[index].word) {
            guard let whom = tokens[(index + 1)...].first(where: { !determiners.contains($0.word) })?.word else { return true }
            if !places.contains(whom), !onScreen.contains(whom) { return true }
        }
        return false
    }

    private static let telling: Set<String> = [
        "depois", "antes", "amanha", "ontem", "hoje", "agora", "cedo", "tarde", "noite", "manha", "sempre", "nunca", "ja", "ainda", "so", "quando",
        "enquanto", "se", "porque", "pois", "mas", "e", "ou", "nao", "todo", "toda", "todos", "todas", "cada", "vez", "vezes", "dia", "dias", "semana",
        "ele", "ela", "eles", "elas", "dele", "dela", "deles", "delas", "gente", "voce", "voces", "te", "lhe", "me", "comigo", "sozinho",
        "sozinha", "mesmo", "mesma", "tambem", "ate", "sem",
    ]
    private static let places: Set<String> = [
        "baixo", "cima", "mim", "fim", "final", "topo", "inicio", "comeco", "proxima", "proximo", "anterior", "direita", "esquerda",
    ]
    static let withConsequence: Set<String> = [
        ActionVerbs.send, ActionVerbs.forward, ActionVerbs.pay, ActionVerbs.delete, ActionVerbs.empty, ActionVerbs.destroy, ActionVerbs.clear,
        ActionVerbs.quit, ActionVerbs.signOut, ActionVerbs.discard, ActionVerbs.install, ActionVerbs.grant,
    ].reduce([]) { $0.union($1) }
}
