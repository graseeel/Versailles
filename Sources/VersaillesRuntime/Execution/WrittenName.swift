import Foundation

/// Whether a word names somebody, told by how it was written: "obrigado, Joana, pela foto" names her, and "uma receita" names nobody.
enum WrittenName {
    /// `texts` are those of an item with `word` in it; `request` is how the person was heard, or typed it.
    static func isName(_ word: String, in texts: [String], request: String?) -> Bool {
        let request = request ?? "", asked = uses(of: word, in: request)
        let hasCapitals = request.contains(where: \.isUppercase) && request.contains(where: \.isLowercase)
        if hasCapitals, asked.contains(where: \.isCapital) { return true }
        // "Receita de Pão de Queijo" is a title, "Obrigado Joana Prado" is not: only a request with capitals of its own tells which.
        let isCommon = hasCapitals && !asked.isEmpty
        return texts.flatMap { uses(of: word, in: $0) }.contains { $0.isCapital && ($0.isAmongCommonWords || !isCommon) }
    }

    private struct Use {
        var isCapital: Bool
        var isAmongCommonWords: Bool
    }

    /// Each place in `text` with `word` where a capital says something, which is not where a sentence begins. "@joana" is a name anywhere.
    private static func uses(of word: String, in text: String) -> [Use] {
        text.split { ".!?…:\n".contains($0) }.flatMap { sentence -> [Use] in
            let written = sentence.split { !$0.isLetter && !$0.isNumber }
            return written.indices.compactMap { place in
                guard ItemButtonWords.words(String(written[place])) == [word] else { return nil }
                if sentence[..<written[place].startIndex].last == "@" { return Use(isCapital: true, isAmongCommonWords: true) }
                guard place > 0 else { return nil }
                return Use(isCapital: written[place].first?.isUppercase == true, isAmongCommonWords: written.contains {
                    $0.startIndex != written[place].startIndex && $0.count > 3 && $0.first?.isLowercase == true && !joining.contains(String($0))
                })
            }
        }
    }

    /// The long words that a title leaves without a capital.
    private static let joining: Set<String> = ["para", "pelo", "pela", "sobre", "como", "with", "from", "into", "over", "about"]
}
