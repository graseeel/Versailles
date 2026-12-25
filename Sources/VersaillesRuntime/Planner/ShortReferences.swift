import VersaillesCore

extension AccessibilitySnapshot {
    /// The `eN` the model reads and writes for each element that Windows names with a long runtime id
    /// (`42,1181170,-2147483611,4,11`), by that id. Gemini 3.5 Flash Lite copied those wrong on 23/12/2026
    /// (`@e42,1181170,4,19`, `@eN`, or cut short), and the step was lost; with `eN`, in none of 82 answers.
    /// Empty on the Mac, whose ids are `eN` already.
    var shortReferences: [ElementID: ElementID] {
        var short: [ElementID: ElementID] = [:]
        for (index, element) in elements.enumerated() where element.id.rawValue.contains(",") {
            short[element.id] = ElementID(rawValue: "e\(index + 1)")
        }
        return short
    }
}

extension ActionTarget {
    /// This target with the element `real` gives for the one it names; as it is when it names none, or `real` has none.
    func renamingElement(_ real: [ElementID: ElementID]) -> ActionTarget {
        guard case let .element(id) = self else { return self }
        return .element(real[id] ?? id)
    }
}

extension Action {
    /// This action on the element `real` gives for the one it names; as it is when it names none, or `real` has none.
    func renamingElement(_ real: [ElementID: ElementID]) -> Action {
        func rename(_ target: ActionTarget) -> ActionTarget { target.renamingElement(real) }
        switch self {
        case let .click(target, button, count): return .click(target: rename(target), button: button, count: count)
        case let .scroll(target, dx, dy): return .scroll(target: rename(target), dx: dx, dy: dy)
        case let .typeText(text, target): return .typeText(text: text, into: target.map(rename))
        case let .performElementAction(id, name): return .performElementAction(real[id] ?? id, name: name)
        case let .setValue(id, value): return .setValue(real[id] ?? id, value: value)
        case .moveMouse, .drag, .press, .openApplication, .openURL, .activate, .wait: return self
        }
    }
}
