import Foundation
import Testing
@testable import VersaillesCore

// Performance guard for the privacy redactor: patterns must be compiled once
// and skipped cheaply when a string cannot match them. Before that fix,
// redacting a realistic 500-element snapshot took ~200 ms in a debug build
// on the development machine (11 regex compilations per string); after it,
// ~6 ms. The threshold keeps generous slack over the fixed cost (loaded or
// slower machines) while still catching a return to per-call compilation.

@Test func redactingLargeSnapshotStaysFast() {
    let roles: [ElementRole] = [.button, .textField, .staticText, .checkbox, .link, .group, .menuItem, .tab, .image, .other]
    let words = ["Enviar", "Salvar", "Cancelar", "Mensagem", "Pesquisar contato", "Abrir arquivo relatório", "Configurações da conta", "Adicionar participante", "Baixar anexo grande", "Fechar janela", "Editar perfil", "Histórico de conversas", "Notificações", "Perfil do usuário", "Procurar na página", "Nova mensagem", "Responder conversa", "Arquivar conversa", "Marcar como lido"]
    let elements = (0..<500).map { index -> ScreenElement in
        let role = roles[index % roles.count]
        let label = index % 7 == 0 ? nil : "\(words[index % words.count]) \(index)"
        let isTextField = role == .textField
        return ScreenElement(
            id: ElementID(rawValue: "e\(index + 1)"),
            role: role,
            rawRole: "AX\(role.rawValue)",
            subrole: nil,
            title: isTextField ? nil : label,
            label: isTextField ? label : nil,
            value: isTextField ? "Texto digitado número \(index)" : nil,
            placeholder: isTextField ? "Escreva aqui" : nil,
            help: index % 10 == 0 ? "Ajuda sobre \(words[(index + 3) % words.count])" : nil,
            frame: index % 13 == 0 ? nil : Rect(x: Double(10 + (index % 40) * 8), y: Double(20 + (index % 30) * 12), width: 120, height: 28),
            isEnabled: index % 17 != 0,
            isFocused: index == 42,
            isSelected: index % 23 == 0,
            actions: index % 5 == 0 ? [] : ["AXPress"],
            depth: 2
        )
    }
    let snapshot = AccessibilitySnapshot(
        app: AppRef(bundleID: "com.example.App", name: "Example App", pid: 42),
        windowTitle: "Janela principal do aplicativo",
        elements: elements,
        capturedAt: Date(timeIntervalSince1970: 1_000),
        focusedElement: ElementID(rawValue: "e43")
    )

    let redactor = PrivacyRedactor()
    for _ in 0..<2 {
        _ = redactor.redactAccessibilitySnapshot(snapshot)
    }
    var samples: [Duration] = []
    for _ in 0..<5 {
        let start = ContinuousClock.now
        _ = redactor.redactAccessibilitySnapshot(snapshot)
        samples.append(start.duration(to: ContinuousClock.now))
    }
    samples.sort()
    let median = samples[samples.count / 2]
    #expect(median < .milliseconds(100), "median snapshot redaction took \(median)")
}
