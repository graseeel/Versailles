import Foundation

/// The person takes the request back without naming an action: "não", "ainda não", "deixa pra lá", "never mind".
///
/// `RequestIntent` uses it inside a request ("manda oi pra Ana, não, deixa pra lá"): what was asked before no longer
/// counts, and only a new request with its own verb does. The session uses it for an answer that is nothing but a
/// refusal, which ends the request without asking the model.
public enum RequestRefusal {
    /// Whether `text` says no and nothing else. "Não, a Ana Paula" and "não, manda amanhã" say something else, and so
    /// does "não fecha, só minimiza".
    public static func isRefusal(_ text: String) -> Bool {
        let pieces = SafetyTextAnalysis.normalized(text)
            .split(whereSeparator: { ",;.!?:…\n".contains($0) })
            .map { RequestIntent.words(String($0)) }.filter { !$0.isEmpty }
        // "Não sei" is an answer the model should hear.
        guard pieces.allSatisfy({ withdraws($0) || $0.allSatisfy(company.contains) || laterAlone.contains($0) }),
              !pieces.contains(where: { !unsure.isDisjoint(with: $0) }) else { return false }
        return pieces.contains { withdraws($0) || laterAlone.contains($0) }
    }

    /// Whether a refusal leaves no doubt that the person dropped the request: "cancela", "deixa pra lá", "mudei de ideia",
    /// "não faz isso". A bare "não" may only answer the question ("Mais alguma coisa antes de mandar?"), so the model hears
    /// it, and nothing asked before it is released any more.
    public static func dropsRequest(_ text: String) -> Bool {
        guard isRefusal(text) else { return false }
        let words = RequestIntent.words(SafetyTextAnalysis.normalized(text))
        let all = Set(words)
        if !all.isDisjoint(with: deferring) { return false }
        if !all.isDisjoint(with: dropping.subtracting(["skip", "leave"])) { return true }
        if !all.isDisjoint(with: ["faz", "faca", "fazer"]) || all.contains("do") && !all.isDisjoint(with: ["dont", "don", "not"]) { return true }
        return all.isSuperset(of: ["never", "mind"]) || all.isSubset(of: ["don", "t", "dont", "please"])
    }

    /// Whether the words of one piece of a sentence (normalized) only take back what was asked.
    static func withdraws(_ words: [String]) -> Bool {
        let all = Set(words)
        if phrases.contains(where: { words.starts(with: $0) && words.dropFirst($0.count).allSatisfy(company.contains) }) { return true }
        if !all.isDisjoint(with: deferring), all.isSubset(of: deferringCompany) { return true }
        guard !all.isDisjoint(with: refusing.union(dropping)), !insists(words) else { return false }
        // "Isso não" may point at another item: "it" and "isso" only go with a word that drops the request.
        let hasDrop = !all.isDisjoint(with: dropping.union(doing))
        return all.subtracting(refusing).subtracting(dropping).allSatisfy {
            company.contains($0) || unsure.contains($0) || (hasDrop && (things.contains($0) || doing.contains($0)))
        }
    }

    /// How many words at the end of a clause take it back, for a recognizer that writes no comma: "manda oi pra Ana
    /// deixa pra lá". 0 when none do.
    public static func withdrawnTail(_ words: [String]) -> Int {
        tails.filter { words.count > $0.count && words.suffix($0.count).elementsEqual($0) && !insists(words) }
            .map(\.count).max() ?? 0
    }

    /// "Não esquece", "don't forget", "não cancela" ask again; they take nothing back.
    private static func insists(_ words: [String]) -> Bool {
        zip(words, words.dropFirst()).contains { ["nao", "t", "dont", "not"].contains($0) && insistedOn.contains($1) }
    }

    private static let phrases: [[String]] = [["nada", "disso"], ["let", "s", "not"], ["lets", "not"]]
    private static let refusing: Set<String> = [
        "nao", "nunca", "jamais", "nem", "negativo", "nenhum", "nenhuma",
        "no", "nope", "nah", "not", "never", "dont", "don",
    ]
    /// Words that drop or hold what was asked.
    private static let dropping: Set<String> = [
        "deixa", "deixe", "deixar", "esquece", "esqueca", "esquecer", "cancela", "cancele", "cancelar", "desisto", "desisti",
        "desiste", "espera", "espere", "esperar", "pera", "perai", "calma", "segura", "aguarda", "aguenta", "para", "pare",
        "parar", "chega", "basta", "brincadeira", "brincando", "zoeira",
        "mudei", "mudamos", "changed",
        "forget", "cancel", "hold", "wait", "nevermind", "stop", "enough", "abort", "scratch", "skip", "drop", "leave", "kidding",
        "joking",
    ]
    private static let insistedOn: Set<String> = [
        "esquece", "esqueca", "esquecer", "cancela", "cancele", "cancelar", "desiste", "para", "pare", "parar",
        "forget", "cancel", "stop", "abort", "skip", "drop", "wait",
    ]
    /// Verbs that name no action by themselves: "não faz isso", "não precisa", "don't do it".
    private static let doing: Set<String> = [
        "faz", "faca", "fazer", "precisa", "preciso", "quero", "queria", "do", "want", "need", "bother", "mind",
    ]
    private static let things: Set<String> = ["isso", "isto", "tudo", "nada", "it", "that", "this", "all", "anything", "nothing"]
    private static let unsure: Set<String> = ["sei", "acho", "know", "sure"]
    /// Words that add nothing to a refusal.
    private static let company: Set<String> = [
        "ainda", "agora", "hoje", "ja", "melhor", "pra", "la", "ca", "mais", "ai", "um", "uma", "o", "a", "so", "pouco", "pouquinho",
        "minuto", "minutinho", "segundo", "segundinho", "instante", "momento", "por", "favor", "obrigado", "obrigada", "valeu",
        "ok", "okay", "ah", "eh", "hum", "bom", "bem", "entao", "alias", "na", "verdade", "quer", "saber", "eu", "voce", "pode",
        "da", "dessa", "vez", "de", "jeito", "forma", "alguma", "pensar", "pedido", "envio", "desculpa", "mas",
        "ideia", "quieto", "my",
        "yet", "now", "on", "just", "please", "thanks", "thank", "you", "actually", "sorry", "oh", "i", "m", "t", "s", "way", "really",
        "absolutely", "rather", "better", "moment", "minute", "second", "sec", "the", "one", "anymore", "today", "out", "for", "but",
        "versailles",
    ]
    /// "Depois eu vejo", "deixa eu ver", "maybe later".
    private static let deferring: Set<String> = ["vejo", "vemos", "ver", "decido", "penso", "resolvo", "later", "tarde"]
    private static let deferringCompany: Set<String> = deferring.union([
        "depois", "eu", "a", "gente", "mais", "isso", "nos", "deixa", "deixe", "talvez", "antes", "primeiro", "pensar", "nao", "agora",
        "maybe", "perhaps", "i", "ll", "will", "do", "it", "see", "check", "let", "me", "no", "not", "now",
    ])
    /// Refusals only when they are the whole answer: inside a request they set the order of things.
    private static let laterAlone: [[String]] = [["depois"], ["talvez", "depois"], ["outra", "hora"], ["later"]]
    private static let tails: [[String]] = [
        ["deixa", "pra", "la"], ["deixa", "para", "la"], ["esquece"], ["esquece", "isso"], ["cancela"], ["cancela", "isso"],
        ["nao", "espera"], ["nao", "deixa"], ["melhor", "nao"], ["depois", "eu", "vejo"],
        ["deixa", "quieto"], ["mudei", "de", "ideia"], ["changed", "my", "mind"],
        ["never", "mind"], ["nevermind"], ["forget", "it"], ["cancel", "that"], ["cancel", "it"], ["hold", "on"], ["no", "wait"],
    ]
}
