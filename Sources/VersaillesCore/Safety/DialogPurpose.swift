import Foundation

/// What a dialog does when it is answered by a button that only agrees ("OK", "Sim", "Continuar"), or by Return.
///
/// Such a button says nothing by itself, so "clica em ok" is no request for what the dialog asks. Only what cannot be taken
/// back counts: erasing for good, paying, and writing to many people. Any other dialog keeps the rules of its button.
enum DialogPurpose {
    case erase, pay, sendToMany

    var risk: (RiskLevel, [SafetyReason]) {
        switch self {
        case .erase: (.high, [.permanentDelete])
        case .pay: (.high, [.payment, .purchase])
        case .sendToMany: (.high, [.send])
        }
    }

    /// The purpose that decides about `action`, or nil when the action says what it does by itself.
    static func of(_ action: Action, target: TargetContext) -> DialogPurpose? {
        switch action {
        case .click: return ofClick(target)
        case let .performElementAction(_, name): return SafetyTextAnalysis.normalized(name) == "axpress" ? ofClick(target) : nil
        case let .press(combo) where combo.modifiers.isEmpty:
            return combo.key == "return" ? ofReturn(target) : combo.key == "space" ? ofClick(target) : nil
        default: return nil
        }
    }

    static func ofClick(_ target: TargetContext) -> DialogPurpose? {
        guard let element = target.element, let purpose = ofReturn(target) else { return nil }
        let words = RequestIntent.words(SafetyTextAnalysis.visibleLabel(element))
        if !words.isEmpty, words.count <= 5, agreeing.isSuperset(of: words) { return purpose }
        // "Excluir", when the dialog says it is for good.
        return purpose == .erase && ActionVerbs.opens(element, with: .delete) ? purpose : nil
    }

    static func ofReturn(_ target: TargetContext) -> DialogPurpose? { target.dialogText.flatMap(read) }

    static func read(_ dialog: String) -> DialogPurpose? {
        // The name of a file or of an item says nothing about the question.
        let text = SafetyTextAnalysis.normalized(
            dialog.replacingOccurrences(of: #"“[^”]*”|"[^"]*"|«[^»]*»|‘[^’]*’"#, with: " ", options: .regularExpression))
        let words = RequestIntent.words(text)
        let all = Set(words)
        if PermanentErasure.names(words) { return .erase }
        if !all.isDisjoint(with: deleted), !all.isDisjoint(with: PermanentErasure.atOnce) || noWayBack.contains(where: text.contains) { return .erase }
        // "Sua conta será excluída".
        if !all.isDisjoint(with: ending), !all.isDisjoint(with: PermanentErasure.accounts) { return .erase }

        let isOver = !all.isDisjoint(with: finished)
        if !isOver, !all.isDisjoint(with: paying) || (RiskClassifier.namesAnAmount(text) && !all.isDisjoint(with: withAnAmount)) { return .pay }
        if !isOver, !all.isDisjoint(with: sending), !all.isDisjoint(with: people) {
            let many = words.contains { Int($0).map { $0 >= crowd } ?? false } || !all.isDisjoint(with: ["todos", "todas", "all", "everyone"])
            if many { return .sendToMany }
        }
        return nil
    }

    /// From this many people on, a message is written to many.
    private static let crowd = 5
    private static let agreeing: Set<String> = [
        "ok", "okay", "sim", "yes", "continuar", "continue", "confirmar", "confirm", "confirmo", "prosseguir", "proceed", "aceitar", "aceito",
        "accept", "concordo", "concordar", "agree", "avancar", "next", "proximo", "entendi", "got", "it", "concluir", "done", "certeza", "sure",
        "tenho", "eu", "i", "m", "am", "agora", "now", "and", "e", "mesmo", "assim", "anyway",
    ]
    private static let deleted: Set<String> = ActionVerbs.delete.subtracting(ActionVerbs.discard).union([
        "excluido", "excluida", "excluidos", "excluidas", "apagado", "apagada", "apagados", "apagadas", "removido", "removida", "removidos",
        "removidas", "exclusao", "deleted", "removed", "erased", "deleting", "deletion",
    ])
    private static let ending: Set<String> = [
        "excluida", "excluido", "excluidas", "excluidos", "apagada", "apagado", "encerrada", "encerrado", "desativada", "desativado", "exclusao",
        "deleted", "closed", "deactivated", "deletion",
    ]
    private static let noWayBack = [
        "ser desfeit", "nao e possivel desfazer", "be undone", "cannot undo", "can't undo", "irreversivel", "irreversible", "para sempre",
        "for good",
    ]
    private static let paying: Set<String> = ActionVerbs.forms(["pagar", "comprar", "cobrar"]).union([
        "pagamento", "cobranca", "cobrado", "cobrada", "pix", "pay", "payment", "purchase", "buy", "charged", "charge",
    ])
    /// Words that pay only beside an amount: "transferir arquivos" moves files.
    private static let withAnAmount: Set<String> = ActionVerbs.forms(["transferir", "assinar", "renovar", "doar"]).union([
        "transferencia", "assinatura", "renovada", "total", "valor", "transfer", "subscription", "subscribe", "renew", "renews", "donate", "send",
        "enviar",
    ])
    private static let finished: Set<String> = [
        "concluido", "concluida", "aprovado", "aprovada", "recebido", "recebida", "realizado", "realizada", "sucesso", "received", "successful",
        "successfully", "completed", "approved",
    ]
    private static let sending: Set<String> = ActionVerbs.send.union(ActionVerbs.forward).union(ActionVerbs.forms(["convidar"])).union([
        "enviado", "enviada", "enviados", "enviadas", "publicado", "publicada", "sent", "invite", "convite", "convites",
    ])
    private static let people: Set<String> = [
        "contatos", "pessoas", "destinatarios", "membros", "participantes", "inscritos", "seguidores", "assinantes", "alunos", "clientes", "usuarios",
        "contacts", "people", "recipients", "members", "participants", "subscribers", "followers", "users", "everyone",
    ]
}
