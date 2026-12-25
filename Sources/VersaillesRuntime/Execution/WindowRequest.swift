import Foundation
import VersaillesCore

/// "Põe o Safari na esquerda", "Notes and Mail side by side", "esconde o Mail": what macOS does with windows by itself, read
/// from the words alone. No screen shows a control for it, so a model looking for one ends saying that it cannot.
///
/// What is named has to be an application of this Mac, or a window: "põe o texto na esquerda" and "put France on the map"
/// go on to whoever reads the screen.
enum WindowRequest {
    /// Each application comes to the front, and there macOS's own keys do the rest. Nil for any other request.
    static func actions(for request: String, front: AppRef?, applications: CitedApplicationFinder) -> [Action]? {
        #if os(Windows)
        // PORT: Windows has these on its own key (Win+Left, Win+Right), which `KeyCombo` cannot say. Control, fn and an arrow would only
        // move the cursor in a text, and Cmd+H open the history of a browser. The request stays the model's until they can be typed.
        return nil
        #else
        let words = Reader(request)
        guard words.mayBeAboutWindows,
              let orders = words.hides(applications) ?? words.standsSideBySide(applications) ?? words.places(applications) else { return nil }
        var front = front?.bundleID
        return orders.flatMap { order -> [Action] in
            guard let application = order.application, application.bundleID != front else { return [.press(order.keys)] }
            front = application.bundleID
            return [.openApplication(name: application.displayName), .press(order.keys)]
        }
        #endif
    }

    private struct Order {
        /// Nil: the window in front.
        var application: CitedApplication?
        var keys: KeyCombo
    }

    /// What the words name.
    private enum Subject {
        case front, application(CitedApplication)

        var application: CitedApplication? { if case let .application(application) = self { application } else { nil } }
    }

    /// The words, as written and as compared, from the first one not read yet.
    private struct Reader {
        private let written: [String]
        private let plain: [String]
        private var start = 0

        init(_ request: String) {
            written = request.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }
            plain = written.map(TextNormalizer.normalize)
        }

        var mayBeAboutWindows: Bool { plain.contains { sides[$0] != nil || hiding.contains($0) } || sideBySideEnding != nil }
        private var sideBySideEnding: [String]? { sideBySide.first { plain.suffix($0.count).elementsEqual($0) } }

        /// Whether any was there.
        @discardableResult
        private mutating func skip(_ words: Set<String>) -> Bool {
            let from = start
            while start < plain.count, words.contains(plain[start]) { start += 1 }
            return start > from
        }

        /// "o Safari", "essa janela", "a janela do Notas": all that is left before `end`. Nil when it is neither an
        /// application nor a window.
        private mutating func subject(upTo end: Int, _ applications: CitedApplicationFinder) -> Subject? {
            defer { start = end }
            var isWindow = false
            while start < end, articles.contains(plain[start]) || windows.contains(plain[start]) {
                isWindow = isWindow || windows.contains(plain[start])
                start += 1
            }
            guard start < end else { return isWindow ? .front : nil }
            return applications.application(named: written[start..<end].joined(separator: " ")).map(Subject.application)
        }

        func hides(_ applications: CitedApplicationFinder) -> [Order]? {
            var rest = self
            rest.skip(courtesy)
            var end = plain.count
            while end > 0, courtesy.contains(plain[end - 1]) { end -= 1 }
            guard rest.skip(hiding), rest.start < end, let subject = rest.subject(upTo: end, applications), let keys = Action.keys("press cmd+h")
            else { return nil }
            // One that is not open has nothing to hide.
            if case let .application(application) = subject, !application.isOpen { return nil }
            return [Order(application: subject.application, keys: keys)]
        }

        func standsSideBySide(_ applications: CitedApplicationFinder) -> [Order]? {
            guard let ending = sideBySideEnding, let toLeft = WindowHalf.left.keys, let toRight = WindowHalf.right.keys else { return nil }
            var rest = self
            rest.skip(courtesy)
            rest.skip(placing)
            let end = plain.count - ending.count
            guard rest.start < end, let middle = plain[rest.start..<end].firstIndex(where: { ["e", "and", "com", "with"].contains($0) }),
                  let left = rest.subject(upTo: middle, applications)?.application else { return nil }
            rest.start += 1
            guard rest.start < end, let right = rest.subject(upTo: end, applications)?.application else { return nil }
            return [Order(application: left, keys: toLeft), Order(application: right, keys: toRight)]
        }

        /// "Safari na esquerda e Notas na direita": every part of the request has to be one of these.
        func places(_ applications: CitedApplicationFinder) -> [Order]? {
            var rest = self, orders: [Order] = []
            rest.skip(courtesy)
            while rest.start < plain.count {
                let hasVerb = rest.skip(placing)
                guard let side = plain[rest.start...].firstIndex(where: { sides[$0] != nil }), let keys = sides[plain[side]]?.keys else { return nil }
                var end = side
                while end > rest.start, towards.contains(plain[end - 1]) { end -= 1 }
                // "Snap Safari left", but not "Safari left", which may be news.
                guard end < side || hasVerb, end > rest.start, let subject = rest.subject(upTo: end, applications) else { return nil }
                orders.append(Order(application: subject.application, keys: keys))
                rest.start = side + 1
                rest.skip(ofTheScreen)
                guard rest.skip(courtesy) || rest.start == plain.count else { return nil }
            }
            return orders.isEmpty ? nil : orders
        }
    }

    private static let sides: [String: WindowHalf] = [
        "esquerda": .left, "esquerdo": .left, "left": .left, "direita": .right, "direito": .right, "right": .right,
    ]
    private static let sideBySide = [["lado", "a", "lado"], ["side", "by", "side"], ["um", "do", "lado", "do", "outro"], ["um", "ao", "lado", "do", "outro"],
                                     ["next", "to", "each", "other"]]
    private static let hiding: Set<String> = ["esconde", "esconda", "esconder", "oculta", "oculte", "ocultar", "hide"]
    private static let placing: Set<String> = [
        "poe", "ponha", "por", "coloca", "coloque", "colocar", "bota", "bote", "botar", "joga", "jogue", "jogar", "deixa", "deixe", "deixar", "encosta",
        "encoste", "encostar", "manda", "mande", "mandar", "move", "mova", "mover", "leva", "leve", "levar", "passa", "passe", "passar", "arrasta",
        "arraste", "arrastar", "abre", "abra", "abrir", "put", "place", "snap", "send", "tile", "drag", "open", "keep", "set",
    ]
    private static let articles: Set<String> = ["o", "a", "os", "as", "do", "da", "essa", "esta", "esse", "este", "minha", "meu", "the", "this", "my", "of"]
    private static let windows: Set<String> = ["janela", "window", "app", "aplicativo"]
    private static let towards: Set<String> = [
        "na", "no", "a", "ao", "pra", "pro", "para", "da", "do", "de", "em", "o", "lado", "metade", "parte", "on", "to", "onto", "at", "in", "the", "side", "half",
    ]
    private static let ofTheScreen: Set<String> = ["side", "half", "da", "do", "of", "the", "my", "tela", "monitor", "screen"]
    private static let courtesy: Set<String> = [
        "e", "and", "agora", "now", "then", "depois", "ai", "entao", "por", "favor", "please", "can", "could", "you", "pode", "voce",
    ]
}

/// A half of the screen: the keys macOS gives to put the window in front there, and the item of the Window menu they stand for.
///
/// The keys are only the name of the step. Sent by an application they arrive without the mark of the keyboard's own arrows, and
/// macOS may take them for Control and an arrow, which leave for another desktop: the executor presses the menu item.
enum WindowHalf: Sendable, CaseIterable {
    case left, right

    var keys: KeyCombo? { Action.keys(self == .left ? "press ctrl+fn+left" : "press ctrl+fn+right") }

    init?(_ keys: KeyCombo) {
        guard let half = Self.allCases.first(where: { $0.keys == keys }) else { return nil }
        self = half
    }

    /// As macOS writes them in English and in the Portuguese of Brazil and of Portugal.
    static let menuTitles = ["Move & Resize", "Mover e Redimensionar"]
    var itemTitles: [String] { self == .left ? ["Left", "Esquerda", "À esquerda"] : ["Right", "Direita", "À direita"] }

    /// Puts the window in front of `app` there. False when neither the application nor this macOS has the command, or it is
    /// greyed. A menu bar is read item by item and no key follows it, so it may take longer than a command that has one.
    func place(_ app: AppRef, by menu: any MenuCommandPressing) async -> Bool {
        await menu.pressMenuItem(
            titledAnyOf: itemTitles, inSubmenuTitledAnyOf: Self.menuTitles, in: app, timeout: .milliseconds(800)) != .notPressed
    }
}

private extension Action {
    static func keys(_ line: String) -> KeyCombo? {
        if case let .press(combo)? = Action(line: line) { combo } else { nil }
    }
}
