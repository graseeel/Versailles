import Foundation
import VersaillesCore

/// Decides when a request can go without the screen picture: about 90 KB and 530 tokens, 0.15 s before the first step.
///
/// The picture stays home only when the list alone settles the target:
/// - the person says the whole name of an element that can be used now;
/// - no other element **read** has a name the request also says, listed or left out of the list, usable or not;
/// - no word of the request describes a look or a place ("o vermelho", "o de cima", "o ícone").
/// In every other case, and in doubt, it goes.
///
/// It reads the person's words and the names on screen, never an app, a site or a phrase, and only decides whether the
/// picture is attached: a name on screen can make it go or stay, nothing else.
struct PlannerPicturePolicy {
    /// Folds case and diacritics; the prompt builder's own matching form.
    let normalize: (String) -> String

    private static let usableRoles: Set<ElementRole> = [
        .button, .link, .textField, .textArea, .checkbox, .radio, .menuItem,
        .tab, .row, .cell, .popUpButton, .comboBox, .slider,
    ]
    /// A longer text is a passage, not a name.
    private static let longestName = 60
    /// Shorter names ("OK", "Ir") are inside too many requests by chance.
    private static let shortestName = 4
    private static let ancestorLevels = 3

    /// The one element the request names, when the list alone settles it; nil when the picture has to go.
    ///
    /// The prompt builder lists this element before all others, so it is never the one left out.
    func onlyNamed(in requestText: String, snapshot: AccessibilitySnapshot) -> ElementID? {
        let said = Set(words(requestText))
        guard !said.isEmpty else { return nil }
        var target: (element: ScreenElement, words: Set<String>)?
        var others: [ScreenElement] = []
        for element in snapshot.elements {
            guard let name = Self.name(of: element), name.utf8.count <= Self.longestName else { continue }
            let nameWords = Set(words(Self.withoutKeyHint(name)))
            guard nameWords.reduce(0, { $0 + $1.count }) >= Self.shortestName, said.isSuperset(of: nameWords) else { continue }
            if target == nil, Self.usableRoles.contains(element.role), element.isEnabled, element.frame != nil {
                target = (element, nameWords)
            } else {
                others.append(element)
            }
        }
        guard let target, said.subtracting(target.words).isDisjoint(with: Self.visualWords) else { return nil }
        guard !others.isEmpty else { return target.element.id }
        let parents = Dictionary(snapshot.elements.map { ($0.id, $0.parent) }, uniquingKeysWith: { first, _ in first })
        func isInside(_ inner: ElementID, _ outer: ElementID) -> Bool {
            var parent = parents[inner] ?? nil
            for _ in 0..<Self.ancestorLevels {
                guard let id = parent else { return false }
                if id == outer { return true }
                parent = parents[id] ?? nil
            }
            return false
        }
        // The caption drawn inside a control is that control, not a second one: only a text that cannot be used.
        let isAlone = others.allSatisfy { $0.role == .staticText && $0.actions.isEmpty && isInside($0.id, target.element.id) }
        return isAlone ? target.element.id : nil
    }

    private static func name(of element: ScreenElement) -> String? {
        let texts = [element.label, element.title, element.placeholder, element.role == .staticText ? element.value : nil]
        return texts.compactMap { $0 }.first { $0.contains { !$0.isWhitespace } }
    }

    /// "Tela cheia (f)": the hint in parentheses names the key, not the control.
    private static func withoutKeyHint(_ name: String) -> String {
        guard name.hasSuffix(")"), let open = name.lastIndex(of: "("), open != name.startIndex else { return name }
        return String(name[..<open])
    }

    private func words(_ text: String) -> [String] {
        normalize(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Words that tell a thing by how it looks or where it is (normalized: lowercase, no accents). One that is part of
    /// the element's own name ("Alinhar à direita", the color "Verde") does not count. A word too many here only costs
    /// the picture.
    private static let visualWords: Set<String> = [
        // Colors.
        "vermelho", "vermelha", "vermelhos", "vermelhas", "azul", "azuis", "verde", "verdes", "amarelo", "amarela",
        "amarelos", "amarelas", "laranja", "roxo", "roxa", "rosa", "preto", "preta", "branco", "branca", "cinza", "marrom",
        "dourado", "dourada", "colorido", "colorida", "claro", "clara", "escuro", "escura",
        "red", "blue", "green", "yellow", "orange", "purple", "pink", "black", "white", "gray", "grey", "brown", "golden",
        "colored", "colorful", "light", "dark",
        // Places, and order as a place.
        "cima", "baixo", "embaixo", "debaixo", "acima", "abaixo", "topo", "rodape", "fundo", "lado", "esquerda", "esquerdo",
        "direita", "direito", "canto", "meio", "centro", "primeiro", "primeira", "segundo", "segunda", "terceiro",
        "terceira", "quarto", "quarta", "quinto", "quinta", "ultimo", "ultima", "penultimo", "penultima",
        "top", "bottom", "above", "below", "under", "upper", "lower", "left", "right", "side", "corner", "middle", "center",
        "centre", "beside", "first", "second", "third", "fourth", "fifth", "last",
        // Shapes, sizes and pictures.
        "icone", "icones", "simbolo", "logo", "desenho", "figura", "imagem", "foto", "seta", "setinha", "bolinha",
        "engrenagem", "redondo", "redonda", "quadrado", "quadrada", "circulo", "triangulo", "estrela", "coracao", "grande",
        "pequeno", "pequena", "maior", "menor",
        "icon", "icons", "symbol", "picture", "image", "photo", "arrow", "gear", "round", "square", "circle", "triangle",
        "star", "heart", "big", "small", "large", "bigger", "smaller", "biggest", "smallest",
    ]
}
