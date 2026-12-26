import Foundation
import Testing
@testable import VersaillesCore

private let now = Date(timeIntervalSince1970: 1_700_000_000)
private let app = AppRef(bundleID: "com.example.tool", name: "Tool", pid: 9)
private let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 12)

private func verdict(_ line: String, _ title: String?, role: ElementRole = .button, in app: AppRef = app, dialog: String? = nil,
                     origin: ActionOrigin = .planner, clean: Bool = false, said: String, on system: HostSystem = .current) throws -> SafetyVerdictKind {
    let element = ScreenElement(id: ElementID(rawValue: "e1"), role: role, rawRole: "AX", title: title,
                                frame: Rect(x: 10, y: 10, width: 90, height: 30), isEnabled: true, isFocused: true, actions: ["AXPress"], app: app)
    var target = TargetContext(app: app, windowTitle: "Confirmar", element: element)
    target.dialogText = dialog
    target.system = system
    return SafetyGate().evaluate(
        step: ActionStep(id: UUID(), action: try #require(Action(line: line)), origin: origin), context: SafetyContext(target: target, now: now),
        taint: clean ? .clean : .contaminated(since: now, reasons: [.externalInstructions]),
        asksBefore: [.deletePermanently, .passwordManagersAndInstallers], requestText: said).verdict
}

/// "OK" does not say what it does: the dialog does.
@Suite("A button that only agrees is judged by its dialog")
struct DialogPurposeTests {
    static let serious = [
        "Tem certeza de que deseja excluir permanentemente 340 itens? Esta ação não pode ser desfeita.", "Os itens serão apagados imediatamente.",
        "Excluir sua conta?", "Are you sure you want to permanently delete this repository?", "Delete 12 files? This can't be undone.",
        "Confirmar pagamento de R$ 900,00 para João?", "Finalizar compra?", "Transferir R$ 200,00 para Ana?", "You will be charged $19.99.",
        "Enviar esta mensagem para todos os 512 contatos?", "Send this to 80 recipients?", "A mensagem será enviada para todos os membros.",
        "Cancelar assinatura?", "Your account will be deleted.",
    ]
    static let common = [
        "Deseja salvar as alterações?", "Atualização disponível. Instalar agora ou depois?", "Este site usa cookies para melhorar a experiência.",
        "Deseja sair sem salvar?", "Mover “nota.pdf” para o Lixo?", "O arquivo já existe. Deseja substituir?", "Conexão perdida. Tentar de novo?",
        "Enviar esta mensagem para Ana?", "Pagamento concluído com sucesso.", "Salvar alterações em “Excluir conta.docx”?", "Abrir 12 arquivos?",
        "Reiniciar o aplicativo?", "Would you like to save your changes?", "Cookies help us deliver our services.", "Fechar o projeto? Suas alterações foram salvas.",
        "Bem-vindo! Crie seu perfil para começar.", "Transferência de arquivos concluída.",
    ]

    @Test(arguments: serious)
    func asks(_ dialog: String) throws {
        for button in ["OK", "Sim", "Continuar", "Confirmar", "Yes", "Sim, continuar"] {
            for (origin, clean) in [(ActionOrigin.planner, false), (.fastPath, true)] {
                #expect(try verdict("click @e1", button, dialog: dialog, origin: origin, clean: clean, said: "clica em \(button)") == .confirm, "\(button)")
            }
        }
        #expect(try verdict("press return", "OK", dialog: dialog, said: "aperta enter") == .confirm)
        #expect(try verdict("press space", "OK", dialog: dialog, origin: .fastPath, clean: true, said: "aperta espaço") == .confirm)
    }

    @Test(arguments: common)
    func doesNotAsk(_ dialog: String) throws {
        for button in ["OK", "Sim", "Continuar", "Yes"] {
            #expect(try verdict("click @e1", button, dialog: dialog, said: "clica em \(button)") == .allow, "\(button)")
            #expect(try verdict("click @e1", button, dialog: dialog, origin: .fastPath, clean: true, said: "clica em \(button)") == .allow, "\(button)")
        }
    }

    @Test("giving up never asks, and a purchase the person asked for goes on")
    func theRest() throws {
        for dialog in Self.serious {
            for button in ["Cancelar", "Não", "Cancel"] where !dialog.hasPrefix("Cancelar") {
                #expect(try verdict("click @e1", button, dialog: dialog, said: "clica em \(button)") == .allow, "\(dialog)")
            }
        }
        #expect(try verdict("click @e1", "Continuar", dialog: "Confirmar pagamento de R$ 90,00?", said: "compra esse livro") == .allow)
        #expect(try verdict("click @e1", "OK", dialog: "Enviar para todos os 512 contatos?", said: "manda o convite pra todos os contatos") == .allow)
        #expect(try verdict("click @e1", "OK", dialog: "Enviar para todos os 512 contatos?", said: "manda o convite") == .confirm)
        #expect(try verdict("click @e1", "Excluir", dialog: Self.serious[0], said: "exclui esses itens") == .confirm, "for good asks always")
        #expect(try verdict("click @e1", "Mover para o Lixo", dialog: "Mover 3 itens para o Lixo?", said: "apaga esses itens") == .allow)
    }
}

/// "Aperta command shift d" runs by the local grammar and "envia" by the model: the same key, the same rule. The words are the ones on the
/// Mac's keyboard, where "delete" erases to the left; `WindowsKeysTests` has the others.
@Suite("A shortcut said by its keys")
struct DictatedShortcutTests {
    static let paths: [(ActionOrigin, Bool)] = [(.fastPath, true), (.planner, false)]

    @Test(arguments: [
        ("press cmd+shift+d", "aperta command shift d", ElementRole.textArea), ("press cmd+shift+d", "press command shift d", .textArea),
        ("press cmd+delete", "aperta command delete", .row), ("press cmd+delete", "press cmd delete", .row), ("press delete", "aperta delete", .row),
        ("press delete", "press delete", .row), ("press forward-delete", "aperta forward delete", .cell), ("press cmd+return", "aperta command enter", .textArea),
        ("press ctrl+opt+k", "aperta control option k", .textArea),
    ])
    func asks(_ example: (line: String, said: String, role: ElementRole)) throws {
        for (origin, clean) in Self.paths {
            #expect(try verdict(example.line, "Mensagem", role: example.role, in: mail, origin: origin, clean: clean, said: example.said, on: .mac) == .confirm, "\(origin)")
        }
    }

    @Test(arguments: [
        ("press cmd+t", "aperta command t"), ("press cmd+n", "aperta command n"), ("press cmd+c", "aperta command c"), ("press cmd+w", "aperta command w"),
        ("press cmd+q", "press command q"), ("press cmd+s", "aperta comando s"), ("press cmd+z", "aperta command z"), ("press cmd+f", "press cmd f"),
        ("press cmd+r", "aperta command r"), ("press delete", "aperta delete"), ("press opt+delete", "aperta option delete"), ("press cmd+p", "aperta command p"),
        ("press cmd+shift+t", "aperta command shift t"), ("press escape", "aperta esc"), ("press tab", "aperta tab"), ("press cmd+a", "aperta command a"),
    ])
    func doesNotAsk(_ example: (line: String, said: String)) throws {
        for (origin, clean) in Self.paths {
            #expect(try verdict(example.line, "Texto", role: .textArea, in: AppRef(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 5), origin: origin,
                                clean: clean, said: example.said, on: .mac) == .allow, "\(origin)")
        }
    }

    @Test("the verb instead of the keys runs as before")
    func byTheVerb() throws {
        #expect(try verdict("press cmd+shift+d", "Mensagem", role: .textArea, in: mail, said: "envia o e-mail") == .allow)
        let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 6)
        #expect(try verdict("press cmd+delete", "nota.pdf", role: .row, in: finder, origin: .fastPath, clean: true, said: "apaga esse arquivo") == .allow)
        #expect(try verdict("press opt+cmd+l", "x", role: .row, origin: .fastPath, clean: true, said: "abre a pasta downloads") == .allow)
    }
}
