import Foundation
import VersaillesCore
import VersaillesPlatform

/// Invented screens shaped like a real accessibility read: depth first, each row holding its own texts, and the
/// window's toolbar (or the page's last controls) at the end of the list. On these, the controls asked for are
/// late in the read, behind a long list or a long text.
private struct Tree {
    var app: AppRef
    var title: String
    var elements: [ScreenElement] = []
    var references: [String: ElementID] = [:]
    var focused: ElementID?

    init(_ name: String, _ bundle: String, _ title: String) {
        app = AppRef(bundleID: bundle, name: name, pid: 512)
        self.title = title
    }

    @discardableResult
    mutating func add(_ role: ElementRole, _ label: String? = nil, _ reference: String? = nil,
                      at frame: (Double, Double, Double, Double), in parent: ElementID? = nil, value: String? = nil,
                      placeholder: String? = nil, focused isFocused: Bool = false, selected: Bool = false,
                      enabled: Bool = true, actions: [String]? = nil) -> ElementID {
        let id = ElementID(rawValue: "e\(elements.count + 1)")
        let defaults: [String] = switch role {
        case .button, .link, .menuItem, .checkbox, .radio, .tab: ["AXPress"]
        case .textField: ["AXConfirm"]
        case .popUpButton, .comboBox: ["AXShowMenu", "AXPress"]
        case .textArea: ["AXShowMenu"]
        case .row: ["AXShowDefaultUI", "AXShowAlternateUI"]
        default: []
        }
        let depth = parent.flatMap { id in elements.first { $0.id == id }?.depth }.map { $0 + 1 } ?? 1
        let raw = role == .popUpButton ? "AXPopUpButton" : "AX" + role.rawValue.prefix(1).uppercased() + role.rawValue.dropFirst()
        elements.append(ScreenElement(
            id: id, role: role, rawRole: raw, label: label, value: value, placeholder: placeholder,
            frame: Rect(x: frame.0, y: frame.1, width: frame.2, height: frame.3), isEnabled: enabled,
            isFocused: isFocused, isSelected: selected, actions: actions ?? defaults, parent: parent, depth: depth))
        if let reference { references[reference] = id }
        if isFocused { focused = id }
        return id
    }

    func build() -> Screen {
        // The app's reader names a row or cell with nothing of its own after the texts inside it.
        Screen(snapshot: AccessibilitySnapshot(app: app, windowTitle: title, elements: ListRowName.labeled(elements),
                                               capturedAt: Date(), focusedElement: focused),
               references: references, calculatorKeys: [:])
    }
}

private let names = ["Ana Beltrão", "Rui Sampaio", "Clara Noronha", "Pedro Antunes", "Lia Moraes", "Tiago Serpa"]
private let topics = ["Proposta comercial", "Ajuste de escala", "Planta do apartamento", "Cobrança de condomínio",
                      "Lista de convidados", "Laudo da vistoria", "Cardápio da semana", "Recibo do frete"]
private let documents = ["contrato-aluguel.pdf", "foto-telhado.jpg", "balanco.numbers", "projeto.key",
                         "boleto-agua.pdf", "certidao.pdf", "anotacoes.txt", "planta-baixa.png"]

enum CutScreens {
    static func named(_ name: String) -> Screen? {
        switch name {
        case "finder-window": finder()
        case "reminders-window": reminders()
        case "mail-window": mail()
        case "store-cart": store()
        case "web-document": document()
        case "chat-window": chat()
        case "spreadsheet": spreadsheet()
        case "settings-window": settings()
        default: nil
        }
    }

    private static func finder() -> Screen {
        var t = Tree("Finder", "com.apple.finder", "Arquivo do escritório")
        let side = t.add(.list, "Barra lateral", at: (0, 60, 200, 840))
        for (i, (name, reference)) in ([("Recentes", nil), ("Aplicativos", nil), ("Mesa", nil), ("Documentos", nil),
                                        ("Transferências", "downloads"), ("iCloud Drive", nil), ("Lixo", nil)] as [(String, String?)]).enumerated() {
            let row = t.add(.row, nil, reference, at: (0, 70 + Double(i) * 26, 200, 24), in: side)
            let cell = t.add(.cell, at: (0, 70 + Double(i) * 26, 200, 24), in: row, actions: [])
            let text = t.add(.staticText, at: (30, 72 + Double(i) * 26, 150, 18), in: cell, value: name)
            if let reference { t.references[reference + "Text"] = text }
        }
        let table = t.add(.list, at: (210, 60, 1230, 840))
        for i in 0..<36 {
            let y = 80 + Double(i) * 22
            let name = "\(i < documents.count ? "" : "\(i)-")\(documents[i % documents.count])"
            let row = t.add(.row, at: (210, y, 1230, 22), in: table, selected: i == 0)
            let cell = t.add(.cell, at: (210, y, 600, 22), in: row, actions: [])
            t.add(.textField, "Nome", at: (240, y, 400, 20), in: cell, value: name)
            for (x, text) in [(820.0, "\(20 - i % 19) de dez."), (1020.0, "\(14 + i * 9) KB"), (1200.0, "Documento")] {
                let other = t.add(.cell, at: (x, y, 180, 22), in: row, actions: [])
                t.add(.staticText, at: (x, y, 170, 18), in: other, value: text)
            }
        }
        let bar = t.add(.toolbar, at: (0, 0, 1440, 52))
        t.add(.button, "Voltar", at: (210, 12, 30, 28), in: bar)
        t.add(.button, "Avançar", at: (246, 12, 30, 28), in: bar, enabled: false)
        for (i, view) in ["como ícones", "como lista", "como colunas", "como galeria"].enumerated() {
            t.add(.radio, view, at: (420 + Double(i) * 34, 12, 32, 28), in: bar, selected: i == 1)
        }
        t.add(.popUpButton, "Agrupar", "group", at: (600, 12, 50, 28), in: bar)
        t.add(.button, "Compartilhar", "share", at: (660, 12, 34, 28), in: bar)
        t.add(.button, "Editar Etiquetas", at: (700, 12, 34, 28), in: bar)
        t.add(.button, "Nova Pasta", "newFolder", at: (740, 12, 34, 28), in: bar)
        t.add(.popUpButton, "Ações", at: (790, 12, 50, 28), in: bar)
        t.add(.textField, "Buscar", at: (1200, 12, 200, 28), in: bar, placeholder: "Buscar")
        return t.build()
    }

    private static func reminders() -> Screen {
        var t = Tree("Lembretes", "com.apple.reminders", "Mercado")
        let side = t.add(.list, "Listas", at: (0, 60, 220, 840))
        for (i, name) in ["Hoje", "Programados", "Todos", "Mercado", "Escritório", "Sítio"].enumerated() {
            let row = t.add(.row, at: (0, 70 + Double(i) * 28, 220, 26), in: side, selected: name == "Mercado")
            t.add(.staticText, at: (30, 74 + Double(i) * 28, 160, 18), in: row, value: name)
        }
        let list = t.add(.scrollArea, at: (230, 60, 1210, 840), actions: [])
        for i in 0..<34 {
            let y = 70 + Double(i) * 24
            let item = i < documents.count ? topics[i] : "\(topics[i % topics.count]) \(i)"
            let row = t.add(.group, at: (230, y, 1210, 23), in: list)
            t.add(.checkbox, "Concluir \(item)", at: (240, y, 20, 20), in: row, value: "0")
            t.add(.textField, "Título", at: (270, y, 600, 20), in: row, value: item)
            t.add(.button, "Informações de \(item)", at: (1380, y, 20, 20), in: row)
        }
        let bar = t.add(.toolbar, at: (0, 0, 1440, 52))
        t.add(.button, "Mostrar Barra Lateral", at: (230, 12, 30, 28), in: bar)
        t.add(.button, "Compartilhar", "shareList", at: (1150, 12, 30, 28), in: bar)
        t.add(.button, "Novo Lembrete", "newReminder", at: (1190, 12, 30, 28), in: bar)
        t.add(.textField, "Buscar", at: (1230, 12, 200, 28), in: bar, placeholder: "Buscar")
        return t.build()
    }

    private static func mail() -> Screen {
        var t = Tree("Mail", "com.apple.mail", "Entrada — 2 não lidas")
        let side = t.add(.list, "Caixas", at: (0, 60, 180, 840))
        for (i, name) in ["Entrada", "VIP", "Sinalizadas", "Rascunhos", "Enviadas", "Lixo"].enumerated() {
            let row = t.add(.row, at: (0, 70 + Double(i) * 26, 180, 24), in: side)
            t.add(.staticText, at: (24, 72 + Double(i) * 26, 140, 18), in: row, value: name)
        }
        let table = t.add(.list, "Mensagens", at: (190, 60, 420, 840))
        for i in 0..<30 {
            let y = 62 + Double(i) * 60
            let row = t.add(.row, "\(names[i % names.count]), \(topics[i % topics.count])", at: (190, y, 420, 58), in: table,
                            selected: i == 0, actions: ["AXPress"])
            let cell = t.add(.cell, at: (190, y, 420, 58), in: row, actions: [])
            t.add(.staticText, at: (200, y + 2, 250, 16), in: cell, value: names[i % names.count])
            t.add(.staticText, at: (200, y + 20, 300, 16), in: cell, value: topics[i % topics.count])
            t.add(.staticText, at: (520, y + 2, 80, 16), in: cell, value: "\(21 - i)/12")
        }
        let message = t.add(.scrollArea, at: (620, 60, 820, 840), actions: [])
        for i in 0..<32 {
            t.add(.staticText, at: (640, 70 + Double(i) * 20, 700, 18), in: message,
                  value: i == 0 ? "De: Ana Beltrão" : "Parágrafo \(i) da proposta, com prazos, valores e condições de entrega.")
        }
        let bar = t.add(.toolbar, at: (0, 0, 1440, 52))
        for (i, (label, reference)) in ([("Obter Mensagens", "getMail"), ("Nova Mensagem", "compose"), ("Arquivar", "archive"),
                                         ("Apagar", "trash"), ("Mover para Indesejados", "junk"), ("Responder", "reply"),
                                         ("Responder a Todos", nil), ("Encaminhar", "forward"), ("Sinalizar", "flag")] as [(String, String?)]).enumerated() {
            t.add(.button, label, reference, at: (640 + Double(i) * 40, 12, 36, 28), in: bar)
        }
        t.add(.textField, "Buscar", at: (1200, 12, 200, 28), in: bar, placeholder: "Buscar")
        return t.build()
    }

    private static func store() -> Screen {
        var t = Tree("Safari", "com.apple.Safari", "Ferramentas — Loja Serrote")
        let web = t.add(.group, "conteúdo da web", at: (0, 56, 1440, 844))
        for (i, name) in ["Início", "Ofertas", "Ferramentas", "Jardim", "Ajuda"].enumerated() {
            t.add(.link, name, at: (20 + Double(i) * 110, 60, 100, 20), in: web)
        }
        let products = ["Furadeira de impacto", "Serra circular", "Parafusadeira", "Lixadeira orbital", "Trena a laser"]
        for i in 0..<28 {
            let x = 20 + Double(i % 4) * 350, y = 90 + Double(i / 4) * 100
            let card = t.add(.group, at: (x, y, 340, 96), in: web)
            t.add(.image, i < 5 ? products[i] : "Produto \(i)", at: (x, y, 60, 60), in: card, actions: [])
            t.add(.link, i < 5 ? products[i] : "Ferramenta modelo \(i)", at: (x + 70, y, 260, 18), in: card)
            t.add(.staticText, at: (x + 70, y + 22, 120, 18), in: card, value: "R$ \(79 + i * 13),90")
            t.add(.button, "Adicionar ao carrinho", at: (x + 70, y + 46, 160, 24), in: card)
            t.add(.button, "Favoritar", at: (x + 240, y + 46, 80, 24), in: card)
        }
        for (i, name) in ["Sobre a loja", "Trocas e devoluções", "Fale conosco", "Privacidade", "Trabalhe conosco"].enumerated() {
            t.add(.link, name, at: (20 + Double(i) * 180, 800, 170, 18), in: web)
        }
        let cart = t.add(.group, "Carrinho", at: (1000, 820, 420, 40), in: web)
        t.add(.staticText, at: (1000, 830, 160, 18), in: cart, value: "2 itens, R$ 310,00")
        t.add(.button, "Finalizar compra", "checkout", at: (1200, 824, 200, 30), in: cart)
        let banner = t.add(.group, "Aviso de cookies", at: (0, 862, 1440, 38), in: web)
        t.add(.staticText, at: (20, 870, 700, 18), in: banner, value: "Usamos cookies para melhorar a loja.")
        t.add(.button, "Aceitar todos", "accept", at: (1100, 866, 140, 30), in: banner)
        t.add(.button, "Recusar", "refuse", at: (1260, 866, 120, 30), in: banner)
        let bar = t.add(.toolbar, at: (0, 0, 1440, 52))
        t.add(.button, "Voltar", at: (80, 12, 30, 28), in: bar)
        t.add(.textField, "Endereço e Busca", at: (400, 12, 600, 28), in: bar, value: "lojaserrote.example/ferramentas")
        t.add(.button, "Nova Aba", at: (1380, 12, 30, 28), in: bar)
        return t.build()
    }

    private static func document() -> Screen {
        var t = Tree("Safari", "com.apple.Safari", "Plano de obra — Papelaria")
        let web = t.add(.group, "conteúdo da web", at: (0, 56, 1440, 844))
        for i in 0..<30 {
            let y = 70 + Double(i) * 24
            let heading = t.add(.link, "Seção \(i + 1)", at: (20, y, 200, 18), in: web)
            _ = heading
            let paragraph = t.add(.group, at: (260, y, 800, 22), in: web)
            t.add(.staticText, at: (260, y, 800, 18), in: paragraph,
                  value: "Etapa \(i + 1): materiais, equipe e prazo previsto para esta parte da obra.")
            t.add(.button, "Copiar link da seção \(i + 1)", at: (1070, y, 24, 18), in: web)
        }
        let actions = t.add(.toolbar, "Ações do documento", at: (1120, 70, 300, 40), in: web)
        t.add(.button, "Exportar", "export", at: (1130, 76, 80, 28), in: actions)
        t.add(.button, "Comentários", "comments", at: (1220, 76, 100, 28), in: actions)
        t.add(.button, "Histórico de versões", "versions", at: (1330, 76, 80, 28), in: actions)
        let bar = t.add(.toolbar, at: (0, 0, 1440, 52))
        t.add(.button, "Voltar", at: (80, 12, 30, 28), in: bar)
        t.add(.textField, "Endereço e Busca", at: (400, 12, 600, 28), in: bar, value: "papelaria.example/plano-de-obra")
        return t.build()
    }

    private static func chat() -> Screen {
        var t = Tree("Conversas", "com.example.chat", "Equipe de campo")
        let side = t.add(.list, "Canais", at: (0, 60, 220, 840))
        for (i, name) in ["Geral", "Equipe de campo", "Compras", "Financeiro"].enumerated() {
            let row = t.add(.row, at: (0, 70 + Double(i) * 30, 220, 28), in: side, selected: i == 1)
            t.add(.staticText, at: (16, 74 + Double(i) * 30, 180, 18), in: row, value: name)
        }
        let feed = t.add(.scrollArea, at: (230, 60, 1210, 760), actions: [])
        for i in 0..<34 {
            let y = 62 + Double(i) * 22
            let message = t.add(.group, at: (230, y, 1210, 21), in: feed)
            t.add(.staticText, at: (240, y, 160, 18), in: message, value: names[i % names.count])
            t.add(.staticText, at: (420, y, 700, 18), in: message, value: "Mensagem \(i): a entrega chega depois do almoço.")
            t.add(.button, "Reagir", at: (1340, y, 20, 18), in: message)
            t.add(.button, "Responder na conversa", at: (1370, y, 20, 18), in: message)
        }
        let composer = t.add(.group, at: (230, 830, 1210, 60))
        t.add(.button, "Anexar arquivo", "attach", at: (240, 840, 30, 30), in: composer)
        t.add(.textArea, "Mensagem para Equipe de campo", "field", at: (280, 836, 1040, 40), in: composer, value: "", focused: true)
        t.add(.button, "Enviar mensagem", "send", at: (1340, 840, 30, 30), in: composer)
        let header = t.add(.toolbar, at: (230, 0, 1210, 52))
        t.add(.button, "Chamada de voz", "voiceCall", at: (1280, 12, 30, 28), in: header)
        t.add(.button, "Chamada de vídeo", "videoCall", at: (1320, 12, 30, 28), in: header)
        t.add(.button, "Detalhes do canal", at: (1360, 12, 30, 28), in: header)
        return t.build()
    }

    private static func spreadsheet() -> Screen {
        var t = Tree("Planilhas", "com.example.sheets", "Orçamento do sítio")
        let grid = t.add(.list, "Planilha", at: (0, 90, 1440, 770))
        for r in 0..<30 {
            let row = t.add(.row, at: (0, 92 + Double(r) * 24, 1440, 23), in: grid)
            for c in 0..<6 {
                t.add(.cell, "\(["A", "B", "C", "D", "E", "F"][c])\(r + 1)", at: (Double(c) * 230, 92 + Double(r) * 24, 228, 22), in: row,
                      value: c == 0 ? "Item \(r + 1)" : "\(100 + r * 7 + c)", actions: ["AXPress"])
            }
        }
        let tabs = t.add(.group, "Abas", at: (0, 866, 1440, 30))
        for (i, (name, reference)) in ([("Resumo", "tabSummary"), ("Materiais", nil), ("Gastos", "tabExpenses"),
                                        ("Fornecedores", nil)] as [(String, String?)]).enumerated() {
            t.add(.tab, name, reference, at: (10 + Double(i) * 130, 868, 120, 26), in: tabs, selected: i == 1)
        }
        let bar = t.add(.toolbar, at: (0, 0, 1440, 80))
        for (i, (name, reference)) in ([("Desfazer", nil), ("Somar", "sum"), ("Inserir Gráfico", "chart"), ("Filtrar", "filter"),
                                        ("Congelar Linhas", nil), ("Compartilhar", "share")] as [(String, String?)]).enumerated() {
            t.add(.button, name, reference, at: (10 + Double(i) * 120, 40, 110, 28), in: bar)
        }
        return t.build()
    }

    private static func settings() -> Screen {
        var t = Tree("Preferências", "com.example.preferences", "Sincronização")
        let side = t.add(.list, "Seções", at: (0, 60, 240, 840))
        let sections = ["Conta", "Sincronização", "Notificações", "Atalhos", "Aparência", "Idioma", "Privacidade", "Rede"]
        for i in 0..<30 {
            let row = t.add(.row, at: (0, 64 + Double(i) * 27, 240, 25), in: side, selected: i == 1)
            let cell = t.add(.cell, at: (0, 64 + Double(i) * 27, 240, 25), in: row, actions: [])
            t.add(.staticText, at: (30, 68 + Double(i) * 27, 180, 18), in: cell,
                  value: i < sections.count ? sections[i] : "Complemento \(i)")
        }
        let pane = t.add(.scrollArea, at: (250, 60, 1190, 840), actions: [])
        for i in 0..<50 {
            let y = 70 + Double(i) * 15
            t.add(.checkbox, "Sincronizar a pasta \(i + 1)", at: (270, y, 320, 20), in: pane, value: i % 2 == 0 ? "1" : "0")
            t.add(.staticText, at: (620, y, 500, 18), in: pane, value: "Última sincronização há \(i + 2) minutos")
        }
        t.add(.button, "Opções avançadas…", "advanced", at: (1200, 840, 180, 28), in: pane)
        t.add(.button, "Ajuda", at: (1390, 840, 28, 28), in: pane)
        return t.build()
    }
}
