import Foundation
import VersaillesCore
import VersaillesRuntime

/// How the request that opens Calculator ended: the test at the end of the setup, and the one of the shortcut in Settings.
public enum CalculatorDemoResult: Sendable {
    case succeeded
    case actionDidNotRun
    case actionFailed

    /// A dedicated, text-only turn, which distinguishes an unexecuted route from a failed calculator opening. A skipped or
    /// interrupted action cannot complete onboarding.
    static func running(_ command: String, using session: SessionCoordinator, journal: ActionJournal,
                        on system: HostSystem = .current) async -> CalculatorDemoResult {
        guard OnboardingLocale.allCases.contains(where: { OnboardingStrings.demoCommand(locale: $0) == command }) else {
            return .actionDidNotRun
        }
        let before = await journal.entries().map(\.id)
        let now = Date()
        let portuguese = command == OnboardingStrings.demoCommand(locale: .ptBR)
        let transcript = Transcript(id: UUID(), text: command, isFinal: true, locale: portuguese ? "pt-BR" : "en-US",
                                    startedAt: now, updatedAt: now, providerID: "local-demo")
        let completed = await TurnCompletion.run(transcript, using: session)
        let newEntries = await journal.entries().filter { !before.contains($0.id) }
        guard newEntries.count == 1, let entry = newEntries.first, entry.origin == .fastPath else {
            return .actionDidNotRun
        }
        if case .skipped = entry.outcome { return .actionDidNotRun }
        if entry.outcome == .cancelled && !entry.effectApplied { return .actionDidNotRun }
        guard completed, entry.outcome == .success, isCalculator(entry.openedApplication?.bundleID, on: system) else {
            return .actionFailed
        }
        return .succeeded
    }

    /// By what the system says it is, never by its name on the screen. Windows says the program: the one of the Store, the older one
    /// that opens it, or the one of the editions without the Store. When the package does not tell its program, it says the package,
    /// with the mark of who made it.
    static func isCalculator(_ bundleID: String?, on system: HostSystem = .current) -> Bool {
        switch system {
        case .mac: return bundleID == "com.apple.calculator"
        case .windows:
            let last = bundleID?.lowercased().split(separator: "\\").last.map(String.init)
            return ["calculatorapp.exe", "calculator.exe", "calc.exe", "win32calc.exe", "microsoft.windowscalculator_8wekyb3d8bbwe!app"].contains(last)
        case .linux: return false // PORT: the welcome of Linux has no demonstration yet.
        }
    }

    /// The whole sentence is one local order, and it opens Calculator.
    static func opensCalculator(_ transcript: Transcript, fastPath: FastPathEngine,
                                applications: any FastPathApplicationResolving,
                                on system: HostSystem = .current) -> Bool {
        let decision = fastPath.evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        guard decision.route == .local, !decision.stop, decision.clarification == nil, decision.remainder == nil,
              decision.intent == nil, decision.actions.count == 1,
              case let .openApplication(name) = decision.actions[0] else { return false }
        return isCalculator(applications.resolveApplication(named: name)?.bundleID, on: system)
    }
}
