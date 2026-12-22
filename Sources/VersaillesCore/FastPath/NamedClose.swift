import Foundation

/// "Fecha o <name>": what the name may be, for whoever has the screen to find it. Nothing but that is ever closed.
public struct NamedClose: Hashable, Sendable, Codable {
    public struct Application: Hashable, Sendable, Codable {
        public var name: String
        public var isRunning: Bool
    }

    /// As normalized words.
    public var words: [String]
    /// The home page of the site of that name, by the table or the browser's history.
    public var site: URL?
    /// The installed app of that name.
    public var application: Application?
    /// The words name something for sure: a known site, an installed app, or a name written with a capital. A common noun
    /// ("o carrinho") may be a thing drawn on the page, which only the models can look for.
    public var isName: Bool

    public var name: String { words.joined(separator: " ") }

    /// `ActionStep.rationale` of closing what was found by its name and is confirmed in front. Only the local path writes
    /// it, and the gate takes it only from there.
    public static let rationale = "versailles.close-by-name"
    /// The same, of what the reading already showed in front: the close waits until a new reading still shows it there.
    public static let inFrontRationale = "versailles.close-by-name-in-front"
}

extension CommandGrammar {
    /// The close `rest` asks for, when it can be a name and there is a screen, or a known site, to look for it.
    /// Nil leaves the words as they were read before.
    func namedClose(_ rest: [String], application: FastPathApplication?, original: String?,
                    snapshot: AccessibilitySnapshot?) -> NamedClose? {
        guard (1...4).contains(rest.count), let head = rest.first,
              !Self.nonApplicationHeads.contains(head), !Self.positionWords.contains(head),
              !rest.contains(where: Self.neverInAName.contains), !rest.allSatisfy({ $0.allSatisfy(\.isNumber) }),
              CalledByName.opensWithAnOrder("fecha " + rest.joined(separator: " ")) else { return nil }
        let site = tabSite(rest)
        let isRunning = application.flatMap { appResolver?.isApplicationRunning(bundleID: $0.bundleID) }
        if let application {
            guard let isRunning else { return nil }
            // The app in front is what its name means, whatever the page says.
            if snapshot?.app.bundleID == application.bundleID { return nil }
            // A running app is closed as before, unless a page of that name is the one in front.
            if site == nil || snapshot != nil {
                let isPage = snapshot.map { PageName.isInFront(rest, site: site, on: $0) } ?? false
                let mayBeATab = !isRunning && snapshot.map { KnownApplications.isBrowser($0.app.bundleID) } == true
                guard isPage || mayBeATab else { return nil }
            }
        }
        guard snapshot != nil || site != nil else { return nil }
        let isWritten = original.map { text in
            text.split(whereSeparator: \.isWhitespace).contains { word in
                word.first?.isUppercase == true && rest.contains(TextNormalizer.normalize(CommandGrammar.trimmedObject(String(word))))
            }
        } ?? false
        return NamedClose(
            words: rest, site: site,
            application: application.map { .init(name: $0.displayName, isRunning: isRunning == true) },
            isName: site != nil || application != nil || isWritten)
    }

    /// Words of a sentence or of a question ("fecha que horas"), or for several things or one pointed at, never of a name.
    private static let neverInAName: Set<String> = [
        "que", "qual", "quais", "quando", "quem", "onde", "como", "quanto", "quanta", "porque", "horas", "hora", "e", "and",
        "se", "depois", "then", "what", "which", "when", "who", "where", "how", "why", "if", "time",
        "todo", "todos", "toda", "todas", "tudo", "all", "every", "everything", "outro", "outros", "outra", "outras", "other", "others",
        "menos", "exceto", "except", "ele", "ela", "eles", "elas", "it", "them", "logo", "rapido", "ja", "abas", "tabs", "janelas", "windows",
    ]
}
