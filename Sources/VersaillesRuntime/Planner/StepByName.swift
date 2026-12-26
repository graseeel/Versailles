import Foundation
import VersaillesCore

/// Internal switch for a plan that goes on, by name, on screens the model has not seen yet. Off by default and for development only:
/// it stays so until the models have been measured on it. `VERSAILLES_NAMES_AHEAD=1` (environment or the preference of the same name)
/// turns it on.
public enum NamesAheadSettings: Sendable {
    public static let environmentKey = "VERSAILLES_NAMES_AHEAD"

    public static func isEnabled(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults? = .standard
    ) -> Bool {
        if let raw = environment[environmentKey] { return isTruthy(raw) }
        switch defaults?.object(forKey: environmentKey) {
        case let flag as Bool: return flag
        case let text as String: return isTruthy(text)
        default: return false
        }
    }

    private static func isTruthy(_ raw: String) -> Bool {
        ["1", "true", "yes", "on"].contains(raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}

/// A step written for a screen the model has not seen: `click "New Note" button`, `type "milk" "Note" textArea`. It says what to press
/// or where to write by the name and the kind it expects there, and becomes a step only when the screen that came has exactly one such
/// element (`step(on:)`).
public struct StepByName: Hashable, Sendable {
    /// What it writes there; nil for a click.
    var text: String?
    /// `text` is on the screen the model did see: the gate wants to know.
    var textFromScreen = false
    let name: String
    let role: ElementRole
    /// What comes after the target of a click: a button, a number of clicks.
    let tail: String

    /// Nil when `line` is no such step. The kind is not optional: a name alone may be a button or the words beside it.
    init?(_ line: String) {
        let quoted = #""(?:[^"\\]|\\.)+""#
        guard let head = line.range(of: #"^(?:click|type "(?:[^"\\]|\\.)*") +"#, options: .regularExpression) else { return nil }
        let rest = String(line[head.upperBound...])
        // The history tells a step by its kind first (`click button "Add Time"`), and models write it so too.
        let named = [#"^("# + quoted + #") +([A-Za-z]+)(?= |$)"#, #"^([A-Za-z]+) +("# + quoted + #")(?= |$)"#].lazy
            .compactMap { rest.range(of: $0, options: .regularExpression) }.first
        guard let named, let open = rest.firstIndex(of: "\""), let close = rest[named].lastIndex(of: "\"") else { return nil }
        let kind = (rest[named.lowerBound..<open] + rest[rest.index(after: close)..<named.upperBound]).trimmingCharacters(in: .whitespaces).lowercased()
        guard let role = ElementRole.allCases.first(where: { PlannerPromptBuilder.displayName($0).lowercased() == kind }) else { return nil }
        name = rest[rest.index(after: open)..<close].replacingOccurrences(of: "\\\"", with: "\"")
        self.role = role
        tail = String(rest[named.upperBound...])
        // Read by the grammar itself, which knows its escapes.
        let act = line[head].trimmingCharacters(in: .whitespaces)
        if act != "click" {
            guard case let .typeText(typed, nil)? = Action(line: act), tail.isEmpty else { return nil }
            text = typed
        }
    }

    /// For the log, never the name.
    var verb: String { text == nil ? "click" : "type" }

    /// The step on `screen`, or nil when no element there, or more than one, has this very name and kind. One that is greyed or out of
    /// the window still counts as another of the same name: which of the two was meant is not for a guess.
    func step(on screen: AccessibilitySnapshot, generation: UInt64, system: HostSystem) -> ActionStep? {
        let wanted = Self.folded(name)
        let found = screen.elements.filter { element in
            element.role == role && Self.names(of: element).contains(wanted)
        }
        guard !wanted.isEmpty, found.count == 1, let element = found.first, element.isEnabled, Self.isInSight(element, on: screen) else { return nil }
        let action: Action
        var isOfTheScreen = textFromScreen
        if let text {
            guard FieldFinder.isTextField(element) else { return nil }
            action = .typeText(text: text, into: .element(element.id))
            // Words of the screen that came, written back into it, are told of as those of the one before.
            let typed = Self.folded(text)
            isOfTheScreen = isOfTheScreen || screen.elements.contains { Self.names(of: $0).contains(typed) || $0.value.map(Self.folded) == typed }
        } else {
            guard !element.refusesClicks, let click = Action(line: "click @\(element.id.rawValue)\(tail)", on: system) else { return nil }
            action = click
        }
        guard (try? action.validate(on: system)) != nil else { return nil }
        return ActionStep(id: UUID(), action: action, origin: .planner, provenance: StepProvenance(
            referencedElementIDs: [element.id], textFromScreen: isOfTheScreen, snapshotGeneration: generation))
    }

    private static func names(of element: ScreenElement) -> [String] {
        [element.title, element.label, element.placeholder].compactMap { $0.map(folded) }
    }

    private static func isInSight(_ element: ScreenElement, on screen: AccessibilitySnapshot) -> Bool {
        guard let frame = element.frame, frame.size.width > 0, frame.size.height > 0 else { return false }
        return screen.elements.first { $0.role == .window }?.frame?.contains(frame.center) ?? true
    }

    /// Only case, accents and the spaces around are not looked at. "Save" is not "Save As", and "Nota" is not "Notas".
    private static func folded(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
