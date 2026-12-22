import Foundation
import VersaillesCore

/// Where the place the decision model pointed at becomes a click, if it does.
///
/// A box question always gets a box back, also when what the person asked for is not on the screen: with nothing
/// else asked, any request became a click on something (field test, 21/12/2026: a request to open a site was about
/// to click a folder). So the same call also asks whether the target is in view (`target_visible`), and what is
/// already known here is read before the click: the words of the known element under the point.
///
/// The words decide how sure the model has to be. "Enviar" is a right name for a button that says "Send", so words
/// that have nothing of the request do not forbid the click, they ask for more certainty; so does a place with no
/// known text (an image, a canvas). They also catch a box that is one row off in a list, which `target_visible`
/// cannot: the element with the asked name, right beside the box, is the one clicked.
///
/// A refusal is never a question to the person: the request goes to the planner, with the screen.
///
/// The limits were chosen with `bench/TargetVisibleBench` (Jev 1.16.0, 21/12/2026): on 36 pairs of request and screen,
/// `target_visible` was 0.74 or more with the target in view and 0.09 or less without it, but for one ("fecha X" with
/// X in front, 0.76), which `namesTheApplication` settles.
public struct TargetClickCheck: Hashable, Sendable {
    /// Smallest `target_visible` probability when the element under the point carries the request's words.
    public var minimumVisible: Double
    /// The same, when nothing known there has words.
    public var minimumVisibleWithoutText: Double
    /// The same, when the element there says something else and nothing known on the screen carries the asked name.
    public var minimumVisibleAgainstText: Double
    /// Smallest confidence of the box, for a model that gives one.
    public var minimumBoxConfidence: Double

    public init(
        minimumVisible: Double = 0.5,
        minimumVisibleWithoutText: Double = 0.8,
        minimumVisibleAgainstText: Double = 0.85,
        minimumBoxConfidence: Double = 0.3
    ) {
        self.minimumVisible = minimumVisible
        self.minimumVisibleWithoutText = minimumVisibleWithoutText
        self.minimumVisibleAgainstText = minimumVisibleAgainstText
        self.minimumBoxConfidence = minimumBoxConfidence
    }

    /// The point to click for this request, or nil when it must not be clicked.
    ///
    /// `visible` is nil when the model did not answer the question: no click then.
    public func clickPoint(
        for requestText: String, at point: Point, visible: Double?, boxConfidence: Double?,
        on snapshot: AccessibilitySnapshot?
    ) -> Point? {
        guard let visible, visible.isFinite, visible >= minimumVisible else { return nil }
        if let boxConfidence, !(boxConfidence >= minimumBoxConfidence) { return nil }
        let evidence = Self.textEvidence(for: requestText, at: point, on: snapshot)
        // "Fecha X" with X in front: what is named is the application, and nothing in its window is it, unless
        // something there has the same name (a folder "X" in X), and then only when the model is sure.
        if Self.namesTheApplication(requestText, on: snapshot) {
            return evidence == .agrees && visible >= minimumVisibleWithoutText ? point : nil
        }
        if evidence == .agrees { return point }
        let named = Self.elementsNamed(in: requestText, on: snapshot)
        if let beside = Self.onlyOne(of: named, beside: point) { return beside }
        switch evidence {
        case .agrees: return point
        case .silent: return visible >= minimumVisibleWithoutText ? point : nil
        // What was asked for is known to be elsewhere: this is not it.
        case .contradicts: return named.isEmpty && visible >= minimumVisibleAgainstText ? point : nil
        }
    }

    // MARK: - The words on the screen

    /// What the known element under the point says about the request.
    public enum TextEvidence: String, Hashable, Sendable {
        /// It carries a word of the request.
        case agrees
        /// It has words, the request names something, and they share nothing.
        case contradicts
        /// Nothing known there has words, or the request names nothing.
        case silent
    }

    /// Compares the words of the request with those of the known elements under `point`.
    public static func textEvidence(
        for requestText: String, at point: Point, on snapshot: AccessibilitySnapshot?
    ) -> TextEvidence {
        guard let snapshot else { return .silent }
        let asked = namingWords(of: requestText)
        guard !asked.isEmpty else { return .silent }
        let under = snapshot.elements.compactMap { element -> (area: Double, words: [String])? in
            guard let frame = element.frame, frame.contains(point) else { return nil }
            let words = nameWords(of: element)
            return words.isEmpty ? nil : (frame.size.width * frame.size.height, words)
        }
        guard let smallest = under.map(\.area).min() else { return .silent }
        // The control and the caption drawn inside it are one thing; what merely lies behind them is not.
        let words = under.filter { $0.area <= smallest * sameThingAreaRatio }.flatMap(\.words)
        return asked.contains { isSaid($0, in: words) } ? .agrees : .contradicts
    }

    private static let sameThingAreaRatio = 6.0

    /// Whether all the request names is the application in front.
    static func namesTheApplication(_ requestText: String, on snapshot: AccessibilitySnapshot?) -> Bool {
        guard let snapshot else { return false }
        let asked = namingWords(of: requestText)
        let name = TextNormalizer.words(TextNormalizer.normalize(snapshot.app.name))
        return !asked.isEmpty && asked.allSatisfy { isSaid($0, in: name) }
    }

    /// The known elements with the asked name: one says all the words of the other.
    static func elementsNamed(in requestText: String, on snapshot: AccessibilitySnapshot?) -> [Rect] {
        let asked = namingWords(of: requestText)
        guard let snapshot, !asked.isEmpty else { return [] }
        return snapshot.elements.compactMap { element in
            guard let frame = element.frame, element.isEnabled else { return nil }
            let name = nameWords(of: element).filter { !commandWords.contains($0) }
            guard !name.isEmpty else { return nil }
            let isNamed = asked.allSatisfy { isSaid($0, in: name) } || name.allSatisfy { isSaid($0, in: asked) }
            return isNamed ? frame : nil
        }
    }

    /// The middle of the one element among `frames`, when it is right beside the point: a box one row off. Two things
    /// with the name, or one far from where the model looked, are for the planner to tell.
    private static func onlyOne(of frames: [Rect], beside point: Point) -> Point? {
        guard let smallest = frames.min(by: { $0.size.width * $0.size.height < $1.size.width * $1.size.height }) else { return nil }
        // A control and its own caption count as one.
        guard frames.allSatisfy({ $0.contains(smallest.center) }) else { return nil }
        let gapX = max(smallest.minX - point.x, point.x - smallest.maxX, 0)
        let gapY = max(smallest.minY - point.y, point.y - smallest.maxY, 0)
        return max(gapX, gapY) <= smallest.size.height * besideHeights ? smallest.center : nil
    }

    private static let besideHeights = 1.5

    private static func nameWords(of element: ScreenElement) -> [String] {
        guard carriesItsOwnName(element.role) else { return [] }
        let texts = [element.label, element.title, element.placeholder, element.role == .staticText ? element.value : nil]
        return texts.compactMap { $0 }.flatMap { TextNormalizer.words(TextNormalizer.normalize($0)) }
    }

    private static func isSaid(_ word: String, in words: [String]) -> Bool {
        words.contains { isSameWord(word, $0) }
    }

    /// A window, a group or a page is behind everything, and a picture has things drawn in it that its name does not
    /// tell (a player's own controls): their names say nothing about the place.
    private static func carriesItsOwnName(_ role: ElementRole) -> Bool {
        switch role {
        case .window, .group, .toolbar, .scrollArea, .list, .menuBar, .menu, .image, .other: false
        default: true
        }
    }

    /// The words of the request that can name a thing on the screen.
    static func namingWords(of requestText: String) -> [String] {
        TextNormalizer.words(TextNormalizer.normalize(requestText)).filter { !commandWords.contains($0) }
    }

    /// The same word in another form: "receita" and "receitas", "arquivar" and "arquive".
    static func isSameWord(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        let shared = zip(lhs, rhs).prefix { $0 == $1 }.count
        return shared >= 4 && Double(shared) >= 0.7 * Double(max(lhs.count, rhs.count))
    }

    /// Words that say what to do or what kind of control it is, never which one (normalized). One missing here only
    /// asks for more certainty from the model; one too many makes the words silent.
    private static let commandWords: Set<String> = [
        // Pointing, opening, going and closing.
        "clica", "clique", "clicar", "aperta", "aperte", "apertar", "toca", "toque", "tocar", "pressiona", "pressione",
        "seleciona", "selecione", "selecionar", "escolhe", "escolha", "marca", "marque", "abre", "abra", "abrir", "entra",
        "entre", "entrar", "vai", "va", "ir", "volta", "volte", "voltar", "muda", "mude", "troca", "troque", "mostra",
        "mostre", "fecha", "feche", "fechar", "click", "press", "tap", "hit", "select", "choose", "open", "go", "switch",
        "show", "close", "back",
        // Articles, prepositions, pronouns and courtesy.
        "o", "a", "os", "as", "um", "uma", "de", "do", "da", "dos", "das", "em", "no", "na", "nos", "nas", "para", "pra",
        "pro", "ao", "e", "com", "por", "esse", "essa", "este", "esta", "isso", "isto", "aquele", "aquela", "ali", "aqui",
        "ai", "la", "que", "me", "favor", "versailles", "the", "an", "of", "on", "in", "to", "for", "at", "and", "this",
        "that", "it", "please", "with",
        // Kinds of control.
        "botao", "link", "aba", "guia", "pasta", "item", "opcao", "menu", "icone", "campo", "janela", "tela", "pagina",
        "site", "app", "aplicativo", "programa", "button", "tab", "folder", "option", "icon", "field", "window", "screen",
        "page", "website",
    ]
}
