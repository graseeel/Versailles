import Foundation
import Testing
@testable import VersaillesCore

/// rodada 4 (orquestrador, 21/12/2026): "Fechar", "Close", "×" or "Dispensar" on a page dismisses
/// a cookie notice, a pop-up or a banner: low risk, no question. `closeOrQuit` stays for Cmd+W/Cmd+Q, closing
/// an app's window and the save dialog.
@Suite("Dismiss on a page")
struct DismissOnAPageTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let gate = SafetyGate()
    private let defaults: Set<ConfirmationCategory> = [.deletePermanently, .passwordManagersAndInstallers]
    private let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 901)
    private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 902)
    private let click = Action.click(target: .element(ElementID(rawValue: "eX")), button: .left, count: 1)

    private func button(_ title: String?, label: String? = nil, help: String? = nil, app: AppRef) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "eX"), role: .button, rawRole: "AXButton", title: title, label: label,
                      help: help, frame: Rect(x: 0, y: 0, width: 30, height: 30), isEnabled: true,
                      actions: ["AXPress"], app: app)
    }

    /// Production context after the page was read: browser, no address, no flow, planner step.
    private func evaluate(_ element: ScreenElement, app: AppRef, request: String = "lê a página",
                          webPage: Bool = false) -> SafetyEvaluation {
        gate.evaluate(step: ActionStep(id: UUID(), action: click, origin: .planner),
                      context: SafetyContext(target: TargetContext(app: app, element: element, isWebPage: webPage),
                                             now: now),
                      taint: .contaminated(since: now, reasons: [.externalInstructions]),
                      asksBefore: defaults, requestText: request)
    }

    static let dismissLabels: [(String?, String?)] = [
        ("Fechar", nil), ("Close", nil), ("×", nil), ("✕", nil), ("Dispensar", nil), ("Dismiss", nil),
        ("Close banner", nil), ("Fechar aviso", nil), (nil, "Close"), ("Fechar", "Close this dialog"),
    ]

    @Test(arguments: dismissLabels)
    func dismissingANoticeOnAPageRunsFree(_ title: String?, _ help: String?) {
        let result = evaluate(button(title, label: title == nil ? help : nil, help: title == nil ? nil : help,
                                     app: safari), app: safari)
        #expect(result.verdict == .allow, "\(title ?? "") \(help ?? ""): \(result.reasons)")
        #expect(result.risk == .low)
    }

    @Test func anAppShowingAPageCountsToo() {
        let shell = AppRef(bundleID: "com.example.webshell", name: "WebShell", pid: 903)
        #expect(evaluate(button("Fechar", app: shell), app: shell, webPage: true).verdict == .allow)
    }

    @Test(arguments: ["Close account", "Fechar conta", "Sair", "Log out", "Encerrar sessão", "Fechar sem salvar",
                      "Não salvar", "Descartar"])
    func whatIsNotADismissStillAsks(_ title: String) {
        let result = evaluate(button(title, app: safari), app: safari)
        #expect(result.verdict == .confirm, "\(title): \(result.reasons)")
    }

    @Test func outsideAPageClosingIsStillCloseOrQuit() throws {
        let close = button("Fechar", app: notes)
        let notAsked = evaluate(close, app: notes)
        #expect(notAsked.verdict == .confirm)
        #expect(notAsked.reasons.contains(.possibleDataLoss))
        #expect(evaluate(close, app: notes, request: "fecha a janela").verdict == .allow)
        let context = SafetyContext(target: TargetContext(app: notes, element: close), now: now)
        #expect(ConfirmationCategoryPolicy.category(
            of: ActionStep(id: UUID(), action: click, origin: .planner), risk: notAsked.risk,
            reasons: notAsked.reasons, context: context, bundleIdentifier: nil) == .closeOrQuit)
        // Cmd+W and Cmd+Q keep their category.
        for key in ["w", "q"] {
            let press = gate.evaluate(
                step: ActionStep(id: UUID(), action: .press(try KeyCombo(key: key, modifiers: [.command])),
                                 origin: .planner),
                context: SafetyContext(target: TargetContext(app: safari, element: nil), now: now),
                taint: .contaminated(since: now, reasons: [.externalInstructions]),
                asksBefore: defaults, requestText: "lê a página")
            #expect(press.verdict == .confirm, "cmd+\(key)")
        }
    }
}
