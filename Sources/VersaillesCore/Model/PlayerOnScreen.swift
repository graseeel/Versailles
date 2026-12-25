import Foundation

/// The accessible name of a control as it is compared: Portuguese and English, with the key and the aside at its end left out.
public enum ControlName {
    /// Lower case, no accents, no key at the end (`ShortcutHint`), no aside, single spaces.
    public static func normalized(_ text: String) -> String { words(of: withoutAside(folded(text))) }

    /// The same with the aside kept: "reproduzir pago".
    public static func withoutKey(_ text: String) -> String { words(of: folded(text)) }

    /// The element's names, normalized: label and title, or its help text when both are empty.
    public static func all(of element: ScreenElement) -> [String] {
        let primary = [element.label, element.title].compactMap { $0.map(normalized) }.filter { !$0.isEmpty }
        if !primary.isEmpty { return primary }
        return [element.help].compactMap { $0.map(normalized) }.filter { !$0.isEmpty }
    }

    /// Whether any of `words` appears in one of `names` as a whole word or phrase.
    public static func mentions(_ words: [String], in names: [String]) -> Bool {
        names.contains { name in
            let padded = " \(name) "
            return words.contains { padded.contains(" \($0) ") }
        }
    }

    private static func folded(_ text: String) -> String {
        ShortcutHint.removed(from: text)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
    }

    private static func words(of text: String) -> String {
        text.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    /// Wider than what the safety gate does, on purpose: to find a button, whatever is in parentheses at the end is left out
    /// ("Play (opens in a new window)"). The gate reads the whole name and asks when the aside says more than a key.
    private static func withoutAside(_ text: String) -> String {
        var text = text
        while text.hasSuffix(")"), let open = text.lastIndex(of: "(") {
            text = String(text[..<open])
            while text.last?.isWhitespace == true { text.removeLast() }
        }
        return text
    }
}

/// Whether what is on screen is a player, for whoever acts on it and for whoever must not take its buttons for the page's.
public enum PlayerOnScreen {
    public static let pause: Set<String> = ["pausar", "pausa", "pause"]
    public static let play: Set<String> = ["reproduzir", "tocar", "play"]
    public static let progressWords: [String] = [
        "progresso", "progressao", "progress", "seek", "posicao", "position", "timeline", "linha do tempo", "reproducao",
        "playback", "scrubber", "tempo", "time", "duracao", "duration",
        // "Controle deslizante de busca": the Portuguese for a seek slider.
        "busca"
    ]
    public static let volumeWords: [String] = ["volume", "som", "sound", "mudo", "mute"]
    public static let windowButtonSubroles: Set<String> = [
        "AXFullScreenButton", "AXZoomButton", "AXCloseButton", "AXMinimizeButton"
    ]

    /// How sure the screen makes it that a player is there.
    public enum Presence: Equatable, Sendable {
        case none
        /// Only a surface with the shape of a video, or alone in full screen, which may be a picture: its controls have to show up first.
        case shapeOfOne
        case player
    }

    public static func presence(among elements: [ScreenElement]) -> Presence {
        if showsControls(elements) { return .player }
        guard let surface = surface(among: elements) else { return .none }
        return isNamedLikeOne(surface) ? .player : .shapeOfOne
    }

    /// Its play or pause button, or its progress bar, which stays when the buttons hide.
    public static func showsControls(_ elements: [ScreenElement]) -> Bool {
        !buttons(in: elements, named: pause.union(play)).isEmpty || elements.contains(where: isProgressBar)
    }

    /// Stricter than `presence`, so that a form is not taken for a player: a bar alone ("Tempo de entrega", "Session
    /// duration") is none. It takes play or pause, a video that says it is one, or a bar on something shaped like a video.
    public static func isPlainlyThere(among elements: [ScreenElement]) -> Bool {
        if !buttons(in: elements, named: pause.union(play)).isEmpty { return true }
        guard let surface = surface(among: elements) else { return false }
        if isNamedLikeOne(surface) { return true }
        guard let frame = surface.frame else { return false }
        let withItsFoot = Rect(x: frame.minX, y: frame.minY, width: frame.size.width, height: frame.size.height + barBelow)
        return elements.contains { isProgressBar($0) && $0.frame?.intersection(withItsFoot) != nil }
    }

    /// The bar of a video lies over its foot or right under it.
    private static let barBelow: Double = 60

    public static func isProgressBar(_ element: ScreenElement) -> Bool {
        element.role == .slider && ControlName.mentions(progressWords, in: ControlName.all(of: element))
            && !ControlName.mentions(volumeWords, in: ControlName.all(of: element))
    }

    /// Enabled buttons whose accessible name, once normalized, is exactly one of `names`.
    public static func buttons(in elements: [ScreenElement], named names: Set<String>) -> [ScreenElement] {
        elements.filter { element in
            guard element.role == .button || element.role == .checkbox, element.isEnabled,
                  !windowButtonSubroles.contains(element.subrole ?? "") else { return false }
            return ControlName.all(of: element).contains { names.contains($0) }
        }
    }

    public static func isNamedLikeOne(_ element: ScreenElement) -> Bool {
        ControlName.mentions(names, in: ControlName.all(of: element))
    }

    /// The largest passive surface named like a player and wide like one, or else the largest with the shape of a 16:9 video, or what is
    /// alone in full screen. What is scrolled out of the page takes up nothing of it.
    public static func surface(among elements: [ScreenElement]) -> ScreenElement? {
        func shape(_ element: ScreenElement) -> Double {
            guard let size = element.frame?.size, size.height > 0 else { return 0 }
            return size.width / size.height
        }
        let sights = [elements.first { $0.rawRole == "AXWebArea" }, elements.first { $0.rawRole == "AXWindow" }].compactMap { $0?.frame }
        func area(_ size: Size?) -> Double { size.map { $0.width * $0.height } ?? 0 }
        func isLess(_ one: ScreenElement, _ other: ScreenElement) -> Bool {
            func shown(_ element: ScreenElement) -> Double {
                area(sights.reduce(element.frame) { seen, sight in seen.flatMap { $0.intersection(sight) } }?.size)
            }
            return (shown(one), area(one.frame?.size)) < (shown(other), area(other.frame?.size))
        }
        let outside = around(thePageIn: elements)
        let surfaces = elements.indices.filter { index in
            guard [.group, .image, .other].contains(elements[index].role), elements[index].rawRole != "AXWebArea",
                  !outside.contains(index), let size = elements[index].frame?.size else { return false }
            return size.width >= minimumWidth && size.height >= minimumHeight
        }.map { elements[$0] }
        // A column or a whole page may carry "video" in its name too: a player is wider than it is tall.
        let named = surfaces.filter {
            (1.2...2.6).contains(shape($0)) && isNamedLikeOne($0)
        }
        if let player = named.max(by: isLess) { return player }
        func largest(of surfaces: [ScreenElement]) -> ScreenElement? {
            surfaces.filter { (1.70...1.85).contains(shape($0)) }.max(by: isLess)
        }
        guard let found = largest(of: surfaces) else { return alone(among: elements) }
        guard let page = elements.first(where: { $0.rawRole == "AXWebArea" })?.frame, found.frame.map({ fills($0, page) }) == true else { return found }
        // As large as the page: a video that fills it has its bar along its own foot, and a box that holds the page a smaller one in it.
        let bars = elements.filter(isProgressBar).compactMap(\.frame)
        func hasItsBar(_ element: ScreenElement) -> Bool {
            guard let frame = element.frame else { return false }
            return bars.contains { abs($0.center.y - frame.maxY) <= barBelow && $0.center.x > frame.minX && $0.center.x < frame.maxX && $0.size.width >= frame.size.width / 2 }
        }
        if hasItsBar(found) { return found }
        let smaller = surfaces.filter { $0.frame.map { fills($0, page) } != true }
        return smaller.filter(hasItsBar).min(by: isLess) ?? largest(of: smaller) ?? (bars.isEmpty ? found : nil)
    }

    /// The boxes a browser puts around its page, by their place in the tree. In a window of some sizes they have the shape of a video.
    private static func around(thePageIn elements: [ScreenElement]) -> Set<Int> {
        guard let page = elements.firstIndex(where: { $0.rawRole == "AXWebArea" }) else { return [] }
        var (holders, depth) = (Set<Int>(), elements[page].depth)
        for index in elements[..<page].indices.reversed() where elements[index].depth < depth {
            holders.insert(index)
            depth = elements[index].depth
        }
        return holders
    }

    /// The one thing a page in full screen shows. A video takes the shape of the screen there, with its black bars, and while its
    /// controls are hidden nothing says what it is: only that there is nothing else to see.
    public static func alone(among elements: [ScreenElement]) -> ScreenElement? {
        guard let start = elements.firstIndex(where: { $0.rawRole == "AXWebArea" }), let page = elements[start].frame,
              let window = elements.first(where: { $0.role == .window || $0.rawRole == "AXWindow" })?.frame, fills(page, window) else { return nil }
        let shown = elements[(start + 1)...].prefix { $0.depth > elements[start].depth }
        guard shown.allSatisfy(saysNothing) else { return nil }
        return shown.first { $0.frame.map { fills($0, page) } == true }
    }

    /// A box with nothing to read in it and nothing to press.
    public static func saysNothing(_ element: ScreenElement) -> Bool {
        [.group, .image, .other].contains(element.role) && element.value?.isEmpty != false && ControlName.all(of: element).isEmpty
    }

    private static func fills(_ inner: Rect, _ outer: Rect) -> Bool {
        guard let seen = inner.intersection(outer) else { return false }
        return seen.size.width >= outer.size.width * 0.97 && seen.size.height >= outer.size.height * 0.97
    }

    private static let names = [
        "video player", "player de video", "reprodutor de video", "media player", "reprodutor de midia", "player",
        "reprodutor", "video",
    ]
    private static let minimumWidth: Double = 320
    private static let minimumHeight: Double = 180
}
