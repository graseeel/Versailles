import Foundation

/// "Minimize a janela", "atualize a página", "desfaça": the order said formally, which many people say and recognizers write for
/// the plain one. The grammar knows its verbs by the plain form ("minimiza"); this gives it that form, for every verb it has.
enum FormalOrder {
    /// `text` with its first word, a formal order, as the plain one; nil when it opens with none.
    static func plain(_ text: String) -> String? {
        let opening = text.drop { !$0.isLetter }.prefix { $0.isLetter }
        guard (2...14).contains(opening.count), let plain = plainForms[TextNormalizer.normalize(String(opening))] else { return nil }
        return text.replacingCharacters(in: opening.startIndex..<opening.endIndex, with: plain)
    }

    private static let plainForms: [String: String] = {
        var forms = [
            "suba": "sobe", "desca": "desce", "saia": "sai", "ponha": "poe", "desfaca": "desfaz", "refaca": "refaz", "traduza": "traduz",
            "reduza": "reduz", "diminua": "diminui", "reabra": "reabre",
        ]
        for verb in CalledByName.regularOrders where verb.hasSuffix("ar") {
            let stem = String(verb.dropLast(2))
            for form in ActionVerbs.forms([verb]) where form.hasSuffix("e") { forms[form] = stem + "a" }
        }
        return forms
    }()
}
