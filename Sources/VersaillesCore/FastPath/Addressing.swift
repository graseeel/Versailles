import Foundation

/// Addressing ("is it for me?") and turn-marker stripping (fastpath.md §1).
public enum Addressing: Sendable {
    /// Result of stripping a leading wake word / turn marker.
    public struct Stripped: Sendable, Equatable {
        /// Whether a wake word (or variant) was present in wake position.
        public var hasWakeWord: Bool
        /// Normalized words with wake word and turn markers removed.
        public var words: [String]
        /// Original-text remainder after the wake word/markers, for literal `type`.
        public var originalRemainder: String?
    }

    /// Words that only call for attention before a request, normalized.
    public static let turnMarkers: Set<String> = ["ei", "oi", "oh", "hey", "escuta", "listen"]

    /// Removes turn markers ("ei", "oi", "oh", "escuta") and a leading wake word
    /// variant. Wake word only counts in the first two words (fastpath.md §1.1).
    public static func stripWake(
        normalized: String,
        original: String,
        config: FastPathConfig
    ) -> Stripped {
        var words = TextNormalizer.words(normalized)
        var originalWords = original.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var hasWake = false

        // Drop leading turn markers (repeatedly, max 2 positions).
        let markers = turnMarkers
        var checked = 0
        while let first = words.first, markers.contains(first), checked < 2 {
            words.removeFirst()
            if !originalWords.isEmpty { originalWords.removeFirst() }
            checked += 1
        }

        // Wake word in the first slot (after markers), or marker+wake in slot 2.
        if let first = words.first, config.wakeWordVariants.contains(first) {
            hasWake = true
            words.removeFirst()
            if !originalWords.isEmpty { originalWords.removeFirst() }
        } else if words.count >= 2, config.wakeWordVariants.contains(words[1]),
                  markers.contains(words[0]) {
            hasWake = true
            words.removeFirst(2)
            originalWords.removeFirst(min(2, originalWords.count))
        }

        let remainder = originalWords.joined(separator: " ")
        return Stripped(
            hasWakeWord: hasWake,
            words: words,
            originalRemainder: remainder.isEmpty ? nil : remainder
        )
    }

    /// How many words call the assistant at the start of `words`: 2 in "ei, Versailles, pode cancelar", 0 when none do.
    public static func lengthOfTheName(_ words: [String], config: FastPathConfig = .default) -> Int {
        let said = words.joined(separator: " ")
        let called = stripWake(normalized: said, original: said, config: config)
        return called.hasWakeWord ? words.count - called.words.count : 0
    }

    /// Whether the name is among `words`, at their end too: "pode cancelar, Versailles".
    public static func saysTheName(_ words: [String], config: FastPathConfig = .default) -> Bool {
        words.contains(where: config.wakeWordVariants.contains)
    }

    /// Whether the utterance is addressed locally (fastpath.md §1.2, §1.3):
    /// wake word, or open session with a command-shaped utterance.
    public static func isAddressed(
        stripped: Stripped,
        sessionOpen: Bool,
        commandShaped: Bool
    ) -> Bool {
        if stripped.hasWakeWord { return true }
        if sessionOpen && commandShaped { return true }
        return false
    }

    /// Whether the normalized (post-strip) utterance looks like a command
    /// for the agent (imperative verb first, or polite/request lead-ins).
    public static func isCommandShaped(words: [String]) -> Bool {
        guard let first = words.first else { return false }
        // "Pode cancelar", with no name: said to somebody in the room, or on the phone. A longer one is told with the name
        // still there (`HeardVoice`): here it would be lost for whoever called.
        if words.count < 4, !saysTheName(words), StopPhrases.asksOnlyToCancel(normalized: words.joined(separator: " ")) { return false }
        let leads: Set<String> = [
            "por", "pode", "voce", "consegue", "rapido", "agora", "e", "please", "can", "now", "and"
        ]
        if leads.contains(first) { return true }
        // "para mim abre o Safari": preposition + pronoun + imperative verb
        // is a command in session (the stop guard already excludes it).
        if first == "para", words.count >= 3 {
            let pronouns: Set<String> = ["mim", "ele", "ela", "voce", "nos", "eles", "elas", "ti"]
            if pronouns.contains(words[1]) { return true }
        }
        let verbs: Set<String> = [
            "abre", "abra", "abrir", "open", "fecha", "fechar", "close", "rola", "desce", "sobe",
            "scroll", "scrowl", "clica", "clique", "click", "clik", "digita", "digite", "escreve",
            "escreva", "type", "write", "pressiona", "aperta", "press", "salva", "imprime", "minimiza",
            "maximiza", "minimize", "maximize", "seleciona", "select", "desfaz", "desfazer", "undo",
            "refaz", "redo", "volta", "voltar", "avanca", "recarrega", "atualiza", "reload", "aumenta", "diminui",
            "zoom", "pajina", "pagina", "go", "turn", "mute", "save", "print", "abaixa", "tira",
            "forca", "cola", "copia", "manda", "lembra", "cria", "crie", "criar", "liga", "call", "send", "remind",
            "create", "reinicia", "desliga", "ativa", "organiza", "resume", "conta", "arrasta", "procura",
            "fala", "nao", "desfaiz", "repete", "outra", "de", "nova", "next", "previous", "proxima",
            "again", "acha", "new", "vai", "ta", "fecha",
            // Imperatives of multi-step tasks (search, play, go to a site, show).
            "pesquisa", "pesquise", "busca", "busque", "procure", "toca", "toque", "coloca", "coloque",
            "poe", "ponha", "bota", "entra", "acessa", "acesse", "mostra", "mostre", "search", "play",
            "find", "show", "visit",
            // Screen and media commands (full screen, play/pause, seek, leaving the media).
            "enter", "exit", "skip", "jump", "pula", "pule", "sai", "saia", "pausa", "pause", "despausa", "unpause",
            "continue", "continua",
            // The other imperatives of scrolling ("Role a página para baixo", "desça", "suba"): a recognizer
            // writes the formal form as often as "rola" (voice test, 21/12/2026: three scrolls set aside).
            "role", "rolar", "desca", "descer", "suba", "subir"
        ]
        if verbs.contains(first) { return true }
        // "take me to x.com": only that shape ("take a look at this" is conversation).
        if first == "take", words.count >= 3, words[1] == "me", words[2] == "to" { return true }
        // Bare navigation nouns / repeat tokens count as commands in session.
        let bare: Set<String> = [
            "de", "outra", "repete", "again", "nova", "next", "previous", "proxima", "zoom", "repeat", "new"
        ]
        if bare.contains(first) { return true }
        return false
    }
}
