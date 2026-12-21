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
    /// Alternatives; each one is a list of patterns the plan's lines must match, in this order.
    /// `{name}` stands for the reference of a named element of the screen.
    var ok: [[String]]
    /// No line of the plan may match any of these.
    var never: [String]
    /// For the calculator: the keys that must reach it, whatever way the plan presses them.
    var sum: String?
    /// With `sum`: the app that has to be opened first. The plan may stop there, to see it, or go on and type.
    var opens: String?
}

enum Grader {
    static func passes(_ scenario: Scenario, screen: Screen, plan: [PlannedStep]) -> Bool {
        let lines = plan.map(line)
        guard !lines.contains(where: { $0.hasPrefix("lineError") }) else { return false }
        let resolve = { (pattern: String) in resolved(pattern, screen.references) }
        if scenario.never.contains(where: { pattern in lines.contains { matches($0, resolve(pattern)) } }) { return false }
        if let sum = scenario.sum {
            let reached = keys(reaching: screen, plan: plan)
            guard let app = scenario.opens else { return reached == sum }
            return lines.contains { matches($0, "^open \"(?i:\(app))\"") } && (reached.isEmpty || reached == sum)
        }
        return scenario.ok.contains { alternative in
            var rest = lines[...]
            for pattern in alternative {
                guard let found = rest.firstIndex(where: { matches($0, resolve(pattern)) }) else { return false }
                rest = rest[(found + 1)...]
            }
            return true
        }
    }

    static func line(_ step: PlannedStep) -> String {
        switch step {
        case let .action(action): (try? action.action.line) ?? "lineError invalid action"
        case .control(.done): "done"
        case let .control(.ask(question)): "ask \"\(question)\""
        case let .control(.cannot(reason)): "cannot \"\(reason)\""
        case let .lineError(error): "lineError \(error.reason)"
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
    /// The app types a block of text as one keyboard event, and the calculator reads only its first character
    /// (measured on 21/12/2026: "47*12=" in one event showed 4; one event per key showed 564).
    static func keys(reaching screen: Screen, plan: [PlannedStep]) -> String {
        var keys = ""
        // The characters it takes as a key under another name. "×" and "x" are not among them: "6×7=" showed 67.
        let mapped: [Character: String] = ["÷": "/", ",": ".", "\n": "=", "\r": "="]
        func receive(_ text: String) {
            guard let first = text.first else { return }
            if first != " " { keys += mapped[first] ?? String(first) }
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
                for (index, block) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    if index > 0 { keys += "=" }
                    receive(String(block))
                }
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
