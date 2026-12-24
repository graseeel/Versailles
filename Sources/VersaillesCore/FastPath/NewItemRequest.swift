import Foundation

/// Generic kind of item asked for by a "new item" request (used to check whether an app's Command-N menu item
/// matches what was requested, using synonym groups rather than a fixed app list).
public enum NewItemKind: String, Sendable, Hashable, Codable, CaseIterable {
    case note
    case window
    case tab
    case document
    case file
    case message
    case spreadsheet
    case presentation

    /// Whether a Command-N menu item title matches `requested`.
    ///
    /// Titles without a known item noun (for example "Novo" or "New...") are accepted. Titles naming only other
    /// item kinds (for example "Nova Nota" when a spreadsheet was requested) return `false`. Synonym groups share
    /// a single case (for example `mensagem`, `message`, `email`, `e-mail`, and `mail` are all `.message`).
    public static func menuItemTitleMatches(_ title: String, requested: NewItemKind) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(title))
        // Masculine "guia" ("um guia", "novo guia", "outro guia") names a guide/manual, never a tab.
        if requested == .tab, containsMasculineGuia(words) {
            return false
        }
        let found = kinds(in: words)
        guard !found.isEmpty else { return true }
        return found.contains(requested)
    }

    /// The kind of new item a whole request asks for anywhere in it, or nil (`NewItemRequest.requestedKind`). "Anota aí:
    /// comprar pão" asks for a note as "cria uma nota com comprar pão" does.
    public static func requested(in request: String) -> NewItemKind? {
        NewItemRequest.requestedKind(in: request) ?? (NoteRequest.reading(request) == .newNote ? .note : nil)
    }

    private static func containsMasculineGuia(_ words: [String]) -> Bool {
        let masculine: Set<String> = ["um", "novo", "outro"]
        for index in words.indices where words[index] == "guia" {
            if index > 0, masculine.contains(words[index - 1]) { return true }
        }
        return false
    }

    /// All item kinds named in normalized `words`.
    static func kinds(in words: [String]) -> Set<NewItemKind> {
        var found: Set<NewItemKind> = []
        var index = 0
        while index < words.count {
            if let entry = NewItemRequest.items.first(where: { NewItemRequest.words(words, at: index, are: $0.words) }) {
                if entry.requiresFeminineDeterminer {
                    let prev = index > 0 ? words[index - 1] : nil
                    if let prev, NewItemRequest.feminineDeterminers.contains(prev) {
                        found.insert(entry.kind)
                    }
                } else {
                    found.insert(entry.kind)
                }
                index += entry.words.count
            } else {
                index += 1
            }
        }
        return found
    }
}

/// A clause that only asks for a new, empty item in the app in front: "cria uma nota", "nota nova",
/// "abre outra aba", "create a document".
///
/// Read from the clause's words, not from a list of phrases. The clause names one kind of item and holds
/// nothing else but an article, at most one "nova"/"novo"/"outra"/"new"/"another" and at most one
/// "em branco"/"vazia"/"blank"/"empty", with "por favor"/"please" allowed at the end when there is no title.
/// It must ask for a new one: with a creating verb ("cria", "faz", "adiciona", "create", "make", "add") or with
/// one of the words for "new". An opening verb ("abre", "open") needs such a word: "abre uma nota" may mean
/// one that already exists.
///
/// "guia" only counts as a tab with a feminine determiner ("uma guia", "nova guia", "outra guia"), because
/// "um guia" / "novo guia" means a guide or manual.
///
/// Each kind maps to the shortcut apps give it: Command-T for a tab, Command-N for everything else. Tabs
/// never take a title or direct writing.
///
/// A title may close a Command-N clause ("cria uma nota com o título Compras", "a new note called Ideas"); its
/// words come back apart, without stripping polite tails from inside the title.
struct NewItemRequest: Equatable, Sendable {
    enum Item: Equatable, Sendable {
        case note, window, tab, other
    }

    struct ItemEntry: Sendable {
        let words: [String]
        let key: String
        let item: Item
        let kind: NewItemKind
        let requiresFeminineDeterminer: Bool

        init(_ words: [String], _ key: String, _ item: Item, _ kind: NewItemKind,
             requiresFeminineDeterminer: Bool = false) {
            self.words = words
            self.key = key
            self.item = item
            self.kind = kind
            self.requiresFeminineDeterminer = requiresFeminineDeterminer
        }
    }

    /// The shortcut's key, pressed with Command: "n", or "t" for a tab.
    var key: String
    var item: Item
    var kind: NewItemKind
    /// Whether the clause began with an explicit creating verb ("cria", "faz", "adiciona", "create", "make", "add").
    var hasCreatingVerb: Bool = false
    /// Whether the clause began with any verb (creating or opening).
    var hasVerb: Bool = false
    /// The title's words, as indices into the words given to `match`, when the clause names one.
    var title: Range<Int>?
    /// Whether the title was introduced in English ("titled", "called"), so it can be handed on the same way.
    var titleInEnglish = false

    /// The shortcut that creates the item.
    var shortcut: KeyCombo? { try? KeyCombo(key: key, modifiers: [.command]) }

    static let creatingVerbs: Set<String> = [
        "cria", "crie", "criar", "faz", "faca", "fazer", "adiciona", "adicione", "adicionar",
        "create", "make", "add",
    ]
    static let openingVerbs: Set<String> = [
        "abre", "abra", "abrir", "comeca", "comece", "inicia", "inicie", "open", "start", "begin",
    ]
    static let articles: Set<String> = ["um", "uma", "a", "an"]
    static let feminineDeterminers: Set<String> = ["uma", "nova", "outra"]
    static let newWords: Set<String> = ["nova", "novo", "outra", "outro", "new", "another"]
    static let blankWords: [[String]] = [["em", "branco"], ["vazia"], ["vazio"], ["blank"], ["empty"]]
    static let politeTails: [[String]] = [["por", "favor"], ["please"], ["pra", "mim"], ["para", "mim"], ["for", "me"]]

    /// The kinds of item, by the words that name each, with shortcut key and generic synonym group. The first that fits is
    /// taken, so a longer name comes before the one it opens or ends with.
    static let items: [ItemEntry] = [
        ItemEntry(["documento", "de", "texto"], "n", .other, .document),
        ItemEntry(["text", "document"], "n", .other, .document),
        ItemEntry(["arquivo", "de", "texto"], "n", .other, .file),
        ItemEntry(["text", "file"], "n", .other, .file),
        ItemEntry(["nota"], "n", .note, .note),
        ItemEntry(["note"], "n", .note, .note),
        ItemEntry(["janela"], "n", .window, .window),
        ItemEntry(["window"], "n", .window, .window),
        ItemEntry(["aba"], "t", .tab, .tab),
        ItemEntry(["guia"], "t", .tab, .tab, requiresFeminineDeterminer: true),
        ItemEntry(["tab"], "t", .tab, .tab),
        ItemEntry(["documento"], "n", .other, .document),
        ItemEntry(["document"], "n", .other, .document),
        ItemEntry(["arquivo"], "n", .other, .file),
        ItemEntry(["file"], "n", .other, .file),
        ItemEntry(["mensagem"], "n", .other, .message),
        ItemEntry(["message"], "n", .other, .message),
        ItemEntry(["email"], "n", .other, .message),
        ItemEntry(["e", "mail"], "n", .other, .message),
        ItemEntry(["mail"], "n", .other, .message),
        ItemEntry(["planilha"], "n", .other, .spreadsheet),
        ItemEntry(["spreadsheet"], "n", .other, .spreadsheet),
        ItemEntry(["apresentacao"], "n", .other, .presentation),
        ItemEntry(["presentation"], "n", .other, .presentation),
    ]

    /// Words that introduce the title of the new item, right after the item.
    static let titleIntroducers: [(words: [String], english: Bool)] = [
        (["com", "o", "titulo"], false), (["com", "titulo"], false), (["com", "o", "nome"], false),
        (["com", "nome"], false), (["de", "nome"], false), (["chamada"], false), (["chamado"], false), (["intitulada"], false),
        (["intitulado"], false),
        (["with", "the", "title"], true), (["with", "title"], true), (["titled"], true), (["called"], true),
        (["named"], true),
    ]

    /// The request in `clause` (normalized words, `TextNormalizer.words`), when it only asks for a new item.
    static func match(_ clause: ArraySlice<String>) -> NewItemRequest? {
        let words = Array(clause)
        var index = 0
        var creates = false
        var opens = false
        var saysNew = false
        var seenBlank = false
        var sawFeminineDeterminer = false

        if index < words.count, creatingVerbs.contains(words[index]) {
            creates = true
            index += 1
        } else if index < words.count, openingVerbs.contains(words[index]) {
            opens = true
            index += 1
        }
        if index < words.count, articles.contains(words[index]) {
            if words[index] == "uma" { sawFeminineDeterminer = true }
            index += 1
        }

        // At most one "new" qualifier and at most one "blank" qualifier across the whole clause.
        func skipQualifiers(trackFeminine: Bool) -> Bool {
            while index < words.count {
                if newWords.contains(words[index]) {
                    guard !saysNew else { return false }
                    saysNew = true
                    if trackFeminine, feminineDeterminers.contains(words[index]) {
                        sawFeminineDeterminer = true
                    }
                    index += 1
                } else if let blank = blankWords.first(where: { Self.words(words, at: index, are: $0) }) {
                    guard !seenBlank else { return false }
                    seenBlank = true
                    index += blank.count
                } else {
                    return true
                }
            }
            return true
        }

        guard skipQualifiers(trackFeminine: true) else { return nil }
        guard let named = items.first(where: { Self.words(words, at: index, are: $0.words) }) else { return nil }
        if named.requiresFeminineDeterminer && !sawFeminineDeterminer { return nil }
        index += named.words.count
        guard skipQualifiers(trackFeminine: false) else { return nil }

        // "nova"/"new", or a verb that creates; an opening alone may be of something that exists.
        guard creates || saysNew else { return nil }
        var request = NewItemRequest(
            key: named.key, item: named.item, kind: named.kind,
            hasCreatingVerb: creates, hasVerb: creates || opens
        )
        guard index < words.count else { return request }

        // If the remaining words are only polite tails (no title), accept without a title.
        let remaining = Array(words[index...])
        if isOnlyPoliteTails(remaining) { return request }

        // Tabs (Cmd+T) never take a title or direct writing.
        guard named.kind != .tab else { return nil }

        // Otherwise, only a title introducer may follow; keep polite-looking words inside the title untouched.
        guard let introducer = titleIntroducers.first(where: { Self.words(words, at: index, are: $0.words) }),
              index + introducer.words.count < words.count else { return nil }
        request.title = (clause.startIndex + index + introducer.words.count)..<(clause.startIndex + words.count)
        request.titleInEnglish = introducer.english
        return request
    }

    /// The kind of new item a whole request asks for anywhere in it ("no TextEdit, cria um documento novo e
    /// escreve …", "escreve num documento novo …", "write it in a new note"), or nil. Tabs are left out: they hold
    /// no text of their own.
    ///
    /// Broader than `match`, which reads one clause that only asks for the item: here the item may sit inside a
    /// longer clause, next to "novo"/"nova"/"new"/"em branco"/"blank" or after a creating verb ("cria um
    /// documento"). "outro"/"another" alone does not count: "escreve no outro documento" names one that exists.
    /// The loop uses it to keep the plan from writing into an item that was already open (M8).
    static func requestedKind(in text: String) -> NewItemKind? {
        let words = TextNormalizer.words(TextNormalizer.normalize(text))
        let freshWords: Set<String> = ["nova", "novo", "novos", "novas", "new"]
        let blankSingles: Set<String> = ["vazia", "vazio", "blank", "empty"]
        var index = 0
        while index < words.count {
            guard let entry = items.first(where: { Self.words(words, at: index, are: $0.words) }),
                  entry.kind != .tab else {
                index += 1
                continue
            }
            let after = index + entry.words.count
            let next = after < words.count ? words[after] : nil
            let previous = index > 0 ? words[index - 1] : nil
            let beforeArticle = index > 1 && previous.map(articles.contains) == true ? words[index - 2] : previous
            if let next, freshWords.contains(next) || blankSingles.contains(next) { return entry.kind }
            if Self.words(words, at: after, are: ["em", "branco"]) { return entry.kind }
            if let previous, freshWords.contains(previous) || blankSingles.contains(previous) { return entry.kind }
            if let beforeArticle, creatingVerbs.contains(beforeArticle) { return entry.kind }
            index = after
        }
        return nil
    }

    /// The first title introduced in `range`, which takes all that is left of it.
    static func title(in words: [String], within range: Range<Int>) -> (start: Int, title: Range<Int>, english: Bool)? {
        for start in range {
            if let introducer = titleIntroducers.first(where: { Self.words(words, at: start, are: $0.words) }),
               start + introducer.words.count < range.upperBound {
                return (start, (start + introducer.words.count)..<range.upperBound, introducer.english)
            }
        }
        return nil
    }

    private static func isOnlyPoliteTails(_ words: [String]) -> Bool {
        var rest = words
        guard !rest.isEmpty else { return false }
        while !rest.isEmpty {
            guard let tail = politeTails.first(where: { rest.count >= $0.count && Array(rest.suffix($0.count)) == $0 }) else {
                return false
            }
            rest.removeLast(tail.count)
        }
        return true
    }

    /// Whether `words` holds `phrase` starting at `index`.
    static func words(_ words: [String], at index: Int, are phrase: [String]) -> Bool {
        guard index >= 0, index + phrase.count <= words.count else { return false }
        return Array(words[index..<(index + phrase.count)]) == phrase
    }
}
