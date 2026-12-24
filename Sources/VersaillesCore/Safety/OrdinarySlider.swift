import Foundation

/// A slider that only changes what is seen or heard: the volume, the place in a video, the brightness, the zoom. It commits the person to
/// nothing, and the same slider puts it back.
///
/// Told by what it speaks of, never by the site. One that speaks of money, of how many to buy, of somebody's age or of the value or the
/// limit of something is not ordinary, and neither is one that does not say what it is for.
public enum OrdinarySlider {
    /// `texts`: what the screen has written beside it. A price filter is often two sliders with no name under the word "Preço".
    public static func isOne(_ slider: ScreenElement, beside texts: [String]) -> Bool {
        guard slider.role == .slider, slider.isEnabled, !ConfirmationCategoryPolicy.isPaymentDetail(slider) else { return false }
        let own = [slider.title, slider.label, slider.placeholder, slider.help].compactMap { $0 }
        let all = own + [slider.value].compactMap { $0 } + texts
        guard !all.contains(where: { $0.contains { "$€£¥₿".contains($0) } }) else { return false }
        return committing.union(lasting).isDisjoint(with: all.flatMap(words)) && !(own.isEmpty ? texts : own).flatMap(words).allSatisfy(saysNothing)
    }

    private static func words(_ text: String) -> [String] { RequestIntent.words(SafetyTextAnalysis.normalized(text)) }

    private static func saysNothing(_ word: String) -> Bool { naming.contains(word) || word.allSatisfy(\.isNumber) }
    private static let naming: Set<String> = [
        "controle", "botao", "deslizante", "barra", "slider", "control", "bar", "range", "o", "a", "do", "da", "de", "the", "of", "input",
    ]

    /// What it deletes and when, who may see or enter, and money that goes out: "Excluir mensagens após", "Privacidade", "Saque".
    private static let lasting: Set<String> = ActionVerbs.delete.union(ActionVerbs.empty).union([
        "limpar", "clear", "manter", "guardar", "keep", "retencao", "retention", "privacidade", "privacy", "seguranca", "security", "permitir", "allow",
        "permissao", "permissoes", "permission", "permissions", "acesso", "access", "compartilhar", "compartilhamento", "share", "sharing", "bloqueio", "lock",
        "transferencia", "transferir", "transfer", "saque", "sacar", "withdraw", "withdrawal", "deposito", "deposit", "aporte", "resgate", "gasto", "gastos", "spending",
    ])

    private static let committing: Set<String> = [
        // Money.
        "preco", "precos", "price", "prices", "pricing", "precio", "precios", "prix", "preis", "custo", "custos", "cost", "costs", "orcamento", "budget",
        "dinheiro", "money", "saldo", "pagamento", "pagamentos", "pagar", "payment", "payments", "pay", "pix", "parcela", "parcelas", "prestacao", "prestacoes",
        "installment", "installments", "juros", "interest", "emprestimo", "loan", "credito", "credit", "financiamento", "mortgage", "renda", "income",
        "salario", "salary", "desconto", "discount", "doacao", "doar", "donation", "donate", "contribuicao", "contribution", "gorjeta", "tip", "lance", "lances",
        "bid", "oferta", "offer", "aposta", "bet", "stake", "alavancagem", "leverage", "investimento", "investir", "invest", "investment", "lucro", "profit",
        "risco", "risk", "venda", "vendas", "vender", "sale", "sales", "sell", "compra", "compras", "comprar", "buy", "purchase", "pedido", "pedidos", "order",
        "assinatura", "subscription", "planos", "plans", "seguro", "insurance", "cobertura", "coverage", "frete", "shipping", "entrega", "delivery", "reais",
        "dollars", "euros", "brl", "usd", "eur",
        // How many.
        "quantidade", "quantidades", "qtd", "qtde", "quantity", "qty", "cantidad", "unidade", "unidades", "unit", "units", "item", "itens", "items", "ingresso",
        "ingressos", "bilhete", "bilhetes", "ticket", "tickets", "passageiro", "passageiros", "passenger", "passengers", "hospede", "hospedes", "guest", "guests",
        "adulto", "adultos", "adult", "adults", "crianca", "criancas", "child", "children", "pessoa", "pessoas", "person", "people", "noites", "nights", "quartos",
        "rooms", "licenca", "licencas", "license", "licenses", "assento", "assentos", "seat", "seats", "vagas", "usuarios", "users", "copias", "copies", "dose",
        "doses", "meses", "months", "prazo", "term",
        // Age, value and limit.
        "idade", "idades", "age", "ages", "edad", "anos", "years", "nascimento", "birth", "valor", "valores", "value", "values", "amount", "quantia", "limite",
        "limites", "limit", "limits", "permitido", "permitida", "allowed", "avaliacao", "rating", "score",
    ]
}
