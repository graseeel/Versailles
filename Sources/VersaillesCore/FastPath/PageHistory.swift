import Foundation

/// "Volta a página", "volta uma página", "go back a page": the page before, where pages have one, a browser or the file manager.
/// In a document the same words are about its pages, so there, and where nobody knows what is in front, they go on as they were.
/// "Volta" and "avança" alone are not read here, nor "volta à página 12" or "volta à página do João", which name one.
enum PageHistory {
    private static let back: Set<String> = ["volta", "volte"], ahead: Set<String> = ["avanca", "avance"]
    private static let one: Set<[String]> = [["a", "pagina"], ["uma", "pagina"], ["1", "pagina"], ["a", "page"], ["one", "page"], ["1", "page"]]

    /// Command-[ or Command-], when `words` are, whole, one page back or ahead.
    static func step(_ words: [String]) -> Action? {
        let words = MediaCommands.trimmingSoftTail(words)
        guard words.count > 2 else { return nil }
        let isEnglish = words[0] == "go"
        guard one.contains(Array(words.dropFirst(isEnglish ? 2 : 1))), isEnglish == (words.last == "page") else { return nil }
        let isBack = isEnglish ? words[1] == "back" : back.contains(words[0])
        guard isBack || (isEnglish ? words[1] == "forward" : ahead.contains(words[0])) else { return nil }
        return (try? KeyCombo(key: isBack ? "left-bracket" : "right-bracket", modifiers: [.command])).map(Action.press)
    }

    /// Whether `front` goes back by page. `screen`: what is seen of it, when it was read; a document open in a browser has
    /// pages of its own.
    static func isKept(by front: String?, showing screen: AccessibilitySnapshot?) -> Bool {
        guard let front, front == CommandGrammar.fileManagerBundleID || KnownApplications.isBrowser(front) else { return false }
        return screen.map(PageName.isADocument) != true
    }
}
