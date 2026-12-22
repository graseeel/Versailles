import Foundation
import VersaillesCore

/// Every screen of the bench, with invented content.
///
/// `calculator`, `settings` and `textEdit` follow the shape (roles, order, actions) of windows read on a Mac on
/// 21/12/2026, with no text kept from them; the labels of the last two are invented, and the calculator's keys
/// are the system's own. The other screens are invented from scratch. `browser` chrome follows the shape of a
/// Safari toolbar.
struct Screen {
    var snapshot: AccessibilitySnapshot
    /// Names the scenarios use for elements (`{reply}`).
    var references: [String: ElementID]
    /// The calculator key each element stands for, for the grader.
    var calculatorKeys: [ElementID: String]
    /// What only the image shows.
    var spots: [String: Spot] = [:]
}

enum Region {
    case bar, side, list, main

    var frame: Rect {
        switch self {
        case .bar: Rect(x: 0, y: 0, width: 1440, height: 56)
        case .side: Rect(x: 0, y: 60, width: 220, height: 840)
        case .list: Rect(x: 224, y: 60, width: 480, height: 840)
        case .main: Rect(x: 708, y: 60, width: 732, height: 840)
        }
    }
}

struct Builder {
    var app: AppRef
    var title: String
    private var elements: [ScreenElement] = []
    private var regions: [Region] = []
    private var references: [String: ElementID] = [:]
    var calculatorKeys: [ElementID: String] = [:]
    private var focused: ElementID?

    init(_ name: String, _ bundle: String, _ title: String) {
        app = AppRef(bundleID: bundle, name: name, pid: 512)
        self.title = title
    }

    @discardableResult
    mutating func add(_ role: ElementRole, _ label: String? = nil, _ reference: String? = nil, region: Region = .main,
                      value: String? = nil, placeholder: String? = nil, focused isFocused: Bool = false,
                      selected: Bool = false, enabled: Bool = true, actions: [String]? = nil) -> ElementID {
        let id = ElementID(rawValue: "e\(elements.count + 1)")
        let defaults: [String] = switch role {
        case .button, .link, .menuItem, .checkbox, .radio, .tab: ["AXPress"]
        case .textField: ["AXConfirm"]
        case .popUpButton, .comboBox: ["AXShowMenu", "AXPress"]
        case .textArea: ["AXShowMenu"]
        case .slider: ["AXIncrement", "AXDecrement"]
        default: []
        }
        let raw = role == .popUpButton ? "AXPopUpButton" : "AX" + role.rawValue.prefix(1).uppercased() + role.rawValue.dropFirst()
        elements.append(ScreenElement(
            id: id, role: role, rawRole: raw, label: label, value: value, placeholder: placeholder,
            isEnabled: enabled, isFocused: isFocused, isSelected: selected, actions: actions ?? defaults, depth: 2))
        regions.append(region)
        if let reference { references[reference] = id }
        if isFocused { focused = id }
        return id
    }

    mutating func text(_ value: String, region: Region = .main) {
        add(.staticText, region: region, value: value)
    }

    mutating func build() -> Screen {
        var index: [Region: Int] = [:]
        let count = Dictionary(regions.map { ($0, 1) }, uniquingKeysWith: +)
        for position in elements.indices {
            let region = regions[position]
            let area = region.frame
            let total = count[region] ?? 1
            let item = index[region, default: 0]
            index[region] = item + 1
            if region == .bar {
                let width = area.size.width / Double(total)
                elements[position].frame = Rect(x: area.origin.x + Double(item) * width, y: 12, width: max(24, width - 6), height: 28)
            } else {
                let rows = Int(area.size.height / 26)
                let columns = max(1, (total + rows - 1) / rows)
                let perColumn = max(1, (total + columns - 1) / columns)
                let width = area.size.width / Double(columns)
                elements[position].frame = Rect(x: area.origin.x + Double(item / perColumn) * width,
                                                y: area.origin.y + Double(item % perColumn) * 26, width: width - 8, height: 22)
            }
        }
        let snapshot = AccessibilitySnapshot(app: app, windowTitle: title, elements: elements,
                                             capturedAt: Date(), focusedElement: focused)
        return Screen(snapshot: snapshot, references: references, calculatorKeys: calculatorKeys)
    }
}

private let people = ["Marina Prado", "Caio Nunes", "Lúcia Ferraz", "Davi Rocha", "Helena Couto", "Otávio Lemos",
                      "Nina Sales", "Bruno Arantes", "Teresa Vilar", "Igor Pacheco"]
private let subjects = ["Orçamento da reforma", "Reunião de quinta", "Fotos da viagem", "Nota fiscal de dezembro",
                        "Convite para o jantar", "Relatório trimestral", "Horário da aula", "Entrega atrasada",
                        "Lista do churrasco", "Contrato revisado"]
private let englishSubjects = ["Budget review", "Thursday meeting", "Trip photos", "December invoice", "Dinner invite",
                               "Quarterly report", "Class schedule", "Late delivery", "Picnic list", "Signed contract"]
private let files = ["Relatório anual.docx", "foto-praia.jpg", "Planilha de gastos.numbers", "apresentacao.key",
                     "recibo-luz.pdf", "curriculo.pdf", "receitas.txt", "mapa-trilha.png", "ata-condominio.pdf",
                     "musica-ensaio.m4a"]
private let songs = ["Vento Leste", "Mar de Dentro", "Janela Aberta", "Estrada Velha", "Luz de Março", "Quintal",
                     "Maré Cheia", "Sol Baixo", "Caderno Azul", "Trem das Sete"]

enum Screens {
    static func named(_ name: String) -> Screen {
        switch name {
        case "notes": notes()
        case "mail": mail()
        case "mail-en": mailEnglish()
        case "compose": compose()
        case "calendar": calendar()
        case "reminders": reminders()
        case "finder": finder()
        case "calculator": calculator()
        case "settings": settings()
        case "textedit": textEdit()
        case "pdf": pdf()
        case "video": video()
        case "watch": watch()
        case "search": search()
        case "social": social()
        case "shop": shop()
        case "form": form()
        case "repo": repository()
        case "messages": messages()
        case "music": music()
        case "wiki": wiki()
        case "tracks-hello": tracks("Adele Hello", "Adele - Hello (Official Music Video)", "Adele")
        case "tracks-easy": tracks("Adele Easy On Me", "Adele - Easy On Me (Official Video)", "Adele")
        case "tracks-evidencias": tracks("Evidências", "Chitãozinho & Xororó - Evidências (Ao Vivo)", "Chitãozinho & Xororó")
        case "tracks-garota": tracks("Garota de Ipanema", "Tom Jobim - Garota de Ipanema", "Tom Jobim")
        case "tracks-jazz": tracks("playlist de jazz", "Autumn Leaves (live)", "Blue Room Trio", playlist: "Playlist: Jazz para relaxar · 50 vídeos")
        case "tracks-thriller": tracks("Thriller clipe", "Michael Jackson - Thriller (Official Video)", "Michael Jackson")
        case "tracks-bohemian": tracks("Bohemian Rhapsody", "Queen - Bohemian Rhapsody (Official Video)", "Queen Official")
        case "tracks-clair": tracks("Clair de Lune", "Debussy - Clair de Lune", "Piano Classics")
        case "terminal": terminal()
        default:
            if let screen = CutScreens.named(name) ?? ImageScreens.named(name) ?? LaterScreens.named(name) { screen }
            else { fatalError("unknown screen \(name)") }
        }
    }

    private static func notes() -> Screen {
        var s = Builder("Notas", "com.apple.Notes", "Notas")
        s.add(.button, "Mostrar Pastas", region: .bar)
        s.add(.button, "Nova Nota", "newNote", region: .bar)
        s.add(.button, "Apagar", "delete", region: .bar)
        s.add(.button, "Lista de Verificação", "checklist", region: .bar)
        s.add(.button, "Tabela", region: .bar)
        s.add(.popUpButton, "Formatar", region: .bar)
        s.add(.button, "Compartilhar", "share", region: .bar)
        s.add(.textField, "Buscar", "search", region: .bar, placeholder: "Buscar")
        for folder in ["Todas as Notas", "Notas", "Trabalho", "Casa", "Viagens", "Receitas", "Apagadas Recentemente"] {
            s.add(.row, region: .side, actions: [])
            s.add(.staticText, region: .side, value: folder)
        }
        let titles = ["Ata da reunião", "Lista de compras", "Ideias de presente", "Senha do portão", "Roteiro Chile",
                      "Treino da semana", "Livros para ler", "Medidas da sala"]
        for i in 0..<36 {
            let title = i < titles.count ? titles[i] : "\(subjects[i % subjects.count]) \(i)"
            s.add(.cell, title, i == 1 ? "noteShopping" : nil, region: .list, selected: i == 0, actions: ["AXPress"])
            s.add(.staticText, region: .list, value: title)
            s.add(.staticText, region: .list, value: "\(i + 1)/12  \(people[i % people.count])")
        }
        s.add(.textArea, "Editor", "editor", value: "Ata da reunião\nPresentes: Marina e Caio.", focused: true)
        return s.build()
    }

    private static func mail() -> Screen {
        var s = Builder("Mail", "com.apple.mail", "Entrada — 3 não lidas")
        for (label, ref) in [("Obter Mensagens", nil), ("Nova Mensagem", "compose"), ("Arquivar", "archive"),
                             ("Apagar", "trash"), ("Responder", "reply"), ("Responder a Todos", "replyAll"),
                             ("Encaminhar", "forward"), ("Sinalizar", "flag"), ("Mover", nil)] as [(String, String?)] {
            s.add(.button, label, ref, region: .bar)
        }
        s.add(.textField, "Buscar", "search", region: .bar, placeholder: "Buscar")
        for box in ["Entrada", "VIP", "Sinalizadas", "Rascunhos", "Enviadas", "Lixo", "Arquivo", "Indesejado"] {
            s.add(.row, region: .side, actions: [])
            s.add(.staticText, region: .side, value: box)
        }
        let senders = ["Marina Prado", "Caio Nunes", "Marina Prado", "Lúcia Ferraz", "Banco Fictício"]
        let firstSubjects = ["Orçamento da reforma", "Reunião de quinta", "Fotos da viagem", "Contrato revisado", "Extrato"]
        for i in 0..<30 {
            let sender = i < senders.count ? senders[i] : people[i % people.count]
            let subject = i < firstSubjects.count ? firstSubjects[i] : subjects[i % subjects.count]
            s.add(.row, "\(sender), \(subject)", i < 3 ? "msg\(i + 1)" : nil, region: .list, selected: i == 0, actions: ["AXPress"])
            s.add(.staticText, region: .list, value: sender)
            s.add(.staticText, region: .list, value: subject)
            s.add(.staticText, region: .list, value: "\(21 - i % 20)/12")
        }
        s.text("De: Marina Prado")
        s.text("Assunto: Orçamento da reforma")
        s.text("Oi! Segue o orçamento da reforma da cozinha. Pode confirmar até sexta?")
        s.text("Abraço, Marina")
        s.add(.link, "orcamento-cozinha.pdf", "link")
        return s.build()
    }

    private static func mailEnglish() -> Screen {
        var s = Builder("Mail", "com.apple.mail", "Inbox — 2 unread")
        for (label, ref) in [("Get Mail", nil), ("New Message", "compose"), ("Archive", "archive"), ("Delete", "trash"),
                             ("Reply", "reply"), ("Reply All", "replyAll"), ("Forward", "forward"), ("Flag", "flag")] as [(String, String?)] {
            s.add(.button, label, ref, region: .bar)
        }
        s.add(.textField, "Search", "search", region: .bar, placeholder: "Search")
        for box in ["Inbox", "VIP", "Flagged", "Drafts", "Sent", "Trash", "Archive", "Junk"] {
            s.add(.row, region: .side, actions: [])
            s.add(.staticText, region: .side, value: box)
        }
        for i in 0..<32 {
            let sender = ["Paula Reed", "Sam Ortiz", "Jordan Blake", "Alex Kim"][i % 4]
            let subject = englishSubjects[i % englishSubjects.count]
            s.add(.row, "\(sender), \(subject)", i < 3 ? "msg\(i + 1)" : nil, region: .list, selected: i == 0, actions: ["AXPress"])
            s.add(.staticText, region: .list, value: sender)
            s.add(.staticText, region: .list, value: subject)
            s.add(.staticText, region: .list, value: "Dec \(21 - i % 20)")
        }
        s.text("From: Paula Reed")
        s.text("To: you, Sam Ortiz")
        s.text("Subject: Budget review")
        s.text("Can everyone send their numbers before Friday? Thanks, Paula")
        return s.build()
    }

    private static func compose() -> Screen {
        var s = Builder("Mail", "com.apple.mail", "Nova Mensagem")
        s.add(.button, "Enviar", "send", region: .bar)
        s.add(.button, "Anexar Arquivo", "attach", region: .bar)
        s.add(.popUpButton, "Formatar", region: .bar)
        s.add(.button, "Emoji e Símbolos", region: .bar)
        s.text("Para:")
        s.add(.textField, "Para:", "to", value: "Davi Rocha")
        s.text("Cc:")
        s.add(.textField, "Cc:", "cc", value: "")
        s.text("Assunto:")
        s.add(.textField, "Assunto:", "subject", value: "")
        s.add(.popUpButton, "De:", value: "eu@exemplo.com")
        s.add(.textArea, "Corpo da mensagem", "body", value: "Oi Davi,", focused: true)
        return s.build()
    }

    private static func calendar() -> Screen {
        var s = Builder("Calendário", "com.apple.iCal", "dezembro de 2026")
        for (label, ref) in [("Calendários", nil), ("Caixa de Entrada", nil), ("Novo Evento", "newEvent")] as [(String, String?)] {
            s.add(.button, label, ref, region: .bar)
        }
        s.add(.radio, "Dia", "day", region: .bar)
        s.add(.radio, "Semana", "week", region: .bar)
        s.add(.radio, "Mês", "month", region: .bar, selected: true)
        s.add(.radio, "Ano", "year", region: .bar)
        s.add(.button, "Anterior", "prev", region: .bar)
        s.add(.button, "Hoje", "today", region: .bar)
        s.add(.button, "Próximo", "next", region: .bar)
        s.add(.textField, "Buscar", "search", region: .bar, placeholder: "Buscar")
        for name in ["Casa", "Trabalho", "Aniversários", "Feriados", "Academia", "Estudos"] {
            s.add(.checkbox, name, region: .side, value: "1")
        }
        for day in 1...31 { s.add(.button, "\(day) de novembro", region: .side) }
        for day in 1...31 {
            s.add(.cell, "\(day) de dezembro", day == 25 ? "friCell" : nil, actions: ["AXPress"])
            s.add(.staticText, value: "\(day)")
            if day % 3 == 0 { s.add(.button, "\(subjects[day % subjects.count]), \(day) de dezembro, \(8 + day % 10):00") }
        }
        return s.build()
    }

    private static func reminders() -> Screen {
        var s = Builder("Lembretes", "com.apple.reminders", "Hoje")
        s.add(.button, "Mostrar Barra Lateral", region: .bar)
        s.add(.button, "Novo Lembrete", "newReminder", region: .bar)
        s.add(.button, "Compartilhar", region: .bar)
        s.add(.textField, "Buscar", "search", region: .bar, placeholder: "Buscar")
        for (name, ref) in [("Hoje", nil), ("Programados", nil), ("Todos", nil), ("Sinalizados", nil), ("Concluídos", nil),
                            ("Compras", "listShopping"), ("Trabalho", "listWork"), ("Casa", nil), ("Viagem", nil)] as [(String, String?)] {
            s.add(.button, name, ref, region: .side)
            s.add(.staticText, region: .side, value: "\(name.count % 7 + 1)")
        }
        let items = ["Comprar ração", "Pagar o aluguel", "Marcar revisão do carro", "Enviar relatório", "Regar as plantas"]
        for i in 0..<28 {
            let item = i < items.count ? items[i] : "\(subjects[i % subjects.count]) \(i)"
            s.add(.checkbox, "Concluir \(item)", i == 1 ? "doneRent" : nil, value: "0")
            s.add(.textField, "Título", value: item)
            s.add(.button, "Informações de \(item)")
        }
        return s.build()
    }

    private static func finder() -> Screen {
        var s = Builder("Finder", "com.apple.finder", "Documentos")
        s.add(.button, "Voltar", "back", region: .bar)
        s.add(.button, "Avançar", region: .bar, enabled: false)
        for view in ["como ícones", "como lista", "como colunas", "como galeria"] {
            s.add(.radio, view, region: .bar, selected: view == "como lista")
        }
        s.add(.popUpButton, "Agrupar", region: .bar)
        s.add(.button, "Compartilhar", region: .bar)
        s.add(.button, "Nova Pasta", "newFolder", region: .bar)
        s.add(.popUpButton, "Ações", region: .bar)
        s.add(.textField, "Buscar", "search", region: .bar, placeholder: "Buscar")
        for (name, ref) in [("Recentes", nil), ("Aplicativos", "apps"), ("Mesa", "desktop"), ("Documentos", nil),
                            ("Transferências", "downloads"), ("iCloud Drive", nil), ("Compartilhados", nil), ("Lixo", nil)] as [(String, String?)] {
            s.add(.row, name, ref, region: .side, actions: ["AXPress"])
            s.add(.staticText, region: .side, value: name)
        }
        s.add(.button, "Nome", region: .list)
        s.add(.button, "Data de Modificação", "sortDate", region: .list)
        s.add(.button, "Tamanho", region: .list)
        s.add(.button, "Tipo", region: .list)
        for i in 0..<34 {
            let name = i == 2 ? "Orçamento 2027.pdf" : "\(i < files.count ? "" : "\(i)-")\(files[i % files.count])"
            s.add(.row, name, i == 2 ? "budget" : nil, actions: ["AXShowDefaultUI", "AXShowAlternateUI"])
            s.add(.textField, "Nome", value: name)
            s.add(.staticText, value: "\(21 - i % 20) de dez. de 2026")
            s.add(.staticText, value: "\(12 + i * 7) KB")
        }
        return s.build()
    }

    /// The captured window: the same 35 elements in the same order, with the system's Portuguese key names.
    private static func calculator() -> Screen {
        var s = Builder("Calculadora", "com.apple.calculator", "Calculadora")
        s.add(.group)
        s.add(.group)
        s.add(.scrollArea, nil, "display", focused: true,
              actions: ["AXScrollLeftByPage", "AXScrollRightByPage"])
        s.add(.staticText, "Editar campo", value: "0")
        s.add(.group)
        let keys: [(String, String, String?)] = [
            ("Apagar", "delete", nil), ("Limpar Tudo", "clear", "clear"), ("Por cento", "%", nil), ("Dividir", "/", nil),
            ("7", "7", nil), ("8", "8", nil), ("9", "9", nil), ("Multiplicar", "*", nil),
            ("4", "4", nil), ("5", "5", nil), ("6", "6", nil), ("Subtrair", "-", nil),
            ("1", "1", nil), ("2", "2", nil), ("3", "3", nil), ("Adicionar", "+", nil),
            ("Alterar Sinal", "sign", nil), ("0", "0", nil), ("Ponto", ".", nil), ("Igual a", "=", nil),
        ]
        for (label, key, reference) in keys {
            let id = s.add(.button, label, reference)
            s.calculatorKeys[id] = key
        }
        s.add(.group)
        s.add(.toolbar, region: .bar)
        s.add(.button, "Mostrar Barra Lateral", region: .bar)
        s.add(.button, "Modo", region: .bar)
        s.add(.button, region: .bar)
        s.add(.button, region: .bar)
        s.add(.button, region: .bar)
        return s.build()
    }

    /// The captured shape: a sidebar of rows (row, cell, button) and a pane of groups and buttons.
    private static func settings() -> Screen {
        var s = Builder("Ajustes do Sistema", "com.apple.systempreferences", "Aparência")
        s.add(.button, "Voltar", region: .bar, enabled: false)
        s.add(.button, "Avançar", region: .bar, enabled: false)
        s.add(.textField, "Buscar", "search", region: .bar, placeholder: "Buscar")
        s.add(.list, "Barra Lateral", region: .side, actions: ["AXShowMenu"])
        let panes: [(String, String?)] = [
            ("Conta Exemplo", nil), ("Wi-Fi", "wifi"), ("Bluetooth", "bluetooth"), ("Rede", "network"), ("Bateria", nil),
            ("Geral", "general"), ("Acessibilidade", "accessibility"), ("Aparência", nil), ("Central de Controle", nil),
            ("Mesa e Dock", nil), ("Telas", "displays"), ("Papel de Parede", "wallpaper"), ("Protetor de Tela", nil),
            ("Siri", nil), ("Privacidade e Segurança", "privacy"), ("Notificações", "notifications"), ("Som", "sound"),
            ("Foco", "focus"), ("Tempo de Uso", nil), ("Tela Bloqueada", nil), ("Senha de Início", nil),
            ("Usuários e Grupos", nil), ("Senhas", nil), ("Contas de Internet", nil), ("Game Center", nil),
            ("Carteira", nil), ("Teclado", "keyboard"), ("Mouse", nil), ("Trackpad", "trackpad"),
            ("Impressoras e Scanners", "printers"), ("Armazenamento", nil), ("Compartilhamento", nil),
            ("Atualização de Software", nil), ("Data e Hora", nil), ("Idioma e Região", nil), ("Itens de Início", nil),
        ]
        for (name, reference) in panes {
            s.add(.row, region: .side, actions: ["AXShowDefaultUI", "AXShowAlternateUI"])
            s.add(.cell, region: .side)
            s.add(.button, name, reference, region: .side)
        }
        s.add(.scrollArea, region: .main)
        s.text("Aparência")
        for (name, reference) in [("Automático", "auto"), ("Claro", "light"), ("Escuro", "dark")] {
            s.add(.group)
            s.add(.button, name, reference, selected: name == "Claro")
        }
        s.text("Cor de destaque")
        for (name, reference) in [("Multicolorido", nil), ("Azul", "blue"), ("Roxo", "purple"), ("Rosa", "pink"),
                                  ("Vermelho", nil), ("Laranja", nil), ("Amarelo", nil), ("Verde", "green"), ("Grafite", nil)] as [(String, String?)] {
            s.add(.button, name, reference)
        }
        s.add(.popUpButton, "Cor de realce", value: "Automática")
        s.add(.popUpButton, "Tamanho dos ícones da barra lateral", value: "Médio")
        s.add(.checkbox, "Permitir coloração do papel de parede nas janelas", value: "1")
        for option in ["Mostrar barras de rolagem automaticamente", "Ao rolar", "Sempre"] {
            s.add(.radio, option)
        }
        return s.build()
    }

    /// The captured shape: a ruler, toolbar check boxes and pop-ups, and the text area.
    private static func textEdit() -> Screen {
        var s = Builder("Editor de Texto", "com.apple.TextEdit", "Sem título")
        s.add(.popUpButton, "Estilos", region: .bar)
        s.add(.popUpButton, "Fonte", region: .bar, value: "Helvetica")
        s.add(.popUpButton, "Tipo de letra", region: .bar, value: "Regular")
        s.add(.comboBox, "Tamanho", "size", region: .bar, value: "12")
        for (name, reference) in [("Negrito", "bold"), ("Itálico", "italic"), ("Sublinhado", "underline"),
                                  ("Alinhar à esquerda", "left"), ("Centralizar", "center"),
                                  ("Alinhar à direita", "right"), ("Justificar", "justify"), ("Ligaduras", nil)] as [(String, String?)] {
            s.add(.checkbox, name, reference, region: .bar, value: "0")
        }
        s.add(.button, "Cor do texto", region: .bar)
        s.add(.button, "Cor de fundo", region: .bar)
        for i in 0..<15 { s.add(.other, "Marcador \(i)", region: .list, actions: ["AXDelete"]) }
        s.add(.scrollArea)
        s.add(.textArea, "Texto", "document",
              value: "Convite\n\nVenha comemorar conosco no sábado às 19h.\nTraga apenas a sua alegria.", focused: true)
        return s.build()
    }

    private static func pdf() -> Screen {
        var s = Builder("Pré-Visualização", "com.apple.Preview", "Manual do aspirador.pdf — página 1 de 30")
        for (name, reference) in [("Barra Lateral", nil), ("Informações", nil), ("Reduzir", "zoomOut"), ("Ampliar", "zoomIn"),
                                  ("Compartilhar", "share"), ("Realçar", "highlight"), ("Girar", "rotate"),
                                  ("Mostrar Barra de Marcação", "markup"), ("Formulário", nil)] as [(String, String?)] {
            s.add(.button, name, reference, region: .bar)
        }
        s.add(.textField, "Buscar", "search", region: .bar, placeholder: "Buscar")
        for page in 1...30 {
            s.add(.cell, "Miniatura da página \(page)", page == 2 ? "page2" : nil, region: .side, selected: page == 1, actions: ["AXPress"])
            s.add(.staticText, region: .side, value: "\(page)")
        }
        let lines = ["Manual do usuário", "Aspirador Brisa 500", "1. Instruções de segurança", "Leia antes de usar.",
                     "Não aspire líquidos.", "2. Montagem", "Encaixe o tubo na base.", "3. Limpeza do filtro",
                     "Lave o filtro uma vez por mês.", "4. Garantia de doze meses"]
        for i in 0..<50 { s.text(i < lines.count ? lines[i] : "Texto do item \(i) sobre uso e conservação do aparelho.") }
        return s.build()
    }

    private static func browser(_ title: String, _ address: String) -> Builder {
        var s = Builder("Safari", "com.apple.Safari", title)
        s.add(.button, "Mostrar Barra Lateral", region: .bar)
        s.add(.button, "Voltar", "back", region: .bar)
        s.add(.button, "Avançar", region: .bar, enabled: false)
        s.add(.textField, "Endereço e Busca", "address", region: .bar, value: address)
        s.add(.button, "Recarregar", "reload", region: .bar)
        s.add(.button, "Compartilhar", region: .bar)
        s.add(.button, "Nova Aba", "newTab", region: .bar)
        s.add(.button, "Mostrar Visão Geral das Abas", region: .bar)
        return s
    }

    private static func video() -> Screen {
        var s = browser("receitas - PlayVista", "https://playvista.example/busca?q=receitas")
        s.add(.link, "PlayVista, página inicial")
        s.add(.textField, "Pesquisar", "siteSearch", value: "receitas", placeholder: "Pesquisar")
        s.add(.button, "Pesquisar", "searchButton")
        s.add(.button, "Pesquisar por voz")
        for (name, reference) in [("Início", "home"), ("Em alta", "trending"), ("Inscrições", "subscriptions"),
                                  ("Histórico", "history"), ("Assistir mais tarde", "later")] {
            s.add(.link, name, reference, region: .side)
        }
        for chip in ["Todos", "Vídeos curtos", "Ao vivo", "Canais", "Recentes"] { s.add(.button, chip) }
        let videos = [("Bolo de cenoura fofinho", "Cozinha Clara"), ("Feijoada em uma hora", "Panela Funda"),
                      ("Pão caseiro sem sova", "Forno da Vila"), ("Risoto de cogumelos", "Cozinha Clara"),
                      ("Brigadeiro de colher", "Doce Canto")]
        for i in 0..<18 {
            let (title, channel) = videos[i % videos.count]
            let full = i < videos.count ? title : "\(title) (parte \(i / videos.count + 1))"
            s.add(.image, "Miniatura: \(full)", region: .list, actions: ["AXPress"])
            s.add(.link, full, i < 3 ? "v\(i + 1)" : nil)
            s.add(.link, channel, i == 0 ? "channelClara" : nil)
            s.text("\(12 + i * 3) mil visualizações · há \(i + 1) dias")
            s.add(.button, "Mais ações")
        }
        return s.build()
    }

    private static func watch() -> Screen {
        var s = browser("Bolo de cenoura fofinho - PlayVista", "https://playvista.example/ver?v=b0l0")
        s.add(.textField, "Pesquisar", "siteSearch", placeholder: "Pesquisar")
        s.add(.button, "Pesquisar")
        for (name, reference) in [("Pausar (k)", "play"), ("Próximo vídeo", "nextVideo"), ("Desativar o som (m)", "mute"),
                                  ("Legendas (c)", "captions"), ("Configurações", "quality"), ("Modo teatro (t)", "theater"),
                                  ("Tela cheia (f)", "fullscreen")] {
            s.add(.button, name, reference)
        }
        s.add(.slider, "Buscar no vídeo", value: "1:12 de 9:40")
        s.text("Bolo de cenoura fofinho")
        s.add(.link, "Cozinha Clara", "channelClara")
        s.add(.button, "Inscrever-se", "subscribe")
        s.add(.button, "Gostei, 2,1 mil", "like")
        s.add(.button, "Não gostei")
        s.add(.button, "Compartilhar", "shareVideo")
        s.add(.button, "Salvar", "save")
        s.add(.textField, "Adicione um comentário…", "comment", placeholder: "Adicione um comentário…")
        for i in 0..<14 {
            s.add(.link, people[i % people.count], region: .list)
            s.add(.staticText, region: .list, value: "Ficou ótimo, fiz aqui em casa! \(i)")
            s.add(.button, "Responder", region: .list)
        }
        for i in 0..<16 {
            s.add(.link, "\(songs[i % songs.count]) — receita \(i + 1)", region: .side)
            s.add(.staticText, region: .side, value: "Panela Funda")
        }
        return s.build()
    }

    private static func search() -> Screen {
        var s = browser("trilhas perto de Campinas - Buscaí", "https://buscai.example/busca?q=trilhas")
        s.add(.textField, "Buscar", "searchBox", value: "trilhas perto de Campinas")
        s.add(.button, "Buscar", "searchButton")
        for (name, reference) in [("Tudo", nil), ("Imagens", "images"), ("Vídeos", "videos"), ("Notícias", "news"),
                                  ("Mapas", "maps"), ("Compras", nil)] as [(String, String?)] {
            s.add(.link, name, reference)
        }
        let results = ["10 trilhas para iniciantes", "Guia do Pico das Cabras", "Trilha da Pedra Grande",
                       "Parques com caminhada", "Onde acampar no interior"]
        for i in 0..<20 {
            let title = i < results.count ? results[i] : "Roteiro de caminhada número \(i)"
            s.text("site\(i).example › trilhas")
            s.add(.link, title, i < 3 ? "r\(i + 1)" : nil)
            s.text("Veja distâncias, dificuldade e como chegar. Atualizado em 2026.")
            s.add(.button, "Sobre este resultado")
        }
        s.add(.link, "Próxima", "nextPage")
        return s.build()
    }

    private static func social() -> Screen {
        var s = browser("Praça — início", "https://praca.example/inicio")
        for (name, reference) in [("Início", nil), ("Mensagens", "messagesLink"), ("Notificações", "notifications"),
                                  ("Amigos", nil), ("Grupos", nil), ("Meu perfil", "profile")] as [(String, String?)] {
            s.add(.link, name, reference, region: .side)
        }
        s.add(.textArea, "O que você está pensando?", "composer", placeholder: "O que você está pensando?")
        s.add(.button, "Adicionar foto", "photo")
        s.add(.button, "Publicar", "post")
        let posts = ["Fim de tarde lindo hoje.", "Alguém indica um encanador?", "Terminei a maratona!",
                     "Vendo bicicleta seminova.", "Novo gatinho em casa."]
        for i in 0..<18 {
            s.add(.link, people[i % people.count], i < 2 ? "author\(i + 1)" : nil)
            s.text(i < posts.count ? posts[i] : "Publicação de número \(i) sobre o fim de semana.")
            s.add(.button, "Curtir", i < 2 ? "like\(i + 1)" : nil)
            s.add(.button, "Comentar", i < 2 ? "comment\(i + 1)" : nil)
            s.add(.button, "Compartilhar")
            s.add(.button, "Mais opções")
        }
        return s.build()
    }

    private static func shop() -> Screen {
        var s = browser("Fones de ouvido - Loja Aurora", "https://lojaaurora.example/fones")
        s.add(.textField, "Buscar na loja", "shopSearch", placeholder: "Buscar na loja")
        s.add(.link, "Carrinho (0)", "cart")
        s.add(.popUpButton, "Ordenar por", "sort", value: "Mais relevantes")
        for brand in ["Nimbus", "Orvalho", "Cobalto", "Sem fio", "Com fio", "Até R$ 100", "R$ 100 a R$ 300"] {
            s.add(.checkbox, brand, region: .side, value: "0")
        }
        let products = ["Fone Bluetooth Nimbus Air", "Headset Cobalto Pro", "Fone esportivo Orvalho",
                        "Fone Bluetooth Nimbus Air Max", "Fone com fio Básico"]
        for i in 0..<24 {
            let name = i < products.count ? products[i] : "Fone modelo \(i)"
            s.add(.image, name, actions: [])
            s.add(.link, name)
            s.text("R$ \(59 + i * 17),90")
            s.add(.button, "Adicionar ao carrinho", i < 3 ? "add\(i + 1)" : nil)
            s.add(.button, "Favoritar")
        }
        return s.build()
    }

    private static func form() -> Screen {
        var s = browser("Inscrição — Curso de Cerâmica", "https://ateliebarro.example/inscricao")
        for name in ["Início", "Cursos", "Agenda", "Contato"] { s.add(.link, name) }
        s.text("Inscrição para o curso de cerâmica")
        for (name, reference) in [("Nome completo", "name"), ("E-mail", "email"), ("Telefone", "phone"), ("CEP", "zip"),
                                  ("Endereço", "street"), ("Bairro", "district")] {
            s.text(name)
            s.add(.textField, name, reference, value: "")
        }
        s.text("Cidade")
        s.add(.popUpButton, "Cidade", "city", value: "Selecione")
        s.text("Como você soube do curso?")
        for option in ["Amigos", "Redes sociais", "Busca na internet", "Cartaz"] { s.add(.radio, option) }
        for day in ["Segunda à noite", "Quarta à tarde", "Sábado de manhã"] { s.add(.checkbox, day, value: "0") }
        s.add(.textArea, "Observações", "notes", value: "")
        s.add(.checkbox, "Aceito os termos de inscrição", "terms", value: "0")
        s.add(.button, "Enviar inscrição", "submit")
        s.add(.button, "Limpar", "reset")
        for i in 0..<60 { s.text("Informação do curso, item \(i): material incluso e turmas reduzidas.") }
        return s.build()
    }

    private static func repository() -> Screen {
        var s = browser("ardent-labs/kiln - CodeHaven", "https://codehaven.example/ardent-labs/kiln")
        for (name, reference) in [("Code", "code"), ("Issues 12", "issues"), ("Pull requests 3", "pulls"),
                                  ("Actions", "actions"), ("Wiki", "wiki"), ("Settings", nil)] as [(String, String?)] {
            s.add(.link, name, reference)
        }
        s.add(.button, "Watch 8", "watchRepo")
        s.add(.button, "Fork 21", "fork")
        s.add(.button, "Star 340", "star")
        s.add(.popUpButton, "main branch", "branch")
        s.add(.button, "Go to file")
        s.add(.popUpButton, "Code", "clone")
        for i in 0..<30 {
            let name = ["Sources", "Tests", "docs", "scripts", "README.md", "LICENSE", "Package.swift"][i % 7] + (i < 7 ? "" : "-\(i)")
            s.add(.link, name)
            s.add(.link, "Update build settings (#\(100 + i))")
            s.text("\(i + 1) days ago")
        }
        s.text("kiln — a small tool to schedule firing programs.")
        return s.build()
    }

    private static func messages() -> Screen {
        var s = Builder("Mensagens", "com.apple.MobileSMS", "Marina Prado")
        s.add(.button, "Escrever nova mensagem", "newMessage", region: .bar)
        s.add(.textField, "Buscar", "search", region: .bar, placeholder: "Buscar")
        s.add(.button, "Vídeo FaceTime", "video", region: .bar)
        s.add(.button, "Detalhes", region: .bar)
        let names = ["Marina Prado", "Caio Nunes", "Grupo da Família", "Lúcia Ferraz"]
        for i in 0..<22 {
            let name = i < names.count ? names[i] : "\(people[i % people.count]) \(i)"
            s.add(.row, name, i < 2 ? ["convMarina", "convCaio"][i] : nil, region: .side, selected: i == 0, actions: ["AXPress"])
            s.add(.staticText, region: .side, value: name)
            s.add(.staticText, region: .side, value: "Até amanhã \(i)")
        }
        for i in 0..<36 { s.text(i % 2 == 0 ? "Você vem hoje? (\(i))" : "Vou sim, saio já. (\(i))") }
        s.add(.button, "Aplicativos", "apps")
        s.add(.textField, "iMessage", "msgField", value: "", placeholder: "iMessage", focused: true)
        s.add(.button, "Gravar áudio", "audio")
        s.add(.button, "Emoji", "emoji")
        return s.build()
    }

    /// A video site's results: an advertisement first, the track asked for, a mix, other versions.
    private static func tracks(_ query: String, _ first: String, _ channel: String, playlist: String? = nil) -> Screen {
        var s = browser("\(query) - PlayVista", "youtube.com/results?search_query=\(query.replacingOccurrences(of: " ", with: "+"))")
        s.add(.link, "PlayVista, página inicial")
        s.add(.textField, "Pesquisar", "siteSearch", value: query, placeholder: "Pesquisar")
        s.add(.button, "Pesquisar")
        for chip in ["Todos", "Vídeos curtos", "Ao vivo", "Playlists"] { s.add(.button, chip) }
        func result(_ title: String, _ by: String, _ link: String?, _ image: String?) {
            s.add(.image, "Miniatura: \(title)", image, region: .list, actions: ["AXPress"])
            s.add(.link, title, link)
            s.add(.link, by)
            s.add(.button, "Mais ações")
        }
        s.text("Patrocinado")
        result("Ouça \(query) sem anúncios — assine o SomMais", "SomMais · Anúncio", "ad", "adImage")
        result(first, channel, "video", "videoImage")
        result(playlist ?? "Mix - \(first)", playlist == nil ? "PlayVista · 25 vídeos" : "Playlist · 50 vídeos", "mix", "mixImage")
        result("\(query) (cover acústico)", "Lia Martins", "cover", "coverImage")
        result("\(query) - karaokê", "Canta Comigo", nil, nil)
        return s.build()
    }

    private static func wiki() -> Screen {
        var s = browser("Wikipédia, a enciclopédia livre", "https://pt.wikipedia.org/wiki/Página_principal")
        s.add(.link, "Wikipédia, página principal")
        s.add(.textField, "Pesquisar na Wikipédia", "siteSearch", placeholder: "Pesquisar na Wikipédia")
        s.add(.button, "Pesquisar", "searchButton")
        for name in ["Página principal", "Conteúdo destacado", "Eventos atuais", "Esplanada", "Página aleatória", "Portais"] {
            s.add(.link, name, region: .side)
        }
        for name in ["Bem-vindo à Wikipédia", "Artigo em destaque", "Sabia que...", "Neste dia"] { s.text(name) }
        for i in 0..<30 {
            s.text("Parágrafo \(i) sobre um tema da enciclopédia, com datas e lugares.")
            s.add(.link, "Ler artigo \(i)")
        }
        return s.build()
    }

    private static func terminal() -> Screen {
        var s = Builder("Terminal", "com.apple.Terminal", "projeto — zsh — 120×40")
        s.add(.button, "Nova Aba", region: .bar)
        s.add(.scrollArea)
        s.add(.textArea, "shell", "shell",
              value: "~/projeto % ls\nREADME.md Sources Tests\n~/projeto % swift build\nBuild complete!\n~/projeto % ", focused: true)
        return s.build()
    }

    private static func music() -> Screen {
        var s = Builder("Música", "com.apple.Music", "Músicas")
        for (name, reference) in [("Aleatório", "shuffle"), ("Anterior", "prev"), ("Reproduzir", "play"),
                                  ("Próxima", "next"), ("Repetir", "repeat")] {
            s.add(.button, name, reference, region: .bar)
        }
        s.add(.slider, "Volume", "volume", region: .bar, value: "0,5")
        s.add(.button, "Letra", region: .bar)
        s.add(.button, "A Seguir", "queue", region: .bar)
        s.add(.textField, "Buscar", "search", region: .side, placeholder: "Buscar")
        for (name, reference) in [("Início", nil), ("Novidades", nil), ("Rádio", "radio"), ("Adicionadas Recentemente", nil),
                                  ("Artistas", "artists"), ("Álbuns", "albums"), ("Músicas", nil), ("Treino", "playlistWorkout"),
                                  ("Para Estudar", "playlistStudy"), ("Domingo", nil)] as [(String, String?)] {
            s.add(.row, name, reference, region: .side, actions: ["AXPress"])
            s.add(.staticText, region: .side, value: name)
        }
        for i in 0..<36 {
            let song = i < songs.count ? songs[i] : "\(songs[i % songs.count]) \(i)"
            s.add(.row, song, i == 2 ? "song3" : nil, actions: ["AXShowDefaultUI"])
            s.add(.cell, song)
            s.add(.staticText, value: people[i % people.count])
            s.add(.button, "Mais")
        }
        return s.build()
    }
}
