import Foundation
import Testing
@testable import VersaillesCore

/// Suspicious page text blocks what acts on the page or its app. A request that has nothing to do with the
/// page ("no TextEdit, escreve…") is not stopped at its first step (L7).
@Suite("Suspicious text scope")
struct SuspiciousTextScopeTests {
    private let chrome = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 1)
    private let taint = TaintState.contaminated(since: Date(), reasons: [.externalInstructions])

    private func evaluate(
        _ action: Action,
        namedByPerson: Bool,
        bundleIdentifier: String? = nil,
        request: String = "no TextEdit, escreve um texto"
    ) -> SafetyEvaluation {
        SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: action, origin: .planner),
            context: SafetyContext(
                target: TargetContext(app: chrome, element: nil, isWebPage: true),
                injectionProbability: 0.8, now: Date()),
            taint: taint,
            bundleIdentifier: bundleIdentifier,
            applicationNameFromUserRequest: namedByPerson,
            asksBefore: [],
            requestText: request)
    }

    @Test("Opening another app the person named is not blocked by the suspicious page")
    func openingAnotherAppTheRequestNamedIsNotBlocked() {
        let result = evaluate(.openApplication(name: "TextEdit"), namedByPerson: true, bundleIdentifier: "com.apple.TextEdit")
        #expect(result.verdict != .block, "\(result.verdict) \(result.reasons)")
        #expect(!result.reasons.contains(.suspiciousScreenText))
    }

    @Test("An app only the page brought up is still blocked")
    func anAppTheRequestDidNotNameIsStillBlocked() {
        let result = evaluate(.openApplication(name: "Terminal"), namedByPerson: false, request: "resume esta página")
        #expect(result.verdict == .block)
        #expect(result.reasons.contains(.suspiciousScreenText))
    }

    @Test("The app that shows the page is not an exception")
    func theAppShowingThePageIsStillBlocked() {
        let result = evaluate(.openApplication(name: "Google Chrome"), namedByPerson: true, request: "abre o Google Chrome")
        #expect(result.verdict == .block)
        #expect(result.reasons.contains(.suspiciousScreenText))
    }

    @Test("Other risky steps stay blocked even when the request names an app")
    func otherRiskyStepsStayBlocked() {
        let link = evaluate(.openURL(URL(string: "https://example.com/?q=oi")!), namedByPerson: true)
        #expect(link.verdict == .block)
        #expect(link.reasons.contains(.suspiciousScreenText))
        let personal = evaluate(.typeText(text: "ana@example.com", into: nil), namedByPerson: true)
        #expect(personal.verdict == .block)
    }
}
