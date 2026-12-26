import Foundation
import VersaillesCore

/// What is said to the assistant and asks for nothing to be done: thanks, praise, "that's not it", a greeting, and questions
/// about it. Answered on this Mac, in few words and in the language they were said in.
///
/// The whole request must be that. The words come from closed classes, so "muito bom" is praise and "muito bom esse bolo" is
/// about a cake; anything else in the sentence is somebody else's to understand.
struct SmallTalk: Hashable, Sendable {
    enum Kind: Hashable, Sendable, CaseIterable {
        case thanks, praise, notThat
        case greeting, howItIs
        case whoItIs, whoMadeIt, itsModel, itsName, whatItDoes

        /// Gone from the pill in a moment: there is nothing in it to read.
        var isCourtesy: Bool { [.thanks, .praise, .notThat].contains(self) }
        var isAboutIt: Bool { [.whoItIs, .whoMadeIt, .itsModel, .itsName, .whatItDoes].contains(self) }
    }

    let kind: Kind
    /// The language of the words.
    let portuguese: Bool

    static func read(_ request: String, wakeWords: Set<String> = names) -> SmallTalk? {
        guard request.count <= 80, !StopPhrases.stopsTheAssistant(request) else { return nil }
        var words = TextNormalizer.words(TextNormalizer.normalize(request.replacingOccurrences(of: "’", with: "'")))
            .flatMap { $0.split(separator: "'").map(String.init) }
        words.removeAll { wakeWords.contains($0) || $0 == "versailles" }
        while words.count > 1, let first = words.first, leadIns.contains(first) { words.removeFirst() }
        guard (1...9).contains(words.count) else { return nil }
        let said = words.joined(separator: " ")
        // "Ficou bom?", "is that wrong?": asked, not told, and "Que bom!" is no answer.
        let isAsked = request.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
        for (kind, portuguese, expression) in expressions where matches(said, expression) {
            return isAsked && kind.isCourtesy ? nil : SmallTalk(kind: kind, portuguese: portuguese)
        }
        // "Bom…" and "so…" alone only begin a sentence.
        if isAsked || words.count == 1 && (Self.portuguese.notAlone.contains(words[0]) || english.notAlone.contains(words[0])) { return nil }
        for language in [Self.portuguese, english] {
            if let kind = courtesy(words[...], language) { return SmallTalk(kind: kind, portuguese: language.isPortuguese) }
        }
        return nil
    }

    /// Thanks or praise, or one after the other: "valeu, ficou perfeito", "great, thank you". Each part is one by itself, so there is still
    /// nothing else in the sentence. Of two, the thanks are what gets a word back, and "não era isso" goes before both.
    private static func courtesy(_ words: ArraySlice<String>, _ language: Language) -> Kind? {
        let groups = [(Kind.thanks, language.thanks), (.praise, language.praise)]
        func single(_ part: ArraySlice<String>) -> Kind? {
            if let (kind, _) = groups.first(where: { _, group in part.contains(where: group.core.contains) && part.allSatisfy { group.core.contains($0) || group.around.contains($0) } }) { return kind }
            let said = part.joined(separator: " ")
            return expressions.first { $0.0.isCourtesy && $0.1 == language.isPortuguese && matches(said, $0.2) }?.0
        }
        guard words.contains(where: { word in groups.contains { $0.1.core.contains(word) } }) else { return nil }
        if let whole = single(words) { return whole }
        for cut in words.indices.dropFirst() {
            guard let first = single(words[..<cut]) else { continue }
            let rest = words[cut...].drop { leadIns.contains($0) || ["mas", "e", "but", "and"].contains($0) }
            if let other = single(rest) ?? courtesy(rest, language) { return [.notThat, .thanks].first { $0 == first || $0 == other } ?? first }
        }
        return nil
    }

    /// Whether it is that, or how it begins ("bom…", "thank…"): the name of an author may have those words, and saying them
    /// does not call that author.
    static func isTalk(_ request: String) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(request))
        return read(request) != nil || words.count == 1 && (portuguese.notAlone.contains(words[0]) || english.notAlone.contains(words[0]))
    }

    /// `turn` chooses among a few, so that two in a row are not the same.
    func reply(_ turn: Int) -> String { reply(turn, on: .current) }

    func reply(_ turn: Int, on system: HostSystem) -> String {
        let names = SystemNames.on(system)
        let told = switch kind {
        case .thanks: portuguese ? ["De nada!", "Imagina!", "Por nada!"] : ["You’re welcome!", "Anytime!", "No problem!"]
        case .praise: portuguese ? ["Que bom!", "Valeu!", "Fico feliz em ajudar!"] : ["Glad to help!", "Thank you!", "Great!"]
        case .notThat:
            portuguese ? ["Desculpe. Diga de outro jeito.", "Errei. Pode dizer de outro jeito?"] : ["Sorry. Try saying it another way.", "My mistake. Can you say it another way?"]
        case .greeting: portuguese ? ["Oi! O que vamos fazer?", "Olá! Pode pedir."] : ["Hi! What are we doing?", "Hello! Go ahead."]
        case .howItIs: portuguese ? ["Tudo pronto por aqui. O que vamos fazer?"] : ["All set here. What are we doing?"]
        case .whoItIs:
            [portuguese ? "Sou o Versailles, um assistente para usar o \(names.computer) por voz. Não sou uma pessoa: leio a tela e faço o que você pede."
                : "I’m Versailles, an assistant for using your \(names.computer) by voice. I’m not a person: I read the screen and do what you ask."]
        case .whoMadeIt:
            [portuguese ? "Sou um projeto de código aberto, feito por quem contribui no GitHub."
                : "I’m an open source project, made by the people who contribute on GitHub."]
        case .itsModel:
            [portuguese ? "Uso os modelos que você escolheu \(names.inSettings). Contas, horas e comandos simples eu resolvo no próprio \(names.computer)."
                : "I use the models you chose in Settings. Sums, the time and simple commands I do on this \(names.computer)."]
        case .itsName: [portuguese ? "Versailles." : "Versailles."]
        case .whatItDoes:
            [portuguese ? "Uso o \(names.computer) por você. Peça, por exemplo: “abre o \(names.browser)”, “aumenta o volume” ou “quanto é 15% de 80”."
                : "I use your \(names.computer) for you. Ask, for example: “open \(names.browser)”, “turn up the volume” or “what’s 15% of 80”."]
        }
        return told[abs(turn) % told.count]
    }

    // MARK: - Talk for the model

    /// Asks to be told something, or what the assistant thinks: a joke, how a thing works. Nothing of the people or of the
    /// place, which nobody but them could tell.
    static func asksToTalk(_ request: String) -> Bool { StandaloneQuestion.asksToBeTold(request) || StandaloneQuestion.asksWhatItThinks(request) }

    // MARK: - Words

    private typealias Group = (core: Set<String>, around: Set<String>)
    private struct Language {
        let isPortuguese: Bool
        let thanks: Group, praise: Group
        let notAlone: Set<String>
    }

    private static let leadIns: Set<String> = ["ah", "oh", "nossa", "uau", "wow", "opa", "ok", "ta", "beleza", "ei", "hey", "poxa", "puxa", "ai", "aí", "hum", "hmm"]

    private static let portuguese = Language(
        isPortuguese: true,
        thanks: (["obrigado", "obrigada", "obrigadao", "brigado", "brigada", "brigadao", "valeu", "agradecido", "agradecida"],
                 ["muito", "muitissimo", "mesmo", "demais", "por", "isso", "tudo", "pela", "ajuda", "viu", "de", "novo", "voce", "era", "e", "so"]),
        praise: (["bom", "boa", "otimo", "otima", "perfeito", "perfeita", "excelente", "incrivel", "maravilha", "maravilhoso", "sensacional", "genial",
                  "fantastico", "fantastica", "demais", "massa", "show", "inteligente", "esperto", "esperta", "parabens", "certinho", "adorei", "gostei", "arrasou", "brilhante"],
                 ["muito", "super", "que", "foi", "ficou", "e", "isso", "mesmo", "voce", "vc", "mandou", "trabalho", "de", "mais", "ai", "o", "sempre", "assim"]),
        notAlone: ["bom", "demais", "show", "massa"])
    private static let english = Language(
        isPortuguese: false,
        thanks: (["thanks", "thank", "thx", "cheers"],
                 ["you", "so", "very", "much", "a", "lot", "for", "that", "the", "your", "help", "again", "many", "s", "was", "it", "all"]),
        praise: (["good", "great", "awesome", "amazing", "perfect", "excellent", "nice", "wonderful", "brilliant", "fantastic", "smart", "impressive", "congratulations",
                  "congrats"],
                 ["very", "really", "so", "that", "s", "is", "was", "you", "re", "are", "it", "job", "work", "one", "did", "a", "the", "this", "just"]),
        notAlone: ["good", "thank"])

    private static let sentences: [(Kind, Bool, String)] = [
        (.praise, true, "(?:voce |vc )?(?:mandou|foi) (?:muito |super )?bem(?: demais)?"),
        (.praise, false, "(?:very )?well done|you did (?:very |really |so )?well|i (?:love|like) (?:it|that|this|you)|you rock"),
        (.notThat, true, "(?:nao|num) (?:era|foi|e) (?:bem )?(?:isso|assim|esse|essa)(?: (?:que|o que) eu (?:pedi|disse|falei|queria|quis))?(?: nao)?"
            + "|(?:voce |vc )?(?:errou|entendeu errado|me entendeu mal)(?: de novo)?|(?:isso )?(?:ta|esta|foi|e) errado|resposta errada|nada a ver"),
        (.notThat, false, "(?:no )?(?:that|this|it) (?:s|is|was) (?:not|wrong)(?: (?:it|right|that|what i (?:asked|asked for|said|meant|wanted)))?"
            + "|(?:no )?(?:that|this|it) (?:isn t|wasn t) (?:it|right|what i (?:asked|asked for|said|meant|wanted))|you(?: re| are| got it| got that)? wrong"
            + "|not what i (?:asked|asked for|said|meant|wanted)|you misunderstood(?: me)?|wrong answer"),
        (.greeting, true, "(?:oi|ola|oie|e ai|bom dia|boa tarde|boa noite|oi oi)"),
        (.greeting, false, "(?:hi|hello|hey|hi there|hello there|good morning|good afternoon|good evening)"),
        (.howItIs, true, "(?:(?:oi|ola|e ai|bom dia|boa tarde|boa noite) )?(?:tudo (?:bem|bom|certo)(?: (?:ai|com voce|contigo))?|como (?:vai|voce esta|voce ta|vai voce|voce vai))"),
        (.howItIs, false, "(?:(?:hi|hello|hey) )?(?:how are you(?: doing)?(?: today)?|how s it going|what s up)"),
        (.whoItIs, true, "(?:quem|o que) (?:e|que e) (?:voce|vc)(?: mesmo)?|(?:voce|vc) e (?:quem|o que)"
            + "|(?:voce|vc) e (?:um |uma |de )?(?:robo|humano|humana|pessoa|ia|inteligencia artificial|gente|verdade|real|maquina|computador)"
            + "|(?:voce|vc) e o (?:chatgpt|claude|gemini|siri)"),
        (.whoMadeIt, true, "(?:por )?quem (?:foi que |que )?(?:te|lhe) (?:fez|criou|desenvolveu|programou)|quem (?:fez|criou|desenvolveu|programou) (?:voce|vc)"
            + "|(?:por )?quem (?:voce|vc) foi (?:feito|criado|desenvolvido)|(?:voce|vc) foi (?:feito|criado|desenvolvido) por quem"),
        (.itsModel, true, "(?:qual|quais) (?:e |sao )?(?:o |os )?(?:seu|teu|seus|teus) modelos?(?: de (?:ia|texto|linguagem))?"
            + "|(?:qual|que|quais) (?:e o |o |sao os )?modelos?(?: de (?:ia|texto|linguagem))? (?:e |que )?(?:voce|vc)(?: (?:usa|e|esta usando|ta usando))?"
            + "|(?:voce|vc) usa (?:qual|que) modelo"),
        (.whoItIs, false, "(?:who|what) are you|are you (?:a |an )?(?:human|person|robot|real|ai|machine|computer|chatgpt|claude|gemini|siri)"),
        (.whoMadeIt, false, "who (?:made|created|built|developed|programmed) you|who (?:were|are) you (?:made|created|built) by"),
        (.itsModel, false, "(?:what|which) (?:ai |language |text )?models? (?:are you(?: using)?|do you use|do you run on)|(?:what|which) (?:s|is) your model"),
        (.itsName, true, "(?:qual|qual e) (?:o )?(?:seu|teu) nome|como (?:e que )?(?:voce|vc) se chama|como (?:eu )?(?:te|posso te) (?:chamo|chamar)"),
        (.itsName, false, "what (?:s|is) your name|what (?:do|should|can) i call you"),
        (.whatItDoes, true, "(?:o )?que (?:e que |mais )?(?:voce|vc) (?:sabe|pode|consegue|faz)(?: (?:fazer|faz))?(?: (?:por mim|para mim|pra mim|aqui|mais))?"
            + "|(?:voce|vc) (?:sabe|pode|consegue) fazer o que|como (?:e que )?(?:voce|vc) (?:pode|consegue) me ajudar|(?:em|no) que (?:voce|vc) (?:pode|consegue) (?:me )?ajudar"
            + "|para que (?:voce|vc) serve|como (?:voce|vc) funciona"),
        (.whatItDoes, false, "what (?:else )?can you do(?: for me)?|what do you do|how can you help(?: me)?|what can i ask(?: you)?|how do you work"),
    ]

    /// Compiled once: every partial transcript is tried against all of them.
    private static let expressions = sentences.map { kind, portuguese, pattern in
        (kind, portuguese, try? NSRegularExpression(pattern: "^(?:\(pattern))$"))
    }
    private static let names = Set(FastPathEngine().config.wakeWordVariants)

    private static func matches(_ text: String, _ expression: NSRegularExpression?) -> Bool {
        expression?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
