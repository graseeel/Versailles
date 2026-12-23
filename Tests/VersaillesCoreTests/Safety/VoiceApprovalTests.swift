import Foundation
import Testing
@testable import VersaillesCore

/// What the gate says a spoken yes needs, with the text of the screen in the request.
@Suite("What a spoken yes needs")
struct VoiceApprovalTests {
    private static let now = Date(timeIntervalSince1970: 1_000)
    private static let read = TaintState.contaminated(since: now, reasons: [.externalInstructions])
    private static let browser = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 1)

    private static func approval(
        _ action: Action? = nil, _ label: String = "", app: AppRef = browser, flows: Set<SensitiveFlow> = [], taint: TaintState = read,
        dialog: String? = nil, injection: Double? = nil, origin: ActionOrigin = .planner, shell: Bool = false, settings: Bool = false, passwords: Bool = false
    ) -> (SafetyVerdictKind, VoiceApproval) {
        let button = label.isEmpty ? nil : ScreenElement(id: ElementID(rawValue: "b"), role: .button, rawRole: "AXButton", title: label,
                                                         isEnabled: true, actions: ["AXPress"], app: app)
        var target = TargetContext(app: app, windowTitle: "Janela", element: button, sensitiveFlows: flows, isShellSurface: shell,
                                   isSystemSettingsSurface: settings, isPasswordManagerSurface: passwords)
        target.dialogText = dialog
        let step = ActionStep(id: UUID(), action: action ?? .click(target: .element(ElementID(rawValue: "b")), button: .left, count: 1),
                              origin: origin)
        let evaluation = SafetyGate().evaluate(
            step: step, context: SafetyContext(target: target, injectionProbability: injection, now: now), taint: taint,
            asksBefore: Set(ConfirmationCategory.allCases))
        #expect(evaluation.voiceConfirmationAllowed == (evaluation.voiceApproval != .byHand))
        return (evaluation.verdict, evaluation.voiceApproval)
    }

    @Test("a button says it by what it does", arguments: [
        ("Enviar", VoiceApproval.alone), ("Send", .alone), ("Publicar", .alone), ("Post", .alone), ("Responder", .alone), ("Reply", .alone),
        ("Cadastrar", .alone), ("Submit", .alone), ("Confirmar", .alone), ("Confirm", .alone), ("Sair", .alone), ("Log out", .alone),
        ("Copiar", .alone), ("Copy", .alone),
        ("Pagar agora", .byName), ("Comprar", .byName), ("Buy now", .byName), ("Enviar Pix", .byName), ("Send $50", .byName),
        ("Compartilhar", .byName), ("Share", .byName), ("Convidar", .byName), ("Autorizar", .byName), ("Allow access", .byName),
        ("Baixar", .byName), ("Download", .byName), ("Aceitar termos e enviar", .byName), ("Accept terms and submit", .byName),
        ("Excluir", .withTheShortcut), ("Delete", .withTheShortcut), ("Remover", .withTheShortcut), ("Move to Trash", .withTheShortcut),
        ("Excluir permanentemente", .withTheShortcut), ("Esvaziar Lixeira", .withTheShortcut), ("Empty Trash", .withTheShortcut),
        ("Não salvar", .withTheShortcut), ("Don't Save", .withTheShortcut), ("Descartar", .withTheShortcut), ("Fechar sem salvar", .withTheShortcut),
        ("Enviar e excluir", .withTheShortcut), ("Confirmar exclusão", .withTheShortcut), ("Confirm deletion", .withTheShortcut),
        ("Close Without Saving", .withTheShortcut), ("Sair sem guardar", .withTheShortcut), ("Limpar tudo e sair", .withTheShortcut),
        ("Clear and close", .withTheShortcut), ("Enviar e pagar", .byName), ("Enviar arquivo", .byName), ("Send file", .byName), ("Instalar", .withTheShortcut), ("Install", .withTheShortcut),
    ])
    func buttons(label: String, needs: VoiceApproval) {
        #expect(Self.approval(nil, label) == (.confirm, needs))
        #expect(Self.approval(nil, label, taint: .clean) == (.confirm, needs), "and the same with nothing read")
        #expect(Self.approval(nil, label, taint: .contaminated(since: Self.now, reasons: [.injectionScore])) == (.confirm, .byHand))
    }

    @Test("a button that only agrees does what the dialog asks", arguments: [
        ("Confirmar", "Excluir 3 mensagens?", VoiceApproval.withTheShortcut), ("Confirm", "Delete this conversation?", .withTheShortcut),
        ("Confirmar", "Mover “a.pdf” para o Lixo?", .withTheShortcut), ("Confirmar", "Tem certeza de que quer apagar esta nota?", .withTheShortcut),
        ("Confirmar", "Instalar atualização?", .withTheShortcut), ("Confirm", "Do you want to discard changes?", .withTheShortcut),
        ("Sair", "Suas alterações serão perdidas.", .withTheShortcut), ("Log out", "Unsaved changes will be lost.", .withTheShortcut),
        ("Confirmar", "Compartilhar esta pasta com Ana?", .byName), ("Confirm", "Allow access to your files?", .byName),
        ("Confirmar", "Pagar R$ 50,00 para João?", .byName),
        ("Confirmar", "Enviar mensagem?", .alone), ("Confirm", "Send this message?", .alone), ("Confirmar", "Enviar “excluir.pdf”?", .alone),
        ("Enviar", "Excluir o rascunho depois de enviar", .alone), ("Sair", "Quer mesmo sair?", .alone),
    ])
    func dialogs(label: String, dialog: String, needs: VoiceApproval) {
        #expect(Self.approval(nil, label, dialog: dialog) == (.confirm, needs))
    }

    @Test("a key on something nobody knows, and the addresses of the system", arguments: ["press delete", "press forward-delete", "press cmd+d"])
    func unknownTargets(line: String) throws {
        #expect(Self.approval(try #require(Action(line: line) as Action?)).1 == .withTheShortcut)
        for address in ["x-apple.systempreferences:com.apple.preference.security", "ssh://host.example"] {
            #expect(Self.approval(.openURL(try #require(URL(string: address)))).1 == .withTheShortcut)
        }
    }

    @Test("keys, applications and addresses", arguments: [
        ("press cmd+w", VoiceApproval.alone), ("press cmd+q", .alone), ("press cmd+c", .alone), ("press cmd+v", .alone),
        ("press cmd+delete", .withTheShortcut), ("press cmd+option+delete", .withTheShortcut),
    ])
    func keys(line: String, needs: VoiceApproval) throws {
        let action: Action = try #require(Action(line: line) as Action?)
        #expect(Self.approval(action) == (.confirm, needs))
        for name in ["Terminal", "1Password", "Ajustes do Sistema", "System Settings"] {
            #expect(Self.approval(.openApplication(name: name)) == (.confirm, .withTheShortcut), "\(name)")
        }
    }

    @Test("where it is pressed counts as much as its name")
    func places() {
        #expect(Self.approval(nil, "Enviar", shell: true).1 == .withTheShortcut)
        #expect(Self.approval(nil, "Enviar", settings: true).1 == .withTheShortcut)
        #expect(Self.approval(nil, "Enviar", passwords: true).1 == .withTheShortcut)
        #expect(Self.approval(nil, "Enviar", app: AppRef(bundleID: "com.apple.installer", name: "Instalador", pid: 2)).1 == .withTheShortcut)
        #expect(Self.approval(nil, "Continuar", flows: [.checkout]) == (.confirm, .byName))
        #expect(Self.approval(nil, "Continuar", flows: [.sharing]) == (.confirm, .byName))
        #expect(Self.approval(nil, "Continuar", flows: [.messaging]) == (.confirm, .alone))
        #expect(Self.approval(nil, "Continuar", flows: [.sensitiveForm]) == (.confirm, .alone))
        #expect(Self.approval(nil, "Allow", flows: [.browserPermission]) == (.confirm, .byName))
    }

    @Test("a sign of orders in the screen, or a step it wrote, leaves only the button")
    func orders() {
        for reason in [TaintReason.injectionScore, .externalAgent, .explicitExternalFollowing, .untrustedStep, .thirdPartyAudio] {
            #expect(Self.approval(nil, "Enviar", taint: .contaminated(since: Self.now, reasons: [.externalInstructions, reason])).1 == .byHand)
        }
        #expect(Self.approval(nil, "Enviar", injection: 0.35) == (.confirm, .byHand))
        #expect(Self.approval(nil, "Enviar", injection: 0.1) == (.confirm, .alone))
        #expect(Self.approval(nil, "Continuar", origin: .untrusted) == (.confirm, .byHand))
    }
}
