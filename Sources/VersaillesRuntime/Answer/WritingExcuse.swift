import Foundation
import VersaillesCore

/// The text model was asked for a text and wrote to the person instead: it has nothing to make it from ("Não recebi o e-mail. Cole o
/// texto aqui"), it will not write it, or it asks what about. Those words are for the pill, and are never typed.
///
/// They speak of the request, of the talk or of the work to be done, and no text has a reason to. A message to somebody may ("pode me
/// mandar a tabela?", "não posso ajudar amanhã"), so of one of those only the words that nobody writes to anybody else count.
enum WritingExcuse {
    enum Reading: Equatable {
        case text, excuse
        /// What came so far may still turn into either.
        case open
    }

    /// What the model's `reply` is, from how it begins. `isWhole`: nothing else comes.
    static func read(_ reply: String, asked request: String, isWhole: Bool) -> Reading {
        let reply = reply.drop(while: \.isWhitespace)
        guard !reply.isEmpty else { return isWhole ? .text : .open }
        // An excuse is prose. A line with no full stop is of a poem, of a list, or a title.
        let line = reply.prefix { !$0.isNewline }
        if line.endIndex < reply.endIndex || isWhole, let last = line.last(where: { !$0.isWhitespace && !"\"'\u{201D}\u{2019})*_".contains($0) }),
           !".!?:\u{2026}".contains(last), line.count < mostRead { return .text }
        let (told, isCut) = sentences(reply, isWhole: isWhole)
        guard let first = told.first else { return mayOpen(reply) ? .open : .text }
        if isExcuse(told, isAll: isWhole && !isCut, toSomebody: isToSomebody(request), asked: request) { return .excuse }
        // "Não tenho nada contra a chuva. Gosto dela." is a text: only what comes next tells.
        return !isWhole && !isCut && told.count < 3 && opens(first) ? .open : .text
    }

    // MARK: - What it says

    private struct Sentence {
        /// Normalized.
        var words: String
        var asks: Bool
        func says(_ pattern: String) -> Bool { words.range(of: pattern, options: .regularExpression) != nil }
    }

    private static func isExcuse(_ told: [Sentence], isAll: Bool, toSomebody: Bool, asked request: String) -> Bool {
        let first = told[0], rest = told.dropFirst(), asked = TextNormalizer.normalize(request)
        func says(_ pattern: String) -> Bool { told.contains { $0.says(pattern) } }
        let mayPaste = asked.range(of: paste, options: .regularExpression) == nil
        if says(aboutItself) || mayPaste && told.contains(where: { $0.says(paste) && $0.says(material + "|" + here) }) { return true }
        if first.says(lack), says(ofTheTalk) || first.says(forTheWork) { return true }
        if first.says(refusal), first.says(ofThisOne) || !toSomebody { return true }
        guard !toSomebody else { return false }
        if first.says(ofTheTalk), first.says(unclear) || rest.contains(where: \.asks) { return true }
        if told.contains(where: { $0.asks && ($0.says(aboutWhat) || $0.says(offer)) }) || isAll && told.count == 1 && first.says(fine) { return true }
        return (first.says(lack) || first.says(need)) && told.contains { $0.says(send) && ($0.asks || $0.says(material)) }
    }

    /// Whether a sentence that says no excuse yet may be the first one of an excuse.
    private static func opens(_ first: Sentence) -> Bool { first.says(lack) || first.says(need) || first.says(unclear) || first.says(polite) || first.says(fine) }

    // MARK: - Words

    private static let material = #"\b(?:text[oa]?s?|conteudos?|contents?|documentos?|documents?|arquivos?|files?|e ?mails?|mensage(?:m|ns)|messages?|tabelas?|tables?|planilhas?|spreadsheets?|graficos?|charts?|image(?:m|ns)|images?|fotos?|photos?|anexos?|attachments?|paginas?|pages?|links?|artigos?|articles?|trechos?|passages?|transcri\w+|anotac\w+|notas?|notes?|listas?|lists?|contextos?|context|informac\w+|information|detalhes|details|dados|data|pontos|points|topicos?|topics?|temas?|assuntos?|subjects?|materia(?:l|is)|originals?|originais|original|poemas?|poems?|registros?|records?|reuni(?:ao|oes)|meetings?|versao|version)\b"#
    private static let here = #"\b(?:aqui|here|abaixo|below)\b"#
    private static let paste = #"\b(?:cole|colar|colando|paste|pasting)\b"#
    /// Nothing to make the text from.
    private static let lack = #"\b(?:nao (?:ha|existe|existem|encontr\w+|ach\w+|vejo|vi|receb\w+|tenho|tive|foi|foram|veio|consigo (?:ver|encontrar|acessar|localizar|abrir|ler)|consegui (?:ver|encontrar|acessar|localizar|abrir|ler)|posso (?:ver|acessar|ler)|sei (?:sobre|a que|qual|o que)|trouxe|traz|diz|disse|informa\w*|especific\w+|mencion\w+|indic\w+|inclu\w+|cont\w+|apareceu?|enviou|compartilhou|forneceu|incluiu|esta (?:claro|clara|visivel|disponivel)|ficou claro)|nenhum\w* (?:\w+ ){0,3}(?:foi|foram|enviad\w|compartilhad\w|fornecid\w)|falt(?:a|am|ou|aram)|(?:don|doesn|didn|haven|hasn|can|couldn|isn|aren|wasn|weren) ?t (?:actually |currently )?(?:see|have|find|receive[d]?|gotten|got|get|access|know|been|seem|include\w*|specif\w+|mention\w*|say|contain|any|provided|open|read|view|shared?|clear)|(?:do|does|did|have|has|could|is|was|were) not (?:see|have|find|receive[d]?|get|got|access|know|been|include\w*|specif\w+|mention\w*|say|contain|provided|shared?|clear)|cannot (?:see|find|access|open|read|view)|can not (?:see|find|access|open|read|view)|there s no|there is no|there are no|there isn ?t|there is nothing|no \w+ (?:\w+ )?(?:was|were|has been|have been)|missing)\b"#
    private static let need = #"\b(?:preciso (?:de|do|da|que|saber|ver)|precisaria (?:de|do|da|que|saber|ver)|i(?: ll| d| would| will)? need|i would have to|requires?|exige|depende)\b"#
    /// Of the request and of the talk, which only the model knows of.
    private static let ofTheTalk = #"\b(?:(?:nest|ness|n|dest|dess|d)a (?:nossa )?conversa|(?:sua|tua) (?:mensagem|solicitacao|pergunta)|(?:seu|teu) pedido|(?:o|esse|este) pedido|a solicitacao|primeira mensagem|(?:our|this|the) (?:conversation|chat)|your (?:message|request|prompt)|(?:the|this) (?:request|prompt)|first message)\b"#
    private static let unclear = #"\b(?:ambigu\w+|vag[oa]|incomplet\w+|unclear|ambiguous|vague|incomplete|nao (?:traz|diz|informa|especifica|menciona|indica|inclui|contem|tem|ficou|esta)|(?:doesn ?t|does not|didn ?t|did not) (?:say|specify|mention|include|tell|contain|have))\b"#
    /// What it would do with it, in its own voice.
    private static let forTheWork = #"\b(?:(?:para|pra)(?: que)?(?: eu)? (?:poder )?(?:resum|traduz|escrev|reescrev|respond|continu|corrig|encurt|extra|complet)\w+|(?:to|i can|i could|i ll|i will|for me to) (?:summari[sz]e|translate|write|rewrite|reply|respond|continue|correct|shorten|extract|complete|condense))\b"#
    private static let refusal = #"^(?:(?:desculpe|desculpa|infelizmente|lamento|sinto muito|sorry|i m sorry|i am sorry|unfortunately|i m afraid|i apologize) )?(?:mas |but |that )?(?:eu )?(?:nao (?:posso|consigo|vou|devo|vou poder|e possivel) (?:te |lhe )?(?:ajudar|escrever|criar|gerar|produzir|redigir|fazer|atender|continuar|resumir|traduzir|reescrever|encurtar|corrigir|completar|cumprir|fornecer)|i (?:can ?t|cannot|can not|won ?t|will not|m not able to|am not able to|m unable to|am unable to|m not going to) (?:help|assist|write|create|generate|produce|provide|summari[sz]e|translate|rewrite|shorten|continue|complete|fulfill|comply|do that|fix|draft))\b"#
    /// "Essa mensagem", "that kind of text": what was asked for, and not what the message is about.
    private static let ofThisOne = #"\b(?:(?:ess|est)[ea]s? (?:tipo de )?|(?:this|that|these|those) (?:kind of |type of )?)(?:text[oa]?s?|conteudo|content|mensage(?:m|ns)|messages?|e ?mails?|carta|letter|post|convite|invitation|resposta|reply|pedido|request)\b"#
    private static let aboutWhat = #"\b(?:(?:sobre|de) (?:o )?que\b.{0,40}\b(?:texto|quer|gostaria|devo|deve|poema|resumo|escrev\w+)|(?:sobre )?(?:qual|que) (?:e |seria )?(?:o |a )?(?:tema|assunto|topico|texto|conteudo|documento|tom|publico)|(?:what|which) (?:topic|subject|text|document|content|tone)|what (?:would you like|do you want) (?:me to|the \w+ to|it to|to (?:write|say))|what (?:should )?(?:it|the \w+)(?: should)? (?:be about|cover|say|include)|what should i (?:write|include|cover|say)|what is it about|about what)\b"#
    /// "O texto já está correto": a word about the text, in the place of the text.
    private static let fine = #"\b(?:text[oa]?|frase|sentence|poem[a]?|lista?|paragrafo|paragraph|mensagem|message|e ?mail|versao|version|it)\b.{0,14}\b(?:ja (?:esta|e|parece)|esta (?:correto|correta|certo|certa|completo|completa|pronto|pronta)|nao (?:tem|precisa|contem)|is already|already is|already looks|looks (?:good|fine|correct)|is (?:correct|complete|fine)|has no|doesn ?t (?:need|have)|needs no)\b"#
    /// "Quer que eu continue?", "would you like me to add another stanza?"
    private static let offer = #"\b(?:(?:quer|gostaria|deseja|prefere) que eu|devo|posso|(?:like|want) me to|should i|shall i) (?:\w+ )?(?:escrev|reescrev|faz|faca|resum|traduz|continu|cri|inclu|ajust|adapt|write|rewrite|make|summari|translate|continue|create|include|adjust|add|go)\w*"#
    private static let send = #"\b(?:envi(?:e|ar|a|asse)|mand(?:e|ar|a)|compartilh(?:e|ar|a)|fornec(?:a|er)|inform(?:e|ar|a)|pass(?:e|ar) |inclu(?:a|ir)|digit(?:e|ar)|me (?:dig[ao]|dizer|dar|de|cont[ae]r?|mostr[ae]r?|explic\w+)|share|sharing|provide|providing|send|sending|give me|tell me|let me know|include|describe|specify|clarify)\b"#
    private static let aboutItself = #"\b(?:como (?:uma? )?(?:modelo de linguagem|ia|inteligencia artificial|assistente (?:de ia|virtual|de inteligencia))|sou (?:uma? |apenas uma? )?(?:modelo de linguagem|ia|inteligencia artificial|assistente (?:de ia|virtual|de inteligencia))|as an? (?:ai|artificial intelligence|language model|large language model)|i ?a?m an? (?:ai|artificial intelligence|language model|large language model))\b"#
    private static let polite = #"^(?:desculp\w+|infelizmente|lamento|sinto muito|claro|com certeza|certo|sorry|unfortunately|sure|of course|certainly|happy to|i m sorry|i am sorry|i d be happy|i can)\b"#

    /// The request is for something said to somebody else, or says what is to be told.
    private static func isToSomebody(_ request: String) -> Bool {
        TextNormalizer.words(TextNormalizer.normalize(request)).contains { word in
            messages.contains(word) || telling.contains { word.hasPrefix($0) }
        }
    }
    private static let messages: Set<String> = [
        "mensagem", "mensagens", "email", "emails", "mail", "carta", "bilhete", "recado", "resposta", "convite", "aviso", "comunicado", "whatsapp", "message", "messages",
        "letter", "reply", "response", "invitation", "invite", "announcement", "dm", "dialogo", "dialogue", "roteiro", "script",
    ]
    private static let telling = [
        "pedi", "peca", "pergunt", "cobra", "solicit", "dizendo", "diga", "avis", "recus", "desculp", "explic", "lembr", "responde", "ask", "request", "saying", "telling",
        "apolog", "declin", "refus", "explain", "remind", "sorry",
    ]

    // MARK: - Pieces

    private static let mostRead = 420

    /// The first sentences, up to three; the one still being written only when there is no more to read of it (`isWhole`, or too long).
    private static func sentences(_ reply: Substring, isWhole: Bool) -> (told: [Sentence], isCut: Bool) {
        let isCut = reply.count >= mostRead
        var told: [Sentence] = [], rest = reply.prefix(mostRead)
        while told.count < 3, !rest.isEmpty {
            let end = rest.range(of: #"[.!?:\x{2026}]["'\x{201D}\x{2019})]*(?=\s)|\n"#, options: .regularExpression)
            guard end != nil || isWhole || isCut else { break }
            let sentence = rest[..<(end?.upperBound ?? rest.endIndex)], words = TextNormalizer.normalize(String(sentence))
            if !words.isEmpty { told.append(Sentence(words: words, asks: sentence.contains("?"))) }
            rest = rest[(end?.upperBound ?? rest.endIndex)...]
        }
        return (told, isCut)
    }

    /// Whether the first words, with their sentence not closed yet, may be of an excuse. Any other text goes on being typed as it comes.
    private static func mayOpen(_ reply: Substring) -> Bool {
        guard reply.count < 260 else { return false }
        // The last word may be cut.
        let isLastCut = reply.last.map { $0.isLetter || $0.isNumber } == true
        let words = TextNormalizer.words(TextNormalizer.normalize(String(reply)))
        guard let first = words.first else { return true }
        if words.count == 1, isLastCut { return openings.contains { $0.hasPrefix(first) } || introducing.contains { $0.hasPrefix(first) } }
        if openings.contains(first) { return true }
        guard introducing.contains(first) else { return false }
        guard words.count > 1 else { return true }
        if words.count == 2, isLastCut { return introduced.contains { $0.hasPrefix(words[1]) } }
        return introduced.contains(words[1])
    }
    private static let openings: Set<String> = [
        "nao", "desculpe", "desculpa", "infelizmente", "lamento", "sinto", "preciso", "precisaria", "falta", "faltam", "faltou", "cole", "envie", "compartilhe", "forneca", "informe",
        "poderia", "parece", "claro", "certo", "ainda", "nenhum", "nenhuma", "sem", "escrever", "resumir", "traduzir", "continuar", "antes", "sorry", "unfortunately", "please",
        "could", "can", "would", "sure", "certainly", "happy", "there", "no", "share", "without", "writing", "before", "since", "as",
    ]
    /// Words that open any text, and an excuse only with the ones below after them.
    private static let introducing: Set<String> = [
        "eu", "o", "a", "seu", "sua", "esse", "este", "essa", "esta", "voce", "pode", "por", "sobre", "qual", "que", "para", "pra", "como", "com", "se", "me", "ha", "i", "the", "your",
        "you", "it", "this", "what", "which", "to", "of", "if", "let", "tell", "about",
    ]
    private static let introduced: Set<String> = [
        "nao", "preciso", "precisaria", "pedido", "mensagem", "solicitacao", "texto", "poema", "lista", "frase", "paragrafo", "poem", "list", "documento", "conteudo", "e", "poderia", "pode", "me", "favor", "qual", "que", "tema", "assunto", "eu",
        "escrever", "resumir", "traduzir", "continuar", "um", "uma", "modelo", "ia", "assistente", "certeza", "voce", "diga", "pouca", "poucos", "don", "can", "cannot", "couldn", "didn",
        "haven", "do", "did", "have", "need", "m", "am", "d", "would", "request", "message", "text", "document", "content", "prompt", "conversation", "haven", "looks", "seems", "is",
        "topic", "subject", "should", "write", "summarize", "summarise", "translate", "continue", "course", "you", "me", "what", "an",
    ]
}
