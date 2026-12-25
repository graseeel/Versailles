import Foundation

/// Stop/pause detection (fastpath.md §2): pre-grammar, verb position only.
///
/// Review item F1: politeness lead-ins before the stop verb must
/// count (`por favor para`, `please stop` — the exact cases where a user
/// tries to halt something politely), while `para` followed by a pronoun
/// or article + noun is the preposition, not the verb (`para mim abre o
/// Safari` is a command, `para o café fica longe?` is a question — neither
/// stops). Default direction on doubt: `para` + object is NOT a stop,
/// except as the whole utterance or before a verb.
public enum StopPhrases: Sendable {
    /// How the recognizer writes a short "pare" (field test of 21/12/2026, 15h27: "pari"), read as the word itself.
    public static let recognizerSpellings: [String: String] = ["pari": "pare", "parem": "pare", "paro": "pare"]

    /// Unambiguous stop words at verb position. Infinitives count too: after a politeness lead ("pode parar por
    /// favor") the verb arrives as "parar".
    public static let stopVerbs: Set<String> = [
        "para", "parar", "pare", "chega", "cancela", "cancelar", "aborta", "abortar", "interrompe",
        "pausa", "pausar", "espera", "esperar", "aguenta", "segura",
        "stop", "halt", "cancel", "abort", "pause", "wait"
    ]

    /// Said alone, or with a word that only insists, these stop too. Inside a sentence they are ordinary words ("basta
    /// clicar", "já deu certo").
    private static let aloneStops: [[String]] = [
        ["basta"], ["perai"], ["pera", "ai"], ["pera"], ["ja", "deu"], ["deu"], ["ta", "bom", "ja"],
    ] + enough

    /// "Chega" and what English says for it. What follows it may still ask for something (`isRequestAtRest`).
    private static let enough: [[String]] = [["chega"], ["ja", "chega"], ["enough"], ["that", "s", "enough"], ["thats", "enough"]]

    /// Whether `words` (normalized) are nothing but one of those.
    public static func isStopSaidAlone(_ words: [String]) -> Bool {
        aloneStops.contains { stop in
            words.starts(with: stop) && words.dropFirst(stop.count).allSatisfy { misheardStopTail.contains($0) || stop.contains($0) }
        }
    }

    /// Words that may follow a misspelled stop and leave it a stop ("pari agora", "parem com isso").
    private static let misheardStopTail: Set<String> = [
        "agora", "ai", "ja", "tudo", "com", "isso", "por", "favor", "now", "please",
    ]

    /// Whether `words` are "pare" as the recognizer misspells it: alone, repeated, or with a word that only insists.
    /// "pari de rolar" counts too; "paro de trabalhar às seis" and "paro o carro" are sentences, not a stop.
    private static func isMisheardStop(_ words: [String]) -> Bool {
        guard let first = words.first, recognizerSpellings[first] != nil else { return false }
        let rest = words.dropFirst()
        if first != "paro", rest.first == "de" { return true }
        return rest.allSatisfy {
            recognizerSpellings[$0] != nil || stopVerbs.contains($0) || misheardStopTail.contains($0)
        }
    }

    /// The words that, said alone with nothing of the assistant running, pause what is playing.
    private static let playerPauseWords: Set<String> = ["pausa", "pausar", "pause", "para", "pare", "stop"]

    /// The bare words that, right after a step of the assistant, are still said to it ("pausa" names a player).
    private static let assistantStopWords: Set<String> = ["para", "pare", "stop"]

    /// Whether the utterance is a bare pause (`isBarePause`) made with one of the words that also stop the assistant.
    public static func isBareAssistantStop(normalized: String, config: FastPathConfig) -> Bool {
        bareStop(politely(normalized, config: config), config: config).map(assistantStopWords.contains) == true
    }

    /// Whether the normalized utterance is nothing but "pausa", "para" or "pare" (a wake word, "por favor", "se puder" or
    /// "agora" aside). It stays a stop: what it stops is the caller's to decide, and the assistant comes first.
    public static func isBarePause(normalized: String, config: FastPathConfig) -> Bool {
        bareStop(politely(normalized, config: config), config: config) != nil
    }

    /// The same words with no courtesy around them: "pausa" for "pausa por gentileza".
    private static func politely(_ normalized: String, config: FastPathConfig) -> String {
        TextNormalizer.normalize(Courtesy.without(normalized, name: Addressing.lengthOfTheName(TextNormalizer.words(normalized), config: config), isWhole: true))
    }

    /// The only word there is, when it stops or pauses.
    private static func bareStop(_ normalized: String, config: FastPathConfig) -> String? {
        let stripped = Addressing.stripWake(normalized: normalized, original: normalized, config: config)
        let soft: Set<String> = ["por", "favor", "please", "agora", "now", "ai", "ja"]
        let words = (stripped.hasWakeWord ? stripped.words : TextNormalizer.words(normalized))
            .filter { !soft.contains($0) }
            .map { recognizerSpellings[$0] ?? $0 }
        return words.count == 1 && playerPauseWords.contains(words[0]) ? words[0] : nil
    }

    /// Whether `text` stops the assistant, whoever says it: no proof is waited for. Only "pare", "para" or "stop" and nothing
    /// else: many sentences of a video start as a stop does ("para quem não me conhece", "espera que eu vou te mostrar").
    public static func stopsTheAssistant(_ text: String) -> Bool {
        bareStop(TextNormalizer.normalize(text), config: .default).map(assistantStopWords.contains) == true
    }

    /// What a person says to end a conversation left open. "Para" is only about the request that runs. The Mac's panel reads the same
    /// phrases from its own list.
    private static let endOfConversation: Set<String> = [
        "pare de ouvir", "para de ouvir", "parar de ouvir", "pode parar de ouvir", "stop listening",
    ]
    public static func endsTheConversation(_ text: String) -> Bool {
        endOfConversation.contains(TextNormalizer.words(TextNormalizer.normalize(text)).joined(separator: " "))
    }

    /// Whether `text`, said in silence while a request runs, stops it and asks for nothing else: "cancela isso", "interrompe tudo, por favor",
    /// "espera um pouco", "para o que você está fazendo". "Pausa" is the player's. "Cancela a reunião de amanhã" and "cancela isso e abre o
    /// Notas" are requests.
    public static func onlyStopsTheWork(_ text: String, config: FastPathConfig = .default) -> Bool {
        let name = Addressing.lengthOfTheName(TextNormalizer.words(TextNormalizer.normalize(text)), config: config)
        let asked = Courtesy.without(text, name: name, isWhole: true), said = LiveSpeechTokens(asked)
        let words = withoutTheName(TextNormalizer.words(TextNormalizer.normalize(asked)), config: config).words.map { recognizerSpellings[$0] ?? $0 }
        guard let first = words.first, !["pausa", "pausar", "pause"].contains(first) else { return false }
        // "Cancela o pedido e abre o Notas": what is asked after the stop has its turn. "Cancela tudo, para" is two stops.
        let end = LiveSpeechSegmenter.clauseEnd(in: said, from: name)
        if let next = said.words[end...].firstIndex(where: { !LiveSpeechSegmenter.connectors.contains($0) }) {
            return onlyStopsTheWork(said.text(of: 0..<end), config: config) && onlyStopsTheWork(said.text(from: next), config: config)
        }
        // "Cancela o pedido, esquece": past the pause, nothing says which one it is.
        if let work = said.tokens.firstIndex(where: { ownWork.contains($0.word) && $0.punctuationAfter }), work + 1 < said.tokens.count,
           !determiners.contains(said.words[work + 1]) { return onlyStopsTheWork(said.text(of: 0..<work + 1), config: config) }
        if stopsAndNamesNothing(text, config: config) || onlyStops(words.joined(separator: " ")) { return true }
        // "Espera um pouco", "hold on a second"; and not "espera que eu vou te mostrar".
        if waiting.contains(first) { return words.dropFirst().allSatisfy(aWhile.contains) }
        guard takingBack.contains(first) else { return false }
        func goesOn(_ word: String?) -> Bool { word.map { insisting.contains($0) || LiveSpeechSegmenter.connectors.contains($0) } ?? true }
        var named = words.dropFirst()
        while let next = named.first {
            let after = named.dropFirst().first
            // "Cancel that and open Safari", "cancela o que você está fazendo".
            guard goesOn(next) || pointing.contains(next) && goesOn(after) || next == "o" && after == "que" else { break }
            named = named.dropFirst()
        }
        guard let next = named.first else { return true }
        // "Tudo da minha agenda" and "tudo que eu tenho amanhã" are of theirs; "isso que eu pedi" is what runs.
        if whichOne.contains(next), named.count > 1 { return false }
        if ["eu", "i"].contains(next), let verb = named.dropFirst().first { return requesting.contains(verb) || notAThing.contains(verb) }
        return !cancelsSomethingElse(["cancela"] + named) && !opensWithAnOrder(Array(named))
    }
    private static let requesting: Set<String> = ["pedi", "falei", "disse", "mandei", "mudei", "desisti", "asked", "said", "told", "changed", "made"]
    private static let takingBack: Set<String> = [
        "cancela", "cancele", "cancelar", "cancel", "interrompe", "interrompa", "interromper", "interrupt", "aborta", "aborte", "abortar", "abort", "halt",
    ]
    private static let waiting: Set<String> = ["espera", "espere", "esperar", "aguarda", "aguarde", "aguardar", "aguenta", "aguente", "segura", "segure", "wait", "hold", "hang"]
    private static let aWhile: Set<String> = [
        "um", "uma", "1", "pouco", "pouquinho", "minuto", "minutinho", "momento", "momentinho", "instante", "instantinho", "segundo", "segundinho", "ai", "so", "agora", "ja", "mais",
        "on", "up", "a", "just", "sec", "second", "minute", "moment", "bit", "little", "now", "there",
    ]

    /// Whether `text` only stops, however politely: "chega", "cancela isso", "can you stop, please". With nothing running there is
    /// nothing to stop, and no model is asked about it. "Pode cancelar esse" and "chega mais pra cá" say something else too.
    public static func onlyStops(_ text: String) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(text)).map { recognizerSpellings[$0] ?? $0 }
        if isStopSaidAlone(words) || FastPathConfig.defaultStopPhrases.contains(words.joined(separator: " ")) { return true }
        let said = words.filter { stopVerbs.contains($0) || !(asking.contains($0) || insisting.contains($0) || misheardStopTail.contains($0)) }
        // Leave to cancel, or to pause, is of something else than what the assistant does.
        let isAsked = !asking.isDisjoint(with: words)
        return !said.isEmpty && said.allSatisfy { isAsked ? ["para", "parar", "pare", "stop"].contains($0) : stopVerbs.contains($0) }
    }
    private static let asking: Set<String> = ["pode", "voce", "consegue", "can", "could", "you"]

    /// "Cancela a reunião das três", "cancel my two o'clock with Dana": what is cancelled is a thing, and not what the
    /// assistant does ("isso", "o pedido", "a ação", "everything"). In doubt it is no thing.
    static func cancelsSomethingElse(_ words: [String]) -> Bool {
        guard let first = words.first, cancelVerbs.contains(first) else { return false }
        let rest = words.dropFirst()
        var named = rest.drop(while: determiners.contains)
        let isPointedAt = named.count < rest.count && pointing.contains(words[named.startIndex - 1])
        // "That one": the normalizer writes "one" as "1".
        if isPointedAt, let next = named.first, ["1", "one", "ones"].contains(next) { named = named.dropFirst() }
        guard let thing = named.first, !insisting.contains(thing) else { return false }
        // "Meu pedido" and "o pedido 12" are of theirs; "o pedido que eu fiz" and "o pedido agora" are what runs.
        if ownWork.contains(thing) { return rest.prefix(upTo: named.startIndex).contains(where: theirs.contains) || tellsItApart(named.dropFirst()) }
        // "Cancel that, thanks", "cancela esse, não quero mais": nothing says which one it is. "Esse com a Dana" does.
        if isPointedAt { return !notAThing.contains(thing) || whichOne.contains(thing) && named.dropFirst().first != "me" }
        // With no article before it, a word may begin another sentence: "cancela, não quero mais", "cancel, never mind".
        return named.count < rest.count || !(notAThing.contains(thing) || CalledByName.imperatives.contains(thing) || CalledByName.isPast(thing))
    }

    /// Whether what follows "o pedido" tells it from the one running: "12", "da pizza", "na Amazon", "para amanhã". "De apagar tudo", "em
    /// andamento" and "pra mim" do not, and neither does an order.
    private static func tellsItApart(_ words: ArraySlice<String>) -> Bool {
        guard let next = words.first else { return false }
        if ["para", "pra"].contains(next) || next != "to" && whichOne.contains(next) {
            let after = words.dropFirst().first ?? ""
            if ["de", "para", "pra", "sem"].contains(next), SearchSites.isInfinitive(after) { return false }
            return !["andamento", "curso", "progress", "mim", "me"].contains(after)
        }
        guard !insisting.contains(next), !requesting.contains(next), !notAThing.contains(next), !["that", "which", "atual"].contains(next), !CalledByName.isPast(next) else { return false }
        // "A tarefa comprar pão", and not "o pedido abre o Notas".
        return SearchSites.isInfinitive(next) || !opensWithAnOrder(Array(words))
    }

    /// Whether `text` opens with a word that stops and names nothing after it: "pare já entendi", "para tudo", "stop, that's fine". "Pare o
    /// cronômetro", "para baixo" and "stop sharing" say what, and "pare, abre o Safari" goes on with an order. The comma tells nothing:
    /// who writes down what was heard seldom puts it there.
    public static func stopsAndNamesNothing(_ text: String, config: FastPathConfig = .default) -> Bool {
        let words = withoutTheName(TextNormalizer.words(TextNormalizer.normalize(text)), config: config).words.map { recognizerSpellings[$0] ?? $0 }
        guard let first = words.first, first == "parar" || assistantStopWords.contains(first),
              isStop(normalized: words.joined(separator: " "), config: config) else { return false }
        var rest = Array(words.drop(while: stopVerbs.contains))
        // "Para de rolar" is what the assistant does. "Para de seguir a Ana Luz" is not.
        if rest.first == "de" { return ItemRequest.stopsFollowing(text) == nil }
        // "Para quando é a entrega", "para que serve isso?", "para eu ver melhor": there it is no verb.
        if first == "para", rest.first == "quando" || rest.first == "que" && endsAsAQuestion(text)
            || rest.count > 1 && ["ar", "er", "ir"].contains(where: rest[1].hasSuffix) { return false }
        // "Para com isso", and "para na próxima aba".
        if let next = rest.first, whichOne.contains(next) { rest.removeFirst() }
        // "Pare agora o cronômetro".
        let named = Array(rest.drop(while: insisting.contains))
        if let next = named.first, determiners.contains(next), cancelsSomethingElse(["cancela"] + named) { return false }
        return !opensWithAnOrder(rest) && !cancelsSomethingElse(["cancela"] + rest)
    }

    private static let cancelVerbs: Set<String> = ["cancela", "cancelar", "cancel"]
    private static let determiners: Set<String> = pointing.union([
        "o", "a", "os", "as", "um", "uma", "meu", "minha", "meus", "minhas", "the", "my", "an", "our",
    ])
    /// These may stand for the thing itself: "cancela esse", "cancel that".
    private static let pointing: Set<String> = [
        "esse", "essa", "esses", "essas", "este", "esta", "aquele", "aquela", "todos", "todas", "ultimo", "ultima", "all", "this", "that", "these",
        "those", "last",
    ]
    /// After one of them: "esse com a Dana", "that at noon".
    private static let whichOne: Set<String> = ["sem", "com", "de", "do", "da", "no", "na", "em", "in", "on", "at", "for", "to"]
    /// Said of what the assistant does. An "order" is of a shop.
    private static let ownWork: Set<String> = [
        "pedido", "acao", "tarefa", "operacao", "comando", "coisa", "processo", "request", "action", "task", "command", "thing", "operation",
    ]
    private static let theirs: Set<String> = ["meu", "minha", "meus", "minhas", "my", "our"]
    private static let insisting: Set<String> = [
        "isso", "isto", "tudo", "ai", "aqui", "agora", "ja", "por", "pra", "para", "logo", "entao", "que", "it", "everything", "now", "please", "what",
        "right", "already", "one", "of",
    ]
    /// Words that begin something else to say after "cancela".
    private static let notAThing: Set<String> = [
        "nao", "sim", "eu", "voce", "vc", "ele", "ela", "a", "e", "mas", "porque", "pois", "se", "quando", "qualquer", "deixa", "desculpa", "obrigado",
        "obrigada", "valeu", "melhor", "errado", "errei", "quero", "queria", "preciso", "me", "mim", "comigo", "vai", "ta", "esta", "era", "e", "foi", "sem",
        "com", "de", "do", "da", "no", "na", "em", "tambem", "so", "ok", "okay", "certo", "beleza", "versailles", "nada", "tanto", "mesmo", "rapido",
        "i", "you", "he", "she", "we", "they", "and", "but", "because", "if", "when", "whenever", "anytime", "any", "sorry", "thanks", "thank", "never",
        "nevermind", "no", "yes", "not", "wait", "actually", "don", "dont", "im", "me", "in", "on", "at", "for", "to", "is", "was", "wrong", "enough",
        "assim", "entendi", "vi", "imediatamente", "immediately", "s", "thats", "its", "here", "there", "doing", "got",
    ]

    /// After "chega" these only insist.
    private static let insistingAfterEnough: Set<String> = [
        "agora", "ai", "ja", "tudo", "isso", "disso", "disto", "daquilo", "por", "favor", "chega", "obrigado", "obrigada", "valeu", "ta", "bom",
        "entao", "hoje", "enquanto", "mesmo", "now", "then", "please", "already", "enough", "thanks", "thank", "you", "ok", "okay", "just",
    ]
    /// "Chega de música", "chega dessa música", "enough of the ads": there is enough of what comes next.
    private static let ofWhat: Set<String> = [
        "de", "do", "da", "dos", "das", "desse", "dessa", "desses", "dessas", "deste", "desta", "destes", "destas", "daquele", "daquela",
        "daqueles", "daquelas", "com", "of", "with",
    ]
    /// "Chega mais perto", "chega mais pra cá": where to.
    private static let places: Set<String> = [
        "perto", "pra", "para", "pro", "pras", "pros", "ao", "a", "aqui", "ca", "ali", "la", "no", "na", "lado", "frente", "tras", "cima", "baixo",
        "to", "toward", "towards", "over", "here", "this", "up", "down", "left", "right", "back", "forward",
    ]
    /// Verbs said for nothing as often as for something: "vai dormir", "olha só", "deixa". What or where comes right after them
    /// in an order: "vai pra próxima aba", "go back".
    private static let looseVerbs: Set<String> = [
        "deixa", "deixe", "deixar", "olha", "olhe", "olhar", "ve", "veja", "ver", "vai", "va", "ir", "fala", "fale", "falar", "diz", "diga", "dizer",
        "escuta", "escute", "ouve", "ouca", "segue", "siga", "let", "look", "go", "say", "listen",
    ]
    private static let whatOrWhere: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "meu", "minha", "meus", "minhas", "esse", "essa", "este", "esta", "pra", "pro", "para", "no", "na", "nos",
        "nas", "ao", "mais", "menos", "que", "qual", "quais", "quem", "quanto", "quantos", "the", "my", "to", "back", "forward", "up", "down", "at", "in",
        "what", "which", "who",
    ]
    private static let ways: Set<String> = ["baixo", "cima", "tras", "frente", "dentro", "fora", "direita", "esquerda", "ca", "la"]
    /// "Para o que você está fazendo", and not "para o que serve isso".
    private static func isWhatIsBeingDone(_ words: [String]) -> Bool {
        guard words.dropFirst().starts(with: ["o", "que"]) else { return false }
        let done = words.dropFirst(3).drop { ["voce", "vc", "ce", "tu", "ai"].contains($0) }
        guard let being = done.first, ["esta", "ta", "estas", "tas", "estava", "tava", "estiver", "tiver"].contains(being), let doing = done.dropFirst().first else { return false }
        return ["ando", "endo", "indo"].contains(where: doing.hasSuffix) && done.dropFirst(2).allSatisfy(insisting.contains)
    }
    private static let pronouns: Set<String> = ["mim", "ele", "ela", "voce", "nos", "eles", "elas", "ti", "nosso", "nossa"]

    /// Lead-ins that ask ("pode cancelar"), and those that only soften.
    private static let askingLeadIns: [[String]] = [["pode"], ["can", "you"], ["voce", "consegue"], ["consegue"]]
    private static let softLeadIns: [[String]] = [["por", "favor"], ["please"], ["rapido"]]
    /// Other ways to ask, as the grammar takes them. Only "cancelar" with nothing named is read after these: "você pode
    /// cancelar?", "could you cancel that?".
    private static let politeLeadIns: [[String]] = [
        ["voce", "pode"], ["vc", "pode"], ["voce", "poderia"], ["vc", "poderia"], ["voce", "podia"], ["vc", "podia"], ["vc", "consegue"],
        ["poderia"], ["podia"], ["could", "you"], ["would", "you"], ["will", "you"],
    ]

    private static func withoutLeadIns(_ words: [String]) -> (words: [String], isAsked: Bool) {
        var words = words, isAsked = false, stripped = true
        // Strip repeated politeness/request lead-ins (F-R1: "please please stop").
        while stripped, !words.isEmpty {
            stripped = false
            for lead in softLeadIns + askingLeadIns + politeLeadIns where words.starts(with: lead) {
                let rest = Array(words.dropFirst(lead.count))
                if politeLeadIns.contains(lead), rest.first.map(cancelVerbs.contains) != true || cancelsSomethingElse(rest) { continue }
                words = rest
                if !softLeadIns.contains(lead) { isAsked = true }
                stripped = true
                break
            }
        }
        return (words, isAsked)
    }

    /// The same with the name before them: "Versailles, você pode cancelar isso?", "ei, Versailles, chega de rolar".
    private static func withoutTheName(_ words: [String], config: FastPathConfig = .default) -> (words: [String], isAsked: Bool) {
        withoutLeadIns(Array(words.dropFirst(Addressing.lengthOfTheName(words, config: config))))
    }

    /// Whether these words, which stop what the assistant is doing, are a request when it does nothing: "chega mais perto",
    /// "chega de música", "chega, para a música" and "pode cancelar?", about something on the screen. Only the screen or the
    /// words that follow settle what they mean. "Chega, já entendi" and "enough, I got it" ask for nothing.
    /// `isQuestion`: the words were written with a question mark, which `normalized` no longer has.
    public static func isRequestAtRest(normalized: String, config: FastPathConfig, isQuestion: Bool = false) -> Bool {
        let words = TextNormalizer.words(normalized)
        guard !words.isEmpty, !config.stopPhrases.contains(words.joined(separator: " ")) else { return false }
        let (rest, isAsked) = withoutTheName(words, config: config)
        if isAsked, let first = rest.first, cancelVerbs.contains(first) { return !cancelsSomethingElse(rest) }
        return switch afterEnough(rest, config: config, isQuestion: isQuestion) {
        case .more, .order, .asking: true
        case .nothing, .telling, nil: false
        }
    }

    /// Whether what is seen, in the window in front or in a dialog over it, has a button that cancels: "pode cancelar isso"
    /// may be about it.
    public static func showsACancel(on screen: AccessibilitySnapshot) -> Bool {
        let window = VisibleWindow(screen)
        return window.elements.contains { element in
            element.role == .button && element.isEnabled && window.shows(element)
                && ControlName.all(of: element).contains { cancelVerbs.contains(String($0.prefix { $0 != " " })) }
        }
    }

    /// Whether `text`, as it was written, ends as a question does.
    public static func endsAsAQuestion(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") }

    /// Whether these words, said while a request runs, are about it: "pode cancelar", "chega de rolar", "chega, já entendi".
    /// "Cancela a reunião das três" is not: it names what to cancel.
    public static func isAboutWhatRuns(normalized: String) -> Bool { lengthOfAStopAsked(TextNormalizer.words(normalized)) != nil }

    /// Whether the same words, heard with no name while nothing runs, are said to somebody there: "pode cancelar?", "chega de
    /// conversa", "chega, já entendi". A bare "chega" is a stop all the same, and "chega, para a música" is told by what it
    /// asks for.
    public static func isTalkAtRest(normalized: String) -> Bool {
        let words = TextNormalizer.words(normalized)
        if Addressing.saysTheName(words) { return false }
        if asksOnlyToCancel(normalized: normalized) { return true }
        return switch afterEnough(withoutLeadIns(words).words, config: .default) {
        case .more, .telling, .asking: true
        case .nothing, .order, nil: false
        }
    }

    /// "Pode cancelar", "can you cancel it?", and nothing else. Only what runs, or what the screen shows, tells what it is
    /// about; with neither, it was said to somebody there.
    public static func asksOnlyToCancel(normalized: String) -> Bool {
        let (words, isAsked) = withoutLeadIns(TextNormalizer.words(normalized))
        guard isAsked, let verb = words.first, cancelVerbs.contains(verb), !cancelsSomethingElse(words) else { return false }
        return !opensWithAnOrder(Array(words.dropFirst().drop(while: onlyInsists)))
    }

    /// "Cancela a reunião das três", "pode cancelar a consulta".
    static func asksToCancelSomethingElse(_ words: [String]) -> Bool { cancelsSomethingElse(withoutTheName(words).words) }

    /// How many words open `words` as a stop that may go on: 2 in "pode cancelar isso" and in "já chega de rolar", 3 with the
    /// name before them. Nil when none do, and when they cancel something else.
    static func lengthOfAStopAsked(_ words: [String]) -> Int? {
        let (rest, isAsked) = withoutTheName(words)
        let before = words.count - rest.count
        if isAsked, let verb = rest.first, cancelVerbs.contains(verb) { return cancelsSomethingElse(rest) ? nil : before + 1 }
        return lengthOfEnough(rest).map { before + $0 }
    }

    /// How many words say "chega" or "enough" at the start; nil when none do. "Enough people came to the party" counts them.
    private static func lengthOfEnough(_ words: [String]) -> Int? {
        guard let length = enough.filter({ words.starts(with: $0) }).map(\.count).max() else { return nil }
        let said = Array(words.dropFirst(length))
        if words[length - 1] == "enough", said.count > 2, said[0] != "more", isAThing(said[0]), !said[0].hasSuffix("ing"), !opensWithAnOrder(said) {
            return nil
        }
        return length
    }

    /// Whether `words`, said after the pause that made `stop` one, only say more of it: "chega… já entendi", and "chega… de
    /// rolar" when there was something to stop. "Chega… próxima aba" asks for something else.
    static func saysMoreOfAStop(_ stop: [String], _ words: [String], stoppedSomething: Bool, config: FastPathConfig) -> Bool {
        guard !words.isEmpty, lengthOfAStopAsked(stop + words) != nil else { return false }
        switch afterEnough(withoutTheName(stop + words, config: config).words, config: config) {
        case .more: return stoppedSomething
        case .asking: return false
        default: break
        }
        let said = words.joined(separator: " ")
        // "Chega… para": one more stop, never swallowed.
        if isStop(normalized: said, config: config) { return false }
        return RequestRefusal.isRefusal(said) || !opensWithAnOrder(words) && CalledByName.reading(of: said, paused: true) != .request
    }

    /// What "chega" goes on with.
    enum AfterEnough {
        /// "Chega", "chega disso, por favor", "chega, para com isso": only a stop.
        case nothing
        /// "Chega, já entendi", "chega um momento em que…": something is told, and nothing is asked.
        case telling
        /// "Chega mais perto", "chega de música": where to, or of what. By itself it says nothing.
        case more
        /// "Chega, para a música": an order of its own.
        case order
        /// "Chega que horas a entrega?": there "chega" is the verb of what arrives.
        case asking
    }

    /// Nil when `words` do not open with "chega" or "enough".
    static func afterEnough(_ words: [String], config: FastPathConfig, isQuestion: Bool = false) -> AfterEnough? {
        guard let length = lengthOfEnough(words) else { return nil }
        let said = words.dropFirst(length)
        let rest = Array(said.drop { insistingAfterEnough.contains($0) || config.wakeWordVariants.contains($0) })
        guard let first = rest.first, !isStop(normalized: rest.joined(separator: " "), config: config) else { return .nothing }
        if ofWhat.contains(first) {
            let what = rest.dropFirst(), named = Array(what.drop(while: onlyInsists))
            // "Chega dessa" and "enough of that" name nothing.
            if named.isEmpty { return .nothing }
            return named.count < what.count && opensWithAnOrder(named) ? .order : .more
        }
        // A question mark says it too, after more than two words and something that is not a tag ("já chega, viu?").
        let asks = asksWhen(said, config: config) || isQuestion && words.count > 2 && !rest.allSatisfy(tags.contains)
        let told: AfterEnough = asks ? .asking : .telling
        if ["mais", "more"].contains(first) { return rest.count == 1 || places.contains(rest[1]) ? .more : told }
        if opensWithAnOrder(rest) || isRequestAtRest(normalized: rest.joined(separator: " "), config: config) { return .order }
        // "Enough music" is "chega de música".
        return words[length - 1] == "enough" && said.first == first && isAThing(first) ? .more : told
    }

    /// Whether `said`, after "chega", asks when something comes: "que horas", "quando", "hoje o carteiro". The question
    /// mark is not always written.
    private static func asksWhen(_ said: ArraySlice<String>, config: FastPathConfig) -> Bool {
        // "Hoje" insists in "chega por hoje", and dates what arrives right after "chega".
        let asked = Array(said.drop { $0 != "hoje" && insistingAfterEnough.contains($0) || config.wakeWordVariants.contains($0) })
        guard let first = asked.first else { return false }
        if ["quando", "when"].contains(first) || whichTime.contains(asked.prefix(2).joined(separator: " ")) { return true }
        // "Amanhã a gente conversa" says who, not what.
        return ["hoje", "amanha"].contains(first) && asked.count > 2 && articles.contains(asked[1]) && !asked.dropFirst().starts(with: ["a", "gente"])
    }

    private static let whichTime: Set<String> = ["que horas", "que dia", "what time", "what day"]
    private static let articles: Set<String> = ["o", "a", "os", "as", "um", "uma", "uns", "umas"]
    private static let tags: Set<String> = ["ne", "viu", "hein", "certo", "right", "alright"]

    /// Whether `word`, right after a stop, says nothing of its own: "pode cancelar isso agora", "enough of that".
    static func onlyInsists(_ word: String) -> Bool { insistingAfterEnough.contains(word) || pointers.contains(word) }
    private static let pointers: Set<String> = ["this", "that", "it", "these", "those", "all", "everything"]

    private static func isAThing(_ word: String) -> Bool {
        !determiners.contains(word) && !insisting.contains(word) && !notAThing.contains(word) && !onlyInsists(word)
            && !CalledByName.isVerbOfAnOrder(word) && !CalledByName.isPast(word)
    }

    /// Whether `words` open with an order for something to be done, what people start talking with aside: "para a música",
    /// "então me mostra as notas". "Deixa pra lá" takes back, and "vai dormir" is for somebody.
    static func opensWithAnOrder(_ words: [String]) -> Bool {
        ([0] + LeadWords.cuts(words)).contains { start in
            var order = withoutLeadIns(Array(words[start...])).words[...]
            if order.first == "me", order.count > 1 { order = order.dropFirst() }
            guard let verb = order.first, !RequestRefusal.isRefusal(order.joined(separator: " ")) else { return false }
            // "Chega de zoom" is written as "dê zoom" is.
            if verb != "de", CalledByName.gives(Array(order)) { return true }
            guard CalledByName.isVerbOfAnOrder(verb) || LiveSpeechSegmenter.actionVerbs.contains(verb) else { return false }
            let next = order.dropFirst().first ?? ""
            // "Para mim já deu": there it is no verb.
            if verb == "para" { return !pronouns.contains(next) }
            return !looseVerbs.contains(verb) || whatOrWhere.contains(next)
        }
    }

    /// Whether the normalized utterance is a stop/pause command.
    ///
    /// `isAtWork`: something of the assistant runs, or its question is on the screen. "Cancela" at the start then stops,
    /// whatever comes after. With nothing to stop, "cancela a reunião das três" is a request (`cancelsSomethingElse`), and
    /// so are the words of `isRequestAtRest`.
    public static func isStop(normalized: String, config: FastPathConfig, isAtWork: Bool = false, isQuestion: Bool = false) -> Bool {
        var words = TextNormalizer.words(normalized)
        guard !words.isEmpty else { return false }
        let joined = words.joined(separator: " ")

        // Exact full-phrase stops.
        if config.stopPhrases.contains(joined) { return true }

        // Strip politeness/request lead-ins before the verb check, mirroring
        // the lead-ins the engine already accepts in the grammar:
        // "por favor para", "please stop", "pode parar", "can you stop".
        words = withoutLeadIns(words).words
        guard !words.isEmpty else { return false }
        if isMisheardStop(words) || isStopSaidAlone(words) { return true }
        // "Já chega, para a música", "enough, I got it".
        if lengthOfEnough(words) != nil { return isAtWork || !isRequestAtRest(normalized: joined, config: config, isQuestion: isQuestion) }
        let tail = words.joined(separator: " ")

        // "para" as preposition: followed by pronoun/article+name it is not
        // the verb, except when it is the whole utterance or precedes a verb.
        if words.first == "para", words.count >= 2 {
            let second = words[1]
            let articles: Set<String> = ["o", "a", "os", "as", "um", "uma", "uns", "umas", "este", "esta", "esse", "essa", "aquele", "aquela"]
            let verbs: Set<String> = ["abre", "abrir", "fecha", "fechar", "clica", "digita", "rola", "volte", "volta", "para", "pare", "deixa", "mostra", "liga", "desliga", "manda", "cria", "apaga", "copia", "cola", "salva", "imprime", "busca", "procura", "toca", "mova", "arrasta"]
            // "Para baixo" and "para trás" say where to.
            if pronouns.contains(second) || ways.contains(second) { return false }
            if articles.contains(second), !isWhatIsBeingDone(words) {
                // "para o café fica longe?" / "para o Safari" → preposition.
                // "para a aba" alone is injected after stripping in-session
                // commands; a bare "para a" tail without a verb is still
                // prepositional in practice.
                if !(words.count >= 3 && verbs.contains(words[2])) {
                    return false
                }
            }
        }

        // Unambiguous stop words at verb position (first remaining token).
        if let first = words.first, stopVerbs.contains(first) {
            // "pausa o vídeo", "stop the music": the media pauses; the assistant goes on.
            if MediaCommands.isMediaPause(words: words) { return false }
            // Remaining false-positive guards.
            if first == "para", words.count >= 2, words[1] == "onde" { return false }
            if first == "espera", words.count >= 2, words[1] == "ele" || words[1] == "ela" { return false }
            if first == "wait", words.count >= 2, words[1] == "for" { return false }
            if first == "stop", words.count >= 2, words[1] == "at" { return false }
            return isAtWork || !cancelsSomethingElse(words) && !isRequestAtRest(normalized: joined, config: config)
        }

        // Veto without a stop verb: "não faz isso" alone halts the turn.
        if tail == "nao faz isso" || tail.hasPrefix("nao faz isso") {
            return true
        }

        // Polite lead-ins ending in a stop ("obrigado, pode parar", "thanks, you can stop now").
        let leads = ["obrigado", "valeu", "thanks", "thank you"]
        if let first = TextNormalizer.words(normalized).first, leads.contains(first) {
            if joined.contains("pode parar") || joined.contains("can stop") || joined.contains("stop now") {
                return true
            }
        }
        // "pode parar" anywhere as a closing phrase.
        if joined.hasSuffix("pode parar") { return true }
        return false
    }
}
