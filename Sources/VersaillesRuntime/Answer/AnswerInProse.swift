import Foundation
import VersaillesCore

/// The model sorts a question with a one-word note ("# fact") and now and then writes the words for the person bare after it, with no
/// `answer "…"` around them. They are the answer when words are what was asked for. After an order, they only tell what the model would do.
enum AnswerInProse {
    /// The notes that come before words for the person. `# changes` comes before a search.
    static let notes: Set<String> = ["fact", "screen", "talk"]

    /// Whether nothing in `request` is to be done: a question, or talk.
    static func isAsked(by request: String) -> Bool {
        // "Quanto custa? Abre o site": what is ordered after the question would be left undone.
        let parts = request.lowercased().replacingOccurrences(of: #"\s(?:e|and|then|depois)\s"#, with: ".", options: .regularExpression)
            .split { ".!?;:,\n".contains($0) }.map { RequestHints.words(String($0)) }.filter { !$0.isEmpty }
        return !parts.isEmpty && !parts.contains(where: orders)
    }

    private static func orders(_ part: [String]) -> Bool {
        // "Você pode abrir o Safari", "can you open Safari": an order, however it is asked.
        let words = Array(part.drop(while: polite.contains))
        guard let verb = words.first, !telling.contains(verb) else { return false }
        if wishing.contains(verb) { return knowing.isDisjoint(with: words) }
        return showing.contains(verb) || CalledByName.opensWithAnOrder((words.count > 1 ? words : words + ["isso"]).joined(separator: " "))
    }

    private static let polite: Set<String> = [
        "por", "favor", "voce", "vc", "pode", "poderia", "podia", "consegue", "tem", "como", "da", "pra", "para", "me", "eu", "agora", "entao", "ai", "ei", "oi",
        "please", "can", "could", "would", "will", "you", "i", "now", "so", "hey", "ok",
    ]
    private static let telling: Set<String> = [
        "diz", "diga", "dizer", "fala", "fale", "falar", "conta", "conte", "contar", "explica", "explique", "explicar", "le", "leia", "ler", "resume", "resuma",
        "resumir", "traduz", "traduza", "traduzir", "compara", "compare", "comparar", "descreve", "descreva", "descrever", "lista", "liste", "listar",
        "tell", "say", "explain", "read", "summarize", "sum", "translate", "describe", "define", "list",
    ]
    private static let wishing: Set<String> = ["quero", "queria", "gostaria", "preciso", "want", "wanna", "need", "i'd", "d", "like"]
    private static let knowing: Set<String> = ["saber", "entender", "conversar", "know", "understand", "talk", "chat"]
    private static let showing: Set<String> = ["mostra", "mostre", "mostrar", "show", "pesquisa", "pesquise", "pesquisar", "procura", "procure", "procurar", "search", "find", "look"]
}
