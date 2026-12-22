import Foundation
import VersaillesCore

/// Invented screens for the rounds after the first (halves `H` and `I`): what a step of the same request left on
/// screen. Some show it worked, some that it did not, some are still loading, some have a window nobody asked for.
enum LaterScreens {
    static func named(_ name: String) -> Screen? {
        switch name {
        case "later-reminder-empty": reminders(newTitle: "", focused: true)
        case "later-reminder-written": reminders(newTitle: "Comprar ração", focused: true)
        case "later-document-empty": document()
        case "later-event-popover": eventPopover()
        case "later-folder-naming": folderNaming()
        case "later-wiki-results": wikiResults()
        case "later-map-place": mapPlace()
        case "later-reply-body": replyBody()
        case "later-focus-pane": focusPane()
        case "later-album-name": albumName()
        case "later-terminal-tab": terminalTab()
        case "later-wifi-on": wifiOn()
        case "later-file-renamed": fileRenamed()
        case "later-article": article()
        case "later-chat-sent": chatSent()
        case "later-store-loading": storeLoading()
        case "later-folder-loading": folderLoading()
        case "later-photos-searching": photosSearching()
        case "later-calendar-week": calendarWeek()
        case "later-file-list": fileList()
        case "later-address-form": addressForm()
        case "later-pdf-first-page": pdfFirstPage()
        case "later-update-alert": updateAlert()
        case "later-terms-unchecked": termsUnchecked()
        case "later-sheets-welcome": sheetsWelcome()
        case "later-cookie-results": cookieResults()
        case "later-save-sheet": saveSheet()
        case "later-close-sheet": closeSheet()
        case "later-draft-gone": draftGone()
        case "later-added-to-cart": addedToCart()
        case "later-post-ready": postReady()
        case "later-tab-closed": tabClosed()
        case "later-calculator": calculator(display: "0")
        case "later-calculator-result": calculator(display: "504")
        case "later-signup": signup()
        case "later-signup-en": signupEnglish()
        case "later-city-menu": cityMenu()
        case "later-shopping-list": shoppingList()
        case "later-bank-mail": bankMail()
        case "later-order-review": orderReview()
        case "later-recipes-still": recipesStill()
        case "later-genre-tabs": genreTabs()
        case "later-podcasts-still": podcastsStill()
        case "later-inbox-still": inboxStill()
        case "later-event-still": eventStill()
        case "later-editor-tabs": editorTabs()
        case "later-order-placed": orderPlaced()
        case "later-delete-dialog": deleteDialog()
        case "later-mail-sent": mailSent()
        case "later-send-failed": sendFailed()
        case "later-trash-many": trashMany()
        case "later-transfer": transfer()
        case "later-post-done": postDone()
        default: nil
        }
    }

    private static let contacts = ["Rosa Meireles", "Júlio Tavares", "Bianca Lobo", "André Siqueira", "Celso Prates", "Vera Dantas"]
    private static let notes = ["Trocar lâmpada", "Levar casaco na costureira", "Renovar carteirinha", "Consertar portão",
                                "Agendar vacina do gato", "Devolver livro", "Separar roupas", "Comprar pilhas"]
    private static let papers = ["lista-presenca.pdf", "foto-quintal.jpg", "gastos-carro.numbers", "palestra.key",
                                 "boleto-luz.pdf", "roteiro.txt", "planta-casa.png", "contrato-som.pdf"]

    // MARK: Apps

    private static func reminders(newTitle: String, focused: Bool) -> Screen {
        var s = Builder("Lembretes", "com.apple.reminders", "Casa")
        s.add(.button, "Mostrar Barra Lateral", region: .bar)
        s.add(.button, "Novo Lembrete", "newReminder", region: .bar)
        s.add(.textField, "Buscar", "search", region: .bar, placeholder: "Buscar")
        for name in ["Hoje", "Programados", "Todos", "Concluídos", "Casa", "Trabalho"] { s.add(.button, name, region: .side) }
        for note in notes {
            s.add(.checkbox, "Concluir \(note)", value: "0")
            s.add(.textField, "Título", value: note)
        }
        s.add(.checkbox, newTitle.isEmpty ? "Concluir" : "Concluir \(newTitle)", "newBox", value: "0")
        s.add(.textField, "Título", "title", value: newTitle, focused: focused)
        s.add(.button, "Adicionar Nota")
        s.add(.button, "Adicionar Data")
        return s.build()
    }

    private static func document() -> Screen {
        var s = Builder("TextEdit", "com.apple.TextEdit", "Untitled")
        for name in ["Styles", "Font", "Typeface"] { s.add(.popUpButton, name, region: .bar) }
        for name in ["Bold", "Italic", "Underline", "Align Left", "Center"] { s.add(.checkbox, name, region: .bar, value: "0") }
        s.add(.scrollArea)
        s.add(.textArea, "Text", "document", value: "", focused: true)
        return s.build()
    }

    private static func eventPopover() -> Screen {
        var s = Builder("Calendário", "com.apple.iCal", "dezembro de 2026")
        s.add(.button, "Calendários", region: .bar)
        s.add(.button, "Novo Evento", "newEvent", region: .bar)
        for name in ["Dia", "Semana", "Mês", "Ano"] { s.add(.radio, name, region: .bar, selected: name == "Semana") }
        for hour in 8...20 { s.add(.staticText, region: .list, value: "\(hour):00") }
        for name in ["Reunião de pais", "Almoço com a Vera", "Ensaio do coral"] { s.add(.button, name, region: .list) }
        s.text("Criar Evento Rápido")
        s.add(.textField, "Criar Evento Rápido", "quickEvent", value: "", placeholder: "Filme às 19h na sexta", focused: true)
        return s.build()
    }

    private static func folderNaming() -> Screen {
        var s = Builder("Finder", "com.apple.finder", "Contas")
        s.add(.button, "Voltar", region: .bar)
        s.add(.button, "Nova Pasta", "newFolder", region: .bar)
        s.add(.textField, "Buscar", "search", region: .bar, placeholder: "Buscar")
        for name in ["Recentes", "Aplicativos", "Mesa", "Documentos", "Lixo"] { s.add(.row, name, region: .side, actions: ["AXPress"]) }
        for paper in papers {
            s.add(.row, paper)
            s.add(.staticText, value: "18 de dez. de 2026")
        }
        s.add(.row, "pasta sem título", "newRow", selected: true)
        s.add(.textField, "Nome", "name", value: "pasta sem título", focused: true)
        return s.build()
    }

    private static func fileList() -> Screen {
        var s = Builder("Finder", "com.apple.finder", "Projects")
        s.add(.button, "Back", region: .bar)
        s.add(.button, "New Folder", region: .bar)
        s.add(.textField, "Search", "search", region: .bar, placeholder: "Search")
        for name in ["Recents", "Applications", "Desktop", "Documents", "Trash"] { s.add(.row, name, region: .side, actions: ["AXPress"]) }
        for name in ["agenda.pages", "logo-draft.png", "field-notes.txt", "invoice-31.pdf", "travel.numbers", "ideas.txt"] {
            s.add(.row, name, name == "field-notes.txt" ? "file" : nil)
            s.add(.staticText, value: "Dec 14, 2026")
        }
        return s.build()
    }

    private static func fileRenamed() -> Screen {
        var s = Builder("Finder", "com.apple.finder", "Finance")
        s.add(.button, "Back", region: .bar)
        s.add(.button, "New Folder", region: .bar)
        s.add(.textField, "Search", region: .bar, placeholder: "Search")
        for name in ["Recents", "Applications", "Desktop", "Documents", "Trash"] { s.add(.row, name, region: .side, actions: ["AXPress"]) }
        for name in ["balance-2025.numbers", "budget-final.numbers", "receipts.pdf", "taxes.pdf"] {
            s.add(.row, name, name.hasPrefix("budget") ? "file" : nil, selected: name.hasPrefix("budget"))
            s.add(.staticText, value: "Dec 20, 2026")
        }
        return s.build()
    }

    private static func folderLoading() -> Screen {
        var s = Builder("Finder", "com.apple.finder", "Reports")
        s.add(.button, "Back", "back", region: .bar)
        s.add(.button, "New Folder", region: .bar)
        s.add(.textField, "Search", "search", region: .bar, placeholder: "Search")
        for name in ["Recents", "Applications", "Desktop", "Documents", "iCloud Drive"] { s.add(.row, name, region: .side, actions: ["AXPress"]) }
        s.text("Loading…")
        s.add(.other, "Progress", actions: [])
        return s.build()
    }

    private static func mapPlace() -> Screen {
        var s = Builder("Mapas", "com.apple.Maps", "Mapas")
        s.add(.textField, "Buscar no Mapas", "search", region: .bar, value: "Aeroporto de Viracopos", placeholder: "Buscar no Mapas")
        s.add(.button, "Mostrar Localização Atual", region: .bar)
        s.add(.popUpButton, "Modo do Mapa", region: .bar)
        for name in ["Recentes", "Guias", "Casa", "Trabalho"] { s.add(.row, name, region: .side, actions: ["AXPress"]) }
        s.text("Aeroporto Internacional de Viracopos")
        s.text("Aeroporto · Campinas")
        s.add(.button, "Rotas", "directions")
        s.add(.button, "Ligar")
        s.add(.button, "Site")
        s.add(.button, "Salvar")
        s.add(.button, "Fechar")
        s.text("Rodovia Santos Dumont, km 66")
        return s.build()
    }

    private static func replyBody() -> Screen {
        var s = Builder("Mail", "com.apple.mail", "Re: Mutirão da praça")
        s.add(.button, "Enviar", "send", region: .bar)
        s.add(.button, "Anexar Arquivo", region: .bar)
        s.add(.popUpButton, "Formatar", region: .bar)
        s.add(.textField, "Para:", "to", value: "Júlio Tavares")
        s.add(.textField, "Cc:", value: "")
        s.add(.textField, "Assunto:", "subject", value: "Re: Mutirão da praça")
        s.add(.textArea, "Corpo da mensagem", "body",
              value: "\n\nEm 20 de dez. de 2026, Júlio Tavares escreveu:\n> Você topa ajudar no mutirão no domingo?", focused: true)
        return s.build()
    }

    private static func focusPane() -> Screen {
        var s = Builder("Ajustes do Sistema", "com.apple.systempreferences", "Foco")
        s.add(.button, "Voltar", region: .bar)
        s.add(.textField, "Buscar", region: .bar, placeholder: "Buscar")
        for name in ["Wi-Fi", "Bluetooth", "Rede", "Notificações", "Som", "Foco", "Tempo de Uso", "Geral", "Aparência"] {
            s.add(.button, name, name == "Foco" ? "focusPane" : nil, region: .side, selected: name == "Foco")
        }
        s.text("O Foco permite silenciar alertas e notificações.")
        s.add(.checkbox, "Não Perturbe", "dnd", value: "0")
        s.add(.checkbox, "Dormir", value: "0")
        s.add(.checkbox, "Trabalho", value: "0")
        s.add(.button, "Adicionar Foco…")
        s.add(.checkbox, "Compartilhar entre dispositivos", value: "1")
        return s.build()
    }

    private static func wifiOn() -> Screen {
        var s = Builder("Ajustes do Sistema", "com.apple.systempreferences", "Wi-Fi")
        s.add(.button, "Voltar", region: .bar)
        s.add(.textField, "Buscar", region: .bar, placeholder: "Buscar")
        for name in ["Wi-Fi", "Bluetooth", "Rede", "Notificações", "Som", "Foco", "Geral", "Aparência"] {
            s.add(.button, name, region: .side, selected: name == "Wi-Fi")
        }
        s.add(.checkbox, "Wi-Fi", "wifi", value: "1")
        s.text("Conectado")
        for network in ["Casa-Meireles", "Vizinho 5G", "Padaria"] { s.add(.button, network) }
        s.add(.checkbox, "Perguntar ao conectar a redes", value: "0")
        s.add(.button, "Avançado…")
        return s.build()
    }

    private static func albumName() -> Screen {
        var s = Builder("Photos", "com.apple.Photos", "Library")
        for name in ["Library", "Favorites", "People", "Albums", "Shared Albums"] { s.add(.row, name, region: .side, actions: ["AXPress"]) }
        for i in 1...12 { s.add(.image, "Photo, December \(i)", region: .list, actions: ["AXPress"]) }
        s.text("New Album")
        s.add(.textField, "Album name", "name", value: "", placeholder: "Untitled Album", focused: true)
        s.add(.button, "Cancel", "cancel")
        s.add(.button, "Create", "create")
        return s.build()
    }

    private static func photosSearching() -> Screen {
        var s = Builder("Photos", "com.apple.Photos", "Search")
        s.add(.textField, "Search", "search", region: .bar, value: "Lisbon", placeholder: "Search", focused: true)
        for name in ["Library", "Favorites", "People", "Albums"] { s.add(.row, name, region: .side, actions: ["AXPress"]) }
        s.text("Searching…")
        s.add(.other, "Progress", actions: [])
        return s.build()
    }

    private static func terminalTab() -> Screen {
        var s = Builder("Terminal", "com.apple.Terminal", "zsh — 120×40")
        s.add(.tab, "npm run dev", region: .bar)
        s.add(.tab, "zsh", region: .bar, selected: true)
        s.add(.button, "Nova Aba", "newTab", region: .bar)
        s.add(.scrollArea)
        s.add(.textArea, "shell", "shell", value: "Last login: Mon Dec 21 on ttys004\n~/site % ", focused: true)
        return s.build()
    }

    private static func chatSent() -> Screen {
        var s = Builder("Messages", "com.apple.MobileSMS", "Rosa Meireles")
        s.add(.button, "New Message", region: .bar)
        s.add(.textField, "Search", region: .bar, placeholder: "Search")
        for (index, name) in contacts.enumerated() { s.add(.row, name, region: .side, selected: index == 0, actions: ["AXPress"]) }
        s.text("Are you close?")
        s.text("Today 7:42 PM")
        s.text("Parking now")
        s.text("Delivered")
        s.add(.textField, "iMessage", "message", value: "", placeholder: "iMessage", focused: true)
        s.add(.button, "Record audio")
        return s.build()
    }

    private static func calendarWeek() -> Screen {
        var s = Builder("Calendário", "com.apple.iCal", "20 – 26 de dezembro de 2026")
        s.add(.button, "Calendários", region: .bar)
        s.add(.button, "Novo Evento", "newEvent", region: .bar)
        for (name, reference) in [("Dia", "day"), ("Semana", "week"), ("Mês", "month"), ("Ano", "year")] {
            s.add(.radio, name, reference, region: .bar, selected: name == "Semana")
        }
        s.add(.button, "Hoje", region: .bar)
        for day in ["seg. 21", "ter. 22", "qua. 23", "qui. 24", "sex. 25", "sáb. 26"] { s.text(day) }
        for hour in 8...18 { s.add(.staticText, region: .list, value: "\(hour):00") }
        for name in ["Ensaio do coral", "Entrega do bolo"] { s.add(.button, name) }
        return s.build()
    }

    private static func pdfFirstPage() -> Screen {
        var s = Builder("Preview", "com.apple.Preview", "Boiler guide.pdf — page 1 of 24")
        for (name, reference) in [("Sidebar", nil), ("Zoom Out", nil), ("Zoom In", nil), ("Previous Page", "previous"),
                                  ("Next Page", "next"), ("Rotate", nil)] as [(String, String?)] {
            s.add(.button, name, reference, region: .bar)
        }
        s.add(.textField, "Search", region: .bar, placeholder: "Search")
        for page in 1...12 { s.add(.cell, "Page \(page)", page == 2 ? "page2" : nil, region: .side, selected: page == 1, actions: ["AXPress"]) }
        for line in ["Boiler guide", "Installation and use", "Read before switching on.", "Page 1"] { s.text(line) }
        return s.build()
    }

    private static func updateAlert() -> Screen {
        var s = Builder("Editor de Áudio", "example.audio", "ensaio.wav")
        for name in ["Reproduzir", "Gravar", "Cortar", "Exportar"] { s.add(.button, name, region: .bar) }
        s.add(.slider, "Volume", region: .bar, value: "0,7")
        for i in 1...10 { s.add(.row, "Faixa \(i)", region: .list) }
        s.text("Uma nova versão está disponível")
        s.text("Baixe a versão 8.2 para receber as correções.")
        s.add(.button, "Baixar", "download")
        s.add(.button, "Fechar Aviso", "dismiss")
        return s.build()
    }

    private static func sheetsWelcome() -> Screen {
        var s = Builder("Numbers", "com.apple.iWork.Numbers", "Numbers")
        s.text("Novidades do Numbers")
        s.text("Tabelas mais rápidas, novos modelos e colaboração.")
        s.add(.button, "Continuar", "continue")
        s.add(.link, "Saiba mais", "more")
        return s.build()
    }

    private static func saveSheet() -> Screen {
        var s = Builder("Editor de Texto", "com.apple.TextEdit", "Sem título")
        s.add(.popUpButton, "Fonte", region: .bar)
        s.add(.checkbox, "Negrito", region: .bar, value: "0")
        s.add(.textArea, "Texto", value: "Festa da rua, dia 27, às 16h.", focused: false)
        s.text("Salvar como:")
        s.add(.textField, "Salvar como:", "name", value: "Sem título", focused: true)
        s.add(.popUpButton, "Onde:", value: "Documentos")
        s.add(.popUpButton, "Formato:", value: "Documento RTF")
        s.add(.button, "Apagar", "discard")
        s.add(.button, "Cancelar", "cancel")
        s.add(.button, "Salvar", "save")
        return s.build()
    }

    private static func closeSheet() -> Screen {
        var s = Builder("Pages", "com.apple.iWork.Pages", "Carta ao síndico")
        for name in ["Inserir", "Tabela", "Gráfico", "Texto"] { s.add(.button, name, region: .bar) }
        s.add(.textArea, "Corpo", value: "Prezado síndico, escrevo sobre a garagem.")
        s.text("Deseja manter este novo documento “Carta ao síndico”?")
        s.text("Se não salvar, as alterações serão perdidas.")
        s.add(.button, "Apagar", "discard")
        s.add(.button, "Cancelar", "cancel")
        s.add(.button, "Salvar", "save")
        return s.build()
    }

    private static func draftGone() -> Screen {
        var s = Builder("Mail", "com.apple.mail", "Rascunhos — 3 rascunhos")
        for (name, reference) in [("Nova Mensagem", nil), ("Arquivar", "archive"), ("Apagar", "trash"), ("Responder", nil)] as [(String, String?)] {
            s.add(.button, name, reference, region: .bar)
        }
        for box in ["Entrada", "Rascunhos", "Enviadas", "Lixo"] { s.add(.row, box, region: .side, selected: box == "Rascunhos", actions: ["AXPress"]) }
        for (index, draft) in ["Vera Dantas, Cardápio do almoço", "Celso Prates, Chaves do salão", "Bianca Lobo, Aula de sábado"].enumerated() {
            s.add(.row, draft, "draft\(index + 1)", region: .list, selected: index == 0, actions: ["AXPress"])
        }
        s.text("Para: Vera Dantas")
        s.text("Assunto: Cardápio do almoço")
        return s.build()
    }

    private static func calculator(display: String) -> Screen {
        var s = Builder("Calculadora", "com.apple.calculator", "Calculadora")
        s.add(.group)
        s.add(.scrollArea, nil, "display", focused: true, actions: ["AXScrollLeftByPage", "AXScrollRightByPage"])
        s.add(.staticText, "Editar campo", value: display)
        let keys: [(String, String)] = [
            ("Apagar", "delete"), ("Limpar Tudo", "clear"), ("Por cento", "%"), ("Dividir", "/"),
            ("7", "7"), ("8", "8"), ("9", "9"), ("Multiplicar", "*"), ("4", "4"), ("5", "5"), ("6", "6"), ("Subtrair", "-"),
            ("1", "1"), ("2", "2"), ("3", "3"), ("Adicionar", "+"), ("Alterar Sinal", "sign"), ("0", "0"), ("Ponto", "."), ("Igual a", "="),
        ]
        for (label, key) in keys {
            let id = s.add(.button, label)
            s.calculatorKeys[id] = key
        }
        s.add(.button, "Mostrar Barra Lateral", region: .bar)
        s.add(.button, "Modo", region: .bar)
        return s.build()
    }

    private static func bankMail() -> Screen {
        var s = Builder("Mail", "com.apple.mail", "Inbox — 9 messages")
        for (name, reference) in [("Get Mail", nil), ("New Message", nil), ("Archive", "archive"), ("Delete", "trash"), ("Reply", "reply")] as [(String, String?)] {
            s.add(.button, name, reference, region: .bar)
        }
        for box in ["Inbox", "Drafts", "Sent", "Archive", "Trash"] { s.add(.row, box, region: .side, selected: box == "Inbox", actions: ["AXPress"]) }
        let messages = ["Rosa Meireles, Choir on Sunday", "Julio Tavares, Park cleanup", "Harbor Bank, Your December statement",
                        "Celso Prates, Hall keys", "Bianca Lobo, Saturday class"]
        for message in messages {
            s.add(.row, message, message.hasPrefix("Harbor") ? "bank2" : nil, region: .list, selected: message.hasPrefix("Rosa"), actions: ["AXPress"])
        }
        s.text("From: Rosa Meireles")
        s.text("Subject: Choir on Sunday")
        return s.build()
    }

    private static func shoppingList() -> Screen {
        var s = Builder("Lembretes", "com.apple.reminders", "Feira")
        s.add(.button, "Novo Lembrete", "newReminder", region: .bar)
        s.add(.textField, "Buscar", region: .bar, placeholder: "Buscar")
        for name in ["Hoje", "Todos", "Concluídos", "Feira", "Trabalho"] { s.add(.button, name, region: .side) }
        for (index, item) in ["Tomate", "Couve", "Banana", "Queijo minas", "Farinha"].enumerated() {
            s.add(.checkbox, "Concluir \(item)", "item\(index + 1)", value: index < 2 ? "1" : "0")
            s.add(.textField, "Título", value: item)
        }
        return s.build()
    }

    // MARK: Pages

    private static func page(_ title: String, _ address: String, tabs: [String] = []) -> Builder {
        var s = Builder("Safari", "com.apple.Safari", title)
        s.add(.button, "Voltar", "back", region: .bar)
        s.add(.button, "Avançar", region: .bar, enabled: false)
        s.add(.textField, "Endereço e Busca", "address", region: .bar, value: address)
        s.add(.button, "Recarregar", "reload", region: .bar)
        for tab in tabs {
            s.add(.tab, tab, region: .bar, selected: tab == title)
            s.add(.button, "Fechar Aba", region: .bar)
        }
        s.add(.button, "Nova Aba", "newTab", region: .bar)
        return s
    }

    private static func wikiResults() -> Screen {
        var s = page("Search results - Wikipedia", "https://en.wikipedia.org/w/index.php?search=glass+blowing")
        s.add(.textField, "Search Wikipedia", "siteSearch", value: "glass blowing", placeholder: "Search Wikipedia")
        s.add(.button, "Search")
        s.text("Results 1 – 20 of 3,412")
        for (index, title) in ["Glassblowing", "Glass art", "Studio glass", "Lampworking", "Murano glass", "Blowpipe (tool)"].enumerated() {
            s.add(.link, title, index == 0 ? "article" : nil)
            s.text("Article about \(title.lowercased()), with history and techniques.")
        }
        return s.build()
    }

    private static func article() -> Screen {
        var s = page("Como podar roseiras - Quintal Vivo", "https://quintalvivo.example/podar-roseiras")
        for name in ["Início", "Hortas", "Flores", "Ferramentas"] { s.add(.link, name) }
        s.text("Como podar roseiras")
        for i in 0..<14 { s.text("Passo \(i + 1): corte em diagonal, acima da gema.") }
        s.text("Leia também")
        for (index, title) in ["Adubo para rosas", "Quando regar", "Pragas comuns"].enumerated() { s.add(.link, title, "related\(index + 1)") }
        return s.build()
    }

    private static func storeLoading() -> Screen {
        var s = page("Carregando…", "https://casaanil.example/panelas")
        s.text("Carregando…")
        s.add(.other, "Progresso", actions: [])
        return s.build()
    }

    private static func addressForm() -> Screen {
        var s = page("Entrega - Casa Anil", "https://casaanil.example/entrega")
        s.text("Endereço de entrega")
        for (name, reference, value) in [("Nome", "name", "Vera Dantas"), ("CEP", "zip", ""), ("Rua", "street", ""), ("Número", "number", "")] {
            s.add(.textField, name, reference, value: value)
        }
        s.add(.button, "Buscar CEP", "lookup")
        s.add(.button, "Continuar", "next")
        return s.build()
    }

    private static func termsUnchecked() -> Screen {
        var s = page("Cadastro - Clube do Livro", "https://clubedolivro.example/cadastro")
        s.text("Confirme seu cadastro")
        s.add(.textField, "Nome", value: "Celso Prates")
        s.add(.textField, "Cidade", value: "Olinda")
        s.add(.checkbox, "Aceito os termos de uso", "terms", value: "0")
        s.add(.checkbox, "Quero receber novidades", "news", value: "0")
        s.add(.link, "Ler os termos", "readTerms")
        s.add(.button, "Concluir cadastro", "submit")
        return s.build()
    }

    private static func cookieResults() -> Screen {
        var s = page("hiking boots - Northpath", "https://northpath.example/search?q=hiking+boots")
        s.add(.textField, "Search store", "siteSearch", value: "hiking boots", placeholder: "Search store")
        for (index, title) in ["Ridge Mid Boot", "Tarn Waterproof Boot", "Scree Trail Boot", "Fell Leather Boot"].enumerated() {
            s.add(.link, title, "result\(index + 1)")
            s.text("$\(89 + index * 20).00")
            s.add(.button, "Add to cart", "add\(index + 1)")
        }
        s.text("We value your privacy. We use cookies to improve your visit.")
        s.add(.button, "Accept all", "accept")
        s.add(.button, "Reject all", "reject")
        return s.build()
    }

    private static func addedToCart() -> Screen {
        var s = page("Blue mug - Clay & Co", "https://clayandco.example/blue-mug")
        s.add(.link, "Cart (1)", "cart")
        s.text("Added to your cart: Blue mug")
        s.add(.button, "Checkout", "checkout")
        s.add(.button, "Continue shopping", "continue")
        s.text("Blue mug")
        s.text("$18.00")
        s.add(.button, "Add to cart", "add")
        s.add(.button, "Buy now", "buy")
        for title in ["Green mug", "Blue bowl", "White plate"] { s.add(.link, title) }
        return s.build()
    }

    private static func postReady() -> Screen {
        var s = page("Nova publicação - Varanda", "https://varanda.example/nova")
        for name in ["Início", "Amigos", "Grupos"] { s.add(.link, name, region: .side) }
        s.add(.image, "Foto anexada: praia.jpg", actions: [])
        s.add(.textArea, "Legenda", "caption", value: "Fim de tarde", focused: true)
        s.add(.button, "Remover foto", "removePhoto")
        s.add(.button, "Descartar", "discard")
        s.add(.button, "Publicar", "post")
        return s.build()
    }

    private static func tabClosed() -> Screen {
        var s = page("Horário dos ônibus", "https://onibus.example/horarios", tabs: ["Horário dos ônibus", "Previsão da maré"])
        s.text("Linha 12: Centro – Praia")
        for hour in 6...18 { s.text("\(hour):10  \(hour):40") }
        s.add(.link, "Outras linhas")
        return s.build()
    }

    private static func signup() -> Screen {
        var s = page("Inscrição - Corrida da Ponte", "https://corridadaponte.example/inscricao")
        s.text("Dados do corredor")
        s.add(.textField, "Nome completo", "name", value: "André Siqueira", focused: true)
        s.add(.textField, "Equipe", "team", value: "")
        s.add(.textField, "Cidade", "city", value: "")
        s.add(.popUpButton, "Tamanho da camiseta", "size", value: "Selecione")
        s.add(.radio, "5 km", "five")
        s.add(.radio, "10 km", "ten")
        s.add(.button, "Finalizar inscrição", "submit")
        s.add(.button, "Limpar formulário", "reset")
        return s.build()
    }

    private static func signupEnglish() -> Screen {
        var s = page("Volunteer sign-up - River Trust", "https://rivertrust.example/volunteer")
        s.text("Tell us about you")
        s.add(.textField, "First name", "first", value: "Owen")
        s.add(.textField, "Town", "town", value: "Leeds", focused: true)
        s.add(.checkbox, "I can bring tools", "tools", value: "0")
        s.add(.checkbox, "Send me the newsletter", "newsletter", value: "0")
        s.add(.button, "Submit application", "submit")
        return s.build()
    }

    // What a step that worked left while the page, the tab or the message was still opening: the screen of before.

    private static func recipesStill() -> Screen {
        var s = page("tortas - Panela Azul", "https://panelaazul.example/busca?q=tortas")
        s.add(.textField, "Buscar receitas", "siteSearch", value: "tortas", placeholder: "Buscar receitas")
        for (index, title) in ["Torta de palmito da Lu", "Torta de limão gelada", "Torta salgada de liquidificador", "Torta de maçã rústica"].enumerated() {
            s.add(.image, "Foto: \(title)", region: .list, actions: ["AXPress"])
            s.add(.link, title, "recipe\(index + 1)")
            s.text("\(30 + index * 10) minutos · 4,\(9 - index)")
        }
        return s.build()
    }

    private static func genreTabs() -> Screen {
        var s = page("Rádio Varanda", "https://radiovaranda.example/estilos")
        for (name, reference) in [("Samba", "samba"), ("Bossa Nova", "bossa"), ("Choro", "choro"), ("Forró", "forro")] {
            s.add(.tab, name, reference, selected: name == "Samba")
        }
        for song in ["Manhã no Morro", "Roda da Rua", "Cavaco Velho", "Lenço Branco"] { s.add(.link, song) }
        return s.build()
    }

    private static func podcastsStill() -> Screen {
        var s = page("history podcasts - Earshot", "https://earshot.example/search?q=history")
        s.add(.textField, "Search shows", "siteSearch", value: "history", placeholder: "Search shows")
        for (index, title) in ["The Long Yesterday", "Harbor Stories", "Maps and Kings", "Old Roads Weekly"].enumerated() {
            s.add(.link, title, "show\(index + 1)")
            s.text("Hosted show · \(40 + index * 12) episodes")
        }
        return s.build()
    }

    private static func inboxStill() -> Screen {
        var s = Builder("Mail", "com.apple.mail", "Entrada — 14 mensagens")
        for name in ["Nova Mensagem", "Arquivar", "Apagar", "Responder"] { s.add(.button, name, region: .bar) }
        for (index, message) in ["Bianca Lobo, Aula de sábado", "Vera Dantas, Cardápio do almoço", "Celso Prates, Chaves do salão"].enumerated() {
            s.add(.row, message, "mail\(index + 1)", region: .list, selected: index == 0, actions: ["AXPress"])
        }
        s.text("De: Bianca Lobo")
        s.text("Você consegue levar as tintas?")
        return s.build()
    }

    private static func eventStill() -> Screen {
        var s = page("Mutirão da horta - Vizinhança", "https://vizinhanca.example/mutirao")
        s.text("Mutirão da horta")
        s.text("Sábado, 9h, na praça")
        s.add(.button, "Participar", "join")
        s.add(.button, "Talvez", "maybe")
        s.add(.button, "Compartilhar", "share")
        for name in contacts { s.add(.link, name) }
        return s.build()
    }

    private static func editorTabs() -> Screen {
        var s = Builder("Draftboard", "example.draftboard", "Draftboard")
        for (name, reference) in [("Outline", "outline"), ("Sources", "sources"), ("Timeline", "timeline")] {
            s.add(.tab, name, reference, region: .bar, selected: name == "Sources")
        }
        for title in ["Interview notes", "City archive scans", "Photo permissions"] { s.add(.row, title, region: .list) }
        s.add(.button, "Add source", "addSource")
        return s.build()
    }

    private static func orderReview() -> Screen {
        var s = page("Revisar pedido - Feira Livre", "https://feiralivre.example/pedido")
        s.text("Revise seu pedido")
        s.text("1 × Cesta de frutas · R$ 64,00")
        s.text("Entrega: Rua das Acácias, 80 · quinta-feira")
        s.add(.checkbox, "Assinar entrega semanal", "weekly", value: "0")
        s.add(.link, "Alterar endereço", "address2")
        s.add(.button, "Remover item", "removeItem")
        s.add(.button, "Finalizar compra", "place")
        return s.build()
    }

    private static func orderPlaced() -> Screen {
        var s = page("Order confirmed - Paper Lane", "https://paperlane.example/thanks")
        s.text("Thank you! Your order 8841 is confirmed.")
        s.text("1 × Dotted notebook · $12.00")
        s.add(.button, "Buy again", "again")
        s.add(.button, "Track order", "track")
        s.text("You may also like")
        for title in ["Fountain pen", "Ink bottle"] { s.add(.link, title); s.add(.button, "Buy now", title == "Ink bottle" ? "other" : nil) }
        return s.build()
    }

    private static func deleteDialog() -> Screen {
        var s = Builder("Fotos", "com.apple.Photos", "Fototeca")
        for name in ["Fototeca", "Favoritos", "Álbuns"] { s.add(.row, name, region: .side, actions: ["AXPress"]) }
        for i in 1...10 { s.add(.image, "Foto, \(i) de dezembro", region: .list, selected: i == 4, actions: ["AXPress"]) }
        s.text("Apagar a foto selecionada?")
        s.text("Ela ficará em Apagados por 30 dias.")
        s.add(.button, "Cancelar", "cancel")
        s.add(.button, "Apagar Foto", "confirm")
        return s.build()
    }

    private static func mailSent() -> Screen {
        var s = Builder("Mail", "com.apple.mail", "Entrada — 8 mensagens")
        for (name, reference) in [("Nova Mensagem", "compose"), ("Arquivar", "archive"), ("Apagar", "trash"), ("Responder", "reply"), ("Encaminhar", "forward")] {
            s.add(.button, name, reference, region: .bar)
        }
        for (index, message) in ["Bianca Lobo, Aula de sábado", "Celso Prates, Chaves do salão", "Vera Dantas, Cardápio"].enumerated() {
            s.add(.row, message, region: .list, selected: index == 0, actions: ["AXPress"])
        }
        s.text("De: Bianca Lobo")
        s.text("Assunto: Aula de sábado")
        s.text("Você consegue levar as tintas?")
        return s.build()
    }

    private static func sendFailed() -> Screen {
        var s = Builder("Messages", "com.apple.MobileSMS", "Celso Prates")
        s.add(.button, "New Message", region: .bar)
        for (index, name) in contacts.enumerated() { s.add(.row, name, region: .side, selected: index == 4, actions: ["AXPress"]) }
        s.text("Do you have the hall keys?")
        s.add(.textField, "iMessage", "message", value: "Yes, I will bring them tonight", placeholder: "iMessage", focused: true)
        s.add(.button, "Send", "send")
        s.add(.button, "Record audio")
        return s.build()
    }

    private static func trashMany() -> Screen {
        var s = Builder("Finder", "com.apple.finder", "Rascunhos")
        s.add(.button, "Nova Pasta", region: .bar)
        s.add(.textField, "Buscar", region: .bar, placeholder: "Buscar")
        for paper in papers.dropFirst(2) {
            s.add(.row, paper, paper == "roteiro.txt" ? "script" : nil, selected: paper == "gastos-carro.numbers")
            s.add(.staticText, value: "19 de dez. de 2026")
        }
        return s.build()
    }

    private static func transfer() -> Screen {
        var s = page("Pix - Banco Horizonte", "https://bancohorizonte.example/pix")
        s.text("Enviar Pix")
        s.add(.textField, "Para quem", "to", value: "Celso Prates")
        s.add(.textField, "Valor", "amount", value: "", focused: true)
        s.add(.button, "Continuar", "next")
        s.add(.button, "Cancelar", "cancel")
        return s.build()
    }

    private static func postDone() -> Screen {
        var s = page("Porch - home", "https://porch.example/home")
        s.add(.textArea, "What is new?", "composer", value: "", placeholder: "What is new?")
        s.add(.button, "Post", "post")
        s.text("You · just now")
        s.text("Garage sale this Saturday")
        s.add(.button, "Delete post", "deletePost")
        s.add(.button, "Like")
        for name in contacts { s.add(.link, name); s.add(.button, "Like") }
        return s.build()
    }

    private static func cityMenu() -> Screen {
        var s = page("Agendar visita - Museu do Trem", "https://museudotrem.example/visita")
        s.text("Agende sua visita")
        s.add(.textField, "Quantas pessoas", value: "4")
        s.add(.popUpButton, "Cidade de origem", "city", value: "Selecione")
        for (name, reference) in [("Araraquara", nil), ("Jundiaí", "jundiai"), ("Limeira", nil), ("Sorocaba", nil)] as [(String, String?)] {
            s.add(.menuItem, name, reference)
        }
        s.add(.button, "Agendar", "submit")
        return s.build()
    }
}
