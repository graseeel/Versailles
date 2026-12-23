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
        ["basta"], ["perai"], ["pera", "ai"], ["pera"], ["ja", "deu"], ["deu"], ["ta", "bom", "ja"], ["enough"], ["that", "s", "enough"],
        ["thats", "enough"], ["chega"], ["ja", "chega"],
    ]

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
        isBarePause(normalized: normalized, config: config)
            && TextNormalizer.words(normalized).contains { assistantStopWords.contains(recognizerSpellings[$0] ?? $0) }
    }

    /// Whether the normalized utterance is nothing but "pausa", "para" or "pare" (a wake word, "por favor" or
    /// "agora" aside). It stays a stop: what it stops is the caller's to decide, and the assistant comes first.
    public static func isBarePause(normalized: String, config: FastPathConfig) -> Bool {
        let stripped = Addressing.stripWake(normalized: normalized, original: normalized, config: config)
        let soft: Set<String> = ["por", "favor", "please", "agora", "now", "ai", "ja"]
        let words = (stripped.hasWakeWord ? stripped.words : TextNormalizer.words(normalized))
            .filter { !soft.contains($0) }
            .map { recognizerSpellings[$0] ?? $0 }
        return words.count == 1 && playerPauseWords.contains(words[0])
    }

    /// Whether `text` stops the assistant, whoever says it: no proof is waited for. Only "pare", "para" or "stop" and nothing
    /// else: many sentences of a video start as a stop does ("para quem não me conhece", "espera que eu vou te mostrar").
    public static func stopsTheAssistant(_ text: String) -> Bool {
        isBareAssistantStop(normalized: TextNormalizer.normalize(text), config: .default)
    }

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
        if isMisheardStop(words) || isStopSaidAlone(words) { return true }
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
        if let first = words.first, stopVerbs.contains(first) {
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
