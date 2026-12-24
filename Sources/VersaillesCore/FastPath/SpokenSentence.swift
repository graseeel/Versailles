import Foundation

/// Whether the words heard so far can stand as a whole sentence, for whoever has to tell the end of a request from a pause
/// in the middle of it.
///
/// It only finds the sentences that visibly go on: the last word asks for another one ("manda um e-mail para", "open
/// notes and"), a verb has no object yet ("abre"), or the recognizer wrote a comma. A stop is always
/// whole, and so is a command that ends in a word of place ("turn it on").
public enum SpokenSentence {
    public static func isComplete(_ text: String) -> Bool {
        let written = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = TextNormalizer.words(TextNormalizer.normalize(written))
        guard let last = words.last else { return false }
        if [",", ";", ":", "-", "…", "..."].contains(where: written.hasSuffix) { return false }
        let heard = Transcript(id: UUID(), text: written, isFinal: true, locale: "", startedAt: .distantPast, updatedAt: .distantPast,
                               providerID: "")
        let decision = FastPathEngine().evaluate(transcript: heard, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        if decision.stop { return true }
        // "Comenta nesse post": what to write is still to be said.
        if case let .item(request)? = decision.intent, request.action == .comment, request.text == nil { return false }
        // "abre o Safari e": the grammar takes the half it knows, and the last word still asks for the other.
        if goesOn.contains(last) { return ["on", "in"].contains(last) && endInPlace.contains(words[0]) }
        // A verb alone still has no object, but for the ones that move or play what is on the screen.
        return words.count > 1 || !LiveSpeechSegmenter.actionVerbs.subtracting(LiveSpeechSegmenter.screenVerbs).contains(last)
    }

    /// Whether the words visibly stop in the middle, for whoever would keep a person waiting for the rest: "Vai pro", "Go to the".
    /// Stricter than not being complete: a question mark, "fecha essa", "clica no A" and "manda" are whole when said so.
    public static func stopsInTheMiddle(_ text: String) -> Bool {
        guard !isComplete(text) else { return false }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") else { return false }
        let words = TextNormalizer.words(TextNormalizer.normalize(text))
        guard let last = words.last else { return true }
        guard words.count > 1 else { return !wholeByThemselves.contains(last) }
        let before = words[words.count - 2]
        if pointing.contains(last) {
            return !(CalledByName.imperatives.contains(before) || ["le", "leia"].contains(before)
                || before.count > 3 && ["ar", "er", "ir"].contains(before.suffix(2)))
        }
        return !(last.count == 1 && beforeALetter.contains(before))
    }

    private static let pointing: Set<String> = ["esse", "essa", "este", "esta"]
    private static let beforeALetter: Set<String> = ["no", "na", "em", "opcao", "letra", "alternativa", "option", "letter"]
    private static let wholeByThemselves: Set<String> = ["manda", "mande", "envia", "envie", "send"]

    private static let endInPlace: Set<String> = ["turn", "switch", "log", "sign", "zoom"]

    /// Normalized (no accents) words that no sentence of these ends in, or almost none.
    private static let goesOn: Set<String> = [
        // Articles, possessives and determiners.
        "o", "a", "os", "as", "um", "uma", "uns", "umas", "meu", "minha", "meus", "minhas", "seu", "sua", "nosso", "nossa", "esse", "essa",
        "este", "esta", "aquele", "aquela", "cada", "the", "an", "my", "your", "our", "his", "their", "every",
        // Prepositions and their contractions.
        "de", "do", "da", "dos", "das", "em", "no", "na", "nos", "nas", "num", "numa", "para", "pra", "pro", "pras", "pros", "por", "pelo",
        "pela", "com", "sem", "sobre", "ate", "entre", "ao", "aos", "desde", "of", "to", "for", "from", "with", "without", "at", "by",
        "into", "about", "between", "until", "in", "on",
        // What joins two parts.
        "e", "ou", "mas", "que", "se", "porque", "quando", "como", "onde", "depois", "entao", "and", "or", "but", "that", "if", "because",
        "when", "then", "which", "who",
        // What comes next is the content.
        "dizendo", "falando", "avisando", "perguntando", "chamado", "chamada", "saying", "asking", "telling", "called", "named", "titled",
        // Thinking aloud.
        "eh", "hum", "ahn", "tipo", "uh", "hmm", "like",
    ]
}
