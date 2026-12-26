import Foundation

/// An application whose Command-N makes items of these kinds: one row of a small data table
/// (`ItemApplications.standard`). No application has code of its own: to teach the app another one, add a row.
public struct ItemApplication: Sendable, Hashable {
    public var bundleID: String
    public var kinds: Set<NewItemKind>

    public init(_ bundleID: String, _ kinds: Set<NewItemKind>) {
        self.bundleID = bundleID
        self.kinds = kinds
    }
}

/// Which application makes a kind of item, for "cria uma nota" said with a browser in front: a browser makes no notes, and
/// every Mac has an application that does.
public enum ItemApplications {
    /// The table, in the order they are tried when none is open: the ones of the Mac and of its maker, then others people
    /// install. The three office applications of the Mac changed identifiers, and the old ones may still be installed.
    public static let standard: [ItemApplication] = [
        ItemApplication("com.apple.Notes", [.note]),
        ItemApplication("com.apple.Pages", [.document, .file]),
        ItemApplication("com.apple.iWork.Pages", [.document, .file]),
        ItemApplication("com.apple.TextEdit", [.document, .file]),
        ItemApplication("com.apple.Numbers", [.spreadsheet]),
        ItemApplication("com.apple.iWork.Numbers", [.spreadsheet]),
        ItemApplication("com.apple.Keynote", [.presentation]),
        ItemApplication("com.apple.iWork.Keynote", [.presentation]),
        ItemApplication("net.shinyfrog.bear", [.note]),
        ItemApplication("com.microsoft.onenote.mac", [.note]),
        ItemApplication("com.evernote.Evernote", [.note]),
        ItemApplication("notion.id", [.note]),
        ItemApplication("md.obsidian", [.note]),
        ItemApplication("com.microsoft.Word", [.document, .file]),
        ItemApplication("com.microsoft.Excel", [.spreadsheet]),
        ItemApplication("com.microsoft.Powerpoint", [.presentation]),
    ]

    /// The kinds a request may be taken to another application for. A window and a tab are always of the one in front, and a
    /// message goes wherever the person talks to somebody, which only they know.
    public static let kinds: Set<NewItemKind> = [.note, .document, .file, .spreadsheet, .presentation]

    /// The kinds whose new item is an empty page of text, where the words are typed at once.
    public static let pagesOfText: Set<NewItemKind> = [.note, .document, .file]

    /// The applications that make each kind on Windows, by the name of their executable file, as `KnownApplications`
    /// names the terminals and browsers there. In the order they are tried when none is open: a document goes to Word or
    /// to LibreOffice and only then to Notepad, a sheet to Excel or LibreOffice, a presentation to PowerPoint or
    /// LibreOffice, and a note to Notepad: the notes application that is already open goes first (the caller looks at the
    /// open ones before this table), and among those OneNote and Sticky Notes come before Evernote, Notion and Obsidian.
    public static let windowsStandard: [ItemApplication] = [
        ItemApplication("winword.exe", [.document, .file]),
        ItemApplication("excel.exe", [.spreadsheet]),
        ItemApplication("powerpnt.exe", [.presentation]),
        ItemApplication("soffice.exe", [.document, .file, .spreadsheet, .presentation]),
        ItemApplication("notepad.exe", [.note, .document, .file]),
        ItemApplication("onenote.exe", [.note]),
        ItemApplication("microsoft.notes.exe", [.note]),
        ItemApplication("evernote.exe", [.note]),
        ItemApplication("notion.exe", [.note]),
        ItemApplication("obsidian.exe", [.note]),
    ]

    /// The same on Linux, where an identifier is the name of the desktop file: the one of the package, of the snap or of the Flatpak. Not
    /// every system there comes with an application for notes, and a page of the text editor does for one.
    static let linuxStandard: [ItemApplication] = [
        ItemApplication("org.gnome.Notes", [.note]),
        ItemApplication("obsidian", [.note]),
        ItemApplication("obsidian_obsidian", [.note]),
        ItemApplication("md.obsidian.Obsidian", [.note]),
        ItemApplication("joplin", [.note]),
        ItemApplication("net.cozic.joplin_desktop", [.note]),
        ItemApplication("libreoffice-writer", [.document, .file]),
        ItemApplication("org.libreoffice.LibreOffice.writer", [.document, .file]),
        ItemApplication("libreoffice-calc", [.spreadsheet]),
        ItemApplication("org.libreoffice.LibreOffice.calc", [.spreadsheet]),
        ItemApplication("libreoffice-impress", [.presentation]),
        ItemApplication("org.libreoffice.LibreOffice.impress", [.presentation]),
        ItemApplication("org.gnome.TextEditor", [.note, .document, .file]),
        ItemApplication("org.gnome.gedit", [.note, .document, .file]),
        ItemApplication("org.kde.kate", [.note, .document, .file]),
        ItemApplication("org.kde.kwrite", [.note, .document, .file]),
    ]

    /// The table of `system`: the Mac's identifiers there, the executables of Windows here.
    public static func table(on system: HostSystem) -> [ItemApplication] {
        switch system {
        case .mac: standard
        case .windows: windowsStandard
        case .linux: standard + linuxStandard
        }
    }

    /// The identifiers of the applications that make `kind`, in the order they are tried.
    public static func makers(of kind: NewItemKind, on system: HostSystem = .current) -> [String] {
        table(on: system).filter { $0.kinds.contains(kind) }.map(\.bundleID)
    }

    /// What `bundleID` makes, by the table; empty for an application that is not in it. On Windows the identifier is a
    /// path and the row is its executable, which a path says by itself on any machine.
    public static func kinds(madeBy bundleID: String?, on system: HostSystem = .current) -> Set<NewItemKind> {
        guard let bundleID else { return [] }
        let lowered = bundleID.lowercased()
        if system == .windows || lowered.contains("\\") || lowered.hasSuffix(".exe"),
           let stem = KnownApplications.executableName(lowered, on: .windows),
           let row = windowsStandard.first(where: { $0.bundleID == stem + ".exe" }) {
            return row.kinds
        }
        return (standard + linuxStandard).first { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }?.kinds ?? []
    }

    /// Applications known to make none of these with Command-N, whatever their menu says or does not: a window, a tab or
    /// a line of commands is all they have.
    public static func makesNone(_ bundleID: String?) -> Bool {
        KnownApplications.isFileManager(bundleID) || KnownApplications.isBrowser(bundleID)
            || KnownApplications.runsCommands(bundleID) || KnownApplications.isPasswordManager(bundleID)
    }

    /// Whether "aqui", said with this one in front, points at nothing: none is made there (`makesNone`), so one goes where it goes without
    /// the word. Not in a password manager: a note there may be a secret.
    public static func hereIsNowhere(_ bundleID: String?) -> Bool {
        makesNone(bundleID) && !KnownApplications.isPasswordManager(bundleID)
    }

    /// Whether the page of a browser speaks of notes, sheets, documents or presentations, by its title or its address: "aqui" may then be
    /// the page, which may make one in a way none of its buttons tells.
    public static func areSpokenOf(by screen: AccessibilitySnapshot) -> Bool {
        guard KnownApplications.isBrowser(screen.app.bundleID) else { return false }
        // "Notas" is "nota", and "apresentacoes" is "apresentacao".
        func words(_ text: String?) -> [String] {
            TextNormalizer.normalize(text ?? "").split { !$0.isLetter && !$0.isNumber }
                .map { $0.hasSuffix("coes") ? $0.dropLast(3) + "ao" : String($0.hasSuffix("s") ? $0.dropLast() : $0) }
        }
        let title = screen.windowTitle.map { PageName.pageTitle(of: $0, in: screen.app) ?? $0 }, address = PageName.address(on: screen)
        let site = words(address?.host()), pages = ["note", "sheet", "slide"]
        return (words(title) + site + words(address?.path())).contains { word in
            pages.contains(word) || [.note, .spreadsheet, .document, .presentation].contains { menuItem(word, names: $0) }
        } || site.contains { word in pages.contains(where: word.hasSuffix) } // A site may be called "examplenotes".
    }

    // MARK: - What is not tried blind

    /// The kinds whose shortcut goes to an application the person did not point at only when it says it makes them
    /// (`says`): in another one, Command-N opens something else, a new chat for a note.
    public static func needsSaying(_ kind: NewItemKind, isMail: Bool = false) -> Bool {
        [.note, .spreadsheet, .presentation].contains(kind) || kind == .message && isMail
    }

    /// Whether the application says it makes `kind`: the table has it, or its menu names it. A menu read with no Command-N and
    /// one that did not answer both say nothing.
    public static func says(
        _ kind: NewItemKind, by bundleID: String?, menuItem: String?, isMail: Bool = false, on system: HostSystem = .current
    ) -> Bool {
        if kinds(madeBy: bundleID, on: system).contains(kind) { return true }
        if isMail, kind == .message, let bundleID,
           mailApplications.contains(bundleID.lowercased()) || KnownApplications.isMailOfWindows(bundleID) { return true }
        return menuItem.map { names(kind, in: TextNormalizer.words(TextNormalizer.normalize($0))) } ?? false
    }

    /// The mail applications of the Mac, of Office and of Linux. Not rows of the table, which choose where to open: an e-mail goes to
    /// the application the person chose for it.
    private static let mailApplications: Set<String> = [
        "com.apple.mail", "com.microsoft.outlook",
        "thunderbird", "thunderbird_thunderbird", "org.mozilla.thunderbird", "org.gnome.geary", "org.gnome.evolution",
    ]

    /// Whether the words say the item goes in the application in front (`NewItemRequest.saysHere`).
    public static func saysHere(_ text: String) -> Bool {
        NewItemRequest.saysHere(TextNormalizer.words(TextNormalizer.normalize(text)))
    }

    // MARK: - The menu

    /// Whether the application in front makes `kind` with Command-N. `menuItem`: how its menu calls that item, nil when it
    /// did not say. `isMail`: the message asked for is an e-mail.
    ///
    /// A title that names another thing, known here ("Nova janela") or not ("New Playlist"), is of another thing. One that
    /// names nothing ("Novo…"), or no title at all, leaves it to what the application is known for; of one nobody knows,
    /// the shortcut is tried. For the kinds of `needsSaying` this is only of an application the person pointed at.
    public static func isMade(
        _ kind: NewItemKind, by bundleID: String?, menuItem: String?, isMail: Bool = false, on system: HostSystem = .current
    ) -> Bool {
        guard kinds.contains(kind) || kind == .message && isMail else {
            return menuItem.map { NewItemKind.menuItemTitleMatches($0, requested: kind) } ?? true
        }
        let known = kinds(madeBy: bundleID, on: system)
        if known.contains(kind) { return true }
        let words = menuItem.map { TextNormalizer.words(TextNormalizer.normalize($0)) } ?? []
        if names(kind, in: words) { return true }
        return words.allSatisfy(isPlain) && known.isEmpty && !makesNone(bundleID)
    }

    /// Whether the menu of an application that is not in front names `kind` itself. Nothing is supposed of it, since the
    /// person is not looking at it.
    public static func menuItem(_ title: String, names kind: NewItemKind) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(title))
        return NewItemKind.kinds(in: words).contains(kind) || (otherNames[kind] ?? []).contains { holds(words, $0) }
    }

    /// Whether `words` name `kind`. A document and a file of text are one thing to whoever asks for them, and so is the
    /// page of an application for notes.
    static func names(_ kind: NewItemKind, in words: [String]) -> Bool {
        let found = NewItemKind.kinds(in: words)
        if found.contains(kind) { return true }
        guard pagesOfText.contains(kind) else { return (otherNames[kind] ?? []).contains { holds(words, $0) } }
        return kind != .note && !found.isDisjoint(with: [.document, .file])
            || ((otherNames[kind] ?? []) + [["pagina"], ["page"]]).contains { holds(words, $0) }
    }

    /// What menus and pages call an item, besides the words it is asked for with (`NewItemRequest.items`).
    private static let otherNames: [NewItemKind: [[String]]] = [
        .document: [["doc"]],
        .spreadsheet: [["pasta", "de", "trabalho"], ["folha", "de", "calculo"], ["workbook"]],
    ]

    /// A word that says an item is new and not which.
    static func isPlain(_ word: String) -> Bool {
        NewItemRequest.creatingVerbs.contains(word) || NewItemRequest.articles.contains(word) || NewItemRequest.newWords.contains(word)
            || NewItemRequest.blankWords.contains { $0.contains(word) } || word == "item"
    }

    private static func holds(_ words: [String], _ phrase: [String]) -> Bool {
        words.indices.contains { NewItemRequest.words(words, at: $0, are: phrase) }
    }

    // MARK: - The words of a request

    /// What is made in a place said by what it keeps: "nas notas", "no bloco de notas", "in my notes". "Na nota" is the one
    /// there is. `name`: normalized.
    public static func kind(keptIn name: String, on system: HostSystem = .current) -> NewItemKind? {
        places.contains(name) || system == .windows && windowsPlaces.contains(name) ? .note : nil
    }

    private static let places: Set<String> = [
        "notas", "bloco de notas", "app de notas", "aplicativo de notas", "notes", "notes app",
    ]

    private static let windowsPlaces: Set<String> = [
        "notas autoadesivas", "sticky notes",
    ]

    /// Whether `text` asks for an e-mail, and not for any message.
    public static func asksForMail(_ text: String) -> Bool {
        !Set(TextNormalizer.words(TextNormalizer.normalize(text))).isDisjoint(with: ["mail", "email"])
    }

    /// "teste.txt": the name of a file to be saved, which is not what opens a text.
    public static func isAFileName(_ title: String) -> Bool {
        title.range(of: #"\p{L}*\.[A-Za-z][A-Za-z0-9]{1,4}(?=[.!?]?($|\s))"#, options: .regularExpression) != nil
    }
}

/// The button of a page that makes a new item of a kind: "Nova nota", "Criar documento", "New page".
///
/// Read by its label, never by the site. All of the label has to be made of the words below, so that nothing a page writes
/// there says anything else to whoever reads it.
public enum NewItemButton {
    /// Whether the button called `label` makes an item of `kind`. `isMail`: the message asked for is an e-mail, and the page
    /// is one of e-mail, where "Escrever" is enough.
    public static func makes(_ kind: NewItemKind, label: String, isMail: Bool = false) -> Bool {
        guard ItemApplications.kinds.contains(kind) || kind == .message && isMail else { return false }
        let words = TextNormalizer.words(TextNormalizer.normalize(label))
        guard !words.isEmpty, words.count <= 7 else { return false }
        if isMail, kind == .message, words.count == 1, composing.contains(words[0]) { return true }
        let verbs = NewItemRequest.creatingVerbs.union(composing).union(["take"])
        // "Adicionar página" is one more sheet of the document already open.
        let adds = !Set(words).isDisjoint(with: ["adiciona", "adicione", "adicionar", "add"])
        guard ItemApplications.names(kind, in: words), !adds || !NewItemKind.kinds(in: words).isEmpty else { return false }
        var saysNew = false
        var index = 0
        while index < words.count {
            let word = words[index]
            if verbs.contains(word) || NewItemRequest.newWords.contains(word) {
                saysNew = true
            } else if let blank = NewItemRequest.blankWords.first(where: { NewItemRequest.words(words, at: index, are: $0) }) {
                saysNew = true
                index += blank.count
                continue
            } else if !isAllowed(word) {
                return false
            }
            index += 1
        }
        return saysNew
    }

    private static let composing: Set<String> = ["escrever", "escreva", "redigir", "redija", "compor", "compose", "write", "iniciar", "start"]

    /// The names of the items, what goes with them, and the keys some buttons write after their name.
    private static func isAllowed(_ word: String) -> Bool {
        named.contains(word) || NewItemRequest.articles.contains(word) || word.count == 1
            || ["de", "do", "of", "texto", "text", "rapida", "rapido", "quick", "ctrl", "cmd", "command", "shift", "alt", "option"].contains(word)
    }

    private static let named: Set<String> = Set(NewItemRequest.items.filter { $0.item != .window && $0.item != .tab }.flatMap(\.words))
        .union(["pagina", "page", "doc", "pasta", "trabalho", "folha", "calculo", "workbook"])
}
