import Foundation

/// Words people start talking with before the order itself: "agora vai, abre o Notas", "okay so close it".
///
/// They are only ever taken away when what is left is a whole order by itself; alone, or before anything else, they mean
/// what they say.
enum LeadWords {
    /// How many words may be dropped from the start, the fewest first. "Vai" is an order too ("vai pra baixo"): it is
    /// dropped only right before another order in the imperative ("vai abre").
    static func cuts(_ words: [String], alsoDropping more: Set<String> = []) -> [Int] {
        var cuts: [Int] = []
        var index = 0
        while index < words.count, cuts.count < longest {
            guard let length = length(words[index...], alsoDropping: more) else { break }
            index += length
            guard index < words.count else { break }
            cuts.append(index)
        }
        return cuts
    }

    private static let longest = 5

    /// "Chega, para a música", "enough, stop the music": enough of what was going on, and an order. Only the fast path drops
    /// it; the safety gate reads the request as it was said.
    static let enough: Set<String> = ["chega", "ja chega", "enough", "that s enough", "thats enough"]

    private static func length(_ words: ArraySlice<String>, alsoDropping more: Set<String>) -> Int? {
        guard let first = words.first else { return nil }
        // "Chega de tela cheia", "chega mais" and "enough full screen": without it they ask for what there is enough of.
        if let said = (1...3).last(where: { more.contains(words.prefix($0).joined(separator: " ")) }) {
            return StopPhrases.opensWithAnOrder(Array(words.dropFirst(said))) ? said : nil
        }
        let next = words.dropFirst().first ?? ""
        if pairs.contains(first + " " + next) { return 2 }
        if single.contains(first) { return 1 }
        if goes.contains(first), isImperative(next) { return 1 }
        return nil
    }

    private static func isImperative(_ word: String) -> Bool {
        // "Vai para o próximo": there "para" is where to, not "stop".
        word != "para" && CalledByName.imperatives.contains(word) && !["ar", "er", "ir"].contains(where: word.hasSuffix)
    }

    private static let goes: Set<String> = ["vai", "va", "go"]
    private static let single: Set<String> = [
        "agora", "entao", "beleza", "blz", "ta", "ok", "okay", "ai", "certo", "bom", "bem", "legal", "pronto", "tipo", "ah", "eh", "e",
        "now", "so", "then", "alright", "right", "well", "great", "cool", "and", "um", "uh",
    ]
    private static let pairs: Set<String> = [
        "ta bom", "ta certo", "ta ok", "tudo bem", "vamos la", "la vai", "all right", "very well", "now then",
    ]
}
