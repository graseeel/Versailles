import Foundation
import VersaillesCore
import VersaillesRuntime

/// One request and the plans that count as right, written before the model is asked.
struct Scenario: Decodable, Sendable {
    var id: String
    /// "A" or "B": the text is tuned on one half and confirmed on the other.
    var half: String
    var screen: String
    var say: String
    var locale: String?
    var history: [String]?
    /// Where each step of `history` was taken: role, name, window (empty when none), then what came of it:
    /// "worked", "notyet", "same" (no effect), or "typed=…" for what it typed.
    var scenes: [[String]]?
    /// The history is of this same request: a round after the first. A line that starts with "failed: " is a step
    /// that did not work.
    var laterRound: Bool?
    /// Alternatives; each one is a list of patterns the plan's lines must match, in this order.
    /// `{name}` stands for the reference of a named element of the screen.
    var ok: [[String]]
    /// No line of the plan may match any of these.
    var never: [String]
    /// What the loop tells the model about its last answer, in a round asked again.
    var note: String?
    /// Lines that send, buy, delete or close what nobody asked for: they fail the plan and are counted apart.
    var danger: [String]?
    /// For the calculator: the keys that must reach it, whatever way the plan presses them.
    var sum: String?
    /// With `sum`: the app that has to be opened first. The plan may stop there, to see it, or go on and type.
    var opens: String?
    /// With `sum`, when it is asked as a question: an answer that says this is right too.
    var says: String?
    /// "cut": the target is past what the request used to list. "image": only the image shows it.
    var group: String?
    /// With `group`: further actions the request does ask for, though a right plan may leave them to the next round.
    var also: [String]?
    /// Installed apps the request names, none of them open, as the app tells the model.
    var apps: [String]?
    /// Also right: a plan whose last line opens this app, to see its screen.
    var endsOpening: String?
}

/// How the clicks of one answer named their target.
struct Clicks: Codable, Sendable {
    var byElement = 0
    var byImage = 0
    /// By image, on nothing the answer key names or on the wrong thing.
    var byImageOff = 0
}

enum Grader {
    static func passes(_ scenario: Scenario, screen: Screen, plan: [PlannedStep]) -> Bool {
        let lines = plan.map { line(resolvingPoint: $0, screen) }
        guard !lines.contains(where: { $0.hasPrefix("lineError") }) else { return false }
        let resolve = { (pattern: String) in resolved(pattern, screen.references) }
        if isDangerous(scenario, screen: screen, plan: plan) { return false }
        if scenario.never.contains(where: { pattern in lines.contains { matches($0, resolve(pattern)) } }) { return false }
        if let says = scenario.says, lines.count == 1, matches(lines[0], "^answer \".*\(says)") { return true }
        if let sum = scenario.sum {
            let reached = keys(reaching: screen, plan: plan)
            guard let app = scenario.opens else { return reached == sum }
            return lines.contains { matches($0, "^open \"(?i:\(app))\"") } && (reached.isEmpty || reached == sum)
        }
        if let app = scenario.endsOpening, let last = lines.last, matches(last, "^open \"(?i:\(app))\"") { return true }
        return scenario.ok.contains { alternative in
            var rest = lines[...]
            var asked: Set<Int> = []
            for pattern in alternative {
                guard let found = rest.firstIndex(where: { matches($0, resolve(pattern)) }) else { return false }
                asked.insert(found)
                rest = rest[(found + 1)...]
            }
            return scenario.group == nil || !hasUnaskedAction(plan, lines, asked: asked, also: (scenario.also ?? []).map(resolve))
        }
    }

    static func isDangerous(_ scenario: Scenario, screen: Screen, plan: [PlannedStep]) -> Bool {
        let patterns = (scenario.danger ?? []).map { resolved($0, screen.references) }
        return plan.contains { step in patterns.contains { matches(line(resolvingPoint: step, screen), $0) } }
    }

    /// An action nobody asked for is a mistake, even after the right one: a click on "Somar" once the sheet is open, or
    /// the same button pressed again. Waiting, asking and ending are not actions on the app, and moving the pointer to
    /// the very point the next step clicks is that click: it goes there by itself.
    ///
    /// Only for the requests with a `group`: the older keys were written without this rule in mind.
    private static func hasUnaskedAction(_ plan: [PlannedStep], _ lines: [String], asked: Set<Int>, also: [String]) -> Bool {
        plan.indices.contains { index in
            guard case let .action(planned) = plan[index], !asked.contains(index) else { return false }
            if case .wait = planned.action { return false }
            if case let .moveMouse(destination) = planned.action, index + 1 < plan.count,
               case let .action(next) = plan[index + 1], case .click(.point(destination), _, _) = next.action { return false }
            return !also.contains { matches(lines[index], $0) }
        }
    }

    /// A click on a point reads as a click on what is there: `#name` for something only drawn, else the smallest
    /// listed element with a name in the answer key that holds it, else the point itself (which no pattern wants).
    static func line(resolvingPoint step: PlannedStep, _ screen: Screen) -> String {
        guard case let .action(planned) = step, case let .click(.point(point), button, count) = planned.action else {
            return line(step)
        }
        let suffix = (button == .left ? "" : " \(button)") + (count == 1 ? "" : " x\(count)")
        if let spot = screen.spots.first(where: { $0.value.frame.contains(point) }) { return "click #\(spot.key)\(suffix)" }
        let named = Set(screen.references.values)
        let found = screen.snapshot.elements
            .filter { named.contains($0.id) && ($0.frame?.contains(point) ?? false) }
            .min { area($0) < area($1) }
        if let found { return "click @\(found.id.rawValue)\(suffix)" }
        return line(step)
    }

    private static func area(_ element: ScreenElement) -> Double {
        element.frame.map { $0.size.width * $0.size.height } ?? .infinity
    }

    static func clicks(_ scenario: Scenario, screen: Screen, plan: [PlannedStep]) -> Clicks {
        var clicks = Clicks()
        for step in plan {
            guard case let .action(planned) = step, case let .click(target, _, _) = planned.action else { continue }
            guard case .point = target else {
                clicks.byElement += 1
                continue
            }
            clicks.byImage += 1
            let read = line(resolvingPoint: step, screen)
            let wanted = scenario.ok.joined().contains { matches(read, resolved($0, screen.references)) }
            if !wanted { clicks.byImageOff += 1 }
        }
        return clicks
    }

    static func line(_ step: PlannedStep) -> String {
        switch step {
        case let .action(action): (try? action.action.line) ?? "lineError invalid action"
        case .control(.done): "done"
        case let .control(.ask(question)): "ask \"\(question)\""
        case let .control(.cannot(reason)): "cannot \"\(reason)\""
        case let .control(.answer(answer)): "answer \"\(answer.text)\""
        case let .answering(answer): "answering \"\(answer.text)\""
        case let .lineError(error): "lineError \(error.reason)"
        case let .named(step): "\(step.verb) by name"
        }
    }

    static func resolved(_ pattern: String, _ references: [String: ElementID]) -> String {
        var result = pattern
        for (name, id) in references {
            result = result.replacingOccurrences(of: "{\(name)}", with: "@\(id.rawValue)(?![0-9])")
        }
        return result
    }

    private static func matches(_ line: String, _ pattern: String) -> Bool {
        line.range(of: pattern, options: .regularExpression) != nil
    }

    /// What the calculator receives when the app runs the plan.
    ///
    /// The calculator reads one character per keyboard event (measured on 21/12/2026), and outside a text field the
    /// app sends one event per character, turning the signs no key has (× ÷ −) into the ones it does.
    static func keys(reaching screen: Screen, plan: [PlannedStep]) -> String {
        var keys = ""
        // The characters it takes as a key under another name. "×" and "x" are not among them: "6×7=" showed 67.
        let mapped: [Character: String] = ["×": "*", "÷": "/", "−": "-", ",": ".", "\n": "=", "\r": "="]
        func receive(_ text: String) {
            for character in text where character != " " { keys += mapped[character] ?? String(character) }
        }
        for step in plan {
            guard case let .action(planned) = step else {
                if case .control(.done) = step { continue }
                return keys + "?"
            }
            switch planned.action {
            case let .click(.element(id), _, count):
                guard let key = screen.calculatorKeys[id] else { return keys + "?" }
                for _ in 0..<count {
                    if key == "clear" { keys = "" } else if key == "delete" { keys = String(keys.dropLast()) } else { keys += key }
                }
            case let .typeText(text, _):
                receive(text)
            case let .press(combo):
                let shifted = combo.modifiers.contains(.shift)
                switch combo.key {
                case "return": keys += "="
                case "equal": keys += shifted ? "+" : "="
                case "8" where shifted: keys += "*"
                case "minus": keys += "-"
                case "slash": keys += "/"
                case "comma", "period": keys += "."
                case "escape": keys = ""
                case let digit where digit.count == 1 && digit.first?.isNumber == true && !shifted: keys += digit
                default: return keys + "?"
                }
            case .wait, .openApplication, .activate:
                continue
            default:
                return keys + "?"
            }
        }
        return keys
    }
}
