import Foundation

/// What the person's own words ask to delete, for a deleting key that a model chose with nothing chosen before it: such a key goes
/// only to what they speak of. It lets nothing through by itself: the gate still judges the step.
public enum AskedDeletion {
    /// Some of the text the person is in ("apaga isso", "delete the last line"), and no thing that is kept on its own: a note, a
    /// file, one of the names in `listed`.
    public static func isOfText(_ requestText: String?, besides listed: [String]) -> Bool {
        RequestIntent(requestText).asksToDeleteText(besides: listed)
    }

    /// A thing that is kept on its own, and so never the text of a field: "apaga a nota Compras", "delete this email", one of `listed`.
    public static func isOfAnItem(_ requestText: String?, among listed: [String]) -> Bool {
        RequestIntent(requestText).asksToDeleteAnItem(among: listed)
    }

    /// The one item that is selected, called `name`: pointed at ("apaga esse arquivo", "put it in the trash") or named whole, and none
    /// of the `others` in its list.
    public static func isOfSelectedItem(_ requestText: String?, named name: String?, among others: [String]) -> Bool {
        RequestIntent(requestText).asksToDeleteWhatIsSelected(named: name, among: others)
    }

    // MARK: - One thing, deleted with no model

    /// What a thing that is kept on its own is called, by people and by the menus of the applications.
    public struct Kind: Hashable, Sendable {
        /// Normalized, of one thing. What the person says of it, in any language.
        let words: [String]
        /// "A nota", as in a sentence.
        public let portuguese: String
        public let english: String

        /// A file is called by what is in it, and an item may be anything: they fit what any application lists.
        public var isAny: Bool { self == Self.file || self == Self.item }
        public var isAMessage: Bool { self == Self.message }

        static let note = Kind(words: ["nota", "note", "anotacao", "notinha"], portuguese: "a nota", english: "note")
        static let reminder = Kind(words: ["lembrete", "reminder", "tarefa", "task"], portuguese: "o lembrete", english: "reminder")
        static let message = Kind(words: ["mensagem", "message", "email", "mail"], portuguese: "a mensagem", english: "message")
        static let file = Kind(words: ["arquivo", "file", "documento", "document", "planilha", "spreadsheet", "pdf"], portuguese: "o arquivo", english: "file")
        public static let item = Kind(words: ["item"], portuguese: "o item", english: "item")
        static let all = [
            note, reminder, message, file, item,
            Kind(words: ["foto", "photo", "imagem", "image", "picture", "print", "screenshot"], portuguese: "a foto", english: "photo"),
            Kind(words: ["video"], portuguese: "o vídeo", english: "video"),
            Kind(words: ["evento", "event", "compromisso", "appointment"], portuguese: "o evento", english: "event"),
            Kind(words: ["contato", "contact"], portuguese: "o contato", english: "contact"),
            Kind(words: ["gravacao", "recording", "audio"], portuguese: "a gravação", english: "recording"),
            Kind(words: ["musica", "song", "faixa", "track"], portuguese: "a música", english: "song"),
            Kind(words: ["conversa", "conversation", "chat"], portuguese: "a conversa", english: "conversation"),
        ]

        public static func called(_ word: String) -> Kind? { all.first { $0.words.contains(word) } }

        /// What `app` lists, where the questions name it (`ConfirmationQuestion.itemNoun`).
        public static func listed(by app: AppRef?) -> Kind? {
            ConfirmationQuestion.itemNoun(for: app).flatMap { noun in all.first { $0.portuguese == noun } }
        }

        /// What the menu of an application may call the command that deletes the chosen one: "Apagar Nota", "Delete Note", "Mover para o Lixo".
        /// `besideAText`: with the cursor in a text, "Apagar" alone would be about the text.
        public func menuTitles(besideAText: Bool) -> [String] {
            let own = words.flatMap { word in ["apagar", "excluir", "delete", "remover", "remove", "trash"].map { "\($0) \(word)" } }
            let trash = ["mover para o lixo", "mover para a lixeira", "mover para lixeira", "move to trash", "move to bin", "move to the trash"]
            return own + trash + (besideAText ? [] : ["apagar", "excluir", "delete"])
        }
    }

    /// One thing to delete, as the words tell which.
    public struct Thing: Hashable, Sendable {
        /// Nil for "isso", and for a name said alone.
        public var kind: Kind?
        /// The words that tell which one, as `telling` leaves them: "mercado" of "a nota do mercado". Empty: the one that is chosen, or open.
        public var name: [String]
        /// All the words around the verb, courtesies too.
        public var said: [String]

        public init(kind: Kind?, name: [String] = [], said: [String] = []) { (self.kind, self.name, self.said) = (kind, name, said) }

        /// Whether a word that was taken for a courtesy may be of the name of `other`, or the words left out hold the whole of it: "apaga a
        /// nota beleza" may be about "Dicas de beleza", and "apaga essa nota agora" about "Agora".
        public func mayMean(_ other: String) -> Bool {
            let words = RequestIntent.naming(other).filter { kind?.words.contains($0) != true }
            return words.contains { said.contains($0) && RequestIntent.courtesies.contains($0) }
                || words.allSatisfy(said.contains) && words.contains { !name.contains($0) }
        }
    }

    /// The one thing the words ask to delete, when it is all that they ask. Nil for several, for all, for a piece of a text, for one told by its
    /// place or by when it was made, and for anything asked together with it: those need more than a list to answer.
    public static func thing(in requestText: String?) -> Thing? { RequestIntent(requestText).thingToDelete }

    /// The words of a name that tell it from another: no article, no preposition.
    public static func telling(_ name: String) -> [String] { RequestIntent.telling(name) }

    /// Whether a command called `name` deletes the item it is offered for and does nothing else: "lixo", "Apagar Nota", "Move to Trash". Not what
    /// takes it out of a list ("Remover dos favoritos"), and not what leaves no way back ("Apagar Imediatamente").
    public static func isCommand(_ name: String) -> Bool {
        var words = RequestIntent.words(SafetyTextAnalysis.normalized(ConfirmationQuestion.elementActionName(name) ?? ""))
        guard let first = words.first, words.count <= 5 else { return false }
        if isTrash(first), words.count == 1 { return true }
        let isVerb = ["apagar", "excluir", "deletar", "eliminar", "remover", "delete", "remove", "trash", "erase"].contains(first)
        guard isVerb || DeletionByOtherWords.deletes(verb: first, rest: words.dropFirst()) else { return false }
        words.removeFirst()
        // "E-mail" is two words.
        let around: Set<String> = ["o", "a", "e", "the", "this", "esse", "essa", "este", "esta", "para", "pra", "no", "na", "to", "in", "into", "selected", "selecionado", "selecionada"]
        return words.allSatisfy { word in around.contains(word) || isTrash(word) || Kind.all.contains { $0.words.contains(word) } }
    }

    /// Whether an action of an item, by its name, deletes something, for the gate: it asks in doubt.
    public static func deletes(_ actionName: String) -> Bool { ConfirmationQuestion.deletes(ConfirmationQuestion.elementActionName(actionName)) }

    /// Whether `name` is the one of a place where deleted things stay: "Apagadas Recentemente", "Lixo", "Trash — 12 items". What is deleted from
    /// there is gone for good. The junk of an e-mail is another place.
    public static func isWhereDeletedThingsStay(_ name: String?) -> Bool {
        // A window says how many there are after the name, or where: "Lixo – iCloud".
        guard let name, let title = name.split(whereSeparator: { "–—-(,•|".contains($0) }).first else { return false }
        let words = RequestIntent.words(SafetyTextAnalysis.normalized(String(title))).filter { !$0.allSatisfy(\.isNumber) }
        guard let first = words.first else { return false }
        if words.count == 1, isTrash(first) { return true }
        let gone: Set<String> = ["apagadas", "apagados", "excluidas", "excluidos", "deletados", "deletadas", "deleted"]
        let said: Set<String> = ["recentemente", "recently", "itens", "items", "mensagens", "messages", "notas", "notes", "fotos", "photos", "arquivos", "files", "emails"]
        return words.contains(where: gone.contains) && words.allSatisfy { gone.contains($0) || said.contains($0) }
    }

    private static func isTrash(_ word: String) -> Bool { ["lixo", "lixeira", "trash", "bin"].contains(word) }
}
