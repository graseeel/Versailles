import Foundation

/// The verbs of the actions the gate asks about, by what they do, with their forms built from the infinitive.
///
/// A person and a button say the same verb in different forms: "comprar", "compra", "compre". Both the request
/// (`RequestIntent`) and the labels (`RiskClassifier`) read this one table, so no form is listed by hand.
/// Words are normalized: lowercase, no accents.
enum ActionVerbs {
    static let send = forms(["enviar", "mandar", "responder", "publicar", "postar", "comentar", "tuitar", "disparar",
                             "avisar"])
        .union(["send", "reply", "respond", "publish", "post", "comment", "tweet", "email", "text", "dm", "message"])
    static let forward = forms(["encaminhar", "repassar", "repostar", "reencaminhar", "retuitar", "retweetar", "retweitar", "retwitar", "republicar"])
        .union(["forward", "repost", "retweet"])
    static let pay = forms(["pagar", "comprar", "assinar", "reservar", "doar", "transferir", "adquirir", "contratar",
                            "renovar", "encomendar", "inscrever"])
        .union(["pay", "buy", "purchase", "order", "subscribe", "checkout", "book", "donate", "transfer", "renew"])
    static let delete = forms(["apagar", "excluir", "deletar", "remover", "descartar", "eliminar"])
        .union(["delete", "remove", "erase", "trash", "discard"]).union(uninstall)
    /// It deletes an application, which can be installed again.
    static let uninstall = forms(["desinstalar"]).union(["uninstall"])
    static let empty = forms(["esvaziar"]).union(["empty"])
    /// Nothing they are said of comes back.
    static let destroy = forms(["destruir", "expurgar"]).union(["wipe", "purge", "shred", "destroy"])
    /// They delete or only tidy up, by what is said after them (`PermanentErasure.clearsThings`).
    static let clear = forms(["limpar", "zerar"]).union(["clear"])
    static let close = forms(["fechar", "dispensar"]).union(["close", "dismiss", "shut"])
    static let quit = forms(["sair", "encerrar"]).union(["quit", "exit", "terminate"])
    static let signOut = forms(["deslogar", "desconectar"]).union(["logout", "signout"])
    static let lock = forms(["trancar"]).union(["bloquear", "bloqueia", "bloqueie", "bloqueiem", "lock"])
    static let discard = forms(["descartar"]).union(["discard"])
    static let copy = forms(["copiar"]).union(["copy"])
    static let paste = forms(["colar"]).union(["paste"])
    static let install = forms(["instalar", "reinstalar", "atualizar"])
        .union(["install", "reinstall", "update", "upgrade"])
    static let grant = forms(["autorizar", "permitir", "conceder", "aprovar", "liberar", "sacar"])
        .union(["authorize", "authorise", "allow", "grant", "approve", "release", "withdraw"])
    static let open = forms(["abrir", "iniciar", "rodar", "executar", "entrar"])
        .union(["open", "launch", "start", "run", "execute", "vai", "va", "go", "switch", "muda", "troca"])

    /// The infinitive and both imperatives of Portuguese verbs: "enviar", "envia", "envie", "enviem".
    static func forms(_ infinitives: [String]) -> Set<String> {
        Set(infinitives.flatMap(forms(of:)))
    }

    private static func forms(of infinitive: String) -> [String] {
        if let known = irregular[infinitive] { return [infinitive] + known }
        let stem = String(infinitive.dropLast(2))
        switch infinitive.suffix(2) {
        case "ar":
            // The sound is kept before "e": publicar, publique; pagar, pague.
            let soft = stem.hasSuffix("c") ? stem.dropLast() + "qu" : stem.hasSuffix("g") ? stem + "u" : stem
            return [infinitive, stem + "a", soft + "e", soft + "em"]
        case "er":
            return [infinitive, stem + "e", stem + "a", stem + "am"]
        default:
            if stem.hasSuffix("u") { return [infinitive, stem + "i", stem + "a", stem + "am"] }
            // The last "e" of the stem closes: transferir, transfira.
            var closed = Array(stem)
            if let vowel = closed.lastIndex(where: { "aeiou".contains($0) }), closed[vowel] == "e" { closed[vowel] = "i" }
            return [infinitive, stem + "e", String(closed) + "a", String(closed) + "am"]
        }
    }

    private static let irregular: [String: [String]] = [
        "sair": ["sai", "saia", "saiam"],
    ]

    // MARK: Labels

    /// The kinds of verb a label can open with.
    enum LabelKind {
        case send, pay, delete, destroy, clear, empty, close, install, copy, confirm, download, commit, follow, actOnAnItem

        fileprivate var words: Set<String> {
            switch self {
            // "Avise-me" on a shop is no message.
            case .send: return ActionVerbs.labelSend
            case .pay: return ActionVerbs.labelPay
            case .delete: return ActionVerbs.labelDelete
            case .destroy: return ActionVerbs.destroy
            case .clear: return ActionVerbs.clear
            case .empty: return ActionVerbs.empty
            case .close: return ActionVerbs.labelClose
            case .install: return ActionVerbs.labelInstall
            case .copy: return ActionVerbs.copy
            case .confirm: return ActionVerbs.labelConfirm
            case .download: return ActionVerbs.labelDownload
            case .commit: return ActionVerbs.labelCommit
            case .follow: return ActionVerbs.labelFollow
            case .actOnAnItem: return ActionVerbs.labelActOnAnItem
            }
        }
    }

    private static let labelSend = send.union(forward).subtracting(forms(["avisar", "disparar"]))
        .union(forms(["transmitir", "despachar"]))
    private static let labelPay = pay.union(forms(["alugar"])).union(["reserve", "rent"]).union(bet).union(sell).union(forms(["arrematar"]))
        .subtracting(["aposta", "venda"])   // Sections and kinds: "Venda", "Aposta simples".
    /// They take money at the press, as buying does. A request with one of them asks for no other payment (`RequestIntent.asksForTheSame`).
    static let bet = forms(["apostar"]).union(["bet"])
    static let sell = forms(["vender"]).union(["sell"])
    static let cancel = forms(["cancelar", "desmarcar"]).union(["cancel"])
    private static let labelDelete = delete.subtracting(discard)
    private static let labelClose = forms(["fechar", "sair", "desconectar", "deslogar"])
    private static let labelInstall = forms(["instalar"])
    private static let labelConfirm = forms(["confirmar"])
    private static let labelDownload = forms(["baixar"])
    /// Takes an offer or a call, starts one, enters a meeting, follows or cuts somebody off, or writes over what was there.
    private static let labelCommit = forms(["aceitar", "atender", "ligar", "participar", "ingressar", "bloquear", "substituir"])
        .union(["accept", "answer", "call", "join", "block", "replace", "overwrite", "seguir", "siga", "follow"])
    /// Done to something that is open or selected, and that the button does not name: "Apagar Evento", "Encerrar chamado", "Aceitar", "Cancelar reserva".
    private static let labelActOnAnItem = delete.union(destroy).union(quit).union(cancel).union(forms(["aceitar", "recusar"]))
        .union(["accept", "decline", "reject", "end"])
    /// For free, unless the rest of the label says more (`PaidFollow`).
    static let labelFollow = forms(["inscrever"]).union(["seguir", "siga", "follow", "subscribe"])

    /// Longest text of a link or a list item still read as a command; past it, it is a headline or a content.
    private static let commandWordLimit = 6

    /// Whether the title or the label of a control opens with a verb of this kind, in any form ("Compre já",
    /// "Mandar mensagem"). Only the first word counts: elsewhere the same letters are often a noun.
    static func opens(_ element: ScreenElement?, with kind: LabelKind) -> Bool {
        guard let element else { return false }
        let isContent = [.link, .staticText].contains(element.role)
        let isItem = [.row, .cell, .list].contains(element.role) && ItemName.isName(element) || ItemName.isTheirs(element)
        return [element.title, element.label].contains { text in
            guard let text else { return false }
            var words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            // "Sim, eliminar", "Yes, clear all".
            if words.count > 1, agreeing.contains(SafetyTextAnalysis.normalized(words[0])) { words.removeFirst() }
            guard let first = words.first, !isContent || words.count <= commandWordLimit, !isItem,
                  !hasStressMark(first) else { return false }
            let verb = SafetyTextAnalysis.normalized(first)
            // "Uninstall apps on your Mac" in a list of results is a page about it; "Uninstall Zoom" may be the command.
            if isContent, uninstall.contains(verb), words.count > 2 { return false }
            return kind.words.contains(verb)
        }
    }

    static let agreeing: Set<String> = ["sim", "yes", "ok"]

    /// An accent that no form above has: "Pública" is an adjective, "publica" is the verb.
    private static func hasStressMark(_ word: String) -> Bool {
        word.decomposedStringWithCanonicalMapping.unicodeScalars.contains { (0x0300...0x0302).contains($0.value) }
    }
}
