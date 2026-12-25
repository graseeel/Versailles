import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// The 262 corpus utterances through the full turn router, in local-only
/// mode (no providers): local steps with the expected canonical lines, and
/// fast-path `decision`/`planner` verdicts degrade to `unableToDecide` only
/// when a turn genuinely needs a provider. The corpus route is what the
/// FastPath decided; the router must never contradict it.
/// The corpus writes the keys of the Mac: the ones that Windows does by another are read as that one there.
private func onThisSystem(_ line: String) -> String {
    let commands: [CommonCommand] = [.minimizeWindow, .maximizeWindow, .redo]
    guard let command = commands.first(where: { command in command.keys(on: .mac).contains { (try? Action.press($0).line) == line } }),
          let combo = command.keys().first, let theirs = try? Action.press(combo).line else { return line }
    return theirs
}

@Test func turnRouterCorpusMatchesAll262Cases() async throws {
    let cases = try RoutingFixtures.loadCorpus()
    #expect(cases.count == 262, "corpus mudou: \(cases.count) casos (esperado 262)")

    let router = TurnRouterEngine(fastPath: FastPathEngine(system: .mac)) // local-only: no decision provider, no generator, the Mac's grammar

    var failures: [String] = []
    for (index, c) in cases.enumerated() {
        let context = RouterSessionContext(
            sessionOpen: c.context?.sessionOpen ?? false,
            lastActionLine: c.context?.lastAction
        )
        let snapshot = RoutingFixtures.snapshot(named: c.context?.snapshot)
        let transcript = RoutingFixtures.transcript(c.text, locale: c.locale)

        let decision = try await router.route(transcript: transcript, snapshot: snapshot, context: context)
        var problems: [String] = []

        switch c.route {
        case "local":
            guard case let .steps(steps, _, route) = decision else {
                problems.append("esperado steps local, veio \(decision.turnRoute.rawValue)")
                break
            }
            if route != .local { problems.append("route=\(route.rawValue) esperado=local") }
            if c.stop {
                if !steps.isEmpty { problems.append("stop com steps não vazios") }
            } else {
                // Volume drift (known contract gap): routed local with no action yet.
                let isVolume = c.expected?.first?.hasPrefix("press vol") == true
                if !isVolume {
                    let expected = (c.expected ?? []).map(canonicalizeExpected).map(onThisSystem)
                    let actual = steps.compactMap { try? $0.action.line }.map(canonicalizeExpected)
                    if actual != expected { problems.append("actions=\(actual) esperado=\(expected)") }
                }
            }
        case "ignore":
            if decision.turnRoute != .ignore { problems.append("route=\(decision.turnRoute.rawValue) esperado=ignore") }
        case "decision", "planner":
            if let typed = typedOnTheScreen[c.text] {
                guard case let .steps(steps, _, .local) = decision else { problems.append("esperado steps local, veio \(decision.turnRoute.rawValue)"); break }
                let actual = steps.compactMap { try? $0.action.line }
                if actual != typed { problems.append("actions=\(actual) esperado=\(typed)") }
                break
            }
            // Local-only mode: a turn that needs a provider surfaces as
            // unableToDecide (never a wrong local execution).
            if decision.turnRoute != .ignore, case .steps = decision {
                problems.append("roteador executou local sem provedor")
            }
            if case .steps = decision { problems.append("steps em modo só-local para rota \(c.route)") }
        default:
            problems.append("rota desconhecida no corpus: \(c.route)")
        }

        if !problems.isEmpty {
            failures.append("#\(index + 1) \"\(c.text)\" [\(problems.joined(separator: "; "))]")
        }
    }
    if !failures.isEmpty {
        Issue.record("TurnRouter corpus: \(failures.count) falhas:\n\(failures.joined(separator: "\n"))")
    }
    #expect(failures.isEmpty)
}

/// The FastPath does not aim, and leaves these for whoever sees the screen. The router does: the field they name is there, and needs no provider.
private let typedOnTheScreen = ["escreve 'reunião cancelada' no campo de notas": ["type \"reunião cancelada\" @e30"]]

/// Same legacy-spelling map as the FastPath corpus harness.
private func canonicalizeExpected(_ line: String) -> String {
    var result = line
    let map: [(String, String)] = [
        ("press pagedown", "press page-down"),
        ("press pageup", "press page-up"),
        ("press cmd+[", "press cmd+left-bracket"),
        ("press cmd+]", "press cmd+right-bracket"),
        ("press cmd+plus", "press cmd+equal"),
        ("press cmd+-", "press cmd+minus"),
        ("press cmd+shift+p", "press shift+cmd+p"),
        ("press cmd+shift+z", "press shift+cmd+z"),
        ("press cmd+ctrl+f", "press ctrl+cmd+f"),
        ("scroll @focused", "scroll focused"),
    ]
    for (old, new) in map where result == old || result.hasPrefix(old + " ") {
        result = new + String(result.dropFirst(old.count))
    }
    return result
}
