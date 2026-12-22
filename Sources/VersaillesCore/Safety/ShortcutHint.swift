import Foundation

/// The key a control's name ends with: "Tela cheia (f)", "Next (SHIFT+n)", "Play keyboard shortcut k", "Fechar ⌘W".
///
/// The key is not part of what the control does, so whoever compares names reads them without it. Only a key goes: what
/// says more ("Fechar (e enviar)", "Reproduzir (pago)") stays, because the safety gate decides by it.
///
/// Read by hand, not by a regular expression: every name on a screen passes here.
public enum ShortcutHint {
    /// `name` without the keys at its end; empty when it is nothing but a key.
    public static func removed(from name: String) -> String {
        var rest = Substring(name)
        while let shorter = withoutOne(rest) { rest = shorter }
        return rest.count == name.count ? name : String(rest)
    }

    private static func withoutOne(_ name: Substring) -> Substring? {
        let name = trimmedEnd(name) { $0.isWhitespace }
        guard let start = startOfHint(name) else { return nil }
        return trimmedEnd(name[..<start]) { $0.isWhitespace || ",–—-".contains($0) }
    }

    private static func startOfHint(_ name: Substring) -> Substring.Index? {
        if name.last == ")" {
            guard let open = name.lastIndex(of: "(") else { return nil }
            return isKey(name[name.index(after: open)...].dropLast()) ? open : nil
        }
        for phrase in phrases {
            guard let said = name.range(of: phrase, options: [.caseInsensitive, .backwards]), isStart(said.lowerBound, of: name),
                  let next = name[said.upperBound...].first, next == ":" || next.isWhitespace else { continue }
            return isKey(name[said.upperBound...].drop { $0 == ":" || $0.isWhitespace }) ? said.lowerBound : nil
        }
        // With nothing around it, only keys held together are surely keys: "Fechar ⌘W", "Salvar Ctrl+S".
        guard name.contains(where: { $0 == "+" || symbols.contains($0) }) else { return nil }
        return name.indices.first { index in
            (symbols.contains(name[index]) || isStart(index, of: name)) && isKey(name[index...], mustBeHeld: true)
        }
    }

    private static func isStart(_ index: Substring.Index, of name: Substring) -> Bool {
        index == name.startIndex || !(name[name.index(before: index)].isLetter || name[name.index(before: index)].isNumber || name[name.index(before: index)] == "+")
    }

    /// Whether `text` is one key, alone or held with others: "f", "espaço", "SHIFT+n", "⌃⌘F".
    private static func isKey(_ text: Substring, mustBeHeld: Bool = false) -> Bool {
        var rest = trimmedEnd(text.drop(while: \.isWhitespace)) { $0.isWhitespace }
        guard rest.count <= longest else { return false }
        var isHeld = false
        while let next = withoutModifier(rest) {
            rest = next
            isHeld = true
        }
        guard isHeld || !mustBeHeld, let first = rest.first else { return false }
        if rest.count == 1 { return characters.contains(Character(first.lowercased())) }
        let key = rest.lowercased()
        return named.contains(key) || isHeld && namedLikeAnAction.contains(key)
    }

    /// What follows the first modifier: "F" of "⌘F" and of "cmd + F", "+" of "⌘+".
    private static func withoutModifier(_ text: Substring) -> Substring? {
        guard let first = text.first else { return nil }
        var rest: Substring
        if symbols.contains(first) {
            rest = text.dropFirst().drop(while: \.isWhitespace)
            guard rest.first == "+", rest.count > 1 else { return rest }
        } else {
            let word = text.prefix(while: \.isLetter)
            rest = text[word.endIndex...].drop(while: \.isWhitespace)
            guard rest.first == "+", modifiers.contains(word.lowercased()) else { return nil }
        }
        rest = rest.dropFirst()
        return rest.drop(while: \.isWhitespace)
    }

    private static func trimmedEnd(_ text: Substring, _ isExtra: (Character) -> Bool) -> Substring {
        var text = text
        while let last = text.last, isExtra(last) { text.removeLast() }
        return text
    }

    private static let phrases = ["atalho do teclado", "atalho de teclado", "keyboard shortcut"]
    private static let symbols: Set<Character> = ["⌘", "⌥", "⌃", "⇧"]
    private static let modifiers: Set<String> = [
        "ctrl", "control", "cmd", "command", "comando", "alt", "option", "opção", "opcao", "shift", "meta", "win", "fn",
    ]
    /// One letter, digit or symbol of a keyboard. Not a currency: "Continuar ($)" says that it costs.
    private static let characters = Set("abcdefghijklmnopqrstuvwxyzç0123456789[]/\\.,;:'\"`~<>?!@#%^&*_=+-←→↑↓↵⏎⎋⇥␣")
    private static let named: Set<String> = Set((1...12).map { "f\($0)" }).union([
        "espaço", "espaco", "barra de espaço", "barra de espaco", "space", "spacebar", "space bar", "esc", "escape", "enter", "return", "retorno", "tab",
        "seta direita", "seta esquerda", "seta cima", "seta baixo", "seta para a direita", "seta para a esquerda", "seta para cima", "seta para baixo",
        "left", "right", "up", "down", "left arrow", "right arrow", "up arrow", "down arrow", "arrow left", "arrow right", "arrow up", "arrow down",
        "page up", "page down",
    ])
    /// Keys whose names are also what a control may do: a hint only when held with another key ("⌘Delete").
    private static let namedLikeAnAction: Set<String> = ["delete", "del", "backspace", "insert", "home", "end"]
    /// "Ctrl + Option + Command + seta para a esquerda", and no title.
    private static let longest = 48
}
