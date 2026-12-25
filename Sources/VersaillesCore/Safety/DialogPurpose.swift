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
        let erases = ActionVerbs.opens(element, with: .delete) || words.count == 1 && erasing.contains(words[0])
        return purpose == .erase && erases ? purpose : nil
    }

    static func ofReturn(_ target: TargetContext) -> DialogPurpose? {
        guard let dialog = target.dialogText, let purpose = read(dialog) else { return nil }
        // In the panel about a reminder or an event of the person's, "Comprar ração" is what it is called. One that asks something, or that
        // shows an amount, may charge.
        let isAboutAnItem = !target.isWebPage && ItemName.keepsTheirThings(target.element?.app) && !dialog.contains("?")
            && !RiskClassifier.namesAnAmount(SafetyTextAnalysis.normalized(dialog))
        return purpose == .pay && isAboutAnItem ? nil : purpose
    }

    /// The name of a file or of an item says nothing about the question.
    static func withoutNames(_ dialog: String) -> String {
        dialog.replacingOccurrences(of: #"“[^”]*”|"[^"]*"|«[^»]*»|‘[^’]*’"#, with: " ", options: .regularExpression)
    }

    static func read(_ dialog: String) -> DialogPurpose? {
        let text = SafetyTextAnalysis.normalized(withoutNames(dialog))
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

    // MARK: What a voice needs (`VoiceApproval`)

    /// What a spoken yes needs by the words around the button. One that only agrees, or Return, does what the dialog asks;
    /// one that sends, submits or closes may do something else too ("Confirmar exclusão", "Enviar e pagar").
    static func voiceApproval(of action: Action, target: TargetContext, closes: Bool) -> VoiceApproval {
        let label = RequestIntent.words(SafetyTextAnalysis.visibleLabel(target.element))
        var least = needed(for: label)
        if ActionVerbs.opens(target.element, with: .send), !files.isDisjoint(with: label) { least = min(least, .byName) }
        guard let dialog = target.dialogText else { return least }
        let asked = RequestIntent.words(SafetyTextAnalysis.normalized(withoutNames(dialog)))
        if closes { return lost.isDisjoint(with: asked) ? least : .withTheShortcut }
        let agrees = if case let .press(combo) = action { combo.key == "return" } else { !label.isEmpty && agreeing.isSuperset(of: label) }
        return agrees ? min(least, needed(for: asked)) : least
    }

    private static func needed(for words: [String]) -> VoiceApproval {
        if !byShortcut.isDisjoint(with: words) { return .withTheShortcut }
        return byName.isDisjoint(with: words) ? .alone : .byName
    }

    private static let lost: Set<String> = [
        "perdido", "perdida", "perdidos", "perdidas", "perdera", "lost", "lose", "unsaved", "descartado", "descartada", "descartados", "descartadas",
        "discarded",
    ]
    private static let byShortcut: Set<String> = deleted.union(lost).union(ActionVerbs.discard).union(ActionVerbs.empty).union(ActionVerbs.install)
        .union(ActionVerbs.forms(["limpar", "eliminar", "formatar"]))
        .union(["clear", "wipe", "format", "lixo", "lixeira", "trash", "remocao", "removal", "eliminado", "eliminada", "eliminados", "eliminadas"])
    private static let byName: Set<String> = paying.union(ActionVerbs.grant).union(ActionVerbs.forms(["compartilhar", "convidar", "anexar"]))
        .union(["share", "sharing", "invite", "upload", "attach", "termos", "terms"])
    private static let files: Set<String> = ["arquivo", "arquivos", "anexo", "anexos", "file", "files", "attachment", "attachments"]

    /// From this many people on, a message is written to many.
    private static let crowd = 5
    private static let agreeing: Set<String> = [
        "ok", "okay", "sim", "yes", "continuar", "continue", "confirmar", "confirm", "confirmo", "prosseguir", "proceed", "aceitar", "aceito",
        "accept", "concordo", "concordar", "agree", "avancar", "next", "proximo", "entendi", "got", "it", "concluir", "done", "certeza", "sure",
        "tenho", "eu", "i", "m", "am", "agora", "now", "and", "e", "mesmo", "assim", "anyway",
    ]
    private static let erasing: Set<String> = ActionVerbs.clear.union(ActionVerbs.forms(["formatar"])).union(["format"])
    private static let deleted: Set<String> = ActionVerbs.delete.subtracting(ActionVerbs.discard).union([
        "excluido", "excluida", "excluidos", "excluidas", "apagado", "apagada", "apagados", "apagadas", "removido", "removida", "removidos",
        "removidas", "exclusao", "eliminado", "eliminada", "eliminados", "eliminadas", "deleted", "removed", "erased", "deleting", "deletion",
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
