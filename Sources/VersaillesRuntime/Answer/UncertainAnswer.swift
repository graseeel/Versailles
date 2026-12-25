import Foundation
import VersaillesCore

/// The model was asked something it does not know and wrote so ("não consigo ver o resultado do jogo") instead of
/// searching. Those words are no answer: the person's own words are searched for in their place.
///
/// A question that goes on with the one before ("e qual é a moeda de lá?") says nothing by itself: it is searched for together
/// with the words of the question it goes on from.
///
/// Only the person's words go to the search page, never the model's nor anything read on the screen, and never when
/// they are about what is shown: a search would not know either, and the model's words are all there is to say. A question
/// about the person's own things ("o que tem na planilha de demissões") is told that the screen does not have it, and a search the
/// model makes for them ("que horas a Ana combinou comigo?") is not made: nobody else knows, and nobody else is to be told.
///
/// When what it wrote asks the person something back ("which building do you mean?"), that is what the person gets: only they can
/// answer it, and no page is opened.
enum UncertainAnswer {
    private static let openings = ["nao", "i", "sorry", "desculpe", "infelizmente", "unfortunately", "lamento"]
    private static let declining = [
        #"^(?:(?:infelizmente|desculpe|lamento|sorry|unfortunately) (?:mas |but )?)?(?:eu )?nao (?:consigo|posso|da para) (?:ver|saber|dizer|encontrar|acessar|confirmar|verificar)\b"#,
        #"^(?:(?:infelizmente|desculpe|lamento) (?:mas )?)?(?:eu )?nao (?:sei|tenho (?:acesso|como|essa|esta|informac))"#,
        #"^(?:(?:sorry|unfortunately) (?:but )?)?i (?:can ?t|cannot|can not|am not able to|m not able to) (?:see|know|tell|find|access|confirm|check|verify)\b"#,
        #"^(?:(?:sorry|unfortunately) (?:but )?)?i (?:don ?t|do not) (?:know|have)\b"#,
        #"^(?:(?:infelizmente|desculpe|lamento) (?:mas )?)?(?:eu )?nao (?:tenho (?:certeza|dados)|estou cert[oa]|faco ideia)\b"#,
        #"^(?:(?:sorry|unfortunately) (?:but )?)?i a?m not (?:sure|certain)\b"#,
        // What is refused may be named first: "essa pergunta sobre … não é algo que eu consiga responder".
        #"^.{0,120}?\bnao e algo que (?:eu )?(?:consiga|possa|saiba)(?: (?:te|lhe))? ?(?:$|responder|dizer|informar|confirmar|afirmar|verificar|saber|ver|encontrar|acessar)"#,
        #"^.{0,120}?\b(?:is not|isn ?t|s not) something (?:that )?i (?:can|could|am able to|m able to)(?: \w+ly)? ?(?:$|answer|tell|say|confirm|check|verify|know|see|find|access)"#,
    ]
    /// "Não tenho certeza, mas são cerca de 450 mil" has the answer in it.
    private static let answersAnyway = #"\b(?:mas|porem|but|however)\b.{0,60}\b(?:cerca de|aproximadamente|por volta de|em torno de|acho que|acredito que|about|around|roughly|approximately|i think|i believe|probably)\b"#
    private static let aboutTheScreen: Set<String> = [
        "aqui", "isso", "isto", "esse", "essa", "esses", "essas", "este", "esta", "estes", "estas", "nesse", "nessa", "neste",
        "nesta", "desse", "dessa", "deste", "desta", "disso", "nisso", "tela", "pagina", "janela", "aba", "meu", "minha",
        "here", "this", "these", "that", "screen", "page", "window", "tab", "my",
    ]

    private static let ownThings: Set<String> = [
        "email", "emails", "mensagem", "mensagens", "conversa", "conversas", "planilha", "planilhas", "documento", "documentos", "contrato",
        "contratos", "arquivo", "arquivos", "nota", "notas", "agenda", "agendas", "anotacao", "anotacoes",
        "message", "messages", "conversation", "conversations", "chat", "spreadsheet", "spreadsheets", "document", "documents", "contract",
        "contracts", "file", "files", "note", "notes", "calendar", "inbox",
    ]
    /// "Como escrever um contrato", "que documentos preciso": any of them, not one of the person's.
    private static let anyOne: Set<String> = ["um", "uma", "a", "an", "que", "quais", "qual", "what", "which", "formal"]
    private static let general = [
        #"^como (?:se |eu )?(?:faz|faco|fazer|escrev\w+) uma?\b"#, #"^quanto custa uma?\b"#, #"^o que (?:e|significa) uma?\b"#,
        #"^(?:que|quais|qual) \w+ .*\b(?:preciso|necessari\w+)\b"#, #"^how (?:do i|to|much) .*\ban?\b"#, #"^what (?:is|are) an?\b"#,
        #"^(?:what|which) \w+ .*\bneed\b"#,
    ]
    /// A grade or a rating, not something written down.
    private static let grade = #"\bnotas? (?:de corte|do (?:filme|enem|jogo|livro)|da serie|no (?:imdb|enem))\b"#

    /// `request` as it is compared, with "e-mail" in one word.
    private static func plain(_ request: String) -> String {
        TextNormalizer.normalize(request).replacingOccurrences(of: #"\be[- ]mail"#, with: "email", options: .regularExpression)
            .replacingOccurrences(of: grade, with: "", options: .regularExpression)
    }

    /// Whether `request` asks about an e-mail, a message, a file: what only the person's own things could answer.
    static func isAboutOwnThings(_ request: String) -> Bool {
        let text = plain(request)
        let words = TextNormalizer.words(text)
        let named = words.indices.filter { ownThings.contains(words[$0]) }
        guard !named.isEmpty else { return false }
        let isGeneral = general.contains { text.range(of: $0, options: .regularExpression) != nil }
        return !(isGeneral && named.allSatisfy { $0 > 0 && anyOne.contains(words[$0 - 1]) })
    }

    private static let mail = #"(?:emails?|mensage(?:m|ns)|recados?|mail|messages?|voicemails?|texts)\b(?! (?:apps?|servic\w+|clients?|providers?|address\w*|templates?|gratis|gratuit\w+))"#
    private static let kept = #"(?:emails?|mensage(?:m|ns)|conversas?|recados?|planilhas?|arquivos?|documentos?|anotac(?:ao|oes)|notas?|lembretes?|mail|messages?|conversations?|spreadsheets?|files?|documents?|notes?|reminders?)"#
    private static let appointment = #"(?:reuni(?:ao|oes)|consultas?|compromissos?|dentista|medico|terapia|entrevista|exame|almoco|jantar|encontro|visita|aula|prova|call|meetings?|appointments?|interview|exam|plans?|lunch|dinner)"#
    private static let day = #"(?:hoje|amanha|segunda|terca|quarta|quinta|sexta|sabado|domingo|semana|today|tonight|tomorrow|\w+day|week)"#
    /// What only the person has, said as theirs: come to them, arranged by them, or a thing of theirs looked for by name. "A prova do Enem", "a visita do
    /// Papa" and what somebody known did are news.
    private static let theirs = [
        #"^(?:(?:e|ai|ja|me diz se|ve se|veja se|olha se) )?(?:chegou|chegaram|veio|recebi|entrou|pintou|tem|tenho|alguma?|any|got any|(?:do|did|have) i (?:have|got|get|receive)|(?:is|are) there)\b(?! (?:como|jeito|to)\b)(?: (?!free\b|good\b)\w+){0,4}? "# + mail,
        #"^(?:(?:e|ai|ja) )?(?:chegou|chegaram|recebi|entrou|pintou) (?:\w+ ){0,3}(?:whatsapp|zap|sms)\b|\b"# + mail + #" (?:(?:eu )?recebi|did i (?:get|receive))\b"#,
        #"\bme (?:mandou|mandaram|enviou|enviaram|escreveu|escreveram|respondeu|responderam|ligou|ligaram|encaminhou)\b|\b(?:wrote|texted|emailed|messaged|sent|called|replied to|answered) me\b"#,
        #"\bdid (?!not\b)(?:\w+ ){1,3}(?:send|tell|write|text|email|message|call|ask|forward|give) me\b"#,
        #"^(?:(?!who|what|when|where|which|why|how)\w+ )?(?:did|has|have) (?!not\b)(?:\w+ ){1,3}(?:write|written|text|texted|email|emailed|call|called|reply|replied|respond|responded|answer|answered)(?: (?:me|back|yet|today))*$"#,
        #"\b(?:combinou|marcou|agendou|acertou) comigo\b|\ba gente (?:combinou|marcou|agendou|acertou)\b|\b(?:combinamos|combinei|marcamos|marquei|agendei|agendamos)\b|\bwe (?:agreed?|arranged?|scheduled?)\b|\bi (?:scheduled|booked|arranged)\b|\barranged with me\b"#,
        appointment + #"\b(?! d[aeo]s? ).*\b(?:marcad|combinad|agendad)[oa]s?\b|\b(?:marcad|combinad|agendad)[oa]s?\b.*\b"# + appointment + #"\b(?! d[aeo]s? )"#,
        "(?:" + kept + "|" + appointment + #") (?:que )?(?:(?:eu )?(?:tenho|temos)\b(?! (?:que|de)\b)|do i have\b(?! to\b))"#,
        #"\bo que (?:e que )?(?:eu tenho|tenho|temos)\b.*\b"# + day + #"\b|\bwhat (?:do i have|have i got)\b.*\b"# + day + #"\b|\b(?:tenho|do i have)\b(?! (?:que|de|to)\b)(?: \w+){0,2} (?:algo|alguma coisa|anything|"# + appointment + #")\b|\b(?:to|estou|tou) livre\b|\bam i (?:free|busy)\b"#,
        #"\bo que (?:(?:tem|esta|estava) n[ao]s? (?:\w+ )?(?:planilha|email|mensagem|conversa|anotacao|nota|agenda|calendario)|(?:diz|dizia|a|o) (?:\w+ )?(?:planilha|email|mensagem|conversa|anotacao))\b|\bon (?:the|my) calendar\b"#,
        #"\b(?:onde|aonde) (?:(?:e )?que )?(?:eu )?(?:coloquei|salvei|guardei|pus|deixei)\b|\bwhere did i (?:put|save|leave)\b"#,
        #"\b(?:cade|(?:onde|aonde) (?:ta|tao|esta|estao|ficou|ficaram|foi parar|foram parar)|where (?:s|is|are))\b (?:[oa]s?|aquel\w+|the|that|those) (?:\w+ )?(?:"# + kept + #"|fotos?|photos?|pictures?)\b"#,
        #"^(?:(?:me|please|can you|pode) )?(?:procur[ae]|procurar|busca|busque|buscar|ach[ae]|achar|encontr[ae]|encontrar|localiz[ae]|find|locate|look for) (?:[oa]s?|aquel\w+|the|that|those) (?:\w+ )?"# + kept + #"\b"#,
    ].joined(separator: "|")
    /// "Que horas é a minha reunião?", "when is my next flight?".
    private static let mine = #"\b(?:meus?|minhas?|nossos?|nossas?|my|our)\b(?: \w+){0,2}? (?:"# + kept + "|" + appointment
        + #"|voos?|viagem|viagens|passagem|passagens|reservas?|agenda|calendario|eventos?|tarefas?|fotos?|flights?|trips?|reservations?|bookings?|calendar|schedule|events?|tasks?|inbox|photos?|pictures?)\b"#
    private static let askingOf = #"\b(?:que horas|que dia|quando|onde|qual|quais|quem|quant[oa]s?|como|o que|ja|alguem|tem|tenho|cade|anyone|what|when|where|which|who|how many|did i|do i|is|are)\b|^(?:\w+ )?(?:procur|busc|ach[ae]|encontr|confer|find|check|read|(?:le|leia|ler|resum[ae]|resumir|summarize)\b)"#
    /// "Anota nas minhas notas: quem leva o bolo?": nothing is asked.
    private static let toBeWritten = #"^(?:\w+ )?(?:escrev[ae]|anot[ae]|cri[ae]|coloc[ae]|coloque|poe|adicion[ae]|mand[ae]|envi[ae]|respond[ae]|write|note|add|create|put|send|reply|make)\b"#
    /// How it is done, which is better, the weather, a score: asked of anybody.
    private static let ofAnybody = #"\b(?:previsao|weather|forecast|precos?|prices?|gols?|goals?)\b|\bcomo\b(?! (?:ta|tao|esta|estao|ficou|foi)\b)|\bpor ?que\b(?! horas)|\b(?:melhor|melhores|best|necessari[oa]s?|exigid[oa]s?|needed|required)\b|\bi need (?:for|to)\b|\b(?:voo|flight) \w{2} ?\d{2,4}\b|\bquanto custa|\bhow (?:do|does|to|can|should|much)\b|\bwhy\b|\b(?:onde|o que|qual \w+|where to|what to) \w+[aei]r\b"#

    /// Whether `request` asks for what only the person has and nobody on the web knows: a message that came, what was arranged with them, their
    /// next appointment, a file of theirs. Narrower than `isAboutOwnThings`: a search is refused by it, so "como recuperar arquivos apagados" is not
    /// one, nor what they ask to be searched on the web.
    static func isOfThePerson(_ request: String) -> Bool {
        let text = plain(request)
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        guard !SearchSites.saysTheWeb(request), !text.contains("google"), RequestHints.later(RequestHints.words(request)) == nil else { return false }
        return (has(theirs) || has(mine) && has(askingOf) && !has(toBeWritten)) && !has(ofAnybody)
    }

    /// The search page for `request`; nil when the question is about the screen or the person's own things, carries what
    /// should not leave the Mac, or goes on with something and nothing in `earlier` says with what.
    static func searchPage(for request: String, after earlier: [RecentConversation.Exchange] = []) -> URL? {
        guard maySearch(request) else { return nil }
        let asked = StandaloneQuestion.searchWords(request)
        if asked.lean != .none, let before = subject(in: earlier) {
            guard !asked.naming.isEmpty, maySearch(before.said) else { return nil }
            let query = before.words + " " + asked.naming
            return maySearch(query) ? SearchSites.webSearchPage(for: query) : nil
        }
        return asked.lean == .surely ? nil : SearchSites.webSearchPage(for: asked.own)
    }

    private static func maySearch(_ text: String) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(text))
        return !words.isEmpty && aboutTheScreen.isDisjoint(with: words) && !isAboutOwnThings(text) && !isOfThePerson(text)
            && PrivacyRedactor().redactText(text).report.replacements == 0
    }

    /// The last question that names what it is about: "a capital da Austrália", past "e quantos habitantes ela tem?". A sum or
    /// something done in between is another subject. What the web was already searched for says it whole, whatever was said; and "e em
    /// Cambará do Sul", answered, is the place that "lá" is now.
    private static func subject(in earlier: [RecentConversation.Exchange]) -> (said: String, words: String)? {
        for exchange in earlier.reversed() {
            if case .sum? = exchange.thread { return nil }
            if let searched = exchange.searchedFor { return (exchange.said, searched) }
            let words = StandaloneQuestion.searchWords(exchange.said)
            guard words.isQuestion || exchange.isAnswer else { return nil }
            if words.lean == .none || namesAnotherPlace(words) { return (exchange.said, words.naming) }
        }
        return nil
    }

    /// The same as words, for who only wants to know what they are of: "previsão do tempo em Gramado", after "e no domingo?" too.
    static func askedAbout(_ earlier: [RecentConversation.Exchange]) -> String {
        subject(in: earlier).map { $0.said + "\n" + $0.words } ?? ""
    }

    private static func namesAnotherPlace(_ words: StandaloneQuestion.SearchWords) -> Bool {
        let named = TextNormalizer.words(TextNormalizer.normalize(words.naming))
        return !words.isQuestion && words.naming == words.own && named.count > 1 && !StandaloneQuestion.saysOnlyADay(words.naming) && ["em", "no", "na", "nos", "nas", "de", "do", "da", "in", "of", "at"].contains(named[0])
    }

    /// "Quer que eu pesquise?" and "posso ajudar em algo mais?" ask for nothing that is missing.
    private static let offers = [
        #"^(?!(?:o que|qual|quais|quem|onde|what|which|who|where)\b).*\b(?:que eu|posso|devo|quer|me to|want to|like to|(?:should|shall|can|may|could) i)\b.*\b(?:pesquis|procur|busc|busq|search|look (?:\w+ )?up|google|web|internet|online)"#,
        #"\b(?:posso|(?:can|may|could) i)\b.*\b(?:ajud|help|assist)|\b(?:algo mais|mais algum|anything else)\b"#,
    ]

    /// The question that `text`, which does not know, asks the person back: "I can't tell what 'it' is. Which building do you mean?"
    static func questionBack(in text: String) -> String? {
        sentences(of: text).last { $0.hasSuffix("?") && !matches($0, offers) }.map(String.init)
    }

    /// Each with the mark that ends it. "St. Paul" and "Dr. Ana" end none.
    private static func sentences(of text: String) -> [Substring] {
        var sentences: [Substring] = [], start = text.startIndex
        while let end = text.range(of: #"([!?…]|(?<!\b\p{Lu}\p{L}{0,3})\.)\s+|\n"#, options: .regularExpression, range: start..<text.endIndex) {
            sentences.append(text[start..<end.upperBound])
            start = end.upperBound
        }
        return (sentences + [text[start...]]).map(trimmed).filter { !$0.isEmpty }
    }

    private static func trimmed(_ text: Substring) -> Substring {
        let text = text.drop(while: \.isWhitespace)
        return text.lastIndex { !$0.isWhitespace }.map { text[...$0] } ?? text
    }

    private static func matches(_ sentence: some StringProtocol, _ patterns: [String]) -> Bool {
        let plain = TextNormalizer.normalize(String(sentence))
        return patterns.contains { plain.range(of: $0, options: .regularExpression) != nil }
    }

    // MARK: - What "isso" is

    /// Said by the app of itself.
    private static let refusing = [
        #"^(?:(?:infelizmente|desculpe|desculpa|lamento|sinto muito) (?:mas )?)?(?:eu )?nao (?:achei|encontrei|localizei|consegui|consigo|posso|pude|entendi|sei)\b"#,
        #"^(?:(?:sorry|unfortunately|i m sorry|i m afraid) (?:but )?)?i (?:can ?t|cannot|can not|could ?n ?t|could not|was ?n ?t able|was not able|a?m not able|a?m unable|(?:did ?n ?t|did not) (?:find|understand|see|get|catch))\b"#,
    ]
    /// "Quer que eu abra?" of what it could do next, "me diga o número" of what it needs, and "claro!" of nothing.
    private static let offering = [
        #"^(?:voce )?(?:quer|gostaria|prefere|deseja) que eu\b|^(?:posso|devo)\b|^(?:do you want|would you like|want) me to\b|^(?:should|shall|can|may) i\b"#,
    ]
    private static let needing = [
        #"^(?:por favor )?me (?:diga|diz|fale|fala|informe|mande|manda|passe|passa)\b|\bpreciso (?:de|do|da|que|saber)\b"#,
        #"^(?:please )?(?:tell me|let me know|give me|send me)\b|\bi need\b"#,
    ]
    private static let courtesy = #"^(?:claro|certo|ok|okay|entendi|beleza|perfeito|sure|got it|of course|all ?right|no problem)$"#
    /// The answer to these may be a question, asked by whoever wrote it: "o que a Ana perguntou", "me conta uma charada".
    private static let ofSomebody: Set<String> = [
        "le", "leia", "ler", "escrito", "escrita", "escreveu", "disse", "falou", "perguntou", "respondeu", "mandou", "pergunta", "perguntas", "piada", "charada",
        "adivinha", "enigma", "letra", "citacao", "read", "written", "wrote", "said", "says", "asked", "replied", "answered", "sent", "question", "questions", "joke",
        "riddle", "lyrics", "quote", "line",
    ]
    /// "What did Ana ask", "o que diz a placa", and not "did you send it" nor "me diz quem ganhou".
    private static let bySomebody = [
        #"\bo que (?:\w+ ){0,2}(?:diz|dizem|fala|falam|pergunta|perguntam|responde|respondem)\b"#,
        #"\b(?:did|does)\b(?! (?:you|i)\b).*\b(?:say|ask|write|send|reply|answer)\b"#,
    ]

    /// What only the app would say of a text it was to write or to read. "Não posso ir" may be the text.
    private static let unable = [
        #"\bnao (?:achei|encontrei|localizei|entendi)\b|\bnao (?:consegui|consigo|posso|pude) (?:ver|ler|abrir|acessar|achar|encontrar|localizar|identificar|entender|escrever|resumir|criar|ajudar)\b"#,
        #"\bi (?:can ?t|cannot|can not|could ?n ?t|could not|was ?n ?t able to|was not able to|a?m not able to|a?m unable to) (?:see|read|open|access|find|locate|identify|understand|write|summarize|create|help)\b"#,
        #"\bi (?:did ?n ?t|did not) (?:find|understand|see|catch)\b"#,
    ]
    private static let opensAsking = #"^(?:(?:e|mas|para|pra|sobre|de|em|com|por|a|and|but|about|for|to|from|in|on|with) )*(?:o que|que|qual|quais|quem|onde|quando|quant[oa]s?|como|what|which|who|whose|where|when|how)\b"#
    /// "Escrever mais sobre o quê?"
    private static let endsAsking = #"\b(?:o que|que|quem|onde|what|who|whom|where)$"#
    /// "O que você quer que eu traduza?", "qual texto?": from whoever was to change a text and sees none.
    private static let ofAText = [
        #"\b(?:traduz|translat)"#,
        #"^(?:o que|qual|que|what|which)\b.*\b(?:encurt|shorten|resum|summar|corrig|correct|reescrev|rewrit|texto|text|trecho|frase|sentence)"#,
    ]
    /// The text was to ask, or to say no: "perguntando que horas ele chega", "dizendo que não achei a chave".
    private static let toAsk = #"\b(?:pergunt\w*|saber|ask\w*|wonder\w*|question\w*|charada|enigma|riddle|que horas|quando|onde|quem|qual|quais|quant[oa]s?|what|which|who|where|when|how)\b"#
    private static let toDeny = #"\b(?:nao|nem|desculp\w*|not|sorry|apolog\w*|(?:ca|could|did|was|do|wo|is|have) ?n ?t)\b"#
    private static let joiningWords: Set<String> = [
        "que", "qual", "quais", "quem", "onde", "como", "quando", "voce", "para", "pra", "por", "com", "uma", "what", "which", "who", "where", "when", "how", "the", "did",
        "does", "was", "are", "you", "from", "for", "and",
    ]

    /// What of `answer`, given to `request`, "escreve isso nas notas" may be about: never what the app asked ("Divide por 3 o quê?"),
    /// could not do ("Não achei isso na tela.") or only let the person know ("Já está assim."). Empty when that is all there is.
    static func told(in answer: String, to request: String) -> String {
        guard !SpokenMessages.isNotice(answer) else { return "" }
        let sentences = sentences(of: answer), writing = FastPathEngine().writing(in: request, afterText: true)?.kind
        // All of it is what was asked for: "cadê você" in English, the same text in fewer words. "Não consegui ler o texto" is not.
        if StandaloneQuestion.asksForWords(request) || writing == .remake {
            return sentences.last.map { isAboutTheRequest($0, request) || matches($0, unable) && isInItsWords($0, request) } == true ? "" : answer
        }
        // "Não consegui ir", in a message that was to say so, and not "claro! Sobre o quê?".
        if writing != nil || WritingRequest.noun(leftBy: request, isOfTheScreen: true) != nil {
            let told = sentences.filter { !matches($0, [courtesy]) }, asks = matches(request, [toAsk]), denies = matches(request, [toDeny])
            let isNoText = !told.isEmpty && told.allSatisfy { $0.hasSuffix("?") ? !asks && matches($0, [opensAsking, endsAsking]) : !denies && matches($0, unable) }
            return isNoText ? "" : answer
        }
        let words = TextNormalizer.words(TextNormalizer.normalize(request))
        let isOfSomebody = !ofSomebody.isDisjoint(with: words) || matches(request, bySomebody)
            || StandaloneQuestion.searchWords(request).isQuestion && WritingRequest.noun(naming: words[...]) != nil
        var told = answer[...]
        for (index, sentence) in sentences.enumerated().reversed() {
            guard isOfSomebody ? isAboutTheRequest(sentence, request) || index > 0 && matches(sentence, offering)
                    : sentence.hasSuffix("?") || matches(sentence, needing + refusing + [courtesy]) else { break }
            told = answer[..<sentence.startIndex]
        }
        let left = String(trimmed(told))
        return declines(left) || matches(firstSentence(left), isOfSomebody ? unable : refusing) && !matches(left, [answersAnyway]) ? "" : left
    }

    /// "Qual mensagem?", "o que você quer que eu traduza?": asked of the request, in its own words, and not by whoever wrote what was
    /// to be read.
    private static func isAboutTheRequest(_ sentence: Substring, _ request: String) -> Bool {
        sentence.hasSuffix("?")
            && (matches(sentence, ofAText) || matches(sentence, [opensAsking] + offering) && isInItsWords(sentence, request))
    }

    private static func isInItsWords(_ sentence: Substring, _ request: String) -> Bool {
        func words(_ text: String) -> Set<String> { Set(TextNormalizer.words(TextNormalizer.normalize(text)).filter { $0.count > 2 && !joiningWords.contains($0) }) }
        return !words(request).isDisjoint(with: words(String(sentence)))
    }

    /// Whether `page` is a web search for words that only point at what was said: the model copied the request instead of
    /// naming what it is about.
    private static func searchesLooseWords(_ page: URL, of request: String) -> Bool {
        guard let web = SearchSites.webSearchPage(for: "a"), page.host == web.host, page.path == web.path,
              let query = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "q" })?.value else { return false }
        let searched = StandaloneQuestion.searchWords(query.replacingOccurrences(of: "+", with: " ")), asked = StandaloneQuestion.searchWords(request)
        return asked.lean != .none
            && (searched.lean == .surely || TextNormalizer.normalize(searched.own) == TextNormalizer.normalize(asked.own))
    }

    static func declines(_ text: String) -> Bool {
        // Only how it opens: "A capital é Camberra. A população não é algo que eu saiba" has an answer.
        let first = TextNormalizer.normalize(String(firstSentence(text))), all = TextNormalizer.normalize(text)
        return declining.contains { first.range(of: $0, options: .regularExpression) != nil }
            && all.range(of: answersAnyway, options: .regularExpression) == nil
    }

    /// The same, and whatever else it says that it cannot do: nothing to tell whoever did not ask the assistant.
    static func refuses(_ text: String) -> Bool {
        declines(text) || TextNormalizer.normalize(text).range(of: #"^(?:eu )?nao (?:consigo|posso)\b|^i (?:can ?t|cannot|can not)\b"#, options: .regularExpression) != nil
    }

    private static func firstSentence(_ text: String) -> Substring {
        let text = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let end = text.range(of: #"[.!?](?=\s)|\n"#, options: .regularExpression) else { return text }
        let first = text[..<end.lowerBound]
        // "Desculpe. Não sei."
        return openings.contains(TextNormalizer.normalize(String(first))) ? text : first
    }

    /// The first words may still turn into "não consigo ver": they wait, so that is never on the pill for an instant.
    static func mayDecline(_ text: String) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(text))
        guard let first = words.first else { return true }
        if words.count == 1, ["essa", "esta", "isso", "isto", "that", "this", "it"].contains(first) { return true }
        // "Essa pergunta sobre a população de Camberra não é algo que…": what is refused comes first.
        if words.count < 14, ["essa pergunta", "esta pergunta", "essa informacao", "esta informacao", "that question", "this question", "that information"]
            .contains(words.prefix(2).joined(separator: " ")) { return true }
        if words.count < 8, ["isso nao", "isto nao", "that s", "that is", "that isn", "it s"].contains(words.prefix(2).joined(separator: " ")) {
            return words.count < 3 || words[1].hasPrefix("nao") || words.contains("not") || words[1] == "isn"
        }
        return words.count < 6 && (openings.contains(first) || (first == "eu" && words.count < 3))
    }

    static func searched(
        _ stream: AsyncThrowingStream<PlannedStep, Error>, for request: String, earlier: [RecentConversation.Exchange] = [], generation: UInt64
    ) -> AsyncThrowingStream<PlannedStep, Error> {
        let pointsAtTheScreen = !aboutTheScreen.isDisjoint(with: TextNormalizer.words(TextNormalizer.normalize(request))), isTheirs = isOfThePerson(request)
        let stream = isTheirs || RequestHints.isMadeHere(RequestHints.words(request)) ? keptOffTheWeb(stream, for: request, isTheirs: isTheirs) : stream
        // About what is in front, the model's own words are all there is to say.
        guard !pointsAtTheScreen else { return stream }
        return searched(stream, page: searchPage(for: request, after: earlier), generation: generation,
                        isLoose: { searchesLooseWords($0, of: request) }, loose: SpokenMessages.requestNotUnderstood(heard: request),
                        otherwise: isTheirs || isAboutOwnThings(request) ? SpokenMessages.notFoundOnTheScreen() : nil)
    }

    /// `stream` without the web searches that would only give the person's own things away; and, in what is done on this Mac ("faz um e-mail pro
    /// Caio"), without one for words nobody said: the model copies the example of a search page now and then ("q=TERMS").
    private static func keptOffTheWeb(
        _ stream: AsyncThrowingStream<PlannedStep, Error>, for request: String, isTheirs: Bool
    ) -> AsyncThrowingStream<PlannedStep, Error> {
        let (steps, continuation) = AsyncThrowingStream<PlannedStep, Error>.makeStream(bufferingPolicy: .unbounded)
        let reading = Task {
            do {
                for try await step in stream {
                    if case let .action(action) = step, case let .openURL(page) = action.action, let words = wordsSearched(page) {
                        if isTheirs {
                            continuation.yield(.control(.answer(PlannerAnswer(text: SpokenMessages.notFoundOnTheScreen()))))
                            continue
                        }
                        if searchesForNothingSaid(words, in: request) { continue }
                    }
                    continuation.yield(step)
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in reading.cancel() }
        return steps
    }

    /// What `page` searches the web for; nil when it is not the page of a web search.
    static func wordsSearched(_ page: URL) -> String? {
        func place(_ page: URL) -> String? { page.host.map { ($0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0) + page.path } }
        guard let web = SearchSites.webSearchPage(for: "a"), place(page) == place(web) else { return nil }
        return (URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value ?? "").replacingOccurrences(of: "+", with: " ")
    }

    private static func searchesForNothingSaid(_ words: String, in request: String) -> Bool {
        // "Escreve pra ela sobre isso": what is searched for may have been said before.
        guard !StandaloneQuestion.leansOnWhatWasSaid(request) else { return false }
        return Set(RequestHints.words(words).filter { $0.count > 2 }).isDisjoint(with: RequestHints.words(request))
    }

    /// `loose`: what is said when the model searches for words that only point and there is no `page` to open in their place.
    static func searched(
        _ stream: AsyncThrowingStream<PlannedStep, Error>, page: URL?, generation: UInt64, isLoose: @escaping @Sendable (URL) -> Bool = { _ in false },
        loose: String = "", otherwise: String? = nil
    ) -> AsyncThrowingStream<PlannedStep, Error> {
        let (steps, continuation) = AsyncThrowingStream<PlannedStep, Error>.makeStream(bufferingPolicy: .unbounded)
        @Sendable func search(_ page: URL) -> PlannedStep {
            .action(ActionStep(
                id: UUID(), action: .openURL(page), rationale: SearchSites.browserSearchRationale, origin: .fastPath,
                provenance: StepProvenance(referencedElementIDs: [], textFromScreen: false, snapshotGeneration: generation)
            ))
        }
        let reading = Task {
            do {
                for try await step in stream {
                    switch step {
                    case let .answering(answer) where mayDecline(answer.text) || declines(answer.text):
                        continue
                    case let .control(.answer(answer)) where declines(answer.text):
                        if let question = questionBack(in: answer.text) {
                            continuation.yield(.control(.ask(question)))
                        } else if let page {
                            continuation.yield(search(page))
                            continuation.yield(.control(.done))
                        } else {
                            continuation.yield(.control(.answer(otherwise.map { PlannerAnswer(text: $0) } ?? answer)))
                        }
                    case let .action(step):
                        guard case let .openURL(asked) = step.action, asked != page, isLoose(asked) else {
                            continuation.yield(.action(step))
                            continue
                        }
                        continuation.yield(page.map(search) ?? .control(.cannot(loose)))
                    default:
                        continuation.yield(step)
                    }
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in reading.cancel() }
        return steps
    }
}
