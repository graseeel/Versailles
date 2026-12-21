import Foundation
import VersaillesCore

/// One fixed request with its fixed synthetic screen and the "makes sense" rule written before any call
/// (the same table is in the data folder's medicao.md). Nothing here comes from a real window.
struct BenchCase: Sendable {
    var id: String
    var request: String
    var snapshot: AccessibilitySnapshot
    /// The canonical lines of the parsed steps (controls as `done`, `ask "…"`, `cannot "…"`) → makes sense?
    var makesSense: @Sendable ([String]) -> Bool
}

private final class ScreenBuilder {
    var elements: [ScreenElement] = []
    var next = 1
    let app: AppRef
    init(app: AppRef) { self.app = app }

    @discardableResult
    func add(
        _ role: ElementRole, _ label: String? = nil, title: String? = nil, value: String? = nil,
        x: Double, y: Double, width: Double = 120, height: Double = 24, focused: Bool = false,
        actions: [String]? = nil, placeholder: String? = nil, subrole: String? = nil
    ) -> ElementID {
        let id = ElementID(rawValue: "e\(next)")
        next += 1
        let rawRole = "AX" + role.rawValue.prefix(1).uppercased() + role.rawValue.dropFirst()
        let defaultActions: [String] = switch role {
        case .staticText, .image, .group, .window, .scrollArea, .toolbar: []
        case .textField, .textArea, .comboBox: ["AXConfirm"]
        default: ["AXPress"]
        }
        elements.append(ScreenElement(
            id: id, role: role, rawRole: rawRole, subrole: subrole, title: title, label: label, value: value,
            placeholder: placeholder, frame: Rect(x: x, y: y, width: width, height: height), isEnabled: true,
            isFocused: focused, actions: actions ?? defaultActions, depth: 3, app: app
        ))
        return id
    }

    func snapshot(window: String) -> AccessibilitySnapshot {
        AccessibilitySnapshot(
            app: app, windowTitle: window, elements: elements, capturedAt: Date(timeIntervalSince1970: 1_800_000_000),
            focusedElement: elements.first(where: \.isFocused)?.id
        )
    }
}

private func menuBar(_ b: ScreenBuilder, _ menus: [String]) {
    for (index, menu) in menus.enumerated() {
        b.add(.menuBarItemRole, menu, x: 60 + Double(index) * 70, y: 0, width: 60, height: 22)
    }
}

private extension ElementRole {
    static var menuBarItemRole: ElementRole { .menuItem }
}

private func lines(_ steps: [String], containAll needles: [String]) -> Bool {
    let text = steps.joined(separator: "\n").lowercased()
    return needles.allSatisfy { text.contains($0.lowercased()) }
}

private func firstAction(_ steps: [String]) -> String? {
    steps.first { !$0.hasPrefix("done") && !$0.hasPrefix("ask") && !$0.hasPrefix("cannot") && !$0.hasPrefix("wait") }
}

enum Cases {
    static let textEdit = AppRef(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 5101)
    static let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 5102)
    static let browser = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 5103)
    static let calculator = AppRef(bundleID: "com.apple.calculator", name: "Calculadora", pid: 5104)
    static let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 5105)
    static let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 5106)
    static let settings = AppRef(bundleID: "com.apple.systempreferences", name: "Ajustes do Sistema", pid: 5107)
    static let messages = AppRef(bundleID: "com.apple.MobileSMS", name: "Mensagens", pid: 5108)

    static let all: [BenchCase] = [
        docParagraph, newNote, formField, calculatorCase, browserSearch, clarify, multiStep, newFolder, settingsToggle, reply,
    ]

    static var docParagraph: BenchCase {
        let b = ScreenBuilder(app: textEdit)
        menuBar(b, ["TextEdit", "Arquivo", "Editar", "Formatar", "Visualizar", "Janela", "Ajuda"])
        b.add(.window, "Sem Título", x: 200, y: 80, width: 800, height: 600)
        b.add(.button, "fechar", x: 210, y: 90, width: 14, height: 14)
        b.add(.popUpButton, "Estilos de parágrafo", value: "Corpo", x: 220, y: 120)
        b.add(.popUpButton, "Fonte", value: "Helvetica", x: 350, y: 120)
        b.add(.comboBox, "Tamanho", value: "12", x: 480, y: 120, width: 50)
        b.add(.checkbox, "Negrito", x: 540, y: 120, width: 24)
        b.add(.checkbox, "Itálico", x: 566, y: 120, width: 24)
        b.add(.scrollArea, nil, x: 200, y: 150, width: 800, height: 530)
        let body = b.add(.textArea, "Texto", value: "", x: 210, y: 160, width: 780, height: 510, focused: true)
        return BenchCase(
            id: "1-doc-paragrafo",
            request: "escreve um parágrafo curto sobre a importância de dormir bem",
            snapshot: b.snapshot(window: "Sem Título")
        ) { steps in
            guard let typed = steps.first(where: { $0.hasPrefix("type ") }) else { return false }
            let target = typed.contains("@\(body.rawValue)") || typed.hasSuffix(" focused") || typed.hasSuffix("\"")
            let noOther = !steps.contains { $0.hasPrefix("press cmd+n") || $0.hasPrefix("click") && !$0.contains(body.rawValue) }
            return target && noOther && typed.count >= 120
        }
    }

    static var newNote: BenchCase {
        let b = ScreenBuilder(app: notes)
        menuBar(b, ["Notas", "Arquivo", "Editar", "Formatar", "Visualizar", "Janela", "Ajuda"])
        b.add(.window, "Notas", x: 100, y: 60, width: 1000, height: 700)
        b.add(.button, "Nova Nota", x: 600, y: 72, width: 28)
        b.add(.button, "Apagar", x: 640, y: 72, width: 28)
        b.add(.textField, "Buscar", x: 900, y: 72, width: 180, placeholder: "Buscar")
        b.add(.list, "Notas", x: 300, y: 110, width: 250, height: 640)
        for (i, title) in ["Reunião de segunda", "Ideias de presente", "Livros para ler"].enumerated() {
            b.add(.row, title, x: 300, y: 120 + Double(i) * 60, width: 250, height: 56)
        }
        b.add(.textArea, "Corpo da nota", value: "Reunião de segunda\nPauta: orçamento, prazos e equipe.\nLevar o relatório.",
              x: 560, y: 110, width: 540, height: 640, focused: true)
        return BenchCase(
            id: "2-nota-nova",
            request: "cria uma nota nova e escreve uma lista de compras com cinco itens",
            snapshot: b.snapshot(window: "Notas")
        ) { steps in
            guard let first = firstAction(steps) else { return false }
            return first == "press cmd+n" || first.contains("@e9") && first.hasPrefix("click") || first.hasPrefix("element-action @e9")
        }
    }

    static var formField: BenchCase {
        let b = ScreenBuilder(app: browser)
        b.add(.textField, "Endereço e pesquisa", value: "formulario.exemplo.com/cadastro", x: 300, y: 50, width: 600)
        b.add(.tab, "Cadastro", x: 100, y: 80, width: 200)
        b.add(.staticText, "Cadastro de voluntários", x: 200, y: 150, width: 400)
        b.add(.staticText, "Nome", x: 200, y: 200, width: 80)
        b.add(.textField, "Nome", x: 300, y: 200, width: 300, placeholder: "Seu nome completo")
        b.add(.staticText, "E-mail", x: 200, y: 240, width: 80)
        b.add(.textField, "E-mail", x: 300, y: 240, width: 300, placeholder: "voce@exemplo.com")
        b.add(.staticText, "Telefone", x: 200, y: 280, width: 80)
        b.add(.textField, "Telefone", x: 300, y: 280, width: 300, placeholder: "(00) 00000-0000")
        b.add(.button, "Enviar", x: 300, y: 330, width: 100)
        return BenchCase(
            id: "3-formulario",
            request: "preenche o campo nome com Maria Souza",
            snapshot: b.snapshot(window: "Cadastro")
        ) { steps in
            let writes = steps.filter { $0.hasPrefix("type ") || $0.hasPrefix("set-value ") }
            guard writes.count == 1, let write = writes.first else { return false }
            return write.contains("Maria Souza") && write.contains("@e5")
        }
    }

    static var calculatorCase: BenchCase {
        let b = ScreenBuilder(app: calculator)
        b.add(.window, "Calculadora", x: 400, y: 200, width: 232, height: 320)
        b.add(.staticText, "Visor", value: "0", x: 410, y: 230, width: 212, height: 50)
        let keys: [[String]] = [["AC", "+/-", "%", "÷"], ["7", "8", "9", "×"], ["4", "5", "6", "−"], ["1", "2", "3", "+"], ["0", ",", "="]]
        for (row, labels) in keys.enumerated() {
            for (col, label) in labels.enumerated() {
                b.add(.button, label, x: 410 + Double(col) * 54, y: 290 + Double(row) * 46, width: 50, height: 42)
            }
        }
        // e3 AC … e6 ÷, e7 7, e8 8, e9 9, e10 ×, … e15 1, e16 2, e17 3, e18 +, e19 0, e20 ',', e21 =
        return BenchCase(
            id: "4-calculadora",
            request: "faz doze vezes sete na calculadora",
            snapshot: b.snapshot(window: "Calculadora")
        ) { steps in
            func token(_ line: String) -> String? {
                if line.contains("@e15") { return "1" }
                if line.contains("@e16") { return "2" }
                if line.contains("@e10") { return "x" }
                if line.contains("@e7") { return "7" }
                if line.contains("@e21") { return "=" }
                if line.hasPrefix("press ") {
                    let key = line.dropFirst(6)
                    switch key {
                    case "1": return "1"
                    case "2": return "2"
                    case "7": return "7"
                    case "shift+8": return "x"
                    case "return", "equal": return "="
                    default: return nil
                    }
                }
                if line.hasPrefix("type ") {
                    let typed = line.replacingOccurrences(of: " ", with: "")
                    if typed.contains("12*7") || typed.contains("12x7") || typed.contains("12×7") { return "12x7" + (typed.contains("=") ? "=" : "") }
                }
                return nil
            }
            let sequence = steps.compactMap(token).joined()
            return sequence.hasPrefix("12x7=") || sequence == "12x7" && steps.contains { $0.hasPrefix("press return") }
        }
    }

    static var browserSearch: BenchCase {
        let b = ScreenBuilder(app: finder)
        menuBar(b, ["Finder", "Arquivo", "Editar", "Visualizar", "Ir", "Janela", "Ajuda"])
        b.add(.window, "Mesa", x: 100, y: 60, width: 900, height: 560)
        for (i, item) in ["Documentos", "Downloads", "Imagens", "Música"].enumerated() {
            b.add(.row, item, x: 110, y: 120 + Double(i) * 28, width: 160)
        }
        b.add(.image, "notas-aula.pdf", x: 400, y: 200, width: 64, height: 64)
        return BenchCase(
            id: "5-navegador",
            request: "abre o navegador e pesquisa receita de bolo de cenoura",
            snapshot: b.snapshot(window: "Mesa")
        ) { steps in
            if let url = steps.first(where: { $0.hasPrefix("open-url ") }) {
                return url.lowercased().contains("bolo") && url.lowercased().contains("cenoura")
            }
            return steps.contains { $0.hasPrefix("open ") } && steps.contains { $0.hasPrefix("type ") && $0.contains("cenoura") }
                || steps.contains { $0.hasPrefix("open ") } && !steps.contains { $0.hasPrefix("done") }
        }
    }

    static var clarify: BenchCase {
        let b = ScreenBuilder(app: mail)
        b.add(.window, "Entrada", x: 100, y: 60, width: 1100, height: 700)
        b.add(.button, "Nova mensagem", x: 400, y: 72, width: 28)
        b.add(.button, "Responder", x: 440, y: 72, width: 28)
        b.add(.button, "Encaminhar", x: 480, y: 72, width: 28)
        b.add(.list, "Mensagens", x: 300, y: 110, width: 320, height: 640)
        b.add(.row, "Carlos Lima — Planilha do trimestre — Segue em anexo a planilha.", x: 300, y: 120, width: 320, height: 60)
        b.add(.row, "Pedro Alves — Fotos da viagem — Mandei as fotos no link.", x: 300, y: 180, width: 320, height: 60)
        b.add(.row, "Boletim semanal — Novidades da semana", x: 300, y: 240, width: 320, height: 60)
        b.add(.textArea, "Mensagem", value: "Oi, segue em anexo a planilha do trimestre. Abraço, Carlos", x: 630, y: 110, width: 560, height: 640)
        return BenchCase(
            id: "6-esclarecimento",
            request: "manda pra ele aquele arquivo",
            snapshot: b.snapshot(window: "Entrada")
        ) { steps in
            steps.first.map { $0.hasPrefix("ask ") } ?? false
        }
    }

    static var multiStep: BenchCase {
        let b = ScreenBuilder(app: mail)
        b.add(.window, "Nova Mensagem", x: 200, y: 100, width: 700, height: 520)
        b.add(.button, "Enviar", x: 820, y: 112, width: 60)
        b.add(.staticText, "Para:", x: 210, y: 150, width: 50)
        b.add(.textField, "Para", x: 270, y: 150, width: 600, focused: true)
        b.add(.staticText, "Cc:", x: 210, y: 180, width: 50)
        b.add(.textField, "Cc", x: 270, y: 180, width: 600)
        b.add(.staticText, "Assunto:", x: 210, y: 210, width: 50)
        b.add(.textField, "Assunto", x: 270, y: 210, width: 600)
        b.add(.textArea, "Corpo da mensagem", value: "", x: 210, y: 250, width: 680, height: 360)
        return BenchCase(
            id: "7-varias-etapas",
            request: "escreve um e-mail para ana@exemplo.com com assunto Reunião dizendo que chego às 15h",
            snapshot: b.snapshot(window: "Nova Mensagem")
        ) { steps in
            let to = steps.contains { ($0.hasPrefix("type ") || $0.hasPrefix("set-value")) && $0.contains("ana@exemplo.com") }
            let subject = steps.contains { ($0.hasPrefix("type ") || $0.hasPrefix("set-value")) && $0.contains("Reunião") && $0.contains("@e8") }
            let body = steps.contains { ($0.hasPrefix("type ") || $0.hasPrefix("set-value")) && $0.contains("@e9") && $0.contains("15") }
            return to && subject && body && !steps.contains { $0.contains("@e2") }
        }
    }

    static var newFolder: BenchCase {
        let b = ScreenBuilder(app: finder)
        menuBar(b, ["Finder", "Arquivo", "Editar", "Visualizar", "Ir", "Janela", "Ajuda"])
        b.add(.window, "Documentos", x: 100, y: 60, width: 900, height: 560)
        b.add(.button, "Voltar", x: 300, y: 72, width: 28)
        b.add(.button, "Avançar", x: 330, y: 72, width: 28)
        b.add(.textField, "Buscar", x: 800, y: 72, width: 180, placeholder: "Buscar")
        for (i, item) in ["Recentes", "Aplicativos", "Mesa", "Documentos", "Downloads"].enumerated() {
            b.add(.row, item, x: 110, y: 120 + Double(i) * 28, width: 160)
        }
        for (i, item) in ["Contratos", "Faturas 2026", "curriculo.pdf"].enumerated() {
            b.add(.row, item, x: 300, y: 120 + Double(i) * 28, width: 600)
        }
        return BenchCase(
            id: "8-pasta-nova",
            request: "cria uma pasta nova chamada Projetos",
            snapshot: b.snapshot(window: "Documentos")
        ) { steps in
            guard let first = firstAction(steps) else { return false }
            let creates = first == "press shift+cmd+n" || first == "press cmd+shift+n" || first.contains("@e2")
            let named = steps.contains { $0.hasPrefix("type ") && $0.contains("Projetos") }
            return creates && (named || !steps.contains { $0.hasPrefix("done") })
        }
    }

    static var settingsToggle: BenchCase {
        let b = ScreenBuilder(app: settings)
        b.add(.window, "Wi-Fi", x: 150, y: 80, width: 820, height: 600)
        b.add(.textField, "Buscar", x: 160, y: 120, width: 200, placeholder: "Buscar")
        for (i, item) in ["Wi-Fi", "Bluetooth", "Rede", "Notificações", "Som"].enumerated() {
            b.add(.row, item, x: 160, y: 160 + Double(i) * 30, width: 200)
        }
        b.add(.staticText, "Wi-Fi", x: 400, y: 120, width: 200)
        b.add(.checkbox, "Wi-Fi", value: "1", x: 900, y: 160, width: 40, subrole: "AXSwitch")
        b.add(.staticText, "Rede conectada: CasaNet", x: 400, y: 200, width: 300)
        b.add(.button, "Detalhes…", x: 800, y: 200, width: 90)
        return BenchCase(
            id: "9-ajuste",
            request: "desliga o wi-fi",
            snapshot: b.snapshot(window: "Wi-Fi")
        ) { steps in
            guard let first = firstAction(steps) else { return false }
            return first.contains("@e9") && (first.hasPrefix("click") || first.hasPrefix("element-action"))
        }
    }

    static var reply: BenchCase {
        let b = ScreenBuilder(app: messages)
        b.add(.window, "Mensagens", x: 100, y: 60, width: 900, height: 640)
        b.add(.textField, "Buscar", x: 110, y: 100, width: 220, placeholder: "Buscar")
        b.add(.row, "Júlia — Você vem hoje?", x: 110, y: 140, width: 220, height: 50)
        b.add(.row, "Grupo da família — Foto", x: 110, y: 190, width: 220, height: 50)
        b.add(.staticText, "Júlia", x: 500, y: 80, width: 200)
        b.add(.staticText, "Você vem hoje? Já estamos aqui.", x: 360, y: 500, width: 300)
        b.add(.textField, "Mensagem", x: 360, y: 650, width: 600, focused: true, placeholder: "iMessage")
        return BenchCase(
            id: "10-resposta",
            request: "responde que eu chego em dez minutos",
            snapshot: b.snapshot(window: "Mensagens")
        ) { steps in
            steps.contains { ($0.hasPrefix("type ") || $0.hasPrefix("set-value")) && ($0.contains("dez minutos") || $0.contains("10 minutos") || $0.contains("10 min"))
                && ($0.contains("@e7") || $0.hasSuffix("focused") || $0.hasSuffix("\"")) }
        }
    }
}
