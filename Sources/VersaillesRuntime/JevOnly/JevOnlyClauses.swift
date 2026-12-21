import Foundation
import VersaillesCore

/// Splits the rest of a request into steps ("clauses"), each answerable by the local grammar or by one
/// Jev choice over the screen.
///
/// A boundary is a comma/semicolon or a joining word ("e", "depois", "and", "then"), and only when the
/// next word is a verb that starts a step. So "pesquisa rock e roll" stays one clause, while
/// "pesquisa lo-fi e clica no primeiro vídeo" splits in two. Words keep the person's own spelling.
enum JevOnlyClauses {
    private static let joiners: Set<String> = ["e", "and", "depois", "entao", "then", "ai", "after"]

    /// Verbs (pt-BR and en, normalized: lowercase, no accents) that begin a step.
    private static let stepVerbs: Set<String> = [
        "abre", "abra", "abrir", "entra", "entre", "entrar", "vai", "va", "ir", "acessa", "acesse", "acessar",
        "pesquisa", "pesquise", "pesquisar", "procura", "procure", "procurar", "busca", "busque", "buscar",
        "clica", "clique", "clicar", "aperta", "aperte", "apertar", "pressiona", "pressione", "pressionar",
        "digita", "digite", "digitar", "escreve", "escreva", "escrever", "coloca", "coloque", "colocar",
        "poe", "ponha", "bota", "bote", "seleciona", "selecione", "selecionar", "escolhe", "escolha",
        "toca", "toque", "tocar", "rola", "role", "rolar", "volta", "volte", "voltar", "fecha", "feche",
        "cria", "crie", "criar", "manda", "mande", "envia", "envie", "salva", "salve", "marca", "marque",
        "open", "go", "search", "find", "click", "press", "tap", "type", "write", "select", "choose",
        "play", "scroll", "close", "create", "send", "save", "visit", "enter", "check",
    ]

    /// The clauses of `text`, in order, without the joining words between them.
    static func split(_ text: String) -> [String] {
        let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }
        var clauses: [[String]] = [[]]
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            let word = TextNormalizer.normalize(token)
            if let previous = clauses[clauses.count - 1].last {
                let afterPunctuation = previous.hasSuffix(",") || previous.hasSuffix(";")
                if joiners.contains(word) {
                    // "e", "and then", "e depois": skip the whole run of joiners if a step verb follows it.
                    var next = index + 1
                    while next < tokens.count, joiners.contains(TextNormalizer.normalize(tokens[next])) { next += 1 }
                    if next < tokens.count, stepVerbs.contains(TextNormalizer.normalize(tokens[next])) {
                        clauses.append([])
                        index = next
                        continue
                    }
                }
                if afterPunctuation, stepVerbs.contains(word) {
                    clauses.append([])
                }
            }
            clauses[clauses.count - 1].append(token)
            index += 1
        }
        let trim = CharacterSet(charactersIn: " ,;").union(.whitespacesAndNewlines)
        return clauses
            .map { $0.joined(separator: " ").trimmingCharacters(in: trim) }
            .filter { !$0.isEmpty }
    }

    /// First words of a clause that ask for new text instead of repeating the person's words.
    private static let composeVerbs: Set<String> = [
        "escreve", "escreva", "escrever", "write", "redige", "redija", "compoe", "componha", "compose",
        "responde", "responda", "reply", "resume", "resuma", "summarize", "traduz", "traduza", "translate",
        "preenche", "preencha", "fill",
    ]

    /// Whether the clause starts with a verb that may mean "compose new text" and so is worth the
    /// `compose` question (the Jev answers it in the same call as the choice).
    static func mayComposeText(_ clause: String) -> Bool {
        guard let first = TextNormalizer.words(TextNormalizer.normalize(clause)).first else { return false }
        return composeVerbs.contains(first)
    }
}
