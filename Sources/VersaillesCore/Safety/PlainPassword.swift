import Foundation

/// "A senha é abacate": a password that is a common word, or several. Nothing in the word tells it from "a senha é
/// obrigatória", so everything after the verb goes, except what is known to describe a password.
public enum PlainPassword {
    public static let mask = "••••"

    /// What follows "a senha é", "o código é", "the PIN is" is hidden to the end of its sentence, also when it is a plain word.
    public static func hidden(in text: String, by mask: String = mask) -> String {
        var text = withoutOddWords(text, mask)
        for (pattern, isWritten) in [(password, false), (code, false), (written, true)] {
            guard let pattern else { continue }
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                guard let name = Range(match.range(at: 1), in: text), let rest = Range(match.range(at: 2), in: text),
                      let secret = secret(in: text[rest], isCode: isCode(text[name]), isWritten: isWritten) else { continue }
                text.replaceSubrange(secret, with: mask)
            }
        }
        return text
    }

    /// "482913 é o seu código", "Use 482913 as your code": the code comes first.
    static func withoutCodesBeforeTheirName(_ text: String) -> String {
        guard let before else { return text }
        return before.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: mask)
    }

    /// "a senha é Abc123", "password: hunter2": a word that no text would have there.
    private static func withoutOddWords(_ text: String, _ mask: String) -> String {
        guard let odd else { return text }
        var result = text
        for match in odd.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range(at: 1), in: text) else { continue }
            let word = text[range]
            let quoted = range.lowerBound > text.startIndex && "\"'“‘«".contains(text[text.index(before: range.lowerBound)])
            let core = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)\"'”’»"))
            guard quoted || core.contains(where: { !$0.isLetter && $0 != "-" }) || core.dropFirst().contains(where: \.isUppercase)
            else { continue }
            result.replaceSubrange(range, with: mask)
        }
        return result
    }

    /// A password as people note it down, with nothing between it and its name: "senha do wi-fi casa1234", or in the line under it. With
    /// something to do in the line ("trocar a senha"), only what can be nothing else is one.
    public static func isNoted(in lines: [String]) -> Bool {
        let lines = lines.map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }.filter { !$0.isEmpty }
        for (index, line) in lines.enumerated() {
            let words = line.map { TextNormalizer.normalize($0).replacingOccurrences(of: " ", with: "") }
            guard let at = words.lastIndex(where: { names.contains($0) || codes.contains($0) }) else { continue }
            if line[(at + 1)...].contains(where: isAKey) { return true }
            guard index + 1 < lines.count, line.last?.last.map({ ".!?".contains($0) }) != true else { continue }
            let next = lines[index + 1], digits = next.joined().count { $0.isNumber }
            if next.count == 1, isAKey(next[0]) || digits >= 4 { return true }
            // "Senha do wi-fi", "wi-fi password:", and "abacate" or "casa 1234" under it.
            let isALabel = words.count <= 6 && names.contains(words[at]) && !words[..<at].contains { word in
                asking.contains(word) || word.count > 3 && ["ar", "er", "ir"].contains { word.hasSuffix($0) }
            }
            if isALabel, next.count == 1 && next[0].count >= 3 || next.count == 2 && digits > 0 { return true }
        }
        return false
    }

    /// Letters and digits in one word, long enough for no time and no size: "casa1234", not "15h30" nor "500ml".
    private static func isAKey(_ word: String) -> Bool {
        let core = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?()\"'\u{201C}\u{201D}"))
        return core.count >= 6 && core.contains(where: \.isNumber) && core.contains(where: \.isLetter)
            && core.range(of: #"^\d+(?:h|hs|hrs|min|am|pm|kg|km|ml|mb|gb|x)\d*(?:min|m)?$"#, options: [.regularExpression, .caseInsensitive]) == nil
    }

    private static let names: Set<String> = ["senha", "senhas", "password", "passwords", "passcode", "passphrase", "pin"]
    private static let codes: Set<String> = ["codigo", "code"]
    private static let asking: Set<String> = [
        "troca", "muda", "cria", "esqueci", "perdi", "troquei", "mudei", "pede", "anota", "qual", "cade", "sem", "change", "reset", "update", "set", "create", "forgot", "lost",
        "changed", "ask", "get", "find", "check", "remember", "what", "which", "no", "need",
    ]

    /// The part of what follows the verb, or the colon, that may be the password.
    private static func secret(in rest: Substring, isCode: Bool, isWritten: Bool) -> Range<Substring.Index>? {
        let words = TextNormalizer.words(TextNormalizer.normalize(String(rest)))
        // "Para trocar a senha: abra os Ajustes e…" goes on; "senha: abacate" ends there.
        guard !words.isEmpty, !isWritten || words.count <= 2 else { return nil }
        guard describes(words, isCode: isCode) else { return rest.startIndex..<rest.endIndex }
        // "É fácil: abacate", "é a mesma, abacate".
        guard let mark = rest.lastIndex(where: { ":,".contains($0) }) else { return nil }
        let tail = rest[rest.index(after: mark)...].drop(while: \.isWhitespace)
        let last = Array(TextNormalizer.words(TextNormalizer.normalize(String(tail))).drop(while: goingOn.contains))
        guard !last.isEmpty, last.count <= 2, !describes(last, isCode: isCode) else { return nil }
        return tail.startIndex..<tail.endIndex
    }

    private static func describes(_ words: [String], isCode: Bool) -> Bool {
        guard let index = words.firstIndex(where: { !beforeAnAdjective.contains($0) }) else { return false }
        let first = words[index]
        if describing.contains(first) { return true }
        guard isCode else { return false }
        if ["um", "uma", "an"].contains(first) || (index > 0 && words[index - 1] == "a" && !first.isEmpty && words.count > index + 2) {
            guard let next = words.dropFirst(index + 1).first else { return false }
            return !digits.contains(next) && Int(next) == nil
        }
        return aboutCode.contains(first) || ["ado", "ada", "ido", "ida"].contains { first.count > 5 && first.hasSuffix($0) }
    }

    /// Spelled out, "um" is a digit of a PIN; before another word it is an article, as for a program ("o código é um app").
    private static func isCode(_ name: Substring) -> Bool { ["c", "pi"].contains { name.lowercased().hasPrefix($0) } }

    private static let passwordNames = "senha|(?<!de )senhas|passwords?|passcodes?|passphrases?|pin"
    private static let codeNames = #"(?:c[oó]digo|code)(?: d[eo] (?:acesso|verifica[cç][aã]o|seguran[cç]a|confirma[cç][aã]o|desbloqueio|cofre|port[aã]o|alarme|wi-?fi))?"#
    private static let start = #"(?i)(?<![\p{L}\d-])"#
    private static let verb = #"\s(?:é|eh|era|são|is|was|are)\s+"#
    private static let rest = #"(\S.*?)(?=[.!?…]+(?:\s|$)|$)"#
    /// "A senha que a Ana mandou é …": what stands between may belong to the password, but not another subject ("e a conta é").
    private static let password = try? NSRegularExpression(
        pattern: start + "(" + passwordNames + #")(?![\p{L}\d-])(?! (?:managers?|fields?|length|polic))(?:(?!\s(?:e|and|mas|but)\s(?:o|a|os|as|the|sua|seu|your)\s(?!d[aeo]\s))[^.!?;:,]){0,40}?"# + verb + rest)
    private static let code = try? NSRegularExpression(pattern: start + "(" + codeNames + #")(?![\p{L}\d-])"# + verb + rest)
    private static let odd = try? NSRegularExpression(
        pattern: #"(?i)\b(?:senhas?|passwords?|passcodes?|passphrases?|pin|cvv|cvc)\b[^.!?]{0,40}?(?:\s(?:é|e|is|são|are)\s|[:=]\s?)["'“‘«]?([^\s"”’»]+)"#
    )
    private static let before = try? NSRegularExpression(
        pattern: #"(?i)(?<![\p{L}\d.,])(?:[a-z]-)?\d(?:[ -]?\d){3,7}(?=\s(?:é|eh|is|como|as)\s(?:[\p{L}-]+\s){0,3}(?:c[oó]digo|code|senha|password|passcode|pin)(?![\p{L}\d]))"#
    )
    private static let written = try? NSRegularExpression(
        pattern: start + "(" + passwordNames + "|" + codeNames + #")(?: (?:d[aeo]|for|for the) [\p{L}\d-]+)?:\s+"# + rest)

    /// "Não é difícil, é abacate", "it's not hard, it's sunflower".
    private static let goingOn: Set<String> = ["e", "eh", "mas", "it", "its", "s", "is", "and", "but"]
    private static let beforeAnAdjective: Set<String> = [
        "muito", "bem", "mais", "menos", "tao", "sempre", "so", "nao", "ja", "ainda", "tambem", "provavelmente", "o", "a", "os", "as",
        "too", "very", "not", "always", "also", "now", "still", "probably", "the", "case", "currently",
    ]
    private static let digits: Set<String> = [
        "zero", "um", "dois", "tres", "quatro", "cinco", "seis", "sete", "oito", "nove", "meia",
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
    ]
    private static let describing: Set<String> = [
        "obrigatoria", "obrigatorio", "necessaria", "necessario", "opcional", "invalida", "invalido", "valida", "valido", "incorreta", "incorreto",
        "correta", "correto", "errada", "errado", "certa", "certo", "curta", "curto", "longa", "longo", "fraca", "fraco", "forte", "segura", "seguro",
        "simples", "facil", "dificil", "igual", "diferente", "diferentes", "mesma", "mesmo", "secreta", "secreto", "sensivel", "pessoal", "pedida",
        "pedido", "solicitada", "solicitado", "exigida", "exigido", "usada", "usado", "salva", "salvo", "guardada", "guardado", "criada", "criado",
        "gerada", "gerado", "enviada", "enviado", "trocada", "alterada", "redefinida", "digitada", "digitado", "mostrada", "exibida", "exibido",
        "escondida", "protegida", "criptografada", "importante", "temporaria", "temporario", "unica", "unico", "vazia", "vazio", "que", "para",
        "campo", "clique", "clica", "toque", "abra", "veja", "digite", "nenhuma", "nenhum", "perigoso", "rapido", "possivel", "impossivel",
        "required", "needed", "necessary", "optional", "invalid", "valid", "incorrect", "wrong", "short", "long", "weak", "strong",
        "secure", "simple", "easy", "hard", "different", "same", "stored", "saved", "hidden", "sent", "set", "reset", "used", "encrypted", "sensitive",
        "unique", "missing", "empty", "expired", "temporary", "none", "what", "for", "field", "click", "visible", "protected", "asked", "requested",
        "compartilhada", "compartilhado", "alfanumerica", "alfanumerico", "numerica", "numerico", "copiada", "copiado", "util", "uteis",
        "alphanumeric", "numeric", "shared", "copied", "at", "useful",
    ]
    /// Of a program: "o código é aberto", "the code is written in Swift".
    private static let aboutCode: Set<String> = [
        "aberto", "escrito", "feito", "livre", "publico", "privado", "de", "do", "da", "em", "este", "esse", "open", "written", "in", "on", "from",
        "public", "private", "free", "compiled", "available", "this", "here", "licensed", "maintained",
    ]
}
