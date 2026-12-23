import Foundation

/// A request that is about the media only where there is a player: "vai pro meio", "pula 10", "go to the end".
public struct PlayerRequest: Hashable, Sendable {
    /// The request said whole: "vai pro meio do vídeo", "pula 10 segundos".
    public var whole: Transcript
    /// The words are said of a page just as well ("vai pro final"): a player on screen is not enough, it has to be the thing
    /// in use.
    public var needsUse: Bool
    /// The words only sound like the request ("Ela é cheia" for "tela cheia"): with no player they are talk, and stay so.
    public var isHeardWrong = false
}

extension FastPathEngine {
    /// What `transcript` asks of a player without naming the media nor the unit. Nil for everything else, for what the
    /// grammar closes by itself, and for a question to somebody in the room ("vai pro meio?").
    ///
    /// The words alone never make it a media command: whoever has the screen does (`PlayerControls`).
    public func playerRequest(_ transcript: Transcript) -> PlayerRequest? {
        guard transcript.origin != .openMicrophone
                || !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") else { return nil }
        var words = body(of: transcript).words[...]
        while words.count > 1, let first = words.first, ["agora", "now", "ai", "e", "and", "ok", "okay"].contains(first) { words = words.dropFirst() }
        var whole = transcript
        if let asked = MediaCommands.onAPlayer(words: Array(words)) {
            whole.text = asked.text
            return PlayerRequest(whole: whole, needsUse: asked.needsUse)
        }
        // A loudspeaker may have said it: only what is said clearly counts.
        guard transcript.origin != .typed, transcript.origin.isDeliberate || !transcript.mayBeTheLoudspeaker, !transcript.text.contains("?"),
              let asked = MediaCommands.nearlyOnAPlayer(words: Array(words)) else { return nil }
        whole.text = asked.text
        return PlayerRequest(whole: whole, needsUse: asked.needsUse, isHeardWrong: true)
    }
}

extension MediaCommands {
    private static let englishVerbs: Set<String> = ["skip", "jump", "go", "seek", "move", "take", "fast", "forward", "rewind", "back"]
    /// "Deixa no meio" and "bota no meio" are how things are laid out on a page; these take the media somewhere.
    private static let placeVerbs = ActionVerbs.forms(["colocar", "levar", "pular", "voltar", "avancar"])
        .union(["vai", "va", "ir", "poe", "ponha", "pula", "pule", "volta", "volte", "avanca", "avance", "coloca", "coloque", "leva", "leve"])
        .union(englishVerbs)
    private static let intoWords: Set<String> = ["para", "pra", "pro", "ate", "ao", "no", "na", "to", "at"]
    private static let middleWords: Set<String> = ["meio", "metade", "middle", "half", "halfway"]
    private static let startWords: Set<String> = ["comeco", "inicio", "beginning", "start"]
    private static let endWords: Set<String> = ["final", "fim", "end"]
    /// Without a unit, fewer than this may be anything: "pula 2" (songs, lines, places in a line).
    private static let fewestBareSeconds = 5

    /// The whole request `words` stand for where a player is, and whether that player has to be in use.
    static func onAPlayer(words input: [String]) -> (text: String, needsUse: Bool)? {
        var words = trimmingSoftTail(input)
        guard let verb = words.first, intent(words: words) == nil else { return nil }
        let isEnglish = englishVerbs.contains(verb)
        if let seconds = bareSeconds(words) { return (FollowUpRequest.said(seconds, portuguese: !isEnglish), false) }
        if words.starts(with: ["go", "back"]) { words.remove(at: 1) }
        // The place closes the sentence: "vai pro meio da sala" is of the room.
        guard placeVerbs.contains(verb), words.count > 2, let place = words.last,
              !intoWords.isDisjoint(with: words.dropFirst().dropLast()),
              case .seek? = intent(words: words + ["video"]) else { return nil }
        if middleWords.contains(place) { return (isEnglish ? "go to the middle of the video" : "vai pro meio do vídeo", false) }
        if startWords.contains(place) { return (isEnglish ? "go to the start of the video" : "vai pro começo do vídeo", true) }
        if endWords.contains(place) { return (isEnglish ? "go to the end of the video" : "vai pro final do vídeo", true) }
        return nil
    }

    // MARK: - The same, heard wrong

    private static let full = [Sound.key("tela"), Sound.key("atela")], middle = Sound.key("meio")

    /// What `words` sound like, where a player is: "Ela é cheia" is "tela cheia", "Vai para o mail" is "vai pro meio", "Sip 10
    /// seconds" is "skip 10 seconds". Of the sentence, only the word heard wrong may differ.
    static func nearlyOnAPlayer(words input: [String]) -> (text: String, needsUse: Bool)? {
        let words = trimmingSoftTail(input)
        guard (3...5).contains(words.count), let first = words.first, let last = words.last, intent(words: words) == nil else { return nil }
        if last == "cheia" {
            let before = putVerbs.contains(first) ? words.dropFirst().dropLast() : words.dropLast()
            let sound = before.flatMap { Sound.key($0) }
            // "Deixa ela cheia" is of a bottle: after such a verb, "ela" is what it is said of.
            guard !before.isEmpty, !(putVerbs.contains(first) && before.last == "ela"), full.contains(where: { Sound.distance(sound, $0) <= 0.3 }) else { return nil }
            return ("coloca em tela cheia", false)
        }
        // An English word read in Portuguese: "mail" is said as "meio" is. It also names an app, so the player has to be in use.
        if last.hasSuffix("ail"), words.count == 4, ["vai", "va", "volta", "pula"].contains(first), intoWords.contains(words[1]), words[2] == "o",
           Sound.key(last.dropLast(3) + "eio") == middle { return ("vai pro meio do vídeo", true) }
        // "Continuou no vídeo": the past of a long verb is one weak sound away from its order. "Tocou a música" tells.
        if words.count == 3, first.hasSuffix("ou"), ["o", "a", "no", "na"].contains(words[1]) {
            let order = [first.dropLast(2) + "a", String(words[1].suffix(1)), last]
            guard case .media? = intent(words: order), Sound.distance(Sound.key(first), Sound.key(order[0])) <= 0.15 else { return nil }
            return (order.joined(separator: " "), false)
        }
        guard let verb = MisheardVerb.jump(words) else { return nil }
        return (([verb] + words.dropFirst()).joined(separator: " "), false)
    }

    /// "pula 10", "volta 15", "skip ahead 10", "avança 30 pra frente": a way to go and a number, and nothing else. "Pula 10
    /// casas" and "pula pra 10" are not that.
    private static func bareSeconds(_ words: [String]) -> Int? {
        // "Mais 10" is no order by itself: it goes on with the request before it (`FollowUpRequest`).
        guard let verb = words.first, !["passa", "passar", "fast"].contains(verb),
              forwardVerbs.contains(verb) || backwardVerbs.contains(verb) || ["vai", "va", "go"].contains(verb),
              let index = words.firstIndex(where: { Int($0) != nil }), index > 0, let number = Int(words[index]),
              (fewestBareSeconds...600).contains(number),
              words[1..<index].allSatisfy({ ["mais", "ahead", "forward", "back"].contains($0) }) else { return nil }
        let after = Array(words[(index + 1)...]).filter { $0 != "more" && $0 != "mais" }
        guard after.allSatisfy({ ["pra", "para", "a", "frente", "tras", "adiante", "ahead", "forward", "back"].contains($0) }),
              case let .skip(seconds)? = intent(words: words[...index] + ["segundos"] + after) else { return nil }
        return seconds
    }
}
