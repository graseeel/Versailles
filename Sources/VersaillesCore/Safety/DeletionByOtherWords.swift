import Foundation

/// Deleting said without a verb of deleting: "Move to Bin", "Bin", "Throw away", "Drop table". Like "Excluir", it asks unless
/// the person asked for it.
///
/// It takes two things: a verb that throws, moves or drops, and where it goes or what is lost with it. "Move to folder",
/// "Drop shadow" and "Bin size" are none. A label and a request are read by the same rule.
enum DeletionByOtherWords {
    /// Whether the title or the label of `element` is such a command.
    static func isCommand(_ element: ScreenElement?) -> Bool {
        guard let element, ![.textField, .textArea, .comboBox, .tab].contains(element.role) else { return false }
        // On a link or in a list the same words may be a headline or a place ("Bin", the folder): the whole text has to be the command.
        let isContent = [.link, .staticText, .row, .cell, .list].contains(element.role)
        return [element.title, element.label].contains { text in
            var words = text.map { RequestIntent.words(SafetyTextAnalysis.normalized(ShortcutHint.removed(from: $0))) } ?? []
            if words.count > 1, ActionVerbs.agreeing.contains(words[0]) { words.removeFirst() }
            guard let verb = words.first else { return false }
            let rest = words.dropFirst()
            if rest.isEmpty { return verb == "bin" && !isContent }
            return deletes(verb: verb, rest: rest) && (!isContent || rest.allSatisfy(isPlain))
        }
    }

    /// Whether `verb`, said of `rest`, deletes something.
    static func deletes(verb: String, rest: ArraySlice<String>) -> Bool {
        if throwing.contains(verb) {
            if goesIntoTheTrash(rest) { return true }
            if ["throw", "toss"].contains(verb) { return rest.contains("away") || rest.contains("out") }
        }
        // "Bin this email", "bin it", "Bin 3 items", "Bin selected": not "Bin size", nor the "Bin calendar" of the city.
        if verb == "bin" {
            return rest.first.map {
                determiners.contains($0) || pronouns.contains($0) || messages.contains($0) || $0 == "selected" || $0.allSatisfy(\.isNumber)
            } == true
        }
        guard dropping.contains(verb) || cutting.contains(verb), !isBroughtIn(rest),
              let thing = rest.first(where: { !determiners.contains($0) }) else { return false }
        // A shop has a "Drop collection" too: the one of a database is said with its name.
        if collections.contains(thing) { return dropping.contains(verb) && rest.count > 1 }
        // "Drop users table", with the name first: not "Drop cards on the table", nor a "Drop-down table".
        if dropping.contains(verb), let last = rest.last, tables.contains(last), placing.isDisjoint(with: rest) { return true }
        // Cutting a text or a column short only shows less of it.
        return tables.contains(thing) || dropping.contains(verb) && partsOfADatabase.contains(thing)
    }

    /// "Drop a database file to import", "Drop table here": it is to be dragged in.
    private static func isBroughtIn(_ rest: ArraySlice<String>) -> Bool {
        rest.contains { ["file", "files", "arquivo", "arquivos", "here", "aqui"].contains($0) }
            || zip(rest, rest.dropFirst()).contains { ["to", "para", "pra"].contains($0) && ["import", "importar"].contains($1) }
    }

    /// "No lixo", "pra lixeira", "to bin", "into the trash": not "do lixo", nor the junk of an e-mail.
    static func goesIntoTheTrash(_ said: ArraySlice<String>) -> Bool {
        let said = said.filter { $0 != "recycle" }
        return said.indices.contains { index in
            guard index > 0, trash.contains(said[index]) else { return false }
            let after = index + 1 < said.count ? said[index + 1] : ""
            guard !["eletronico", "folder", "de"].contains(after) else { return false }
            let before = said[index - 1]
            if ["no", "na", "pro", "pra", "ao"].contains(before) || toward.contains(before) { return true }
            return index > 1 && ["o", "a", "the"].contains(before) && toward.contains(said[index - 2])
        }
    }

    private static func isPlain(_ word: String) -> Bool {
        [determiners, pronouns, trash, toward, tables, partsOfADatabase, collections, PermanentErasure.kept, messages, ["selected"], ["no", "na", "ao", "recycle", "away", "out"]]
            .contains { $0.contains(word) }
    }

    private static let throwing: Set<String> = ActionVerbs.forms(["jogar", "colocar", "botar", "mover", "passar", "arrastar", "levar"])
        .union(["poe", "ponha", "ponham", "move", "put", "throw", "toss", "drag"])
    private static let dropping: Set<String> = ActionVerbs.forms(["dropar"]).union(["drop"])
    private static let cutting: Set<String> = ActionVerbs.forms(["truncar"]).union(["truncate"])
    private static let trash: Set<String> = ["lixeira", "lixo", "trash", "bin"]
    private static let toward: Set<String> = ["para", "pra", "to", "in", "into"]
    private static let tables: Set<String> = ["table", "tables", "tabela", "tabelas", "database", "databases", "banco", "bancos"]
    private static let partsOfADatabase: Set<String> = [
        "schema", "schemas", "column", "columns", "index", "indexes", "esquema", "esquemas", "coluna", "colunas",
        "indice", "indices",
    ]
    private static let placing: Set<String> = [
        "on", "onto", "in", "into", "to", "off", "down", "from", "at", "under", "over", "no", "na", "em", "para", "pra",
    ]
    private static let messages: Set<String> = ["message", "messages", "email", "emails", "conversation", "conversations", "thread", "threads"]
    private static let collections: Set<String> = ["collection", "collections", "colecao", "colecoes"]
    private static let determiners: Set<String> = [
        "o", "a", "os", "as", "esse", "essa", "esses", "essas", "este", "esta", "estes", "estas", "todos", "todas", "the", "this", "that",
        "these", "those", "my", "all",
    ]
    private static let pronouns: Set<String> = ["it", "them", "isso", "isto"]
}
