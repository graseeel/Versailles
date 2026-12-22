import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// A long text the model broke with raw line breaks (field log 5.0 and 5.1, 21/12/2026) is one `type`, not
/// four invalid lines; what is not such a text reads exactly as before.
@Suite("Planner parser: quoted text across lines")
struct MultilineQuotedTextTests {
    private func parse(_ lines: [String], chunked: Bool = true) -> [PlannedStep] {
        let snapshot = AccessibilitySnapshot(
            app: AppRef(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 7),
            windowTitle: "Sem título",
            elements: [],
            capturedAt: Date(),
            truncated: false,
            focusedElement: nil
        )
        var core = PlannerStreamCore(snapshot: snapshot, snapshotGeneration: 1, configuration: StreamingPlanParserConfiguration())
        var steps: [PlannedStep] = []
        if chunked {
            for line in lines { steps += core.append(line + "\n").steps }
        } else {
            steps += core.append(lines.joined(separator: "\n")).steps
        }
        steps += core.finish().steps
        return steps
    }

    @Test("Paragraphs with blank lines between them are one type, line breaks kept")
    func paragraphsBecomeOneType() {
        let steps = parse(["type \"Primeiro parágrafo.", "", "Segundo parágrafo.", "", "Terceiro.\"", "done"])
        #expect(steps.count == 2)
        guard case let .action(step) = steps.first, case let .typeText(text, target) = step.action else {
            Issue.record("expected a type step, got \(steps)")
            return
        }
        #expect(text == "Primeiro parágrafo.\n\nSegundo parágrafo.\n\nTerceiro.")
        #expect(target == nil)
        #expect(steps.last == .control(.done))
    }

    @Test("The same text in one piece of the stream reads the same, with its target")
    func unchunkedWithTarget() {
        let steps = parse(["type \"Linha um", "linha dois\" focused", "done"], chunked: false)
        guard case let .action(step) = steps.first, case let .typeText(text, target) = step.action else {
            Issue.record("expected a type step, got \(steps)")
            return
        }
        #expect(text == "Linha um\nlinha dois")
        #expect(target == .focused)
        #expect(steps.last == .control(.done))
    }

    @Test("Escaped quotes inside the text do not close it")
    func escapedQuotes() {
        let steps = parse(["type \"Ele disse \\\"bom dia\\\"", "e saiu.\"", "done"])
        guard case let .action(step) = steps.first, case let .typeText(text, _) = step.action else {
            Issue.record("expected a type step, got \(steps)")
            return
        }
        #expect(text == "Ele disse \"bom dia\"\ne saiu.")
    }

    @Test("A quote never closed is read line by line as before: the key and done still count")
    func neverClosedFallsBack() {
        let steps = parse(["type \"sem fim", "press return", "done"])
        #expect(steps.count == 3)
        if case .lineError = steps[0] {} else { Issue.record("expected the open line to be invalid, got \(steps[0])") }
        if case let .action(step) = steps[1] {
            #expect(step.action == .press(try! KeyCombo(key: "return", modifiers: [])))
        } else {
            Issue.record("expected press, got \(steps[1])")
        }
        #expect(steps[2] == .control(.done))
    }

    @Test("A question broken over two lines is one ask")
    func askAcrossLines() {
        let steps = parse(["ask \"Qual documento?", "O de ontem ou o de hoje?\""])
        #expect(steps == [.control(.ask("Qual documento?\nO de ontem ou o de hoje?"))])
    }

    @Test("Single-line steps are untouched")
    func singleLines() {
        let steps = parse(["press cmd+n", "type \"Olá\"", "done"])
        #expect(steps.count == 3)
        #expect(steps.last == .control(.done))
    }
}
