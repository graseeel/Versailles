import Foundation
import VersaillesCore

/// Takes away what a model puts around a new version of a text, and the text itself has not: a line that only announces it ("Aqui está o
/// texto corrigido:"), a fence of code, quotes around all of it. Only what can be nothing else, and nobody asked for: the rest stays as it came.
enum BareText {
    /// `asked`: the person's own words, which may ask for just that: "põe entre aspas", "põe o título Nova lista".
    static func read(_ reply: String, for old: String, asked: String) -> String {
        let said = Set(TextNormalizer.words(TextNormalizer.normalize(asked))), adds = [.add, .entitle].contains(TextIntent(asked)) ? asked : ""
        func bare(_ text: String) -> String? {
            withoutTheOpening(text, old, adds) ?? (said.isDisjoint(with: fences) ? withoutTheFence(text, old) : nil) ?? (said.isDisjoint(with: marks) ? withoutTheQuotes(text, old) : nil)
        }
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        // One may be inside the other: the line, and then the quotes.
        while let next = bare(text), next.contains(where: { !$0.isWhitespace }) { text = next }
        return text
    }

    private static func withoutTheOpening(_ text: String, _ old: String, _ added: String) -> String? {
        guard let mark = text.firstIndex(of: ":"), !text[..<mark].contains(where: \.isNewline) else { return nil }
        let line = text[..<mark], rest = text[text.index(after: mark)...].drop { "*_".contains($0) }
        guard rest.first.map(\.isWhitespace) != false, line.count <= 90 else { return nil }
        let words = TextNormalizer.normalize(String(line))
        guard words.range(of: opening, options: .regularExpression) != nil else { return nil }
        // Theirs, when it is in the text there is, or they said to put it there.
        guard TextChange.kept(words, in: old) < 0.6, TextChange.kept(words, in: added) < 0.6 else { return nil }
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func withoutTheFence(_ text: String, _ old: String) -> String? {
        let fence = "```"
        guard !old.contains(fence), text.hasPrefix(fence), text.hasSuffix(fence), let line = text.firstIndex(where: \.isNewline) else { return nil }
        // "```markdown"
        guard text[..<line].dropFirst(fence.count).allSatisfy({ $0.isLetter || $0.isWhitespace }), text.count > text[...line].count + fence.count else { return nil }
        let inside = text[text.index(after: line)...].dropLast(fence.count)
        return inside.contains(fence) ? nil : inside.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func withoutTheQuotes(_ text: String, _ old: String) -> String? {
        let was = old.trimmingCharacters(in: .whitespacesAndNewlines)
        for (start, end) in [("\"", "\""), ("\u{201C}", "\u{201D}"), ("\u{AB}", "\u{BB}")] as [(Character, Character)] {
            guard text.count > 2, text.first == start, text.last == end else { continue }
            let inside = text.dropFirst().dropLast()
            // "Oi", disse ela. "Tchau": two of theirs, and none around all of it.
            guard !inside.contains(start), !inside.contains(end), !(was.first.map(quotes.contains) == true && was.last.map(quotes.contains) == true) else { return nil }
            return inside.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private static let marks: Set<String> = ["aspas", "quote", "quotes", "quotation"]
    private static let fences: Set<String> = ["codigo", "code", "markdown"]
    private static let quotes: Set<Character> = ["\"", "\u{201C}", "\u{201D}", "\u{AB}", "\u{BB}", "'", "\u{2018}", "\u{2019}"]
    /// Normalized: "claro aqui esta o texto corrigido", "here s the corrected text", "versao revisada", "translation".
    private static let opening = #"^(?:(?:claro|certo|pronto|com certeza|ok|okay|sure|certainly|of course|absolutely) )?"#
        + #"(?:(?:aqui (?:esta|estao|vai|segue)|segue(?:m)?(?: abaixo)?|eis|here (?:is|are|s)|below is)\b.*\b(?:"# + texts + #")\b.*|"#
        + #"(?:(?:o|a|the|your|seu) )?(?:"# + texts + #")(?: (?:do|da|of the) (?:"# + texts + #"))? (?:"# + changed + #").*|"#
        + #"(?:the )?(?:"# + changed + #") (?:"# + texts + #")(?: .{0,30})?|traducao(?: (?:para|em) .{0,20})?|translation(?: (?:to|into|in) .{0,20})?)$"#
    private static let texts = "texto|versao|traducao|resumo|mensagem|e ?mail|nota|lista|paragrafo|frase|poema|titulo|text|version|translation|summary|message|note|list|paragraph|sentence|poem|title"
    private static let changed = "corrigid[oa]|revisad[oa]|traduzid[oa]|atualizad[oa]|reescrit[oa]|formal|final|nov[oa]|em \\w+|corrected|revised|translated|updated|rewritten|edited|proofread|new|in \\w+"
}
