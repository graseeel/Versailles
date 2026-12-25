import Foundation

/// "Quero ver o segundo vídeo", "roda o vídeo da Lia", "dá play no segundo", "let me watch the last one": "toca …" asked in another way.
///
/// These words ask for many things that are no video ("quero ver se chove", "roda o programa"), so what they name has to be in view, with the
/// same proof as after "toca", and is searched for nowhere. How the request ends is read from the words as they were said (`AskedHere`).
enum AskedToWatch {
    /// The request as "toca …" or "play …", and as it was written from there on. Nil when it is no such request, or says so already.
    static func plain(_ text: String) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let said = words.map { word in
            word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let start = said.firstIndex { !leadIns.contains($0) } ?? said.count
        var at = start
        while at < said.count, wishing.contains(said[at]) { at += 1 }
        let isWished = at > start
        // "Quero o segundo vídeo", "I want the last video".
        if isWished, ["quero", "queria", "want"].contains(said[at - 1]), isAVideo(said[at...]) { return toPlay(words[at...], english: said[at] == "the") }
        // "Dá um play no …", "aperta o play no …", "hit play on …".
        let press = at
        if at + 1 < said.count, pressing.contains(said[at]) { at += 1 }
        while at + 1 < said.count, ["o", "um"].contains(said[at]), said[at + 1] == "play" { at += 1 }
        guard at + 1 < said.count else { return nil }
        let verb = said[at], isPress = verb == "play" && at > press
        at += 1
        if verb == "listen", said[at] == "to" { at += 1 }
        // "Toca aí o segundo", "roda pra mim o vídeo da Lia".
        let thing = said[at...].firstIndex { !between.contains($0) } ?? said.count
        let isFar = thing > at && thing < said.count && pointers.contains(said[thing])
        if isFar { at = thing }
        var rest = words[at...], object = said[at...]
        // "Play no segundo" is of "o segundo".
        if let first = object.first, isPress, ["em", "on"].contains(first) { (rest, object) = (rest.dropFirst(), object.dropFirst()) }
        if isPress, let first = object.first, let plain = contracted[first] { (rest[rest.startIndex], object[object.startIndex]) = (plain, plain) }
        guard let first = object.first, !clauses.contains(first), !(object.count > 1 && ["que", "what"].contains(object[object.startIndex + 1])) else { return nil }
        while let last = object.last, object.count > 1, after.contains(last) { object.removeLast() }
        switch verb {
        case _ where isPress || watching.contains(verb): break
        case "toca", "toque", "tocar", "play", "ouvir", "escutar", "hear", "listen": guard isWished || isFar && playing.contains(verb) else { return nil }
        case _ where running.contains(verb): guard isOneOfThem(object) else { return nil }
        case _ where seeing.contains(verb): guard isWished || ["ve", "veja"].contains(verb), isOneOfThem(object) else { return nil }
        // "Abre o do Djavan" may be a folder: only what is called a video is one.
        case _ where opening.contains(verb): guard isAVideo(object) else { return nil }
        // "Coloca o da Ana na lista" puts it somewhere, and "coloca o vídeo da Ana" says so already.
        case _ where putting.contains(verb):
            let says = object.contains(where: PlaybackRequest.mediaWords.contains)
            guard isOneOfThem(object), !object.contains(where: into.contains), !says || OrdinalReference.position(alone: object.dropFirst().first ?? "") != nil else { return nil }
        default: return nil
        }
        return toPlay(rest, english: english.contains(verb) && !["o", "a"].contains(first))
    }

    private static func toPlay(_ rest: ArraySlice<String>, english: Bool) -> String {
        // "The KamiKit video" is "the video by KamiKit"; "the last video" is by its place.
        let said = rest.map { $0.lowercased().filter { $0.isLetter || $0.isNumber } }
        if english, rest.count > 2, said[0] == "the", let kind = said.last, PlayByName.namesMedia(kind), !said.dropFirst().dropLast().contains(where: { OrdinalReference.position(alone: $0) != nil || PlayByName.namesMedia($0) }) {
            return "play the \(kind) by " + rest.dropFirst().dropLast().joined(separator: " ")
        }
        return (english ? "play " : "toca ") + rest.joined(separator: " ")
    }

    /// "O vídeo …", "o segundo vídeo", "the KamiKit video".
    private static func isAVideo(_ object: ArraySlice<String>) -> Bool {
        guard let first = object.first, pointers.contains(first) else { return false }
        return object.dropFirst().prefix(2).contains(where: PlayByName.namesMedia) || ["the", "this", "that"].contains(first) && object.last.map(PlayByName.namesMedia) == true
    }

    /// The same, or "o segundo", "o do KamiKit", "the one by KamiKit". "O programa" and "a previsão" may be anything.
    private static func isOneOfThem(_ object: ArraySlice<String>) -> Bool {
        if isAVideo(object) { return true }
        guard let first = object.first, pointers.contains(first), let next = object.dropFirst().first else { return false }
        return ["do", "da", "de", "dos", "das", "one"].contains(next) || OrdinalReference.position(alone: next) != nil
    }

    private static let leadIns: Set<String> = ["versailles", "e", "ai", "entao", "agora", "ei", "oi", "ola", "olha", "ok", "okay", "hey", "hi", "so", "now", "then", "and"]
    /// "Quero", "deixa eu", "você pode", "dá pra", "I'd like to", "can you", "let me".
    private static let wishing: Set<String> = [
        "eu", "quero", "queria", "gostaria", "de", "vou", "vamos", "bora", "deixa", "deixe", "me", "posso", "podemos", "pode", "podia", "poderia", "consegue", "voce", "vc", "ce", "tu", "gente", "muito", "tem", "como", "da", "pra", "para",
        "i", "id", "ill", "want", "wanna", "to", "would", "like", "love", "can", "could", "you", "we", "let", "lets", "us", "gonna",
    ]
    private static let watching: Set<String> = ["assiste", "assista", "assistir", "watch"]
    private static let running: Set<String> = ["roda", "rode", "rodar", "solta", "solte", "soltar", "run", "start"]
    private static let seeing: Set<String> = ["ver", "ve", "veja", "olhar", "see"]
    private static let playing: Set<String> = ["toca", "toque", "tocar", "play"]
    private static let putting: Set<String> = ["coloca", "coloque", "colocar", "bota", "bote", "botar", "poe", "ponha"]
    private static let opening: Set<String> = ["abre", "abra", "abrir", "open"]
    private static let pressing: Set<String> = ["da", "de", "dar", "aperta", "aperte", "apertar", "clica", "clique", "mete", "hit", "press", "click"]
    private static let english: Set<String> = ["watch", "see", "hear", "listen", "play", "open", "run", "start"]
    private static let contracted = ["no": "o", "na": "a", "nesse": "esse", "nessa": "essa", "neste": "este", "nesta": "esta", "naquele": "aquele", "naquela": "aquela"]
    private static let into: Set<String> = ["no", "na", "nos", "nas", "em", "num", "numa", "pra", "para", "pro", "in", "into", "on"]
    private static let between: Set<String> = ["ai", "la", "logo", "pra", "para", "mim", "nos", "gente", "a", "me", "for", "us"]
    /// "… aí pra mim": of whom it is for, and not of what it is.
    private static let after: Set<String> = ["ai", "la", "logo", "pra", "para", "mim", "for", "me"]
    private static let pointers: Set<String> = ["o", "a", "ao", "esse", "essa", "este", "esta", "aquele", "aquela", "the", "this", "that"]
    /// "Quero ver se chove", "deixa eu ver como faz": what is asked for is to know.
    private static let clauses: Set<String> = ["se", "como", "quando", "quanto", "quantos", "quantas", "quem", "onde", "que", "qual", "quais", "isso", "isto", "if", "how", "what", "when", "where", "who", "why", "which", "it", "um", "uma"]
}
