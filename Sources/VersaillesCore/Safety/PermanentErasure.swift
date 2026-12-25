import Foundation

/// Erasing with no way back: a whole Mac or device, a disk or a volume, the factory settings, the Trash itself, and
/// anything deleted "immediately" or "for good", and an account, a profile, a subscription, a channel, a group, a server, a
/// repository, a project or a site. It counts as a permanent deletion in every application, and it asks also when the
/// person asked for it.
///
/// It is recognized by the name of the control ("Apagar Todo o Conteúdo e Ajustes", "Erase Disk") and by the request:
/// after "formata o pendrive", the "Continuar" and the Return of any window may be the last step.
enum PermanentErasure {
    /// Whether the control in `target` erases for good, by its own name or by the assistant it is in.
    static func isCommand(_ target: TargetContext) -> Bool {
        guard let element = target.element, !textRoles.contains(element.role) else { return false }
        let isContent = [.link, .row, .cell, .list, .staticText].contains(element.role)
        let isDiskTool = isDiskTool(target), formats = isAFormatWindow(target)
        return [element.title, element.label].contains { text in
            let words = labelWords(text)
            guard let first = words.first else { return false }
            // "Iniciar" says nothing by itself, and there it erases the disk.
            if formats, !isContent, confirming.contains(first) { return true }
            // A headline about it ("Como formatar o disco") is no command: a content must open with the verb.
            if names(words, onlyFirst: isContent) {
                // "Excluir sua conta do Google - Ajuda" is a page about it.
                return !isContent || words.count <= confirmingWords || !endsAThing(verb: first, rest: Array(words.dropFirst()))
            }
            // Of anything else it is the name of a song or a film as often: "Destroy Boys", "Wipe Out". It asks as an "Excluir".
            if !isContent, ActionVerbs.destroy.contains(first), words.dropFirst().allSatisfy(isPlainlyErased) { return true }
            guard !isContent, erasing.contains(first) || copyingOver.contains(first) else { return false }
            return isDiskTool || (!target.isWebPage && isAssistant(target.windowTitle))
        }
    }

    /// The tool that erases whole disks: on Windows, the page of its console that manages them.
    private static func isDiskTool(_ target: TargetContext) -> Bool {
        guard let app = target.app?.bundleID?.lowercased() else { return false }
        if app == "com.apple.diskutility" || KnownApplications.isExecutable(app, in: ["diskpart"]) { return true }
        guard KnownApplications.isExecutable(app, in: ["mmc"]) else { return false }
        let title = Set(words(target.windowTitle))
        return !title.isDisjoint(with: ["disco", "discos", "disk", "disks"]) || !title.isDisjoint(with: ["computador", "computer"])
    }

    /// The window of Windows that formats a disk, or the one its console opens for that: "Formatar KINGSTON (E:)", "Format D:". The letter of the
    /// disk tells it from a folder with the word in its name.
    static func isAFormatWindow(_ target: TargetContext) -> Bool {
        guard let app = target.app?.bundleID?.lowercased(), KnownApplications.isFileManager(app) || KnownApplications.isExecutable(app, in: ["mmc", "rundll32"]),
              let title = target.windowTitle, words(title).first.map(["formatar", "format", "formatando", "formatting"].contains) == true else { return false }
        return title.range(of: #"(^|[\s(])[A-Za-z]:($|[\s)])"#, options: .regularExpression) != nil
    }

    /// Whether the label of `element` clears what somebody keeps: "Limpar tudo", "Clear all messages", "Empty cart".
    static func clears(_ element: ScreenElement?) -> Bool {
        // "Empty cart" in a plain text says how the cart is.
        let empties = element?.role != .staticText && ActionVerbs.opens(element, with: .empty)
        return (empties || ActionVerbs.opens(element, with: .clear)) && [element?.title, element?.label].contains { text in
            let words = labelWords(text)
            guard let first = words.first else { return false }
            if ActionVerbs.empty.contains(first) { return empties && emptiesThings(words.dropFirst()) }
            return ActionVerbs.clear.contains(first) && clearsThings(words.dropFirst(), verb: first)
        }
    }

    /// What is said after "esvaziar" or "empty": a cart, or anything kept with an article before it. Without one, "Empty
    /// document" is a kind of document.
    static func emptiesThings(_ rest: ArraySlice<String>) -> Bool {
        if rest.contains(where: carts.contains) { return true }
        return rest.first.map(determiners.contains) == true && rest.contains { kept.contains($0) && !determiners.contains($0) }
    }

    private static func isPlainlyErased(_ word: String) -> Bool {
        [determiners, everything, kept, storage, devices, ["now", "agora", "it", "isso"]].contains { $0.contains(word) }
    }

    /// The words of a control, without the "Sim," that only agrees.
    private static func labelWords(_ text: String?) -> [String] {
        let words = words(text)
        return words.count > 1 && ActionVerbs.agreeing.contains(words[0]) ? Array(words.dropFirst()) : words
    }

    /// What is said after "limpar" or "clear": things that are lost with it. A search, a filter, a style or a field is only
    /// emptied, and "Limpar" alone does not say what.
    static func clearsThings(_ rest: ArraySlice<String>, verb: String) -> Bool {
        // What is cleared decides, not what is said of it: "mensagens de texto", "text messages", "caixa de entrada".
        if let thing = thing(cleared: rest, verb: verb), kept.contains(thing), !["lista", "list"].contains(thing) { return true }
        if rest.drop(while: determiners.contains).starts(with: ["caixa", "de", "entrada"]) { return true }
        // The person is signed out everywhere, whatever else is cleared.
        if rest.contains("cookies") { return true }
        // "Clear site data", not "Clear form data" nor "Limpar validação de dados". In Portuguese "data" is a date.
        if let thing = thing(cleared: rest, verb: verb), thing == "dados" || thing == "data" && verb == "clear", emptied.isDisjoint(with: rest) { return true }
        let rest = Set(rest)
        return rest.isDisjoint(with: emptied) && !rest.isDisjoint(with: kept)
    }

    /// The noun before any preposition: the first in Portuguese, the last in English.
    private static func thing(cleared rest: ArraySlice<String>, verb: String) -> String? {
        let object = rest.filter { !determiners.contains($0) || prepositions.contains($0) }.prefix { !prepositions.contains($0) }
        return verb == "clear" ? object.last : object.first
    }

    /// Whether `step` goes on with, or confirms, an erasure the person asked for.
    static func isConfirming(_ step: ActionStep, target: TargetContext, requestText: String?) -> Bool {
        switch step.action {
        case .click:
            break
        case let .performElementAction(_, name):
            guard SafetyTextAnalysis.normalized(name) == "axpress" else { return false }
        case let .press(combo):
            if ["delete", "forward-delete"].contains(combo.key) {
                guard combo.modifiers == [.command] || [.row, .cell].contains(target.element?.role) else { return false }
                break
            }
            guard ["return", "enter", "space"].contains(combo.key), combo.modifiers.isEmpty else { return false }
            if isCommand(target) { return true }
            // "Exclui o projeto" ends in the key that deletes the selected item.
            if let role = target.element?.role, textRoles.contains(role) {
                // Return in a field presses the default button of its window; in a search field it searches.
                return combo.key != "space" && !SafetyTextAnalysis.isSearchField(target.element)
                    && RequestIntent(requestText).asksToEraseForGood
            }
        default:
            return false
        }
        if case let .press(combo) = step.action, combo.key.hasSuffix("delete") { return RequestIntent(requestText).asksToEraseForGood }
        let words = [target.element?.title, target.element?.label].flatMap { words($0) }
        guard words.count <= confirmingWords, words.contains(where: { erasing.contains($0) || ending.contains($0) || confirming.contains($0) }),
              let first = words.first else { return false }
        let intent = RequestIntent(requestText)
        // "Cancelar" gives up, except after "cancela a assinatura", where it is the very thing.
        return refusing.contains(first) ? cancelling.contains(first) && intent.asksToCancelForGood : intent.asksToEraseForGood
    }

    /// Whether `words` (normalized) name such an erasure. With `onlyFirst`, they must open with it.
    static func names(_ words: [String], onlyFirst: Bool = false) -> Bool {
        let all = Set(words)
        // "Redefinir de fábrica", "factory reset", "restaurar os padrões de fábrica".
        if !all.isDisjoint(with: ["fabrica", "factory"]), !all.isDisjoint(with: resetting.union(factoryState)),
           !onlyFirst || words.first.map({ resetting.contains($0) || $0 == "factory" }) == true { return true }
        return words.indices.contains { index in
            guard !onlyFirst || index == 0 else { return false }
            return erases(verb: words[index], rest: Array(words[(index + 1)...]))
        }
    }

    /// Whether the verb deletes, closes, deactivates or cancels an account, a profile, a project... The thing is said right
    /// after the verb: "exclui a foto do perfil" deletes a photo, and "remove o site dos favoritos" only takes it off a list.
    static func endsAThing(verb: String, rest: [String]) -> Bool {
        guard ending.contains(verb) else { return false }
        let object = rest.prefix { !prepositions.contains($0) }.filter { !determiners.contains($0) }
        // Closing a project or a site only puts it away.
        guard !(closing.contains(verb) ? accounts : things).isDisjoint(with: object), ordinary.isDisjoint(with: object) else { return false }
        return Set(rest.drop { !prepositions.contains($0) }).isDisjoint(with: takenOff)
    }

    private static func erases(verb: String, rest: [String]) -> Bool {
        if endsAThing(verb: verb, rest: rest) { return true }
        let after = Set(rest)
        if ActionVerbs.empty.contains(verb) { return !after.isDisjoint(with: trash) }
        // "Limpar o histórico", "Clear browsing history": like the Trash, it does not come back.
        if ActionVerbs.clear.contains(verb),
           !after.isDisjoint(with: trash) || thing(cleared: rest[...], verb: verb).map(history.contains) == true { return true }
        guard erasing.contains(verb) || resetting.contains(verb) else { return false }
        if deleting.contains(verb), !after.isDisjoint(with: atOnce) || zip(rest, rest.dropFirst()).contains(where: {
            ["para sempre", "pra sempre", "for good"].contains("\($0) \($1)")
        }) { return true }
        if !after.isDisjoint(with: contents), !after.isDisjoint(with: settings) { return true }
        // What is erased: the words up to the first preposition, or after it when they only say "everything".
        var parts = rest.split(whereSeparator: prepositions.contains).map { $0.filter { !determiners.contains($0) } }
        while let first = parts.first, first.allSatisfy(everything.contains), parts.count > 1 { parts.removeFirst() }
        guard let object = parts.first, Set(object).isDisjoint(with: insideADisk) else { return false }
        if !after.isDisjoint(with: sound) { return false }
        return object.contains { (storage.contains($0) && erasing.contains(verb) && !($0 == "sd" && takingOut.contains(verb))) || devices.contains($0) }
    }

    /// "Erase Assistant", "Assistente de Apagamento".
    private static func isAssistant(_ windowTitle: String?) -> Bool {
        let title = Set(words(windowTitle))
        return names(words(windowTitle)) || (!title.isDisjoint(with: ["assistant", "assistente"])
            && !title.isDisjoint(with: erasing.union(["apagamento"])))
    }

    private static func words(_ text: String?) -> [String] {
        text.map { RequestIntent.words(SafetyTextAnalysis.normalized($0)) } ?? []
    }

    /// Longest label of a button that goes on ("Sim, apagar agora").
    private static let confirmingWords = 4
    private static let textRoles: Set<ElementRole> = [.textField, .textArea, .comboBox]
    /// "Uninstall from this device" erases no device.
    private static let deleting: Set<String> = ActionVerbs.delete.subtracting(ActionVerbs.uninstall)
    private static let erasing: Set<String> = deleting.subtracting(ActionVerbs.discard).subtracting(["trash"])
        .union(ActionVerbs.forms(["formatar"])).union(["format", "reformat"]).union(ActionVerbs.clear).union(ActionVerbs.destroy)
    private static let resetting: Set<String> = ActionVerbs.forms(["restaurar", "resetar", "voltar"])
        .union(["redefinir", "redefine", "redefina", "restauracao", "redefinicao", "reset", "restore", "zerar", "zera", "zere"])
    /// In a disk tool, "Restaurar" writes one volume over another.
    private static let copyingOver: Set<String> = ActionVerbs.forms(["restaurar"]).union(["restore"])
    private static let factoryState: Set<String> = [
        "padrao", "padroes", "ajustes", "configuracao", "configuracoes", "definicoes", "estado", "default", "defaults", "settings",
    ]
    private static let contents: Set<String> = ["conteudo", "conteudos", "content", "contents"]
    private static let settings: Set<String> = ["ajustes", "configuracoes", "definicoes", "settings"]
    private static let everything: Set<String> = contents.union(["tudo", "everything", "dados", "data"])
    private static let storage: Set<String> = [
        "disco", "discos", "volume", "volumes", "hd", "ssd", "particao", "particoes", "pendrive", "pen", "disk", "disks", "disc",
        "drive", "drives", "partition", "partitions", "container", "sd",
    ]
    private static let devices: Set<String> = [
        "mac", "macbook", "imac", "computador", "computer", "pc", "notebook", "laptop", "iphone", "ipad", "celular", "phone",
        "aparelho", "dispositivo", "device",
    ]
    static let kept: Set<String> = carts.union([
        "tudo", "todos", "todas", "all", "everything", "conversa", "conversas", "chat", "chats", "conversation", "conversations", "mensagem",
        "mensagens", "message", "messages", "email", "emails", "inbox", "nota", "notas", "note", "notes", "arquivo", "arquivos", "file", "files",
        "pasta", "pastas", "folder", "folders", "documento", "documentos", "document", "documents", "download", "downloads", "foto", "fotos",
        "photo", "photos", "video", "videos", "lista", "list", "tabela", "table", "planilha", "registro", "registros", "record", "records",
        "log", "logs", "backup", "backups", "favoritos", "bookmarks", "notificacoes", "notifications", "rascunho",
        "rascunhos", "drafts", "contatos", "contacts", "agenda", "calendario", "calendar", "gravacoes", "recordings",
        "tarefas", "tasks", "lembretes", "reminders", "senhas", "passwords",
    ])
    /// Losing what is in one is losing the purchase.
    private static let carts: Set<String> = ["carrinho", "sacola", "cesta", "cart", "basket", "bag", "trolley"]
    private static let emptied: Set<String> = [
        "busca", "buscas", "pesquisa", "search", "searches", "filtro", "filtros", "filter", "filters", "formatacao", "formatacoes", "formato",
        "formatos", "formatting", "format", "formats", "estilo", "estilos", "style", "styles", "campo", "campos", "field", "fields", "selecao", "selecoes",
        "selection", "selections", "formulario", "form", "texto", "text", "tela", "screen", "console", "cache", "cached", "entrada", "input", "query", "marcacoes",
        "highlights", "calculadora", "calculator",
    ]
    /// "Remover cartão SD" also ejects it.
    private static let takingOut: Set<String> = ActionVerbs.forms(["remover"]).union(["remove"])
    private static let history: Set<String> = ["historico", "history"]
    private static let trash: Set<String> = ["lixo", "lixeira", "trash", "bin"]
    static let atOnce: Set<String> = [
        "imediatamente", "immediately", "permanentemente", "permanently", "definitivamente", "forever",
    ]
    /// "Limpar cache do disco", "delete drive file": something on it, not the disk.
    private static let insideADisk: Set<String> = [
        "cache", "arquivo", "arquivos", "file", "files", "imagem", "image", "foto", "photo", "espaco", "space",
    ]
    private static let sound: Set<String> = ["som", "audio", "sound", "musica", "music"]
    private static let prepositions: Set<String> = [
        "de", "do", "da", "dos", "das", "em", "no", "na", "nos", "nas", "pro", "pra", "para", "desse", "deste", "dessa", "desta",
        "of", "from", "on", "in", "to", "for", "with", "com",
    ]
    private static let determiners: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "esse", "essa", "este", "esta", "meu", "minha", "meus", "minhas", "todo", "toda", "todos",
        "todas", "the", "this", "that", "my", "all", "entire", "whole",
    ]
    private static let confirming: Set<String> = [
        "continuar", "continue", "ok", "avancar", "next", "proximo", "sim", "yes", "confirmar", "confirm", "prosseguir", "proceed",
        "redefinir", "restaurar", "resetar", "reset", "restore", "concluir", "iniciar", "start", "reiniciar", "restart", "done",
    ]
    private static let cancelling: Set<String> = ActionVerbs.forms(["cancelar"]).union(["cancel"])
    /// Verbs that end what cannot be opened again.
    private static let ending: Set<String> = deleting.subtracting(ActionVerbs.discard).union(ActionVerbs.destroy).union(cancelling)
        .union(ActionVerbs.forms(["encerrar", "fechar", "desativar"])).union(["close", "deactivate", "terminate", "disable"])
    private static let closing: Set<String> = ActionVerbs.forms(["fechar"]).union(["close"])
    static let accounts: Set<String> = ["conta", "contas", "perfil", "account", "accounts", "profile"]
    private static let things: Set<String> = [
        "conta", "contas", "perfil", "perfis", "assinatura", "assinaturas", "canal", "canais", "grupo", "grupos", "servidor", "servidores",
        "repositorio", "repositorios", "projeto", "projetos", "site", "sites", "account", "accounts", "profile", "profiles", "subscription",
        "subscriptions", "channel", "channels", "group", "groups", "server", "servers", "repository", "repositories", "repo", "repos",
        "project", "projects", "website", "websites",
    ]
    /// Beside one of those words it is something else: "delete profile picture", "delete the project files".
    private static let ordinary: Set<String> = [
        "arquivo", "arquivos", "foto", "imagem", "nota", "mensagem", "mensagens", "aba", "abas", "janela", "file", "files", "folder", "photo",
        "picture", "image", "note", "notes", "message", "messages", "post", "comment", "tab", "tabs", "window", "email", "emails", "name",
        "icon", "invitation", "invite", "notification", "notifications",
    ]
    /// Where a thing is only listed, or a word that makes it another one: a bill, the signature of an e-mail, a group of tabs.
    private static let takenOff: Set<String> = [
        "favoritos", "lista", "barra", "historico", "dock", "recentes", "bookmarks", "favorites", "list", "sidebar", "history", "recents",
        "luz", "agua", "gas", "telefone", "internet", "energia", "email", "emails", "abas", "guias", "tabs",
    ]
    private static let refusing: Set<String> = ["nao", "no", "don", "dont", "cancelar", "cancel"]
}
