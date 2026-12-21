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
    /// Whether the normalized utterance is a stop/pause command.
    public static func isStop(normalized: String, config: FastPathConfig) -> Bool {
        var words = TextNormalizer.words(normalized)
        guard !words.isEmpty else { return false }
        let joined = words.joined(separator: " ")

        // Exact full-phrase stops.
        if config.stopPhrases.contains(joined) { return true }

        // Strip politeness/request lead-ins before the verb check, mirroring
        // the lead-ins the engine already accepts in the grammar:
        // "por favor para", "please stop", "pode parar", "can you stop".
        let leadIns: [[String]] = [
            ["por", "favor"],
            ["please"],
            ["pode"],
            ["can", "you"],
            ["voce", "consegue"],
            ["consegue"],
            ["rapido"],
        ]
        // Strip repeated politeness/request lead-ins (F-R1: "please please stop").
        var stripped = true
        while stripped, !words.isEmpty {
            stripped = false
            for lead in leadIns where words.count >= lead.count && Array(words.prefix(lead.count)) == lead {
                words.removeFirst(lead.count)
                stripped = true
                break
            }
        }
        guard !words.isEmpty else { return false }
        let tail = words.joined(separator: " ")

        // "para" as preposition: followed by pronoun/article+name it is not
        // the verb, except when it is the whole utterance or precedes a verb.
        if words.first == "para", words.count >= 2 {
            let second = words[1]
            let pronouns: Set<String> = ["mim", "ele", "ela", "voce", "nos", "eles", "elas", "ti", "nosso", "nossa"]
            let articles: Set<String> = ["o", "a", "os", "as", "um", "uma", "uns", "umas", "este", "esta", "esse", "essa", "aquele", "aquela"]
            let verbs: Set<String> = ["abre", "abrir", "fecha", "fechar", "clica", "digita", "rola", "volte", "volta", "para", "pare", "deixa", "mostra", "liga", "desliga", "manda", "cria", "apaga", "copia", "cola", "salva", "imprime", "busca", "procura", "toca", "mova", "arrasta"]
            if pronouns.contains(second) { return false }
            if articles.contains(second) {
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
        // Infinitives count here too: after a politeness lead stripped above
        // ("pode parar por favor") the verb arrives as "parar".
        let verbStops: Set<String> = [
            "para", "parar", "pare", "chega", "cancela", "cancelar", "aborta", "abortar", "interrompe",
            "pausa", "pausar", "espera", "esperar", "aguenta", "segura",
            "stop", "halt", "cancel", "abort", "pause", "wait"
        ]
        if let first = words.first, verbStops.contains(first) {
            // "pausa o vídeo", "stop the music": the media pauses; the assistant goes on.
            if MediaCommands.isMediaPause(words: words) { return false }
            // Remaining false-positive guards.
            if first == "para", words.count >= 2, words[1] == "onde" { return false }
            if first == "espera", words.count >= 2, words[1] == "ele" || words[1] == "ela" { return false }
            if first == "wait", words.count >= 2, words[1] == "for" { return false }
            if first == "stop", words.count >= 2, words[1] == "at" { return false }
            return true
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
