import Foundation
import VersaillesCore
import VersaillesPlatform

/// The applications that are open, the one used last first. Asked of the system alone: nothing of what they show is read.
public protocol OpenApplicationsListing: Sendable {
    func openApplications() async -> [AppRef]
}

public enum OpenApplicationsOrder {
    /// `running`, each by its window nearest to the front, which tells the one used last. Those with no window on the screen come after.
    public static func lastUsedFirst(_ running: [AppRef], windowOwners: [Int32]) -> [AppRef] {
        let place = Dictionary(windowOwners.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        return running.enumerated().sorted { (place[$0.element.pid] ?? .max, $0.offset) < (place[$1.element.pid] ?? .max, $1.offset) }.map(\.element)
    }
}

/// Which application makes a new item that the one in front does not. "Cria uma nota" said over a browser goes to the
/// application for notes by the same steps as "abre as Notas e cria uma nota", and no model is asked which.
struct NewItemPlace: Sendable {
    /// The longest that all the applications already open are asked about, together.
    static let readingLimit: Duration = .milliseconds(150)

    var resolver: (any FastPathApplicationResolving)?
    var listing: (any OpenApplicationsListing)?
    var probe: (any NewItemMenuProbing)?
    var timeSource: TextModelWaitClock
    /// Whose applications make the item: the identifiers of the Mac, or the executables of Windows.
    var system: HostSystem = .current

    /// One already open that makes `kind`, the one used last first; else the first installed of the table. Nil when there is
    /// none. `front` is the one that does not. `titles`: how the menus read so far call their new item, by process; they come
    /// back with the ones read here.
    func choose(
        _ kind: NewItemKind, isMail: Bool = false, besides front: AppRef, knowing titles: [Int32: String] = [:]
    ) async -> (application: FastPathApplication?, titles: [Int32: String]) {
        var titles = titles
        guard kind != .message else {
            // An e-mail is written in the application the person chose for it. When that is a browser, its shortcut makes windows.
            guard isMail, let mail = resolver?.defaultMailApplication(), !ItemApplications.makesNone(mail.bundleID),
                  mail.bundleID.caseInsensitiveCompare(front.bundleID ?? "") != .orderedSame else { return (nil, titles) }
            return (mail, titles)
        }
        guard ItemApplications.kinds.contains(kind) else { return (nil, titles) }
        let limit = timeSource.now().advanced(by: Self.readingLimit)
        for app in await listing?.openApplications() ?? [] {
            guard let bundleID = app.bundleID, !SessionCoordinator.sameApplication(app, front), !AgentProcessIdentity().matches(app),
                  !ItemApplications.makesNone(bundleID) else { continue }
            let known = ItemApplications.kinds(madeBy: bundleID, on: system)
            if known.isEmpty {
                if titles[app.pid] == nil, let probe {
                    let left = timeSource.now().duration(to: limit)
                    // Out of time, one of the table may still come after this one, and nobody has to be asked about it.
                    guard left > .zero else { continue }
                    if let title = await probe.commandNMenuItemTitle(in: app, timeout: left) { titles[app.pid] = title }
                }
                guard let title = titles[app.pid], ItemApplications.menuItem(title, names: kind) else { continue }
            } else if !known.contains(kind) {
                continue
            }
            // By its name in the catalog, as the step that opens it needs.
            if let installed = resolver?.resolveExactApplication(named: bundleID) { return (installed, titles) }
        }
        return (ItemApplications.makers(of: kind, on: system).lazy.compactMap { resolver?.resolveExactApplication(named: $0) }.first, titles)
    }

    // MARK: - The page in front

    /// What makes a new item of `kind` in the page in front, in sight, by how it is called ("Nova nota") and never by the site: its button,
    /// or else the text box or the item of a list where one begins. Of the words the closed list of `NewItemButton` knows: whatever a page
    /// writes, nothing else reaches the model.
    static func maker(of kind: NewItemKind, isMail: Bool, on snapshot: AccessibilitySnapshot) -> (what: String, name: String)? {
        let elements = snapshot.elements, holders = ItemButtonFinder.holders(of: elements)
        guard let area = ItemButtonFinder.visibleArea(elements, holders) else { return nil }
        let readsMail = isMail && isOfMail(snapshot)
        var beginning: (what: String, name: String)?
        for (index, element) in elements.enumerated() where element.isEnabled {
            guard let frame = element.frame, area.contains(frame.center) else { continue }
            let chain = ItemButtonFinder.chain(from: index, holders)
            guard chain.contains(where: { elements[$0].rawRole == "AXWebArea" }), let what = Self.what(element, in: chain.prefix(2).map { elements[$0].role }),
                  what == "button" || beginning == nil && kind != .message else { continue }
            let names = [element.label, element.title].compactMap { $0 }.filter { !$0.isEmpty }
            // What an empty box says, and what a plain text is; never what somebody typed.
            let other = what == "text box" ? element.placeholder : element.role == .staticText ? element.value : names.isEmpty ? element.help : nil
            guard let name = (names + [other].compactMap { $0 }).first(where: { NewItemButton.makes(kind, label: $0, isMail: readsMail) }) else { continue }
            let made = (what: what, name: TextNormalizer.words(TextNormalizer.normalize(name)).joined(separator: " "))
            if what == "button" { return made }
            beginning = made
        }
        return beginning
    }

    /// How the model is told what `element` is; nil for the rest of a page. `holders`: the two it is directly in.
    private static func what(_ element: ScreenElement, in holders: [ElementRole]) -> String? {
        if ItemButtonFinder.pressed.contains(element.role) { return "button" }
        if [.textField, .textArea, .comboBox].contains(element.role) { return "text box" }
        // Some pages show an item of a list as a plain text in it.
        return ([element.role] + holders).contains { [.row, .cell].contains($0) } || holders.contains(.list) ? "list item" : nil
    }

    /// "Escrever" is of an e-mail only where e-mails are read.
    private static func isOfMail(_ snapshot: AccessibilitySnapshot) -> Bool {
        let named = [snapshot.windowTitle] + snapshot.elements.flatMap { [$0.label, $0.title] }
        return named.contains { name in
            let words = name.map { TextNormalizer.words(TextNormalizer.normalize($0)) } ?? []
            return words.first == "inbox" || words.starts(with: ["caixa", "de", "entrada"])
        }
    }

    // MARK: - What the new item holds

    /// Whether a field holds `text` and nothing else, which this request typed there. An editor may tell the length alone of what it
    /// holds, and may have corrected a word: a few letters more or less are still the same text.
    static func holds(_ value: String?, only text: String) -> Bool {
        guard let value else { return false }
        func bare(_ string: String) -> String { TextNormalizer.normalize(string).trimmingCharacters(in: .whitespacesAndNewlines) }
        if bare(value) == bare(text) { return true }
        return (-3...3).contains { more in
            text.count + more > 0 && value == ObservationValuePolicy.hiddenValueMarker(for: String(repeating: " ", count: text.count + more))
        }
    }

    // MARK: - What the model is told

    /// The page in front makes it: it is done there, and no application is opened over it. `button` is in the closed words of
    /// `maker(of:isMail:on:)`, and so is `what` it is.
    static func pageNote(kind: NewItemKind, button: String, what: String = "button") -> String {
        """
        App fact (from Versailles, not from the screen): the page in front makes a new \(kind.rawValue) itself, with its \(what) "\(button)". \
        Do the request here: press that \(what), then write in the new item it opens, never in one that was already open. \
        Do not open another application for it.
        """
    }

    /// The page in front speaks of such items (`ItemApplications.areSpokenOf`): whether it makes one is for who sees it. `maker`: the
    /// application that does.
    static func pageMayNote(kind: NewItemKind, maker: String?, on system: HostSystem = .current) -> String {
        let newItem = system == .windows ? "ctrl+n" : "cmd+n"
        let fact = """
        App fact (from Versailles, not from the screen): the page in front may make a new \(kind.rawValue) itself. If it does, do the request here, \
        in a new one, never in one already open, and open no other application for it.
        """
        guard let maker else { return fact }
        return fact + " " + """
        If it does not, "\(shown(maker))" is installed and makes it: open it, make a new one there with \(newItem) and do the request in that one.
        """
    }

    /// A message with no place said: only the person knows where they talk to somebody.
    static func messageNote(application: String) -> String {
        """
        App fact (from Versailles, not from the screen): the app in front, "\(shown(application))", makes no message with its new-item command. \
        Write it in the app or site the request names, opening it first, or in the one on the screen when it is for messages. \
        If neither says where, ask it with ask "QUESTION".
        """
    }

    /// The name of an application as a note may quote it: redacted, on one line.
    static func shown(_ application: String) -> String {
        PrivacyRedactor().redactText(application).text
            .components(separatedBy: .newlines).joined(separator: " ")
            .replacingOccurrences(of: "\"", with: "'")
            .trimmingCharacters(in: .whitespaces)
    }
}

extension ActionStep {
    /// The rationale of the opening that a new item needs and the person did not say.
    static let itemPlaceRationale = "newItemPlace"
}

extension SpokenMessages {
    /// What the pill says while the application for a new item opens.
    static func openingForItem(_ name: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        guard isPortuguese(preferredLanguages) else { return "Opening \(name)…" }
        return TextNormalizer.normalize(name) == "notas" ? "Abrindo as \(name)…" : "Abrindo o \(name)…"
    }

    /// The new item did not show up empty, with the cursor in it: nothing was typed. `hasText`: what was to be written comes next.
    static func newItemNotOpened(
        _ kind: NewItemKind, hasText: Bool, preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        guard isPortuguese(preferredLanguages) else {
            let item = switch kind {
            case .note: "note"
            case .document: "document"
            case .file: "file"
            default: "item"
            }
            return hasText ? "The new \(item) didn't open. Here is the text:" : "The new \(item) didn't open, so I wrote nothing."
        }
        let item = kind == .note ? "A nota nova" : kind == .document ? "O documento novo" : kind == .file ? "O arquivo novo" : "O item novo"
        return item + (hasText ? " não abriu. Aqui está o texto:" : " não abriu, então não escrevi nada.")
    }

    /// The application opened for the item never came forward, with its text already written.
    static func applicationNotOpened(_ name: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "O app \(name) não abriu a tempo. Aqui está o texto:"
            : "\(name) did not open in time. Here is the text:"
    }

    /// After the words that say what went wrong, before a text that was typed nowhere.
    static func hereIsTheText(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Aqui está o texto:" : "Here is the text:"
    }

    /// Another application came to the front before the text was typed, or with only its beginning there (`hasWritten`).
    static func anotherApplicationInFront(hasWritten: Bool = false, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        guard isPortuguese(preferredLanguages) else {
            return hasWritten ? "Another app came to the front, so I stopped writing. The text is not complete."
                : "Another app came to the front, so I stopped and wrote nothing."
        }
        return hasWritten ? "Outro app veio para a frente, então parei de escrever. O texto ficou pela metade."
            : "Outro app veio para a frente, então parei e não escrevi nada."
    }
}
