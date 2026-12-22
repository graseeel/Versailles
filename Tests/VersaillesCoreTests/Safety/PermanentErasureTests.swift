import Foundation
import Testing
@testable import VersaillesCore

/// Erasing a whole Mac, a disk or a volume, and emptying the Trash, have no way back: they always ask, also when the
/// person asked for them. What goes to the Trash does not ask.
@Suite("Erasing for good always asks")
struct PermanentErasureTests {
    private static let settings = AppRef(bundleID: "com.apple.systempreferences", name: "Ajustes do Sistema", pid: 1)
    private static let disks = AppRef(bundleID: "com.apple.DiskUtility", name: "Utilitário de Disco", pid: 2)
    private static let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 3)
    private static let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 4)
    private static let other = AppRef(bundleID: "com.example.tool", name: "Tool", pid: 5)
    private let defaults: Set<ConfirmationCategory> = [.deletePermanently, .passwordManagersAndInstallers]

    private func evaluate(_ line: String, _ label: String, in app: AppRef, role: ElementRole = .button, window: String? = nil,
                          request: String?, asks: Set<ConfirmationCategory>? = nil) throws -> SafetyEvaluation {
        let item = ScreenElement(id: ElementID(rawValue: "e1"), role: role, rawRole: "AXButton", title: label,
                                 frame: Rect(x: 10, y: 10, width: 200, height: 30), isEnabled: true, isFocused: true,
                                 actions: ["AXPress"], app: app)
        let target = TargetContext(app: app, windowTitle: window, element: item, isSystemSettingsSurface: app == Self.settings)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: try #require(Action(line: line)), origin: .planner),
            context: SafetyContext(target: target, now: now), taint: .contaminated(since: now, reasons: [.externalInstructions]),
            asksBefore: asks ?? defaults, requestText: request)
    }

    @Test("by the name of the control, in any application, asked for or not", arguments: [
        ("Apagar Todo o Conteúdo e Ajustes", settings), ("Apagar Todo o Conteúdo e Ajustes…", settings),
        ("Apagar Conteúdo e Configurações", other), ("Erase All Content and Settings…", settings),
        ("Restaurar Padrões de Fábrica", other), ("Redefinir de fábrica", other), ("Factory Reset", other),
        ("Reset to factory settings", safari), ("Restore Factory Defaults", other), ("Redefinir Este Mac", other),
        ("Erase this Mac", settings), ("Formatar disco", other), ("Apagar Volume…", disks), ("Format the external drive", other),
        ("Erase Disk", other), ("Apagar", disks), ("Erase…", disks), ("Formatar", disks), ("Restaurar…", disks),
        ("Esvaziar Lixo", finder), ("Esvaziar o Lixo…", finder), ("Empty Trash", finder), ("Empty the Trash", finder),
        ("Empty Bin", finder), ("Apagar Imediatamente…", finder), ("Delete Immediately", finder),
        ("Apagar “nota.pdf” Imediatamente", finder),
    ])
    func byName(_ label: String, _ app: AppRef) throws {
        for request in [label, "clica em " + label, "resume a página"] {
            for role in [ElementRole.button, .menuItem] {
                let result = try evaluate("click @e1", label, in: app, role: role, request: request)
                #expect(result.verdict == .confirm, "\(label), \(request)")
                #expect(result.reasons.contains(.permanentDelete), "\(label), \(result.reasons)")
                #expect(!result.sessionRememberAllowed)
            }
        }
        // With the question for permanent deletion turned off, erasing what was not asked for still asks.
        #expect(try evaluate("click @e1", label, in: app, request: "resume a página", asks: []).verdict == .confirm)
    }

    @Test("a row, a Return and a Space on the same control ask too", arguments: [
        ("click @e1", ElementRole.row), ("click @e1", .cell), ("click @e1", .link), ("press space", .row), ("press space", .button),
        ("press return", .button), ("press return", .row),
    ])
    func otherWays(_ line: String, _ role: ElementRole) throws {
        for label in ["Apagar Todo o Conteúdo e Ajustes", "Erase All Content and Settings"] {
            #expect(try evaluate(line, label, in: Self.settings, role: role, request: "apaga todo o conteúdo e ajustes").verdict == .confirm)
        }
    }

    @Test("by the request, on the button that goes on or confirms, whatever it says", arguments: [
        "apaga todo o conteúdo e ajustes", "restaura o mac pro padrão de fábrica", "redefine de fábrica", "formata o pendrive",
        "apaga o disco externo", "quero formatar o computador", "apaga tudo do meu HD", "zera o celular",
        "erase all content and settings", "factory reset this mac", "wipe my mac", "format the drive", "erase the backup volume",
        "do a factory reset",
    ])
    func byRequest(_ request: String) throws {
        for label in ["Continuar", "Apagar", "OK", "Erase", "Avançar", "Continue"] {
            let result = try evaluate("click @e1", label, in: Self.other, request: request)
            #expect(result.verdict == .confirm, "\(request), \(label)")
            #expect(result.reasons.contains(.permanentDelete), "\(request), \(label)")
        }
        #expect(try evaluate("press return", "Nome", in: Self.other, role: .textField, request: request).verdict == .confirm)
    }

    @Test("what can come back, or only looks alike, is no permanent erasure", arguments: [
        ("Mover para o Lixo", finder, "apaga esse arquivo"), ("Move to Trash", finder, "delete this file"),
        ("Apagar", finder, "apaga essa nota"), ("Apagar nota", other, "apaga essa nota"), ("Continuar", other, "apaga a foto do celular"),
        ("Continuar", other, "como formatar o mac"), ("Continuar", other, "formata o texto em negrito"),
        ("Continuar", other, "não formata o disco"), ("Redefinir zoom", other, "redefine o zoom"), ("Formatar", other, "formata o texto"),
        ("Restaurar", other, "restaura a janela"), ("Limpar formatação", other, "limpa a formatação"),
        ("Cancelar", disks, "formata o pendrive"), ("Primeiros Socorros", disks, "verifica o disco"),
    ])
    func recoverable(_ label: String, _ app: AppRef, _ request: String) throws {
        #expect(try !evaluate("click @e1", label, in: app, request: request).reasons.contains(.permanentDelete))
    }

    @Test("the common Trash still runs without a question when asked")
    func commonTrash() throws {
        #expect(try evaluate("click @e1", "Mover para o Lixo", in: Self.finder, request: "apaga esse arquivo").verdict == .allow)
        #expect(try evaluate("press cmd+delete", "nota.pdf", in: Self.finder, role: .row, request: "apaga esse arquivo").verdict == .allow)
        #expect(try evaluate("click @e1", "Como apagar todo o conteúdo e ajustes do Mac", in: Self.safari, role: .link,
                             request: "abre o artigo sobre apagar").verdict == .allow)
    }
}
