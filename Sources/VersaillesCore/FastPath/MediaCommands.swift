import Foundation

/// Spoken screen commands that close locally as a `ScreenIntent` (full screen, play/pause, seek, leaving the
/// media, continuous scroll), in pt-BR and en.
///
/// Every match is of the whole utterance (after request lead-ins): a phrase may hold only the words of its
/// own command, so "a tela cheia de janelas abertas" or "vai para o meio da página" is never an intent. No app,
/// site or player is named here: what the intent presses or clicks is decided on the screen by the caller.
enum MediaCommands {
    /// What the person can say the media is.
    static let mediaNouns: Set<String> = [
        "video", "videos", "filme", "musica", "audio", "podcast", "episodio", "faixa", "cancao", "reproducao",
        "player", "movie", "music", "song", "track", "episode", "playback", "clip",
    ]
    /// "o som" names what is heard, only for play and pause: elsewhere "som" is the volume ("fecha o som").
    static let soundNouns: Set<String> = ["som", "sound"]
    /// The words that name what is heard rather than what is seen.
    static let heardNouns: Set<String> = ["musica", "musicas", "cancao", "music", "song", "som", "sound"]
    /// Determiners allowed between a verb and the media ("pausa esse vídeo", "pause the video").
    static let determiners: Set<String> = [
        "o", "a", "os", "as", "esse", "essa", "este", "esta", "aquele", "aquela", "the", "this", "that", "my",
    ]
    /// Words that only soften a request and may close it ("…, por favor", "… now").
    static let softTail: Set<String> = ["por", "favor", "please", "agora", "now", "ai", "ja", "logo"]
    /// Verbs that start one clause of a request, for telling one command from several said together.
    static let clauseVerbs: Set<String> = [
        "abre", "abra", "abrir", "open", "fecha", "feche", "close", "rola", "rolar", "scroll", "scrowl", "desce",
        "sobe", "clica", "clique", "click", "clik", "digita", "digite", "escreve", "type", "write", "aperta",
        "pressiona", "press", "entra", "entre", "enter", "sai", "saia", "sair", "exit", "leave", "pausa",
        "pausar", "pause", "play", "toca", "continua", "resume", "pula", "pular", "skip", "jump", "vai", "go",
        "take", "volta", "back", "pesquisa", "search", "busca", "procura", "seleciona", "select", "copia",
        "cola", "manda", "send", "tela", "full", "fullscreen", "despausa", "unpause",
    ]

    /// The intent the whole utterance asks for, or nil.
    static func intent(words input: [String]) -> ScreenIntent? {
        let words = trimmingSoftTail(expandingFullScreen(input))
        guard !words.isEmpty else { return nil }
        return continuousScroll(words) ?? fullScreen(words) ?? leaveMedia(words) ?? media(words) ?? seek(words)
    }

    static let pauseVerbs: Set<String> = ["pausa", "pausar", "pause", "para", "pare", "parar", "stop"]

    /// "pausa o vídeo", "stop the music", also as the first clause of longer speech ("pausa o vídeo, rola…"):
    /// a pause/stop verb whose object is the media. Such speech pauses the media and is not the stop of the
    /// assistant (`StopPhrases`).
    static func isMediaPause(words: [String]) -> Bool {
        guard let verb = words.first, pauseVerbs.contains(verb) else { return false }
        var index = 1
        while index < words.count, determiners.contains(words[index]) { index += 1 }
        return index < words.count && (mediaNouns.contains(words[index]) || soundNouns.contains(words[index]))
    }

    /// Whether speech starts with a screen command ("tela cheia, rola pra baixo"): such speech is for the
    /// assistant in an open session, even if the rest is another command.
    static func startsWithIntent(words: [String]) -> Bool {
        guard words.count >= 1 else { return false }
        return (1...min(words.count, 8)).contains { intent(words: Array(words.prefix($0))) != nil }
    }

    // MARK: - Pieces

    /// "fullscreen" written as one word becomes "full screen", so both spellings match the same phrases.
    static func expandingFullScreen(_ words: [String]) -> [String] {
        words.flatMap { $0 == "fullscreen" ? ["full", "screen"] : [$0] }
    }

    private static func trimmingSoftTail(_ words: [String]) -> [String] {
        var result = words
        while let last = result.last, softTail.contains(last), result.count > 1 { result.removeLast() }
        // Lead-ins the engine does not strip ("just", "por favor" kept by a different order).
        while let first = result.first, ["just", "so", "entao", "ok", "okay"].contains(first), result.count > 1 {
            result.removeFirst()
        }
        if result.count > 2, result[0] == "por", result[1] == "favor" { result.removeFirst(2) }
        if result.count > 1, result[0] == "please" { result.removeFirst() }
        return result
    }

    /// True when every word is in `allowed`.
    private static func only(_ words: [String], _ allowed: Set<String>) -> Bool {
        words.allSatisfy { allowed.contains($0) }
    }

    private static func contains(_ words: [String], _ phrase: [String]) -> Bool {
        guard phrase.count <= words.count else { return false }
        return (0...(words.count - phrase.count)).contains { Array(words[$0..<($0 + phrase.count)]) == phrase }
    }

    // MARK: Position said in time

    private static let timeUnits: Set<String> = ["segundo", "segundos", "minuto", "minutos", "second", "seconds", "minute", "minutes"]
    /// Verbs that only mean moving inside media, said alone ("adianta", "rebobina").
    private static let windVerbs: Set<String> = ["adianta", "adiantar", "adiante", "rebobina", "rebobinar", "rebobine", "rewind"]
    /// Verbs that also mean "next" on any page: they count only with the media named ("avança o vídeo").
    private static let advanceVerbs: Set<String> = ["avanca", "avancar", "avance", "forward"]
    private static let windFiller: Set<String> = [
        "um", "pouco", "mais", "bit", "a", "little", "fast", "ahead", "back", "pra", "para", "frente", "tras",
    ]

    /// Whether the utterance asks for a position of the media that is no fraction of it: "adianta", "volta 10
    /// segundos", "30 segundos". The grammar does not close these; the caller only makes sure the player's
    /// controls are on screen before whoever decides them looks at it.
    static func asksForRelativePosition(words input: [String]) -> Bool {
        let words = trimmingSoftTail(input)
        guard let verb = words.first else { return false }
        let moves = seekVerbs.contains(verb) || windVerbs.contains(verb) || advanceVerbs.contains(verb)
        if words.contains(where: { timeUnits.contains($0) }), words.contains(where: { Int($0) != nil }) {
            // The number first: "30 segundos" alone.
            return moves || Int(verb) != nil
        }
        guard windVerbs.contains(verb) || (advanceVerbs.contains(verb) && words.contains { mediaNouns.contains($0) })
        else { return false }
        return words.dropFirst().allSatisfy { windFiller.contains($0) || determiners.contains($0) || mediaNouns.contains($0) }
    }

    // MARK: Full screen

    private static let exitVerbs: Set<String> = [
        "sai", "sair", "saia", "tira", "tire", "tirar", "desativa", "desative", "desliga", "fecha", "feche",
        "exit", "leave", "quit", "close", "off", "turn",
    ]
    private static let fullScreenFiller: Set<String> = [
        "coloca", "coloque", "poe", "ponha", "bota", "deixa", "deixe", "entra", "entre", "entrar", "ativa",
        "ative", "liga", "faz", "faca", "abre", "vai", "em", "no", "na", "da", "do", "de", "modo", "pra", "para",
        "o", "a", "isso", "isto", "enter", "go", "make", "it", "put", "switch", "to", "into", "in", "mode", "on",
        "the", "this", "of", "tela", "cheia", "full", "screen",
    ]

    private static func fullScreen(_ words: [String]) -> ScreenIntent? {
        let hasPhrase = contains(words, ["tela", "cheia"]) || contains(words, ["full", "screen"])
        guard hasPhrase else { return nil }
        let rest = words.filter { !mediaNouns.contains($0) }
        guard only(rest, fullScreenFiller.union(exitVerbs)) else { return nil }
        let exits = words.contains { exitVerbs.contains($0) }
        // "turn off full screen" exits; "turn on full screen" enters.
        if words.contains("turn") { return .fullScreen(enter: !words.contains("off")) }
        return .fullScreen(enter: !exits)
    }

    // MARK: Leaving the media

    private static func leaveMedia(_ words: [String]) -> ScreenIntent? {
        let verbs: Set<String> = ["sai", "sair", "saia", "exit", "leave", "quit", "fecha", "feche", "close"]
        guard let first = words.first, verbs.contains(first), words.count >= 2,
              let last = words.last, mediaNouns.contains(last) else { return nil }
        let middle = words.dropFirst().dropLast()
        guard only(Array(middle), determiners.union(["do", "da", "deste", "desse", "dessa", "desta", "of", "out"]))
        else { return nil }
        return .leaveMedia
    }

    // MARK: Play and pause

    private static func media(_ words: [String]) -> ScreenIntent? {
        let pauseVerbs = Self.pauseVerbs
        let playVerbs: Set<String> = [
            "continua", "continuar", "continue", "retoma", "retome", "retomar", "resume", "play", "toca", "toque",
            "despausa", "despausar", "despause", "unpause", "reproduz", "reproduza",
        ]
        // Bare words that are a play on their own; "pausa" alone stays the stop of the assistant.
        let barePlay: [[String]] = [
            ["play"], ["despausa"], ["despausar"], ["unpause"], ["da", "play"], ["de", "play"], ["da", "o", "play"],
            ["aperta", "o", "play"], ["aperta", "play"], ["press", "play"], ["hit", "play"], ["resume", "playback"],
            ["play", "it"], ["play", "again"],
        ]
        if barePlay.contains(words) { return .media(.play) }
        guard let verb = words.first, words.count >= 2, let last = words.last,
              mediaNouns.contains(last) || soundNouns.contains(last) else {
            return nil
        }
        guard only(Array(words.dropFirst().dropLast()), determiners) else { return nil }
        if pauseVerbs.contains(verb) { return .media(.pause) }
        if playVerbs.contains(verb) { return .media(.play) }
        return nil
    }

    // MARK: Seek

    private static let seekVerbs: Set<String> = [
        "pula", "pular", "pule", "vai", "va", "ir", "avanca", "avancar", "avance", "volta", "voltar", "volte",
        "leva", "coloca", "poe", "skip", "jump", "go", "seek", "move", "take", "fast", "forward", "rewind", "back",
        // The other ways to say "put" ("Coloque a música no meio", "ponha o vídeo na metade"): without the media
        // named they are no seek, as "coloca" (`mediaSeekVerbs` leaves them out).
        "coloque", "ponha", "bota", "bote", "deixa", "deixe", "leve",
    ]
    /// Verbs that mean moving inside the media even without saying "do vídeo" ("pula pra metade").
    private static let mediaSeekVerbs: Set<String> = [
        "pula", "pular", "pule", "avanca", "avancar", "avance", "skip", "jump", "seek", "fast", "forward", "rewind",
    ]
    private static let seekFiller: Set<String> = [
        "pra", "para", "pro", "o", "a", "os", "as", "ao", "na", "no", "ate", "em", "to", "the", "point", "ponto",
        "parte", "do", "da", "of", "this", "esse", "essa", "este", "me", "it", "way", "mark", "position",
        "posicao", "e", "and",
        // "Coloque a duração da música no meio": the length of the media is where the middle is.
        "duracao", "duration",
    ]

    private static func seek(_ words: [String]) -> ScreenIntent? {
        guard let verb = words.first, seekVerbs.contains(verb) else { return nil }
        var rest = Array(words.dropFirst())
        let namesMedia = rest.contains { mediaNouns.contains($0) }
        rest.removeAll { mediaNouns.contains($0) }
        var fraction: Double?
        var anchorWords: Set<String> = []
        let halfWords: Set<String> = ["metade", "meio", "halfway", "half", "middle"]
        let startWords: Set<String> = ["comeco", "inicio", "beginning", "start"]
        let endWords: Set<String> = ["final", "fim", "end"]
        if let half = rest.first(where: { halfWords.contains($0) }) {
            fraction = 0.5
            anchorWords = [half]
        } else if let start = rest.first(where: { startWords.contains($0) }) {
            // "volta pro começo" alone may be the top of a page: only the media's start is a seek.
            guard namesMedia else { return nil }
            fraction = 0
            anchorWords = [start]
        } else if let end = rest.first(where: { endWords.contains($0) }) {
            // As with the start: "vai para o final da página" is no seek.
            guard namesMedia else { return nil }
            fraction = 1
            anchorWords = [end]
        } else if let quarters = quarterFraction(rest) {
            fraction = quarters.fraction
            anchorWords = quarters.words
        } else if let index = rest.firstIndex(where: { Int($0) != nil }), let value = Int(rest[index]) {
            let after = rest.dropFirst(index + 1)
            let isPercent = after.first == "percent" || after.first == "porcento"
                || Array(after.prefix(2)) == ["por", "cento"]
            // "30%" loses its sign in normalization: the number counts only before the media ("30 do vídeo").
            guard isPercent || namesMedia, (0...100).contains(value) else { return nil }
            fraction = Double(value) / 100
            anchorWords = [rest[index], "percent", "porcento", "por", "cento"]
        }
        guard let fraction else { return nil }
        guard only(rest, seekFiller.union(anchorWords)) else { return nil }
        // Without the media named, only a verb of moving inside media or "halfway" makes it a seek.
        guard namesMedia || mediaSeekVerbs.contains(verb) || rest.contains("halfway") else { return nil }
        return .seek(fraction: fraction)
    }

    private static func quarterFraction(_ words: [String]) -> (fraction: Double, words: Set<String>)? {
        if contains(words, ["3", "quartos"]) || contains(words, ["3", "quarters"]) || contains(words, ["three", "quarters"]) {
            return (0.75, ["3", "quartos", "quarters", "three"])
        }
        if contains(words, ["um", "quarto"]) || contains(words, ["1", "quarto"]) || contains(words, ["a", "quarter"])
            || contains(words, ["1", "quarter"]) || contains(words, ["one", "quarter"]) {
            return (0.25, ["um", "1", "quarto", "a", "quarter", "one"])
        }
        return nil
    }

    // MARK: Continuous scroll

    /// Words of scrolling. "enrolando"/"enrolar" are how the on-device recognizer writes "rolando"/"rolar" after
    /// "continue" (field test of 21/12/2026, 15h27: "continue enrolando a tela até eu mudar para").
    static let continuousScrollWords: Set<String> = [
        "rola", "rolar", "rolando", "role", "scroll", "scrolling", "desce", "descendo", "descer", "sobe",
        "subindo", "subir", "enrolando", "enrolar",
    ]
    /// Verbs that say "keep on" before a gerund ("continua rolando", "segue descendo", "keep scrolling").
    static let keepOnVerbs: Set<String> = [
        "continua", "continue", "continuar", "fica", "fique", "vai", "va", "segue", "siga", "keep",
    ]
    static let scrollGerunds: Set<String> = ["rolando", "enrolando", "descendo", "subindo", "scrolling"]

    private static func continuousScroll(_ words: [String]) -> ScreenIntent? {
        guard words.contains(where: { continuousScrollWords.contains($0) }) else { return nil }
        let markers: [[String]] = [
            ["sem", "parar"], ["continuamente"], ["continuously"], ["nonstop"], ["non", "stop"],
            ["keep", "on", "scrolling"], ["until", "i"], ["ate", "eu"], ["ate", "que", "eu"],
        ]
        // "continua rolando", "continue enrolando", "keep scrolling": a keep-on verb right before a scroll gerund.
        let keepsOn = words.indices.dropLast().contains { keepOnVerbs.contains(words[$0]) && scrollGerunds.contains(words[$0 + 1]) }
        guard keepsOn || markers.contains(where: { contains(words, $0) }) else { return nil }
        // Another clause in the same speech ("… e clica no primeiro") is not one continuous scroll. What the person
        // says the stop will be ("até eu mandar parar", "até eu falar pare") is no clause of its own.
        let otherVerbs = clauseVerbs.subtracting(["rola", "rolar", "scroll", "desce", "sobe", "continua", "vai", "manda"])
        let untilIndex = words.indices.first { words[$0] == "ate" || words[$0] == "until" } ?? words.endIndex
        // "a tela" is what scrolls ("rola a tela até eu falar pare"); only "tela cheia" asks for something else.
        let anotherClause = words[..<untilIndex].indices.contains { index in
            guard words[index] == "tela" else { return otherVerbs.contains(words[index]) }
            return words.indices.contains(index + 1) && ["cheia", "inteira"].contains(words[index + 1])
        }
        guard !anotherClause else { return nil }
        let up = words[..<untilIndex].contains { ["cima", "up", "sobe", "subindo", "subir"].contains($0) }
        return .scrollContinuously(up: up)
    }
}

extension FastPathEngine {
    /// Whether `transcript` asks for a position of the media that the grammar does not close ("adianta",
    /// "volta 10 segundos").
    public func asksForRelativeMediaPosition(_ transcript: Transcript) -> Bool {
        var words = TextNormalizer.words(TextNormalizer.normalize(transcript.text))
        if let first = words.first, config.wakeWordVariants.contains(first) { words.removeFirst() }
        let body = Self.stripRequestLeadIns(words.joined(separator: " "))
        return MediaCommands.asksForRelativePosition(words: TextNormalizer.words(body))
    }
}

public extension FastPathEngine {
    /// Whether the request names the music or the sound ("pausa a música"), not the video on screen.
    func namesWhatIsHeard(_ transcript: Transcript) -> Bool {
        TextNormalizer.words(TextNormalizer.normalize(transcript.text))
            .contains { MediaCommands.heardNouns.contains($0) }
    }
}
