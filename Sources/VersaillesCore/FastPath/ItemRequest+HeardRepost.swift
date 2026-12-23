import Foundation

extension ItemRequest {
    /// `text` with "dá RT" written where a recognizer wrote what it sounds like: "Da irrete nesse post", "Tá, irritendo esse
    /// post", "WRT nesse post". Nil when nothing was put back, or when the whole is still no request to repost.
    ///
    /// Two letters said by name are no word, so each recognizer writes the nearest one it knows. The sound decides, and only
    /// right before the post: "dá erro nesse post" and "tá irritado esse post" stay what they are. Who reads the request and
    /// the gate, which reads it for itself, both start here, so that they agree on what was asked.
    static func repostHeard(in text: String) -> String? {
        guard !text.contains("?") else { return nil }
        let said = LiveSpeechTokens(writtenForPost: text), words = said.words
        let start = words.first.flatMap(SpokenName.likeness(of:)) == nil ? 0 : 1
        guard words.count >= start + 3 else { return nil }
        var heard = start
        if givers.contains(words[start]) {
            heard += 1
            if ["um", "1", "o"].contains(words[heard]) { heard += 1 }
        }
        let rest = heard + 1
        guard rest + 1 < words.count, isBeforeAPost(words[rest...]) else { return nil }
        if heard == start {
            guard spelled.contains(words[heard]) else { return nil }
        } else {
            guard spelled.contains(words[heard]) || soundsLikeIt(words[heard], before: words[rest]) else { return nil }
            // Written right already.
            if words[heard] == "rt", words[start] != "ta" { return nil }
        }
        let first = said.tokens[start].range.lowerBound, next = said.tokens[rest].range.lowerBound
        // Another sentence is another request.
        guard !text[first..<next].contains(where: { ".;!:".contains($0) }) else { return nil }
        let order = "dá RT " + text[next...]
        guard let request = read(order), request.action == .repost, !request.undoes else { return nil }
        return String(text[..<first]) + order
    }

    private static let givers: Set<String> = ["da", "ta", "dar"]
    /// The letters themselves, with one more or one changed.
    private static let spelled: Set<String> = ["rt", "rter", "wrt"]
    private static let soundsOfRT = ["errete", "irrete"].map(Sound.key)
    /// "Irritei" is within it; "rita", "irrita", "rede" and "derrete" are not.
    private static let near = 0.155

    private static func soundsLikeIt(_ word: String, before next: String) -> Bool {
        var word = word
        // The "n" of "nesse" went to the word before: "irritendo esse".
        if ["esse", "este", "essa", "esta"].contains(next), let ending = ["ndo", "n"].first(where: word.hasSuffix) { word.removeLast(ending.count) }
        let sound = Sound.key(word)
        return soundsOfRT.contains { Sound.distance(sound, $0) <= near }
    }

    /// "Nesse post", "no post do Davi", "no primeiro post": the post comes at once.
    private static func isBeforeAPost(_ words: ArraySlice<String>) -> Bool {
        let words = Array(words.prefix(3))
        guard words.count > 1, into.contains(words[0]) else { return false }
        return plain.contains(words[1]) || words.count > 2 && places.contains(words[1]) && plain.contains(words[2])
    }

    private static let into: Set<String> = [
        "nesse", "neste", "nessa", "nesta", "esse", "este", "essa", "esta", "desse", "deste", "dessa", "desta", "no", "na", "do", "da",
    ]
    private static let places: Set<String> = ["primeiro", "primeira", "segundo", "segunda", "terceiro", "terceira", "ultimo", "ultima"]
}
