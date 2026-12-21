import Foundation

/// A clause that only asks for a new, empty item in the app in front: "cria uma nota", "nota nova",
/// "abre outra aba", "create a document".
///
/// Read from the clause's words, not from a list of phrases. The clause names one kind of item and holds
/// nothing else but an article, "nova"/"novo"/"outra"/"new"/"another" and "em branco"/"vazia"/"blank"/"empty",
/// with "por favor"/"please" allowed at the end. It must ask for a new one: with a creating verb ("cria", "faz",
/// "adiciona", "create", "make", "add") or with one of the words for "new". An opening verb ("abre", "open")
/// needs such a word: "abre uma nota" may mean one that already exists.
///
/// Each kind maps to the shortcut apps give it: Command-T for a tab, Command-N for everything else. Either one
/// only creates an empty item in the application in front and changes nothing that exists.
///
/// A title may close the clause ("cria uma nota com o título Compras", "a new note called Ideas"); its words
/// come back apart, so what is written next can start with it.
struct NewItemRequest: Equatable, Sendable {
    enum Item: Equatable, Sendable {
        case note, window, tab, other
    }

    /// The shortcut's key, pressed with Command: "n", or "t" for a tab.
    var key: String
    var item: Item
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
    static let newWords: Set<String> = ["nova", "novo", "outra", "outro", "new", "another"]
    static let blankWords: [[String]] = [["em", "branco"], ["vazia"], ["vazio"], ["blank"], ["empty"]]
    static let politeTails: [[String]] = [["por", "favor"], ["please"], ["pra", "mim"], ["para", "mim"], ["for", "me"]]

    /// The kinds of item, by the words that name each, with the key of their shortcut.
    static let items: [(words: [String], key: String, item: Item)] = [
        (["nota"], "n", .note), (["note"], "n", .note),
        (["janela"], "n", .window), (["window"], "n", .window),
        (["aba"], "t", .tab), (["guia"], "t", .tab), (["tab"], "t", .tab),
        (["documento"], "n", .other), (["document"], "n", .other), (["arquivo"], "n", .other), (["file"], "n", .other),
        (["mensagem"], "n", .other), (["message"], "n", .other),
        (["email"], "n", .other), (["e", "mail"], "n", .other), (["mail"], "n", .other),
        (["planilha"], "n", .other), (["spreadsheet"], "n", .other),
        (["apresentacao"], "n", .other), (["presentation"], "n", .other),
    ]

    /// Words that introduce the title of the new item, right after the item.
    static let titleIntroducers: [(words: [String], english: Bool)] = [
        (["com", "o", "titulo"], false), (["com", "titulo"], false), (["com", "o", "nome"], false),
        (["com", "nome"], false), (["chamada"], false), (["chamado"], false), (["intitulada"], false),
        (["intitulado"], false),
        (["with", "the", "title"], true), (["with", "title"], true), (["titled"], true), (["called"], true),
        (["named"], true),
    ]

    /// The request in `clause` (normalized words, `TextNormalizer.words`), when it only asks for a new item.
    static func match(_ clause: ArraySlice<String>) -> NewItemRequest? {
        var words = Array(clause)
        while let tail = politeTails.first(where: { words.count > $0.count && Array(words.suffix($0.count)) == $0 }) {
            words.removeLast(tail.count)
        }
        var index = 0
        var creates = false
        var saysNew = false
        if index < words.count, creatingVerbs.contains(words[index]) {
            creates = true
            index += 1
        } else if index < words.count, openingVerbs.contains(words[index]) {
            index += 1
        }
        if index < words.count, articles.contains(words[index]) { index += 1 }

        func skipQualifiers() {
            while index < words.count {
                if newWords.contains(words[index]) {
                    saysNew = true
                    index += 1
                } else if let blank = blankWords.first(where: { Self.words(words, at: index, are: $0) }) {
                    index += blank.count
                } else {
                    return
                }
            }
        }

        skipQualifiers()
        guard let named = items.first(where: { Self.words(words, at: index, are: $0.words) }) else { return nil }
        index += named.words.count
        skipQualifiers()

        // "nova"/"new", or a verb that creates; an opening alone may be of something that exists.
        guard creates || saysNew else { return nil }
        var request = NewItemRequest(key: named.key, item: named.item)
        guard index < words.count else { return request }
        guard let introducer = titleIntroducers.first(where: { Self.words(words, at: index, are: $0.words) }),
              index + introducer.words.count < words.count else { return nil }
        request.title = (clause.startIndex + index + introducer.words.count)..<(clause.startIndex + words.count)
        request.titleInEnglish = introducer.english
        return request
    }

    /// Whether `words` holds `phrase` starting at `index`.
    static func words(_ words: [String], at index: Int, are phrase: [String]) -> Bool {
        guard index >= 0, index + phrase.count <= words.count else { return false }
        return Array(words[index..<(index + phrase.count)]) == phrase
    }
}
