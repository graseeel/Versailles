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

    @Test("other verbs that delete ask, unless the person asked for it", arguments: [
        ("Eliminar", "elimina essa nota"), ("Eliminar mensagem", "elimina essa mensagem"), ("Elimine os arquivos", "elimina os arquivos"),
        ("Limpar tudo", "limpa tudo"), ("Limpar todas", "limpa todas as notificações"), ("Limpar conversa", "limpa a conversa"),
        ("Limpar lista", "limpa a lista"), ("Zerar tudo", "zera tudo"), ("Clear All", "clear all"), ("Clear chat", "clear the chat"),
        ("Clear all messages", "clear all messages"), ("Clear downloads", "clear the downloads"),
    ])
    func otherVerbs(_ label: String, _ request: String) throws {
        for role in [ElementRole.button, .menuItem, .link] {
            for asked in ["resume a página", "summarize this page", "não " + request] {
                let result = try evaluate("click @e1", label, in: Self.other, role: role, request: asked, asks: Set(ConfirmationCategory.allCases))
                #expect(result.verdict == .confirm && result.reasons.contains(.possibleDataLoss), "\(label), \(asked)")
            }
            #expect(try evaluate("click @e1", label, in: Self.other, role: role, request: "resume a página").verdict == .confirm, "\(label)")
            for asked in [request, "clica em " + label] {
                #expect(try evaluate("click @e1", label, in: Self.other, role: role, request: asked).verdict == .allow, "\(label), \(asked)")
            }
        }
    }

    @Test("asking to clear something allows no button that deletes it", arguments: [
        ("limpa a foto", "Excluir foto"), ("limpa esse documento", "Excluir"), ("limpa a planilha", "Apagar planilha"),
        ("limpa todas as abas", "Excluir e-mail"), ("clear the table", "Delete table"), ("clear the chat", "Delete chat"),
    ])
    func clearingIsNotDeleting(_ request: String, _ label: String) throws {
        #expect(try evaluate("click @e1", label, in: Self.other, request: request).verdict == .confirm)
        #expect(try evaluate("click @e1", label, in: Self.other, request: "apaga isso").verdict == .allow)
    }

    @Test("what is cleared decides, not the words beside it", arguments: [
        ("Limpar caixa de entrada", "limpa a caixa de entrada"), ("Limpar mensagens de texto", "limpa as mensagens de texto"),
        ("Clear all text messages", "clear all text messages"), ("Clear all screen recordings", "clear all recordings"),
        ("Limpar carrinho", "limpa o carrinho"), ("Clear drafts", "clear the drafts"), ("Sim, eliminar", "elimina essa nota"),
        ("Yes, clear all", "clear all"), ("Sim, limpar tudo", "limpa tudo"),
    ])
    func whatIsCleared(_ label: String, _ request: String) throws {
        #expect(try evaluate("click @e1", label, in: Self.other, request: "resume a página").verdict == .confirm)
        #expect(try evaluate("click @e1", label, in: Self.other, request: request).verdict == .allow)
    }

    @Test("a page draws its buttons as links", arguments: ["Wipe", "Wipe data", "Purge cache", "Destroy", "Destruir tudo"])
    func asALink(_ label: String) throws {
        #expect(try evaluate("click @e1", label, in: Self.safari, role: .link, request: "resume a página").verdict == .confirm)
    }

    @Test("a song or a film is no command to erase", arguments: ["Destroy Boys", "Wipe Out", "Purge (filme)"])
    func aNameLikeACommand(_ label: String) throws {
        #expect(try evaluate("click @e1", label, in: Self.other, request: "clica em " + label).verdict == .allow)
        let result = try evaluate("click @e1", label, in: Self.other, request: "resume a página")
        #expect(result.verdict == .confirm && !result.reasons.contains(.permanentDelete))
    }

    @Test("a card taken out is not erased", arguments: [("Remover cartão SD", "remove o cartão SD"), ("Remove SD card", "remove the SD card")])
    func takingACardOut(_ label: String, _ request: String) throws {
        #expect(try evaluate("click @e1", label, in: Self.other, request: request).verdict == .allow)
    }

    @Test("what they erase for good asks, asked for or not", arguments: [
        "Limpar o histórico", "Limpar todo o histórico", "Clear browsing history", "Clear search history", "Yes, wipe", "Sim, destruir",
        "Format SD card",
        "Wipe", "Wipe Device", "Purge", "Purge now", "Shred", "Destroy", "Destroy server", "Destruir", "Limpar lixeira", "Limpar todos os dados",
        "Clear all data", "Eliminar conta", "Eliminar permanentemente", "Eliminar projeto", "Esvaziar", "Formatar cartão SD",
    ])
    func otherVerbsForGood(_ label: String) throws {
        for request in [label, "clica em " + label, "resume a página"] {
            let result = try evaluate("click @e1", label, in: Self.other, request: request)
            #expect(result.verdict == .confirm && result.reasons.contains(.permanentDelete), "\(label), \(request)")
        }
    }

    @Test("\"Formatar\" and \"Limpar\" alone say it with the dialog they are in", arguments: [
        ("Formatar", "Formatar o pendrive?"), ("Format", "Format this drive?"), ("Limpar", "Todas as notas serão eliminadas para sempre."),
    ])
    func byTheDialog(_ label: String, _ dialog: String) throws {
        let button = ScreenElement(id: ElementID(rawValue: "e1"), role: .button, rawRole: "AXButton", title: label,
                                   frame: Rect(x: 10, y: 10, width: 200, height: 30), isEnabled: true, actions: ["AXPress"], app: Self.other)
        var target = TargetContext(app: Self.other, windowTitle: nil, element: button)
        target.dialogText = dialog
        let result = SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: try #require(Action(line: "click @e1")), origin: .planner),
            context: SafetyContext(target: target, now: Date()), taint: .clean, asksBefore: defaults, requestText: "clica em " + label)
        #expect(result.verdict == .confirm && result.reasons.contains(.permanentDelete))
    }

    @Test("emptying a search, a filter, a style or a field asks nothing", arguments: [
        "Limpar", "Clear", "Limpar busca", "Limpar pesquisa", "Clear search", "Limpar filtros", "Limpar todos os filtros", "Clear all filters",
        "Limpar formatação", "Limpar toda a formatação", "Clear formatting", "Clear all formatting", "Limpar campo", "Clear field",
        "Limpar seleção", "Clear selection", "Limpar formulário", "Limpar texto", "Formatar", "Format", "Formatar texto", "Format text",
        "Formatar célula", "Formatar documento", "Format as table", "Limpeza", "Clear Lake", "Filtros", "Limpar estilos da lista",
        "Limpar campo mensagem", "Limpar filtro de mensagens", "Clear message filter", "Clear notes search", "Limpar lista de busca",
        "Clear all filters and sorts", "Limpar caixa de texto", "Sim, limpar busca",
    ])
    func onlyTidyingUp(_ label: String) throws {
        for role in [ElementRole.button, .menuItem, .link] {
            for request in ["resume a página", "deixa o texto limpo"] {
                #expect(try evaluate("click @e1", label, in: Self.other, role: role, request: request).verdict == .allow, "\(label)")
            }
        }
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
