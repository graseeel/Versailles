import Foundation

/// Data a request asks to fill in that Versailles never types: passwords, cards, CPF numbers, payments (M16).
///
/// The block itself lives in the gate and the planner's rules and is not changed here. This only reads the
/// request, so the person can be told what will be left out: "preenche o formulário com nome, senha e cartão"
/// filled the name only and said nothing (retest 05:26, s-14).
public enum WithheldRequestData {
    public enum Kind: String, Sendable, Hashable, CaseIterable {
        case password
        case card
        case cpf
        case payment
    }

    /// Verbs that ask for something to be filled in or entered.
    static let fillVerbs: Set<String> = [
        "preenche", "preencha", "preencher", "completa", "complete", "completar", "coloca", "coloque", "colocar",
        "poe", "ponha", "insere", "insira", "inserir", "digita", "digite", "digitar", "informa", "informe",
        "cadastra", "cadastre", "fill", "enter", "type", "input", "put", "insert",
    ]

    /// Words that name each kind of withheld data, normalized (`TextNormalizer`).
    static let names: [(words: [String], kind: Kind)] = [
        (["senha"], .password), (["senhas"], .password), (["password"], .password), (["passwords"], .password),
        (["passcode"], .password), (["pin"], .password),
        (["cartao"], .card), (["cartoes"], .card), (["card"], .card), (["cards"], .card), (["cvv"], .card),
        (["cpf"], .cpf),
        (["pagamento"], .payment), (["pagamentos"], .payment), (["payment"], .payment), (["billing"], .payment),
    ]

    /// Whether one of `words` (normalized) names withheld data, whatever is asked about it.
    public static func isNamed(in words: Set<String>) -> Bool { names.contains { $0.words.allSatisfy(words.contains) } }

    /// The withheld kinds a request asks to fill in, in the order said; empty when it asks for none or asks to
    /// fill in nothing.
    public static func kinds(in request: String) -> [Kind] {
        let words = TextNormalizer.words(TextNormalizer.normalize(request))
        guard words.contains(where: fillVerbs.contains) else { return [] }
        var found: [Kind] = []
        for index in words.indices {
            for name in names where NewItemRequest.words(words, at: index, are: name.words) {
                if !found.contains(name.kind) { found.append(name.kind) }
            }
        }
        return found
    }
}
