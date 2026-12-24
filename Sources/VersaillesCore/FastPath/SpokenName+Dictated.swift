import Foundation

extension SpokenName {
    /// `text`, dictated for other people to read, with the assistant's name as it is written where a recognizer wrote the
    /// palace or half of the name: "estou usando Versalhes", "testei o versais".
    ///
    /// Only after what is said of an application. "Fui a Versalhes" and "o Palácio de Versalhes" are the place. And only what has the
    /// whole sound, or lost no more than the "l": people are called "Veraci" and "Varsi", and "falei com o Veraci" is about one.
    public static func written(in text: String) -> String {
        let said = LiveSpeechTokens(text)
        var result = text
        for (index, token) in said.tokens.enumerated().reversed() where index > 0 {
            let before = said.tokens[index - 1]
            guard ofAnApplication.contains(before.word), !before.punctuationAfter, token.word.hasPrefix("v"), token.word != written,
                  likeness(of: token.word) == .whole || isClippedName(token.word) else { continue }
            result.replaceSubrange(token.range, with: "Versailles")
        }
        return result
    }

    private static let ofAnApplication: Set<String> = [
        "o", "do", "no", "ao", "pelo", "this", "the", "usando", "uso", "usei", "usar", "testando", "testei", "baixei", "instalei", "conhecendo",
        "using", "tried",
    ]
}
