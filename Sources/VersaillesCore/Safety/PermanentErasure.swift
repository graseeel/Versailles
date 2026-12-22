import Foundation

/// Erasing with no way back: a whole Mac or device, a disk or a volume, the factory settings, the Trash itself, and
/// anything deleted "immediately". It counts as a permanent deletion in every application, and it asks also when the
/// person asked for it.
///
/// It is recognized by the name of the control ("Apagar Todo o Conteúdo e Ajustes", "Erase Disk") and by the request:
/// after "formata o pendrive", the "Continuar" and the Return of any window may be the last step.
enum PermanentErasure {
    /// Whether the control in `target` erases for good, by its own name or by the assistant it is in.
    static func isCommand(_ target: TargetContext) -> Bool {
        guard let element = target.element, !textRoles.contains(element.role) else { return false }
        let isContent = [.link, .row, .cell, .list, .staticText].contains(element.role)
        let isDiskTool = target.app?.bundleID?.lowercased() == "com.apple.diskutility"
        return [element.title, element.label].contains { text in
            let words = words(text)
            guard let first = words.first else { return false }
            // A headline about it ("Como formatar o disco") is no command: a content must open with the verb.
            if names(words, onlyFirst: isContent) { return true }
            guard !isContent, erasing.contains(first) || copyingOver.contains(first) else { return false }
            return isDiskTool || (!target.isWebPage && isAssistant(target.windowTitle))
        }
    }

    /// Whether `step` goes on with, or confirms, an erasure the person asked for.
    static func isConfirming(_ step: ActionStep, target: TargetContext, requestText: String?) -> Bool {
        switch step.action {
        case .click:
            break
        case let .performElementAction(_, name):
            guard SafetyTextAnalysis.normalized(name) == "axpress" else { return false }
        case let .press(combo):
            guard ["return", "enter", "space"].contains(combo.key), combo.modifiers.isEmpty else { return false }
            if isCommand(target) { return true }
            if let role = target.element?.role, textRoles.contains(role) {
                // Return in a field presses the default button of its window; in a search field it searches.
                return combo.key != "space" && !SafetyTextAnalysis.isSearchField(target.element)
                    && RequestIntent(requestText).asksToEraseForGood
            }
        default:
            return false
        }
        let words = [target.element?.title, target.element?.label].flatMap { words($0) }
        guard words.count <= confirmingWords, words.contains(where: { erasing.contains($0) || confirming.contains($0) }),
              words.first.map(refusing.contains) != true else { return false }
        return RequestIntent(requestText).asksToEraseForGood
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

    private static func erases(verb: String, rest: [String]) -> Bool {
        let after = Set(rest)
        if ActionVerbs.empty.contains(verb) { return !after.isDisjoint(with: trash) }
        guard erasing.contains(verb) || resetting.contains(verb) else { return false }
        if ActionVerbs.delete.contains(verb), !after.isDisjoint(with: atOnce) { return true }
        if !after.isDisjoint(with: contents), !after.isDisjoint(with: settings) { return true }
        // What is erased: the words up to the first preposition, or after it when they only say "everything".
        var parts = rest.split(whereSeparator: prepositions.contains).map { $0.filter { !determiners.contains($0) } }
        while let first = parts.first, first.allSatisfy(everything.contains), parts.count > 1 { parts.removeFirst() }
        guard let object = parts.first, Set(object).isDisjoint(with: insideADisk) else { return false }
        if !after.isDisjoint(with: sound) { return false }
        return object.contains { (storage.contains($0) && erasing.contains(verb)) || devices.contains($0) }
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
    private static let erasing: Set<String> = ActionVerbs.delete.subtracting(ActionVerbs.discard).subtracting(["trash"])
        .union(ActionVerbs.forms(["formatar", "zerar", "limpar"])).union(["format", "reformat", "wipe", "clear"])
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
        "drive", "drives", "partition", "partitions", "container",
    ]
    private static let devices: Set<String> = [
        "mac", "macbook", "imac", "computador", "computer", "pc", "notebook", "laptop", "iphone", "ipad", "celular", "phone",
        "aparelho", "dispositivo", "device",
    ]
    private static let trash: Set<String> = ["lixo", "lixeira", "trash", "bin"]
    private static let atOnce: Set<String> = [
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
    private static let refusing: Set<String> = ["nao", "no", "don", "dont", "cancelar", "cancel"]
}
