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

        public var isAMessage: Bool { self == Self.message }

        static let note = Kind(words: ["nota", "note", "anotacao", "notinha"], portuguese: "a nota", english: "note")
        static let reminder = Kind(words: ["lembrete", "reminder", "tarefa", "task"], portuguese: "o lembrete", english: "reminder")
        static let message = Kind(words: ["mensagem", "message", "email", "mail"], portuguese: "a mensagem", english: "message")
        static let file = Kind(words: ["arquivo", "file", "documento", "document", "planilha", "spreadsheet", "pdf"], portuguese: "o arquivo", english: "file")
        static let folder = Kind(words: ["pasta", "folder"], portuguese: "a pasta", english: "folder")
        static let photo = Kind(words: ["foto", "photo", "imagem", "image", "picture", "print", "screenshot"], portuguese: "a foto", english: "photo")
        static let video = Kind(words: ["video"], portuguese: "o vídeo", english: "video")
        static let recording = Kind(words: ["gravacao", "recording", "audio"], portuguese: "a gravação", english: "recording")
        static let song = Kind(words: ["musica", "song", "faixa", "track"], portuguese: "a música", english: "song")
        static let conversation = Kind(words: ["conversa", "conversation", "chat"], portuguese: "a conversa", english: "conversation")
        /// Whatever is in a list, called by nothing of its own.
        public static let item = Kind(words: ["item"], portuguese: "o item", english: "item")
        static let all = [
            note, reminder, message, file, item, folder, photo, video, recording, song, conversation,
            Kind(words: ["evento", "event", "compromisso", "appointment"], portuguese: "o evento", english: "event"),
            Kind(words: ["contato", "contact"], portuguese: "o contato", english: "contact"),
        ]

        public static func called(_ word: String) -> Kind? { all.first { $0.words.contains(word) } }

        /// What `app` lists, when it is one kind of thing.
        public static func listed(by app: AppRef?) -> Kind? { Place.known(app).flatMap { $0.lists.count == 1 ? $0.lists[0] : nil } }

        /// Whether `name`, of a place or of a command, says that this is what is there: "Notas", "Minhas tarefas", "Apagar Conversa".
        func isSaid(by name: String) -> Bool {
            let said = RequestIntent.words(SafetyTextAnalysis.normalized(ConfirmationQuestion.elementActionName(name) ?? ""))
            return words.contains { one in
                // "Notas", "mensagens", "gravações".
                let stem = one.hasSuffix("m") ? one.dropLast() + "n" : one.hasSuffix("ao") ? one.dropLast(2) + "oe" : one[...]
                return said.contains { $0 == one || $0 == stem + "s" || $0 == one + "s" }
            }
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
        /// "Essa nota do mercado", "this one": the one that is chosen, whatever else has that name.
        public var points: Bool

        public init(kind: Kind?, name: [String] = [], said: [String] = [], points: Bool = false) {
            (self.kind, self.name, self.said, self.points) = (kind, name, said, points)
        }

        /// Not told what it is ("isso", "esse item"): only what the person is at says it.
        public var isUnnamed: Bool { kind == nil || kind == .item }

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

    /// How many messages `text` says that there are: "3 mensagens", "12 messages". Nil when it says anything else.
    public static func messages(saidBy text: String) -> Int? {
        let words = RequestIntent.words(SafetyTextAnalysis.normalized(text))
        guard words.count == 2, let count = Int(words[0]), count > 1, Kind.message.isSaid(by: words[1]) else { return nil }
        return count
    }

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
        // "Apagar Pasta" takes the folder that the item is in, with all there is in it.
        return words.allSatisfy { word in around.contains(word) || isTrash(word) || Kind.all.contains { $0 != .folder && $0.words.contains(word) } }
    }

    /// Whether an action of an item, by its name, deletes something, for the gate: it asks in doubt.
    public static func deletes(_ actionName: String) -> Bool { ConfirmationQuestion.deletes(ConfirmationQuestion.elementActionName(actionName)) }

    /// Stands in a step for the command of the menu that deletes what is chosen, as an action of the item.
    public static let menuCommand = "Menu:Delete"

    /// Whether an action deletes the very item it is offered for. "Remover dos favoritos" leaves it where it is.
    static func deletesTheItem(_ actionName: String) -> Bool { actionName.hasPrefix(menuCommand) || isCommand(actionName) }

    // MARK: - The item, looked at again

    /// What a step is about to delete, as the screen showed it when it was judged, for whoever acts to look at once more right before: a list
    /// goes on changing, and an application may give the same element to whatever comes to that place.
    ///
    /// It holds text of the screen, so it is never encoded with the step that carries it.
    public struct Item: Hashable, Sendable {
        /// The elements that say which one it is, its name first.
        public var texts: [ScreenElement]
        /// For what takes whatever is chosen: the first of them, the list, and how many are chosen in it. Nil for an action of the line's own.
        public var line: ScreenElement?
        public var list: ScreenElement?
        public var count: Int
        /// What the list says is written in the first one, when that is out of sight or the reading hides its name.
        public var firstText: String?
        /// How many of `texts`, after the name, may say something else by then.
        public var mayChange: Int

        public init(line: ScreenElement? = nil, texts: [ScreenElement] = [], list: ScreenElement? = nil, count: Int = 1, firstText: String? = nil, mayChange: Int = 0) {
            (self.line, self.texts, self.list, self.count, self.firstText, self.mayChange) = (line, texts, list, count, firstText, mayChange)
        }
    }

    // MARK: - What an application lists, and whether it keeps what is deleted

    private struct Place {
        /// What a line of its lists is.
        var lists: [Kind]
        /// What is deleted there stays in a Trash, or in "Apagadas Recentemente".
        var keeps = true

        /// By lowercased identifier. Anywhere else, what the window and its commands are called is all there is to go by.
        private static let all: [String: Place] = [
            "com.apple.notes": Place(lists: [.note]),
            "com.apple.mail": Place(lists: [.message]),
            "com.apple.reminders": Place(lists: [.reminder]),
            "com.apple.finder": Place(lists: [.file, .folder, .photo, .video, .recording, .song]),
            "com.apple.photos": Place(lists: [.photo, .video]),
            "com.apple.mobilesms": Place(lists: [.conversation], keeps: false),
            "net.whatsapp.whatsapp": Place(lists: [.conversation], keeps: false),
            "ru.keepcoder.telegram": Place(lists: [.conversation], keeps: false),
            "org.telegram.desktop": Place(lists: [.conversation], keeps: false),
        ]

        /// Of Windows, by the name of the program. A file goes to the Recycle Bin, except where there is none, which only Windows knows
        /// (`AccessibilityReader.deletesForGood`).
        private static let ofWindows: [String: Place] = {
            let files = Place(lists: [.file, .folder, .photo, .video, .recording, .song]), mail = Place(lists: [.message]), notes = Place(lists: [.note])
            let photos = Place(lists: [.photo, .video]), chat = Place(lists: [.conversation], keeps: false)
            return [
                "explorer": files, "outlook": mail, "olk": mail, "hxoutlook": mail, "todo": Place(lists: [.reminder]),
                "microsoft.notes": notes, "onenote": notes, "onenoteim": notes, "photos": photos, "microsoft.photos": photos,
                "whatsapp": chat, "whatsapp.root": chat, "telegram": chat, "phoneexperiencehost": chat,
            ]
        }()

        /// The file managers of Linux. Some may be set to delete with no Trash.
        private static let filesOfLinux = Place(lists: [.file, .folder, .photo, .video, .recording, .song], keeps: false)

        static func known(_ app: AppRef?) -> Place? {
            guard let id = app?.bundleID?.lowercased() else { return nil }
            return all[id] ?? KnownApplications.executableName(id).flatMap { ofWindows[$0] }
                ?? (KnownApplications.fileManagerDesktopNames.contains(id) ? filesOfLinux : nil)
        }
    }

    /// What tells a line of a list from another one, on a later reading of it.
    public enum Telling { case byItsName, byAllButItsDate, byMostOfIt }

    /// Several messages are of one person. A note, a reminder and a file are called by a name of their own, and of the others nobody knows.
    public static func lineIsTold(in app: AppRef?) -> Telling {
        Place.known(app).map { $0.lists.contains(.message) ? .byAllButItsDate : .byItsName } ?? .byMostOfIt
    }

    /// Whether `text` says when and nothing else, as the date of a message does: "10:32", "Ontem", "há 2 min", "qua., 3 de dez.", "2 days ago". A number
    /// alone counts something.
    public static func saysOnlyWhen(_ text: String) -> Bool {
        let words = RequestIntent.words(SafetyTextAnalysis.normalized(text))
        func isADay(_ word: String) -> Bool { momentWords.contains(word) || word.count > 2 && ItemName.days.contains { $0.hasPrefix(word) } }
        let isWhen = words.allSatisfy { word in
            let unit = word.drop(while: \.isNumber)
            return unit.isEmpty || timeUnits.contains(String(unit)) || isADay(word) || ["ha", "as", "de", "do", "a", "o", "ago", "atras", "at", "on", "feira", "mesmo", "just"].contains(word)
        }
        return isWhen && words.contains { isADay($0) || $0.first?.isNumber == true && (words.count > 1 || $0.last?.isNumber == false) }
    }
    private static let momentWords: Set<String> = ["agora", "ontem", "anteontem", "now", "yesterday"]
    private static let timeUnits: Set<String> = [
        "s", "seg", "segundo", "segundos", "min", "mins", "minuto", "minutos", "h", "hora", "horas", "d", "dia", "dias", "sem", "semana", "semanas", "mes", "meses", "ano", "anos", "am", "pm",
        "sec", "secs", "second", "seconds", "minute", "minutes", "hr", "hrs", "hour", "hours", "day", "days", "w", "week", "weeks", "month", "months", "y", "year", "years", "st", "nd", "rd", "th",
    ]

    /// Whether what is deleted in `app` is known to stay somewhere.
    public static func isKept(by app: AppRef?) -> Bool { Place.known(app)?.keeps ?? KnownApplications.isFileManager(app?.bundleID) }

    /// Whether a line of a list of `app` may be what `thing` is about: the PDF in a note is not the note, nor is a note a file. `names`: what the
    /// place and its commands are called, for an application nobody knows. In a chat the line is the whole conversation, never one message nor an item.
    public static func isListed(_ thing: Thing, by app: AppRef?, where names: [String]) -> Bool {
        let known = Place.known(app)?.lists
        guard let kind = thing.kind, kind != .item else { return !(known?.contains(.conversation) ?? names.contains(where: Kind.conversation.isSaid)) }
        return known?.contains(kind) ?? (!kind.isAMessage && names.contains(where: kind.isSaid))
    }

    /// What the ending of a file says that it is, for the words that say more than "arquivo". A folder has none.
    private static let endings: [(words: [String], endings: Set<String>)] = {
        let sounds: Set<String> = ["m4a", "mp3", "wav", "aac", "aif", "aiff", "flac", "ogg", "opus", "caf"]
        let films: Set<String> = ["mp4", "mov", "m4v", "avi", "mkv", "webm", "mpg", "mpeg"]
        return [
            (Kind.photo.words, ["png", "jpg", "jpeg", "heic", "heif", "gif", "tif", "tiff", "webp", "bmp", "svg", "dng", "psd"]), (Kind.video.words, films),
            (Kind.recording.words, sounds.union(films)), (Kind.song.words, sounds), (["planilha", "spreadsheet"], ["xlsx", "xls", "csv", "tsv", "numbers", "ods"]),
            (["pdf"], ["pdf"]), (Kind.folder.words, []),
        ]
    }()

    /// Whether what is called `name` may be what `thing` calls it: "essa foto" is no "Gastos.xlsx". A name with no ending does not say.
    public static func mayBe(_ thing: Thing, _ name: String?) -> Bool {
        guard let kind = thing.kind, let name, let dot = name.lastIndex(of: "."), dot > name.startIndex else { return true }
        let ending = name[name.index(after: dot)...].lowercased()
        // "Projeto 1.2" and "Sr. Silva" have none.
        guard (2...8).contains(ending.count), ending.contains(where: \.isLetter), ending.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return true }
        return endings.allSatisfy { words, fitting in !words.contains { kind.words.contains($0) && thing.said.contains($0) } || fitting.contains(ending) }
    }

    /// Whether `name` is the one of a place where deleted things stay: "Apagadas Recentemente", "Lixo", "Trash — 12 items". What is deleted from
    /// there is gone for good. The junk of an e-mail is another place.
    public static func isWhereDeletedThingsStay(_ name: String?) -> Bool {
        // A window says how many there are after the name, or where: "Lixo – iCloud".
        guard let name, let title = name.split(whereSeparator: { "–—-(,•|".contains($0) }).first else { return false }
        let words = RequestIntent.words(SafetyTextAnalysis.normalized(String(title))).filter { !$0.allSatisfy(\.isNumber) }
        // "Recycle Bin", "Reciclagem" in Portugal, and "Lixeira e mais 1 guia", which is how the Explorer calls a window with other tabs.
        let place = words.first == "recycle" ? words.dropFirst() : words[...]
        guard let first = place.first else { return false }
        let otherTabs: Set<String> = ["e", "mais", "guia", "guias", "and", "more", "tab", "tabs"]
        if isTrash(first) || first == "reciclagem", place.dropFirst().allSatisfy(otherTabs.contains) { return true }
        let gone: Set<String> = ["apagadas", "apagados", "excluidas", "excluidos", "deletados", "deletadas", "deleted"]
        let said: Set<String> = ["recentemente", "recently", "itens", "items", "mensagens", "messages", "notas", "notes", "fotos", "photos", "arquivos", "files", "emails"]
        return words.contains(where: gone.contains) && words.allSatisfy { gone.contains($0) || said.contains($0) }
    }

    private static func isTrash(_ word: String) -> Bool { ["lixo", "lixeira", "trash", "bin"].contains(word) }
}
