import Foundation
import VersaillesCore

/// The model's answers that only waited, one after another in a request. Waiting is no plan: twice in a row on a screen that
/// brings nothing to go on with, there is no third. What is still coming (a page loading, a download, a request that says to
/// wait) gets the time it always had.
struct WaitingAnswers {
    /// With nothing coming.
    static let limit = 2
    /// With something coming: on a screen that stays exactly as it is, and in all.
    static let limitUnchanged = 3
    static let limitInAll = 6

    private(set) var inARow = 0
    private var idle = 0
    private var unchanged = 0
    /// What the request already showed. A player's buttons come and go with the pointer: back again, they are nothing new.
    private var seen: Set<String> = []
    private let asksToWait: Bool

    init(request: String) {
        let words = Set(TextNormalizer.words(TextNormalizer.normalize(request)))
        asksToWait = !words.isDisjoint(with: [
            "espera", "espere", "esperar", "aguarda", "aguarde", "quando", "enquanto", "ate", "assim", "terminar", "acabar", "wait", "until", "when",
            "once", "finishes", "done",
        ])
    }

    /// The model is about to answer on `screen`, or a step changed it.
    mutating func see(_ screen: AccessibilitySnapshot?) {
        if let screen { seen.formUnion(Self.names(on: screen)) }
    }

    /// The answer did something else than wait.
    mutating func acted() { (inARow, idle, unchanged) = (0, 0, 0) }

    /// The answer, given on `before`, only waited, and left the screen as `after`. True when there is no other one.
    mutating func waited(before: AccessibilitySnapshot?, after: AccessibilitySnapshot?) -> Bool {
        inARow += 1
        unchanged = before?.elements == after?.elements ? unchanged + 1 : 0
        see(before)
        let bringsSomething = after.map { !Self.names(on: $0).subtracting(seen).isEmpty } ?? false
        see(after)
        let isComing = asksToWait || after.map { Self.isLoading($0, since: before) } ?? false
        idle = bringsSomething || isComing ? 0 : idle + 1
        return idle >= Self.limit || unchanged >= Self.limitUnchanged || inARow >= Self.limitInAll
    }

    /// The last answer waited for nothing: the screen is the same, and nothing on it says that something is coming.
    var wasForNothing: Bool { idle > 0 && unchanged > 0 }

    /// What there is on `screen` to act on or to read, without its numbers: a clock and the time of a video only tick.
    private static func names(on screen: AccessibilitySnapshot) -> Set<String> {
        Set(screen.elements.compactMap { element in
            guard element.role.isControl || element.role == .staticText || element.role == .image,
                  let name = text(of: element)?.filter({ !$0.isNumber }), name.contains(where: \.isLetter) else { return nil }
            return element.role.rawValue + " " + name
        })
    }

    private static func text(of element: ScreenElement) -> String? { texts(of: element).first }

    private static func texts(of element: ScreenElement) -> [String] {
        [element.title, element.label, element.role == .staticText ? element.value : nil].compactMap { $0 }.filter { !$0.isEmpty }
    }

    /// Whether `screen` shows that something is still on its way: a progress indicator, a browser that offers to stop loading,
    /// words that say so, an amount that grew, or a page with nothing in it yet.
    static func isLoading(_ screen: AccessibilitySnapshot, since before: AccessibilitySnapshot?) -> Bool {
        let earlier = Set(before?.elements.flatMap(texts) ?? [])
        var pageIsEmpty = true
        let page = screen.elements.first { $0.rawRole == "AXWebArea" }?.frame
        for element in screen.elements {
            if ["AXProgressIndicator", "AXBusyIndicator"].contains(element.rawRole) { return true }
            guard let text = text(of: element) else { continue }
            if let page, element.role.isControl || element.role == .staticText, element.frame.map({ page.contains($0.center) }) == true {
                pageIsEmpty = false
            }
            guard text.count <= 80 else { continue }
            let words = TextNormalizer.words(TextNormalizer.normalize(text))
            if element.role == .staticText || element.role == .button, !loadingWords.isDisjoint(with: words) || saysItIsAtWork(text, words) {
                return true
            }
            // Under a name, "Progresso", the amount is the value.
            if element.role == .staticText, texts(of: element).contains(where: { !earlier.contains($0) && isAmount($0) }) { return true }
        }
        return page != nil && pageIsEmpty
    }

    private static func isAmount(_ text: String) -> Bool {
        guard text.count <= 80, text.contains(where: \.isNumber) else { return false }
        return text.contains("%") || !Set(["kb", "mb", "gb"]).isDisjoint(with: TextNormalizer.words(TextNormalizer.normalize(text)))
    }

    /// "Verificando sua conta", "Exporting…", "Please wait", "Só um momento": a few words that say what is being done, or ask for time.
    /// Not "Salvar…", which is a button to press, nor "Trending" and "Seguindo".
    private static func saysItIsAtWork(_ text: String, _ words: [String]) -> Bool {
        guard let first = words.first, words.count <= 6 else { return false }
        if !words.filter({ ["wait", "momento", "moment", "instante"].contains($0) }).isEmpty { return true }
        guard first.count >= 6 else { return false }
        let isDoing = ["ando", "endo", "indo"].contains { first.hasSuffix($0) } && !notDoing.contains(first)
        if isDoing || works.contains(first) { return true }
        return first.hasSuffix("ing") && ["…", "..."].contains { text.hasSuffix($0) }
    }

    /// Words that only look like it, and what a player or a profile says of itself.
    private static let notDoing: Set<String> = [
        "quando", "comando", "fernando", "orlando", "dividendo", "contrabando", "seguindo", "tocando", "reproduzindo", "assistindo", "ouvindo",
    ]
    private static let works: Set<String> = [
        "verifying", "checking", "exporting", "importing", "signing", "logging", "saving", "generating", "preparing", "connecting", "syncing",
        "searching", "creating", "rendering", "converting", "updating", "thinking", "redirecting", "sending", "analyzing", "opening",
    ]
    private static let loadingWords: Set<String> = [
        "carregando", "carregamento", "baixando", "enviando", "processando", "instalando", "aguarde", "loading", "downloading", "uploading",
        "processing", "installing", "buffering",
    ]
}
