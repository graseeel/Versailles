import Foundation

/// "Volta como estava", "desfaz isso", "o de antes", "put it back": a text the assistant has just changed, as it was before.
///
/// Read by closed classes, and every word has to be in one: "volta a música anterior" and "desfaz a mala" name something else, and are no
/// request of a text. It only says what was asked: whether there is anything to put back is for who keeps it.
public enum GoingBack: Hashable, Sendable {
    /// One change back.
    case last
    /// "Volta o primeiro", "o original", "desfaz tudo": all of them.
    case first

    /// Numbers come in digits, "one" among them (`TextNormalizer`). Nil for any other request, for "desfaz" and "undo" with nothing after
    /// them, which are the command of the application, and for what is not to be done ("não desfaz isso"). `asks`: said with a question mark.
    /// `saysOfWhat`: only with words that speak of the text or of how it was; "põe isso de volta" is said of anything in a house.
    static func read(_ clauses: [[String]], asks: Bool = false, saysOfWhat: Bool = false) -> GoingBack? {
        var complains = false, denies = false, words: [String] = []
        for clause in clauses {
            guard var rest = clause.first.map({ _ in clause[...] }) else { continue }
            // "Não", "eu não gostei", "ficou pior": why, and not what.
            if rest.count == 1, ["no", "nope"].contains(rest[rest.startIndex]) { continue }
            if let first = rest.first, ["eu", "i"].contains(first), rest.dropFirst().first.map(denying.contains) == true { rest = rest.dropFirst() }
            if let first = rest.first, denying.contains(first) {
                let isAComplaint = rest.dropFirst().first.map(complaining.contains) == true || rest.count > 2 && disliking.contains(Array(rest.prefix(3)).joined(separator: " "))
                if isAComplaint { rest = rest.dropFirst(2) } else if rest.count == 1 { rest = [] }
                complains = complains || isAComplaint
            }
            if rest.first == "ficou" || rest.first == "piorou" || rest.first == "estragou" {
                complains = true
                rest = rest.drop { !verbs.contains($0) }
            }
            denies = denies || !denying.isDisjoint(with: rest) && !rest.contains("nem")
            words += rest
        }
        guard !denies, !words.isEmpty, words.count <= 16, words.allSatisfy(known.contains) else { return nil }
        let said = " " + words.joined(separator: " ") + " "
        func says(_ pattern: String) -> Bool { said.range(of: pattern, options: .regularExpression) != nil }
        if goesToAnother(words), !says(asItWas) { return nil }
        if saysOfWhat, !says(asItWas), !says(original), !says(aChange), versions.isDisjoint(with: words) { return nil }
        let undoes = !undoing.isDisjoint(with: words), moves = !returning.isDisjoint(with: words), leaves = !leaving.isDisjoint(with: words)
        let isPointed = words.contains { pointing.contains($0) || WritingRequest.isText($0) || changes.contains($0) }
        let isBefore = says(asItWas) || says(before) || says(broughtBack), prefers = says(preferring)
        // "Como estava?" wants to know, and "pode voltar como estava?" is only polite.
        if asks, !undoes, !moves, !leaves { return nil }
        let isOfTheStart = says(start), namesAVersion = words.contains { versions.contains($0) }
        // One of a list may be "o primeiro" too: only what goes back, or a version, is of the text as it was.
        if isOfTheStart, undoes || moves || isBefore || namesAVersion || says(original) && (leaves || prefers || words.count <= 3) { return .first }
        if undoes, isPointed || isBefore { return says(all) ? .first : .last }
        if isBefore, moves || leaves || prefers || words.allSatisfy({ !verbs.contains($0) }) { return .last }
        // "Volta isso", "volta mais uma", "não gostei, volta".
        if moves, says(" (isso|isto|it) | mais uma? ") || complains { return .last }
        return undoes && complains ? .last : nil
    }

    private static let asItWas = " (como|nem|igual|igualzinho|feito|conforme|jeito|jeitinho|forma|maneira|versao|texto|o|ao|no|pro|do|way|how|like|as|what|where|version|text|1) "
        + "(que |a |ja |it |that |this |i |we |you |there )*(estava|estavam|tava|tavam|era|eram|tinha|havia|estivesse|fosse|was|were|had|used to be|had been) "
    private static let before = " (de|do|da|como|que|o|a|tinha|estava|tava|era|melhor|preferia|prefiro|mais|igual|like|as|was|better|from|had) antes "
        + "| (like|as|was|had|better|from|1|version|text) before | antes (estava|tava|era) (melhor|bom|boa) "
        + "| (anterior|antigo|antiga|previous|older|earlier) | (the|my|old) old | old (1|version|text) "
    private static let broughtBack = " de volta | volta(r)? atras | (put|change|bring|take|switch|turn|set|roll|give) (it|that|this|them|(the|my) \\w+( \\w+)?) back "
        + "| (put|bring|change) back | (want|need) (it|that|this|(the|my) \\w+( \\w+)?) back | go back (on|to) (that|it|the \\w+) "
    private static let aChange = " (mudanca|alteracao|edicao|modificacao|traducao|translation)s? | (alteracoes|edicoes|modificacoes) | (the|that|this|last|my|your|all) (change|edit)s? "
    private static let preferring = " (prefiro|preferia|melhor|gostei|gostava|prefer|preferred|better|liked) "
    private static let start = " (primeiro|primeira|original|inicial|first|initial|originally) | (era|estava|tava|was) (no|at the|in the) (comeco|inicio|start|beginning) "
    private static let original = " original "
    private static let all = " (tudo|todas|everything|all) "

    /// "Volta pra nota anterior", "go back to the list": to another text, or to a place in one. "Volta pra versão anterior" is of the one there is.
    private static func goesToAnother(_ words: [String]) -> Bool {
        let after = words.drop { !returning.contains($0) }.dropFirst().drop { ["la", "ai", "aqui", "again", "me"].contains($0) }
        guard let first = after.first, towards.contains(first), let named = after.first(where: { places.contains($0) || versions.contains($0) }) else { return false }
        return !versions.contains(named)
    }
    private static let towards: Set<String> = ["para", "pra", "pro", "a", "ao", "aos", "na", "no", "em", "to", "on", "into"]

    private static let undoing = ActionVerbs.forms(["reverter", "restaurar"]).union([
        "desfaz", "desfaca", "desfazer", "desfaiz", "desfazendo", "undo", "revert", "restore",
    ])
    /// What takes the text back by itself.
    private static let returning = ActionVerbs.forms(["voltar", "retornar", "devolver"]).union(["voltasse", "volto", "back"])
    /// They only leave it as what follows says.
    private static let leaving = ActionVerbs.forms(["deixar", "colocar", "botar", "trazer", "ficar", "manter", "usar"]).union([
        "poe", "ponha", "por", "traz", "mantem", "quero", "queria", "faz", "faca", "fazer", "da", "make", "leave", "put", "keep", "want", "use", "bring", "give", "get", "go",
        "take", "change", "switch", "turn", "set", "roll", "have", "need",
    ])
    private static let verbs = undoing.union(returning).union(leaving)
    private static let pointing: Set<String> = ["isso", "isto", "ele", "ela", "tudo", "ultima", "ultimo", "it", "this", "that", "everything", "last", "all", "coisa", "thing"]
    private static let changes: Set<String> = [
        "mudanca", "mudancas", "alteracao", "alteracoes", "troca", "trocas", "edicao", "edicoes", "modificacao", "modificacoes", "traducao", "fez", "mudou", "trocou", "mexeu",
        "alterou", "change", "changes", "edit", "edits", "did", "changed", "translation",
    ]
    private static let versions: Set<String> = ["versao", "texto", "jeito", "version", "text", "way", "wording"]
    private static let denying: Set<String> = ["nao", "nunca", "nem", "not", "don", "dont", "never"]
    /// After "não": it is said of the text, and forbids nothing.
    private static let complaining: Set<String> = ["gostei", "curti", "gosto", "ficou", "era", "presta", "prestou", "rolou", "amei", "combinou", "good", "thanks"]
    private static let disliking: Set<String> = ["don t like", "dont like it", "not what i"]

    /// What may be said around it and changes nothing.
    private static let around: Set<String> = [
        "por", "favor", "pfv", "pf", "para", "pra", "pro", "mim", "me", "a", "o", "as", "os", "ao", "aos", "de", "do", "da", "dos", "das", "no", "na", "em", "com", "um", "uma", "e", "que", "se",
        "nem", "ai", "la", "aqui", "entao", "agora", "ja", "mesmo", "mais", "so", "eu", "voce", "vc", "ce", "pode", "poderia", "podia", "consegue", "favorzinho", "tem", "como", "ser",
        "esse", "essa", "esses", "essas", "este", "esta", "meu", "minha", "seu", "sua", "todo", "toda", "todos", "todas", "ah", "eh", "oh", "ih", "opa", "ops", "putz", "poxa", "eita", "hum", "mas", "ta", "bom", "boa", "bem",
        "vez", "atras", "tudo", "obrigado", "obrigada", "valeu", "isso", "ne", "viu", "melhor", "acabou", "disso", "ate", "antes", "igual", "igualzinho", "feito", "conforme", "jeitinho", "forma",
        "maneira", "estava", "estavam", "tava", "tavam", "era", "eram", "tinha", "havia", "estivesse", "fosse", "anterior", "antigo", "antiga", "primeiro", "primeira", "original", "inicial",
        "comeco", "inicio", "gostei", "gostava", "prefiro", "preferia", "disse", "ficou", "gente",
        "please", "the", "to", "an", "of", "in", "at", "on", "for", "and", "i", "you", "can", "could", "would", "will", "just", "now", "so", "is", "s", "d", "t", "m", "like", "liked", "as", "how", "what", "where",
        "was", "were", "had", "been", "be", "used", "there", "we", "before", "previous", "old", "older", "earlier", "first", "initial", "originally", "start", "beginning", "1", "ones", "back", "better",
        "prefer", "preferred", "actually", "wait", "hey", "hmm", "ok", "okay", "again", "more", "much", "my", "your", "thanks", "thank", "let", "exactly", "from", "them", "those", "these", "really",
    ]
    private static let places = WritingRequest.textNames.union([
        "recado", "bilhete", "carta", "nota", "anotacao", "convite", "resposta", "note", "letter", "reply", "invitation", "comeco", "inicio", "start", "beginning",
    ])
    private static let known = around.union(verbs).union(pointing).union(changes).union(versions).union(places).union(["conteudo", "content", "titulo", "title"])
}

extension FastPathEngine {
    /// What `text` asks to have back of what was just changed (`GoingBack`); nil for any other request. `saysOfWhat`: and for one that may be
    /// of anything, for words that nobody said to whom they are.
    public func goingBack(in text: String, saysOfWhat: Bool = false) -> GoingBack? {
        let said = withoutTheCall(text)
        // Between quotes, or after a colon, are words to write.
        guard !said.contains(where: { ":\"\u{201C}\u{201D}\u{AB}\u{BB}".contains($0) }) else { return nil }
        let clauses = said.split(whereSeparator: { ",;.!?\u{2026}\n".contains($0) }).map { TextNormalizer.words(TextNormalizer.normalize(String($0))) }
        return GoingBack.read(clauses, asks: said.contains("?"), saysOfWhat: saysOfWhat)
    }
}
