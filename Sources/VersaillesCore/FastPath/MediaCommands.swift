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
    /// The words that name what is seen, on the page in front, rather than whatever is heard.
    static let seenNouns: Set<String> = ["video", "videos", "filme", "episodio", "movie", "episode", "clip"]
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
    static func intent(words input: [String], on system: HostSystem = .current) -> ScreenIntent? {
        let words = trimmingSoftTail(expandingFullScreen(input))
        guard !words.isEmpty else { return nil }
        // "só mais 10 segundos" and "just 10 more seconds" ask somebody to wait.
        return order(words, system) ?? (["so", "just"].contains(input.first) ? nil : bareSkip(words, isRough: withoutRoughly(input) != input) ?? bareCaptions(words))
    }

    /// The same, for what has a word of its own at the start.
    private static func order(_ words: [String], _ system: HostSystem) -> ScreenIntent? {
        if let intent = continuousScroll(words) ?? fullScreen(words) ?? captions(words) ?? leaveMedia(words) ?? media(words)
            ?? volume(words, system) ?? track(words) ?? seekTo(words) ?? skip(words) ?? seek(words) { return intent }
        return again(words)
    }

    static let pauseVerbs: Set<String> = ["pausa", "pausar", "pause", "para", "pare", "parar", "stop"]

    /// "pausa o vídeo", "stop the music", also as the first clause of longer speech ("pausa o vídeo, rola…"):
    /// a pause/stop verb whose object is the media. Such speech pauses the media and is not the stop of the
    /// assistant (`StopPhrases`).
    static func isMediaPause(words: [String]) -> Bool {
        guard let verb = words.first, pauseVerbs.contains(verb) else { return false }
        var index = 1
        while index < words.count, determiners.contains(words[index]) { index += 1 }
        // "Pausa o de baixo", "pause the other one": one of the players in sight. "Para" goes on being for the assistant.
        if index > 1, ["pausa", "pausar", "pause"].contains(verb), ItemRequest.Place(words[index...]) != nil { return true }
        // "Pausa o outro vídeo", "pause the bottom video".
        if index + 1 < words.count, ItemRequest.placeBefore(words[index]) != nil || ItemRequest.ordinals[words[index]] != nil { index += 1 }
        return index < words.count && (mediaNouns.contains(words[index]) || soundNouns.contains(words[index]))
    }

    /// Whether speech starts with a screen command ("tela cheia, rola pra baixo"): such speech is for the
    /// assistant in an open session, even if the rest is another command. A time with no verb counts only when it is
    /// all that was said: "mais 10 segundos de paciência" starts with none.
    static func startsWithIntent(words: [String], on system: HostSystem = .current) -> Bool {
        guard words.count >= 1 else { return false }
        return intent(words: words, on: system) != nil || (1...min(words.count, 8)).contains {
            let start = trimmingSoftTail(expandingFullScreen(Array(words.prefix($0))))
            return !start.isEmpty && order(start, system) != nil
        }
    }

    // MARK: - Pieces

    /// "fullscreen" written as one word becomes "full screen", so both spellings match the same phrases.
    static func expandingFullScreen(_ words: [String]) -> [String] {
        words.flatMap { $0 == "fullscreen" ? ["full", "screen"] : [$0] }
    }

    static func trimmingSoftTail(_ words: [String]) -> [String] {
        var result = withoutRoughly(words)
        while let last = result.last, softTail.contains(last), result.count > 1 { result.removeLast() }
        // Lead-ins the engine does not strip ("just", "por favor" kept by a different order).
        while let first = result.first, ["just", "so", "entao", "ok", "okay"].contains(first), result.count > 1 {
            result.removeFirst()
        }
        if result.count > 2, result[0] == "por", result[1] == "favor" { result.removeFirst(2) }
        if result.count > 1, result[0] == "please" { result.removeFirst() }
        return result
    }

    /// "Uns vinte segundos", "about ten seconds", "mais ou menos um minuto": said roughly, it is asked for as that number.
    private static func withoutRoughly(_ words: [String]) -> [String] {
        var rest = words[...], kept: [String] = []
        while let word = rest.first {
            let after = pastRoughly(rest)
            if after.count < rest.count, isAnAmount(after) {
                rest = after
            } else {
                kept.append(word)
                rest = rest.dropFirst()
            }
        }
        return kept
    }

    /// Whether `text` says an amount roughly, or a volume by its number: "uns vinte segundos", "o volume em 10 por cento".
    static func saysALooseAmount(_ text: String) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(text))
        if withoutRoughly(words) != words { return true }
        return words.contains { Int($0) != nil } && words.contains(where: volumeNouns.contains)
    }

    /// "Uns", and the two of "tipo uns".
    private static func pastRoughly(_ words: ArraySlice<String>) -> ArraySlice<String> {
        roughly.first { words.starts(with: $0) }.map { pastRoughly(words.dropFirst($0.count)) } ?? words
    }

    /// "20 segundos", "meio minuto", "half a minute", "10 por cento". "Umas três músicas" are three of them, and no amount.
    private static func isAnAmount(_ words: ArraySlice<String>) -> Bool {
        guard let number = words.first, let measure = words.dropFirst().first(where: { $0 != "more" }) else { return false }
        if unit(measure) != nil { return count(number) != nil || ["meio", "meia"].contains(number) }
        if number == "half" { return ["a", "an"].contains(measure) }
        return Int(number) != nil && (["percent", "porcento"].contains(measure) || words.dropFirst().starts(with: ["por", "cento"]))
    }

    private static let roughly: [[String]] = [
        ["uns"], ["umas"], ["mais", "ou", "menos"], ["cerca", "de"], ["coisa", "de"], ["tipo"], ["quase"], ["aproximadamente"],
        ["about"], ["around"], ["like"], ["roughly"], ["approximately"], ["more", "or", "less"], ["maybe"],
    ]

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
        "the", "this", "of", "tela", "cheia", "full", "screen", "toda", "inteira", "whole", "mim", "me", "clipe",
    ]
    /// The ways to say it. "A tela toda" is only where something goes: "fecha a tela toda" leaves no player.
    static let wholeScreen: [[String]] = [["tela", "cheia"], ["full", "screen"], ["tela", "toda"], ["tela", "inteira"], ["toda", "a", "tela"], ["whole", "screen"]]
    /// Verbs of seeing something larger, or at all, which only the words above make a request of this.
    static let showingVerbs = ActionVerbs.forms(["ampliar", "expandir", "aumentar", "assistir", "abrir", "ver"])
        .union(["quero", "ver", "show", "watch", "play", "view", "expand", "open", "see"])

    private static func fullScreen(_ words: [String]) -> ScreenIntent? {
        guard let phrase = wholeScreen.first(where: { contains(words, $0) }) else { return nil }
        let rest = words.filter { !mediaNouns.contains($0) }
        guard only(rest, fullScreenFiller.union(determiners).union(putVerbs).union(showingVerbs).union(exitVerbs)) else { return nil }
        let exits = words.contains { exitVerbs.contains($0) }
        if phrase != ["tela", "cheia"], phrase != ["full", "screen"] {
            guard !exits, words.first.map({ putVerbs.contains($0) || showingVerbs.contains($0) || ["make", "put"].contains($0) }) == true else { return nil }
        }
        // "turn off full screen" exits; "turn on full screen" enters.
        if words.contains("turn") { return .fullScreen(enter: !words.contains("off")) }
        return .fullScreen(enter: !exits)
    }

    // MARK: Captions

    private static let captionNouns: Set<String> = ["legenda", "legendas", "caption", "captions", "subtitle", "subtitles"]
    static let putVerbs = ActionVerbs.forms(["colocar", "botar"]).union(["poe", "ponha", "deixa", "deixe"])
    private static let captionsOnVerbs = ActionVerbs.forms(["colocar", "botar", "ativar", "ligar", "habilitar", "mostrar", "exibir"])
        .union(["poe", "ponha", "show", "enable", "activate", "display"])
    private static let captionsOffVerbs = ActionVerbs.forms(["tirar", "desativar", "desligar", "desabilitar", "ocultar", "esconder", "remover"])
        .union(["hide", "disable", "deactivate", "remove"])
    /// "CC" is also who gets a copy of a message: only a verb of switching makes it the captions.
    private static let switchVerbs = ActionVerbs.forms(["ativar", "ligar", "desativar", "desligar"]).union(["turn", "switch", "enable", "disable"])
    private static let captionsFiller: Set<String> = determiners.union(mediaNouns).union([
        "do", "da", "no", "na", "de", "em", "nesse", "nessa", "neste", "nesta", "desse", "dessa", "deste", "desta", "ai", "aqui", "pra", "para",
        "mim", "ocultas", "closed", "for", "me", "of", "on", "in", "novo", "again", "back", "here",
    ])

    /// "coloca legenda", "tira a legenda do filme", "turn the captions off", "deixa sem legenda". A language, or a caption of
    /// something else ("a legenda da foto"), leaves a word over, and it is none.
    private static func captions(_ input: [String]) -> ScreenIntent? {
        let words = joiningSubtitles(input)
        guard let verb = words.first else { return nil }
        let isNoun: (String) -> Bool = { captionNouns.contains($0) || ($0 == "cc" && switchVerbs.contains(verb)) }
        guard words.dropFirst().contains(where: isNoun) else { return nil }
        var rest = words.dropFirst().filter { !isNoun($0) }
        func take(_ word: String) -> Bool {
            guard let index = rest.firstIndex(of: word) else { return false }
            rest.remove(at: index)
            return true
        }
        let on: Bool
        if ["turn", "switch", "put", "take"].contains(verb) {
            let saysOff = take("off")
            guard saysOff ? verb != "put" : verb != "take" && take("on") else { return nil }
            on = !saysOff
        } else if putVerbs.contains(verb), take("sem") {
            on = false
        } else if putVerbs.contains(verb), take("com") {
            on = true
        } else if captionsOnVerbs.contains(verb) || captionsOffVerbs.contains(verb) {
            on = captionsOnVerbs.contains(verb)
        } else {
            return nil
        }
        return only(rest, captionsFiller) ? .captions(on: on) : nil
    }

    /// "subtitles off", "closed captions on", and nothing else: "captions on the wall" starts a sentence.
    private static func bareCaptions(_ input: [String]) -> ScreenIntent? {
        var words = joiningSubtitles(input)[...]
        while let first = words.first, words.count > 2, ["the", "closed"].contains(first) { words = words.dropFirst() }
        guard words.count == 2, let noun = words.first, captionNouns.contains(noun) || noun == "cc", let way = words.last,
              ["on", "off"].contains(way) else { return nil }
        return .captions(on: way == "on")
    }

    /// "sub titles", as a recognizer splits it.
    private static func joiningSubtitles(_ words: [String]) -> [String] {
        guard let start = words.firstIndex(of: "sub"), words.indices.contains(start + 1), ["title", "titles"].contains(words[start + 1]) else {
            return words
        }
        return words[..<start] + ["subtitles"] + words[(start + 2)...]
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
        if let pressed = playerButton(words) { return pressed }
        guard let verb = words.first, words.count >= 2, let last = words.last,
              mediaNouns.contains(last) || soundNouns.contains(last) else {
            return nil
        }
        guard only(Array(words.dropFirst().dropLast()), determiners) else { return nil }
        if pauseVerbs.contains(verb) { return .media(.pause) }
        // "Resume o vídeo" is Portuguese for what it says, told short; only "resume the video" plays it.
        if verb == "resume", ["o", "a", "os", "as", "esse", "essa", "este", "esta"].contains(words[1]) { return nil }
        if playVerbs.contains(verb) { return .media(.play) }
        return nil
    }

    /// "dá play na música", "aperta o pause no vídeo": the player's button said by its name.
    private static func playerButton(_ words: [String]) -> ScreenIntent? {
        guard let verb = words.first, ["da", "de", "aperta", "aperte", "press", "hit", "give"].contains(verb) else { return nil }
        var rest = Array(words.dropFirst())
        while let first = rest.first, ["o", "um", "no", "it", "a"].contains(first) { rest.removeFirst() }
        guard let button = rest.first, ["play", "pause", "pausa"].contains(button) else { return nil }
        rest.removeFirst()
        if !rest.isEmpty {
            guard ["na", "no", "em", "on", "in"].contains(rest[0]), let noun = rest.last,
                  mediaNouns.contains(noun) || soundNouns.contains(noun),
                  only(Array(rest.dropFirst().dropLast()), determiners) else { return nil }
        }
        return .media(button == "play" ? .play : .pause)
    }

    // MARK: Volume

    private static let volumeUpVerbs: Set<String> = [
        "aumenta", "aumentar", "aumente", "sobe", "subir", "suba", "raise", "increase",
    ]
    private static let volumeDownVerbs: Set<String> = [
        "abaixa", "abaixar", "abaixe", "baixa", "baixar", "baixe", "diminui", "diminuir", "diminua", "reduz",
        "reduzir", "reduza", "lower", "decrease",
    ]
    private static let volumeNouns: Set<String> = ["volume", "som", "audio", "sound"]
    private static let volumeAmounts: Set<String> = [
        "um", "pouco", "pouquinho", "mais", "muito", "bastante", "bem", "a", "bit", "little", "lot",
    ]
    private static let belonging: Set<String> = ["do", "da", "no", "na", "de", "of", "on"]

    /// What "o volume do …" may name: this computer, and on Windows also by "PC" and by the system's own name.
    private static func volumeOwners(on system: HostSystem) -> Set<String> {
        system == .windows ? ["mac", "computador", "pc", "windows"] : ["mac", "computador"]
    }

    /// "aumenta o volume", "abaixa um pouco o som do vídeo", "volume up", "muta": the system's own keys. "muta a
    /// conversa" and "muta o microfone" are about something else, and are no match.
    private static func volume(_ words: [String], _ system: HostSystem) -> ScreenIntent? {
        if words == ["muta"] || words == ["mute"] || words == ["mutar"] { return .mute }
        let muteObjects = volumeNouns.union(mediaNouns).union(determiners).union(belonging).union(["isso", "it"])
        if let verb = words.first, ["muta", "mute", "mutar"].contains(verb), words.count >= 2,
           only(Array(words.dropFirst()), muteObjects) {
            return .mute
        }
        if let verb = words.first, ["tira", "tire", "desliga", "desligue"].contains(verb), words.contains("som"),
           only(Array(words.dropFirst()), muteObjects) {
            return .mute
        }
        if let verb = words.first, ["coloca", "coloque", "bota", "bote", "poe", "ponha", "deixa", "deixe"].contains(verb),
           words.last == "mudo", words.dropLast().last == "no",
           only(Array(words.dropFirst().dropLast(2)), muteObjects) {
            return .mute
        }
        var rest = words
        let up: Bool
        if let verb = rest.first, volumeUpVerbs.contains(verb) || volumeDownVerbs.contains(verb) {
            up = volumeUpVerbs.contains(verb)
            rest.removeFirst()
        } else {
            // "volume up", "turn the volume down", "turn down the volume".
            let directions = rest.filter { $0 == "up" || $0 == "down" }
            guard directions.count == 1, rest.first == "volume" || rest.first == "turn" else { return nil }
            up = directions[0] == "up"
            rest.removeAll { $0 == "up" || $0 == "down" || $0 == "turn" }
        }
        guard let noun = rest.firstIndex(where: { volumeNouns.contains($0) }),
              only(Array(rest[..<noun]), determiners.union(volumeAmounts)) else { return nil }
        // "baixa o áudio" may be a download; "baixa o som" is not.
        if ["baixa", "baixar", "baixe"].contains(words[0]), rest[noun] == "audio" { return nil }
        var after = Array(rest[(noun + 1)...]), asked: Int?
        // "10 por cento", "by 10 percent": how much, each key being a sixteenth. "Pra 50 por cento" is where to stop.
        if let first = after.first, ["em", "by"].contains(first) { after.removeFirst() }
        if let number = after.first.flatMap(Int.init), (1...100).contains(number) {
            asked = max(1, (number * 16 + 50) / 100)
            after.removeFirst()
            if after.starts(with: ["por", "cento"]) { after.removeFirst(2) } else if ["percent", "porcento"].contains(after.first) { after.removeFirst() }
        }
        guard only(after, determiners.union(volumeAmounts).union(belonging).union(mediaNouns).union(volumeOwners(on: system)))
        else { return nil }
        let size = asked ?? (["pouco", "pouquinho", "bit", "little"].contains(where: rest.contains) ? 1
            : ["muito", "bastante", "bem", "lot"].contains(where: rest.contains) ? 4 : 2)
        return .volume(steps: up ? size : -size)
    }

    // MARK: Next and previous

    private static let trackNouns: Set<String> = [
        "video", "musica", "faixa", "cancao", "episodio", "filme", "podcast", "song", "track", "episode", "movie", "clip",
    ]
    private static let nextWords: Set<String> = ["proximo", "proxima", "next"]
    private static let previousWords: Set<String> = ["anterior", "previous"]

    /// "próximo vídeo", "próxima música", "anterior", "pula essa música". With a verb of going somewhere the media has
    /// to be named: "vai para o próximo" is a step of whatever is on screen.
    private static func track(_ words: [String]) -> ScreenIntent? {
        let goes: Set<String> = ["vai", "va", "go", "volta", "volte", "voltar", "passa", "passar", "pula", "pular", "pule",
                                 "skip", "coloca", "coloque", "bota", "bote", "poe", "ponha"]
        let plays: Set<String> = ["toca", "toque", "play"]
        var rest = words
        var verb: String?
        if let first = rest.first, goes.contains(first) || plays.contains(first) { verb = rest.removeFirst() }
        while let first = rest.first, determiners.contains(first) || ["pra", "para", "pro", "to", "no", "na"].contains(first) {
            rest.removeFirst()
        }
        func command(_ word: String) -> ScreenIntent? {
            if nextWords.contains(word) { return .media(.next) }
            return previousWords.contains(word) ? .media(.previous) : nil
        }
        switch rest.count {
        case 1:
            if let verb, ["pula", "pular", "pule", "skip", "passa", "passar"].contains(verb), trackNouns.contains(rest[0]) {
                return .media(.next)
            }
            return verb.map { plays.contains($0) } ?? true ? command(rest[0]) : nil
        case 2:
            if trackNouns.contains(rest[1]) { return command(rest[0]) }
            return trackNouns.contains(rest[0]) ? command(rest[1]) : nil
        default:
            return nil
        }
    }

    // MARK: Skip a time, or go to one

    static let forwardVerbs: Set<String> = [
        "pula", "pular", "pule", "passa", "passar", "avanca", "avancar", "avance", "adianta", "adiantar", "adiante",
        "skip", "jump", "forward", "fast",
    ]
    static let backwardVerbs: Set<String> = [
        "volta", "voltar", "volte", "rebobina", "rebobinar", "rebobine", "retrocede", "retroceder", "rewind", "back",
    ]
    private static let skipFiller: Set<String> = [
        "pra", "para", "pro", "frente", "tras", "atras", "adiante", "ahead", "back", "forward", "backward", "mais", "do",
        "da", "no", "na", "de", "the", "this", "of", "o", "a", "esse", "essa", "este", "esta",
    ]
    /// Right before a time: it is where to go, not how far.
    private static let destinationWords: Set<String> = ["para", "pra", "pro", "to", "ate", "ao", "em", "no", "at"]

    private static func unit(_ word: String) -> Int? {
        switch word {
        case "segundo", "segundos", "second", "seconds": 1
        case "minuto", "minutos", "minute", "minutes": 60
        case "hora", "horas", "hour", "hours": 3600
        default: nil
        }
    }

    private static func count(_ word: String) -> Int? {
        if ["um", "uma", "one", "a", "an"].contains(word) { return 1 }
        return Int(word).flatMap { (1...600).contains($0) ? $0 : nil }
    }

    /// A length of time starting at `start`: "10 segundos", "meio minuto", "um minuto e meio", "1 minuto e 20",
    /// "half a minute", "a minute and a half".
    private static func duration(_ words: [String], at start: Int) -> (seconds: Int, end: Int)? {
        func word(_ index: Int) -> String { words.indices.contains(index) ? words[index] : "" }
        if ["meio", "meia"].contains(word(start)), let size = unit(word(start + 1)), size > 1 {
            return (size / 2, start + 2)
        }
        if word(start) == "half", ["a", "an"].contains(word(start + 1)), let size = unit(word(start + 2)), size > 1 {
            return (size / 2, start + 3)
        }
        var total = 0, index = start, last = 0
        while let number = count(word(index)), let size = unit(word(index + 1)), last == 0 || size < last {
            total += number * size
            last = size
            index += 2
            let joined = ["e", "and"].contains(word(index))
            if joined, ["meio", "meia"].contains(word(index + 1)) { return (total + size / 2, index + 2) }
            if joined, word(index + 1) == "a", word(index + 2) == "half" { return (total + size / 2, index + 3) }
            let next = joined ? index + 1 : index
            if count(word(next)) != nil, unit(word(next + 1)) != nil {
                index = next
                continue
            }
            // "1 minuto e 20": the seconds go without saying.
            if size == 60, let rest = Int(word(next)), (1...59).contains(rest) { return (total + rest, next + 1) }
            break
        }
        return total > 0 ? (total, index) : nil
    }

    /// A time of the media: "1 30" (1:30 loses its colon), "minuto 2", or a length from the start.
    private static func moment(_ words: [String], at start: Int) -> (seconds: Int, end: Int)? {
        func word(_ index: Int) -> String { words.indices.contains(index) ? words[index] : "" }
        func two(_ text: String) -> Int? { text.count == 2 ? Int(text).flatMap { $0 < 60 ? $0 : nil } : nil }
        if let first = Int(word(start)), let second = two(word(start + 1)) {
            if let third = two(word(start + 2)) { return (first * 3600 + second * 60 + third, start + 3) }
            return (first * 60 + second, start + 2)
        }
        if ["minuto", "minute"].contains(word(start)), let minutes = Int(word(start + 1)) ?? count(word(start + 1)) {
            var index = start + 2
            let next = ["e", "and"].contains(word(index)) ? index + 1 : index
            var seconds = 0
            if let rest = Int(word(next)), (1...59).contains(rest) {
                seconds = rest
                index = unit(word(next + 1)) == 1 ? next + 2 : next + 1
            }
            return (minutes * 60 + seconds, index)
        }
        return duration(words, at: start)
    }

    /// "pula 10 segundos", "volta um minuto e meio", "go back one minute".
    private static func skip(_ words: [String]) -> ScreenIntent? {
        guard let verb = words.first,
              forwardVerbs.contains(verb) || backwardVerbs.contains(verb) || ["vai", "va", "go"].contains(verb)
        else { return nil }
        for start in words.indices.dropFirst() {
            guard let length = duration(words, at: start) else { continue }
            let rest = Array(words[1..<start] + words[length.end...])
            guard only(rest, skipFiller.union(mediaNouns)) else { continue }
            let saysBack = rest.contains { ["tras", "atras", "back", "backward"].contains($0) }
            let saysForward = rest.contains { ["frente", "adiante", "ahead", "forward"].contains($0) }
            // "vai 10 segundos" goes no way by itself.
            if ["vai", "va", "go"].contains(verb), !saysBack, !saysForward { return nil }
            let back = saysBack || (backwardVerbs.contains(verb) && !saysForward)
            return .skip(seconds: back ? -length.seconds : length.seconds)
        }
        return nil
    }

    enum Way { case forward, back, more, less }

    /// A length of time with no verb, and what it says of the way: "mais 10 segundos", "10 more seconds", "menos um
    /// minuto", "10 segundos pra frente". Nil without any ("10 segundos"), and for "10 minutos atrás", which tells when.
    static func length(_ input: [String]) -> (seconds: Int, way: Way)? {
        var words = input, way: Way?
        if words.count >= 3, count(words[0]) != nil, words[1] == "more" {
            way = .more
            words.remove(at: 1)
        } else if let first = words.first, words.count >= 2, ["mais", "menos", "another"].contains(first) {
            way = first == "menos" ? .less : .more
            // "another minute" is one.
            if first == "another", unit(words[1]) != nil { words[0] = "one" } else { words.removeFirst() }
        }
        guard let length = duration(words, at: 0) else { return nil }
        switch words[length.end...].joined(separator: " ") {
        case "": break
        case "a mais", "mais", "more": way = way ?? .more
        case "a menos": way = .less
        case "pra frente", "para frente", "para a frente", "adiante", "forward", "ahead": way = .forward
        case "pra tras", "para tras", "back", "backward", "backwards": way = .back
        default: return nil
        }
        return way.map { (length.seconds, $0) }
    }

    /// Fewer seconds than this, with no verb and nothing to go on with, are a way to ask for patience ("mais um segundo").
    private static let shortestBareSkip = 5

    /// "mais 10 segundos" and "10 segundos pra frente", said with nothing before them. "Mais cinco minutos" is what people
    /// tell each other, so with no direction only seconds count; after a skip, `FollowUpRequest` takes any time.
    /// "Mais uns dez segundos" is as much of a talk.
    private static func bareSkip(_ words: [String], isRough: Bool) -> ScreenIntent? {
        guard let length = length(words) else { return nil }
        switch length.way {
        case .forward: return .skip(seconds: length.seconds)
        case .back: return .skip(seconds: -length.seconds)
        case .more, .less:
            guard !isRough, length.seconds >= shortestBareSkip, words.allSatisfy({ (unit($0) ?? 1) == 1 }) else { return nil }
            return .skip(seconds: length.way == .more ? length.seconds : -length.seconds)
        }
    }

    /// "vai para 1:30", "vai para o minuto 2", "go to 1 minute 20", "toca a partir do minuto 2", "play from 1:30".
    private static func seekTo(_ words: [String]) -> ScreenIntent? {
        guard let verb = words.first, seekVerbs.contains(verb) || goOnVerbs.contains(verb) else { return nil }
        for start in words.indices.dropFirst() {
            guard let time = moment(words, at: start) else { continue }
            var before = Array(words[1..<start])
            while let last = before.last, ["o", "os", "the"].contains(last) { before.removeLast() }
            if let mark = startMark(before[...]) {
                before.removeLast(mark)
            } else {
                guard let marker = before.last, seekVerbs.contains(verb) ? destinationWords.contains(marker) || ["pros", "nos", "aos"].contains(marker)
                        : startsAt(verb, marker, words[start..<time.end], ofTheMedia: before.contains(where: mediaNouns.contains)) else { continue }
                before.removeLast()
            }
            guard only(before + words[time.end...], seekFiller.union(mediaNouns).union(["back"])) else { continue }
            return .seekTo(seconds: time.seconds)
        }
        return nil
    }

    /// "Começa no minuto 2", "start the video at minute 2". "Começa em 2 minutos" and "start the movie at 8:30" tell when.
    private static func startsAt(_ verb: String, _ marker: String, _ time: ArraySlice<String>, ofTheMedia: Bool) -> Bool {
        guard startVerbs.contains(verb) || verb == "put" && ofTheMedia else { return false }
        if marker == "do" { return time.first == "minuto" }
        let isMeasured = time.contains { unit($0) != nil }
        return marker == "at" && verb != "put" ? isMeasured : ["no", "nos", "aos", "at"].contains(marker) && (ofTheMedia || isMeasured)
    }

    /// How many words at the end of `words` say that the media goes on from what follows them: "a partir de", "desde", "from".
    private static func startMark(_ words: ArraySlice<String>) -> Int? {
        startMarks.first { words.count >= $0.count && Array(words.suffix($0.count)) == $0 }?.count
    }

    /// Whether `words` are a time of what plays and nothing else: "a partir do minuto 2", "from 1 30", "desde o comeco", "nos 2 minutos".
    /// "4 Minutes" and "desde 1989" are none.
    static func isATime(_ words: [String]) -> Bool {
        var words = words[...]
        if let tail = [["em", "diante"], ["pra", "frente"], ["para", "frente"], ["on"], ["onwards"], ["mark"]].first(where: { words.count > $0.count && Array(words.suffix($0.count)) == $0 }) {
            words.removeLast(tail.count)
        }
        let whole = Array(words)
        return whole.indices.dropFirst().contains { start in
            let isPart = start == whole.count - 1 && !partWords.isDisjoint(with: [whole[start]])
            guard isPart || moment(whole, at: start)?.end == whole.count else { return false }
            var mark = whole[..<start]
            while let last = mark.last, mark.count > 1, ["o", "a", "os", "the"].contains(last) { mark.removeLast() }
            return startMark(mark) == mark.count || !isPart && mark.count == 1 && ["no", "nos", "aos", "ao", "em", "at", "in"].contains(mark[0])
        }
    }

    // MARK: Seek

    private static let seekVerbs = ActionVerbs.forms(["jogar", "mandar", "arrastar", "adiantar"]).union([
        "pula", "pular", "pule", "vai", "va", "ir", "avanca", "avancar", "avance", "volta", "voltar", "volte",
        "leva", "coloca", "poe", "skip", "jump", "go", "seek", "move", "take", "fast", "forward", "rewind", "back",
        // The other ways to say "put" ("Coloque a música no meio", "ponha o vídeo na metade"): without the media
        // named they are no seek, as "coloca" (`mediaSeekVerbs` leaves them out).
        "coloque", "ponha", "bota", "bote", "deixa", "deixe", "leve",
    ])
    /// Verbs that mean moving inside the media even without saying "do vídeo" ("pula pra metade").
    private static let mediaSeekVerbs: Set<String> = [
        "pula", "pular", "pule", "avanca", "avancar", "avance", "skip", "jump", "seek", "fast", "forward", "rewind",
    ]
    /// Verbs that play: with a time, only what says where to go on from makes them a seek ("toca em 2 minutos" tells when). Not "resume",
    /// which in Portuguese tells the video short.
    private static let goOnVerbs: Set<String> = startVerbs.union([
        "toca", "toque", "tocar", "play", "reproduz", "reproduza", "reproduzir", "continua", "continue", "continuar", "put",
    ])
    private static let startVerbs: Set<String> = ["comeca", "comece", "comecar", "inicia", "inicie", "iniciar", "start"]
    private static let startMarks: [[String]] = [
        ["a", "partir", "de"], ["a", "partir", "do"], ["a", "partir", "da"], ["a", "partir", "dos"], ["desde"], ["starting", "at"], ["starting", "from"], ["from"],
    ]
    private static let halfWords: Set<String> = ["metade", "meio", "halfway", "half", "middle"]
    private static let startWords: Set<String> = ["comeco", "comecinho", "inicio", "beginning", "start"]
    private static let endWords: Set<String> = ["final", "finalzinho", "fim", "end"]
    private static let partWords = halfWords.union(startWords).union(endWords)
    private static let seekFiller: Set<String> = [
        "pra", "para", "pro", "o", "a", "os", "as", "ao", "na", "no", "ate", "em", "to", "the", "point", "ponto",
        "parte", "do", "da", "of", "this", "esse", "essa", "este", "me", "it", "way", "mark", "position",
        "posicao", "e", "and",
        // "Coloque a duração da música no meio": the length of the media is where the middle is.
        "duracao", "duration",
        // "Vai lá pro meio", "go back to the beginning", "fast forward to the end": the place is what counts.
        "la", "back", "forward",
        // "O meio desse vídeo", "halfway through the video".
        "desse", "deste", "dessa", "desta", "nesse", "neste", "nessa", "nesta", "that", "through", "into", "in",
    ]

    private static func seek(_ words: [String]) -> ScreenIntent? {
        // "Me leva pro meio do vídeo".
        let words = words.first == "me" ? Array(words.dropFirst()) : words
        guard let verb = words.first, seekVerbs.contains(verb) || goOnVerbs.contains(verb) else { return nil }
        var rest = Array(words.dropFirst())
        let namesMedia = rest.contains { mediaNouns.contains($0) }
        rest.removeAll { mediaNouns.contains($0) }
        // "Toca a música desde o começo", "coloca o vídeo a partir da metade": from there on, and never from the end.
        let mark = rest.indices.lazy.compactMap { index in startMark(rest[...index]).map { (index - $0 + 1)...index } }.first
        if let mark { rest.removeSubrange(mark) }
        if mark != nil || !seekVerbs.contains(verb) {
            let isFromTheStart = !seekVerbs.contains(verb) && (contains(rest, ["do", "comeco"]) || contains(rest, ["do", "inicio"]))
            guard namesMedia, mark != nil || isFromTheStart, endWords.isDisjoint(with: rest) else { return nil }
        }
        var fraction: Double?
        var anchorWords: Set<String> = []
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
        } else if let part = partOfTheWhole(rest) {
            fraction = part.fraction
            anchorWords = part.words
        } else if let index = rest.firstIndex(where: { Int($0) != nil }), let value = Int(rest[index]) {
            let after = rest.dropFirst(index + 1)
            let isPercent = after.first == "percent" || after.first == "porcento"
                || Array(after.prefix(2)) == ["por", "cento"]
            // "30%" loses its sign in normalization.
            guard isPercent || namesMedia && mark == nil && saysHowFar(words, rest[index]), (0...100).contains(value) else { return nil }
            fraction = Double(value) / 100
            anchorWords = [rest[index], "percent", "porcento", "por", "cento"]
        }
        guard let fraction else { return nil }
        guard only(rest, seekFiller.union(anchorWords)) else { return nil }
        // Without the media named, only a verb of moving inside media or "halfway" makes it a seek.
        guard namesMedia || mediaSeekVerbs.contains(verb) || rest.contains("halfway") else { return nil }
        return .seek(fraction: fraction)
    }

    /// Whether `number` is how far into the media, with no "por cento": said before its name ("30 do vídeo") or after where to put it
    /// ("o vídeo em 30"). Right after the name it is which one: "o episódio 5", "the track 4".
    private static func saysHowFar(_ words: [String], _ number: String) -> Bool {
        guard let index = words.firstIndex(of: number), index > 0 else { return false }
        return ["em", "no", "nos", "ao", "aos", "at"].contains(words[index - 1]) || !words[..<index].contains(where: mediaNouns.contains)
    }

    /// Whether `words` are one of several by its number and nothing else: "o episódio 5", "the track number 7".
    static func isOneByNumber(_ words: [String]) -> Bool {
        var words = words[...]
        while let first = words.first, determiners.contains(first) { words.removeFirst() }
        guard let noun = words.popFirst(), mediaNouns.contains(noun) else { return false }
        if let mark = words.first, ["numero", "number"].contains(mark) { words.removeFirst() }
        return words.count == 1 && words.first.flatMap { Int($0) } != nil
    }

    /// "Toca de novo essa música", "play this song again", "recomeça o vídeo": the one that plays, from its start. "Toca de novo" alone may be
    /// of anything just done, and "aquela música" is not the one that plays.
    private static func again(_ words: [String]) -> ScreenIntent? {
        guard let verb = words.first, words.contains(where: mediaNouns.contains) else { return nil }
        var rest = Array(words.dropFirst())
        if !restartVerbs.contains(verb) {
            // "Coloca o áudio de novo", after a "tira o som", is of the sound: the media stays where it is.
            guard ["toca", "toque", "tocar", "reproduz", "reproduza", "play"].contains(verb) || putOnVerbs.contains(verb), !rest.contains("audio"),
                  let mark = againMarks.first(where: { contains(rest, $0) }),
                  let start = rest.indices.first(where: { rest[$0...].starts(with: mark) }) else { return nil }
            rest.removeSubrange(start..<(start + mark.count))
        }
        guard only(rest, mediaNouns.union(["o", "a", "esse", "essa", "este", "esta", "the", "this", "on"])) else { return nil }
        return .seek(fraction: 0)
    }
    private static let restartVerbs: Set<String> = ["recomeca", "recomece", "recomecar", "reinicia", "reinicie", "reiniciar", "restart", "replay"]
    private static let putOnVerbs: Set<String> = ["coloca", "coloque", "bota", "bote", "poe", "ponha", "put"]

    /// What `input`, which moves the media, asks of a player that is stopped. "Volta pro começo do vídeo" and "coloca o vídeo no minuto 3" ask
    /// for nothing more: nil.
    static func whenStopped(words input: [String]) -> WhenStopped? {
        switch intent(words: input) {
        case .seek?, .seekTo?: break
        default: return nil
        }
        let words = trimmingSoftTail(expandingFullScreen(input))
        guard let verb = words.first, putOnVerbs.contains(verb) else {
            return words.first.map { goOnVerbs.contains($0) || restartVerbs.contains($0) } == true ? .playsFromThere : nil
        }
        if againMarks.contains(where: { contains(words, $0) }) { return .playsOn }
        return words.indices.contains { startMark(words[...$0]) != nil } ? .playsFromThere : nil
    }

    /// "Uma vez" is normalized with a number, or not.
    private static let againMarks: [[String]] = [
        ["de", "novo"], ["outra", "vez"], ["mais", "uma", "vez"], ["mais", "1", "vez"], ["novamente"], ["again"], ["once", "more"],
    ]

    /// "Três quartos", "um terço", "two thirds", and "pra 1/3", which loses its bar in normalization.
    private static func partOfTheWhole(_ words: [String]) -> (fraction: Double, words: Set<String>)? {
        let counts = ["um": 1, "a": 1, "one": 1, "dois": 2, "two": 2, "tres": 3, "three": 3]
        let parts = ["terco": 3, "tercos": 3, "third": 3, "thirds": 3, "quarto": 4, "quartos": 4, "quarter": 4, "quarters": 4]
        for index in words.indices.dropLast() {
            let (count, part, after) = (words[index], words[index + 1], words.dropFirst(index + 2).first)
            guard let taken = counts[count] ?? Int(count), let whole = parts[part] ?? Int(part),
                  taken > 0, taken < whole, whole <= 10 else { continue }
            // "Pula 2, 3 vídeos" counts them.
            guard parts[part] != nil || !destinationWords.isDisjoint(with: words[..<index])
                || ["do", "da", "of"].contains(after) else { continue }
            return (Double(taken) / Double(whole), [count, part])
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

/// What a request that moves the media asks of a player that is stopped.
public enum WhenStopped: Sendable {
    /// "Toca essa música de novo", "toca a partir do minuto 2": it goes there and plays.
    case playsFromThere
    /// "Coloca a música de novo": it only plays, from where it was.
    case playsOn
}

public extension FastPathEngine {
    /// The words of the request, without the name and what only leads in to it.
    private func requestWords(_ transcript: Transcript) -> [String] {
        var words = TextNormalizer.words(TextNormalizer.normalize(transcript.text))
        if let first = words.first, config.wakeWordVariants.contains(first) { words.removeFirst() }
        return TextNormalizer.words(Self.stripRequestLeadIns(words.joined(separator: " ")))
    }

    /// What `transcript` asks of a player that is stopped, besides a point of the media; nil when it only moves it, or is about something else.
    func whenStopped(_ transcript: Transcript) -> WhenStopped? { MediaCommands.whenStopped(words: requestWords(transcript)) }

    /// Whether some part of the request plays or pauses, also as one of two commands ("volta para o Notas e pausa a
    /// música"). Needs no list of apps: it is only for knowing whether to ask the system what is playing.
    func saysPlayOrPause(_ transcript: Transcript) -> Bool {
        let body = requestWords(transcript)
        if MediaCommands.whenStopped(words: body) != nil { return true }
        return body.split(whereSeparator: { ["e", "and", "depois", "then"].contains($0) }).contains { part in
            if case .media = MediaCommands.intent(words: Array(part)) { return true }
            return false
        }
    }

    /// Whether "next" or "previous" came with what it is about ("próxima música"), not said alone.
    func namesTheMedia(_ transcript: Transcript) -> Bool {
        TextNormalizer.words(TextNormalizer.normalize(transcript.text)).contains { MediaCommands.mediaNouns.contains($0) }
    }

    /// Whether `text` is a time of what plays, with the words that mark it, and no name: "a partir do minuto 2", "from 1:30", "desde o começo".
    static func isATimeOfTheMedia(_ text: String) -> Bool { MediaCommands.isATime(TextNormalizer.words(TextNormalizer.normalize(text))) }

    /// Whether `text` is one of several by its number alone: "o episódio 5", "track 7".
    static func isOneByNumber(_ text: String) -> Bool { MediaCommands.isOneByNumber(TextNormalizer.words(TextNormalizer.normalize(text))) }

    /// Whether the request names what is seen ("pausa o vídeo"), and nothing that is only heard.
    func namesWhatIsSeen(_ transcript: Transcript) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(transcript.text))
        return words.contains { MediaCommands.seenNouns.contains($0) } && !words.contains { MediaCommands.heardNouns.contains($0) }
    }

    /// Whether the request names the music or the sound ("pausa a música"), not the video on screen.
    func namesWhatIsHeard(_ transcript: Transcript) -> Bool {
        TextNormalizer.words(TextNormalizer.normalize(transcript.text))
            .contains { MediaCommands.heardNouns.contains($0) }
    }
}
