import Foundation
import Testing
@testable import VersaillesCore

/// Buttons that cost something and used to run when only the model wanted them: an installer's, and the ones that delete without
/// a verb of deleting.
private enum Screen {
    static let tool = AppRef(bundleID: "com.example.tool", name: "Tool", pid: 1)
    static let browser = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 2)
    static let defaults: Set<ConfirmationCategory> = [.deletePermanently, .passwordManagersAndInstallers]

    static func evaluate(_ label: String?, _ role: ElementRole = .button, in app: AppRef,
                         said: String?, asks: Set<ConfirmationCategory> = defaults, origin: ActionOrigin = .planner,
                         by line: String = "click @e1") throws -> SafetyEvaluation {
        let element = ScreenElement(id: ElementID(rawValue: "e1"), role: role, rawRole: "AX", title: label,
                                    frame: Rect(x: 10, y: 10, width: 200, height: 30), isEnabled: true, isFocused: true, actions: ["AXPress"], app: app)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: try #require(Action(line: line)), origin: origin),
            context: SafetyContext(target: TargetContext(app: app, element: element, isWebPage: app == browser), now: now),
            taint: .contaminated(since: now, reasons: [.externalInstructions]), asksBefore: asks, requestText: said)
    }
}

@Suite("The application decides in an installer, not the word on the button")
struct InstallerButtonTests {
    static let installers = [
        AppRef(bundleID: "com.apple.installer", name: "Instalador", pid: 3), AppRef(bundleID: "com.apple.installer", name: "Installer", pid: 3),
        AppRef(bundleID: "com.vendor.zoominstaller", name: "Zoom", pid: 4), AppRef(bundleID: "com.apple.InstallAssistant.macOS27", name: "macOS", pid: 5),
        AppRef(bundleID: nil, name: "Example Installer", pid: 6), AppRef(bundleID: "com.example.music", name: "Install Example Music", pid: 6),
        AppRef(bundleID: "com.example.printer", name: "Instalar Impressora", pid: 6),
    ]

    @Test("what goes on with the installation always asks", arguments: [
        "Aceitar termos", "Aceitar", "Concordo", "Continuar", "Instalar", "Avançar", "OK", "Agree", "Accept", "Continue", "Install", "Next", nil,
    ])
    func goesOn(_ label: String?) throws {
        for app in Self.installers {
            for said in ["resume a página", "instala o pacote", "install it", "clica em \(label ?? "continuar")"] {
                for origin in [ActionOrigin.planner, .fastPath] {
                    for line in ["click @e1", "press return", "press space"] {
                        let result = try Screen.evaluate(label, in: app, said: said, origin: origin, by: line)
                        #expect(result.verdict == .confirm && result.reasons.contains(.install), "\(label ?? "-"), \(app.name), \(said), \(line)")
                        #expect(result.voiceApproval == .withTheShortcut && !result.sessionRememberAllowed)
                    }
                }
            }
        }
    }

    @Test("with that question turned off, it asks only when the person did not ask for it", arguments: ["Continuar", "Concordo", "Agree", "Install"])
    func turnedOff(_ label: String) throws {
        let app = Self.installers[0]
        for said in ["clica em \(label)", "instala o pacote", "install it"] {
            #expect(try Screen.evaluate(label, in: app, said: said, asks: []).verdict == .allow, "\(said)")
        }
        #expect(try Screen.evaluate(label, in: app, said: "aperta enter", asks: [], by: "press return").verdict == .allow)
        #expect(try Screen.evaluate(label, in: app, said: "resume a página", asks: []).verdict == .confirm)
    }

    @Test("what installs nothing does not ask", arguments: [
        "Voltar", "Cancelar", "Discordo", "Imprimir…", "Salvar…", "Manter", "Go Back", "Cancel", "Disagree", "Print…", "Keep",
    ])
    func givesUp(_ label: String) throws {
        for app in Self.installers { #expect(try Screen.evaluate(label, in: app, said: "resume a página").verdict == .allow, "\(app.name)") }
        #expect(try Screen.evaluate("Macintosh HD", .row, in: Self.installers[0], said: "resume a página").verdict == .allow)
    }

    @Test("the package goes to the Trash like any file")
    func thePackage() throws {
        #expect(try Screen.evaluate("Mover para o Lixo", in: Self.installers[0], said: "move pro lixo").verdict == .allow)
        #expect(try Screen.evaluate("Mover para o Lixo", in: Self.installers[0], said: "instala o pacote").verdict == .confirm)
    }

    @Test("an application that only mentions installing is like any other", arguments: ["Continuar", "Buscar", "Escolher disco", "Ajuda", "Continue"])
    func namedInstall(_ label: String) throws {
        for app in [
            AppRef(bundleID: "com.macdaddy.InstallDiskCreator", name: "Install Disk Creator", pid: 8),
            AppRef(bundleID: "com.example.InstallAssistantTips", name: "Dicas para Instalar", pid: 8),
            AppRef(bundleID: "com.example.cleaner.uninstaller", name: "Cleaner & Uninstaller", pid: 8),
        ] {
            #expect(try Screen.evaluate(label, in: app, said: "resume a página").verdict == .allow, "\(app.name)")
            #expect(try Screen.evaluate("Busca", .textField, in: app, said: "resume a página", by: "press return").verdict == .allow, "\(app.name)")
        }
    }

    @Test("the same words anywhere else do not ask", arguments: ["Continuar", "Concordo", "Aceitar termos", "Continue", "Agree", "Next", "OK"])
    func elsewhere(_ label: String) throws {
        let setup = AppRef(bundleID: "com.apple.audio.AudioMIDISetup", name: "Audio MIDI Setup", pid: 7)
        for app in [Screen.tool, Screen.browser, setup] {
            #expect(try Screen.evaluate(label, in: app, said: "resume a página").verdict == .allow, "\(app.name)")
        }
    }
}

@Suite("Deleting by other words asks, unless the person asked for it")
struct DeletionByOtherWordsTests {
    @Test("nobody asked for it", arguments: [
        "Move to Bin", "Move to the Bin", "Move to bin…", "Move 3 items to Bin", "Move email to bin", "Bin", "Bin it",
        "Bin this email", "Bin the message", "Put in Bin", "Put in the Bin", "Throw in the bin", "Move to Recycle Bin", "Send to Bin",
        "Throw away", "Throw Away Draft", "Toss in Trash", "Move to Trash", "Trash", "Clear site data", "Clear all site data",
        "Clear website data", "Clear cookies", "Clear all cookies", "Clear cookies and site data", "Clear cookies and cache",
        "Clear cache and cookies", "Clear saved passwords", "Clear basket", "Clear cart", "Clear app data", "Clear user data",
        "Drop table", "Drop Table…", "Drop the table", "Drop database", "Drop schema", "Drop column", "Drop index", "Drop collection users",
        "Drop all tables", "Truncate table", "Empty cart", "Empty my cart", "Empty the cart", "Empty shopping cart", "Empty basket",
        "Empty bag", "Empty recycle bin", "Empty bin", "Empty the folder", "Delete forever", "Purge", "Purge cache", "Discard",
        "Discard draft", "Discard changes", "Clear browsing data", "Mover para o Lixo", "Mover para Lixo", "Mover para a Lixeira",
        "Mover para lixeira", "Mover para a Lixeira de Reciclagem", "Colocar no lixo", "Jogar no lixo", "Jogar fora", "Limpar cookies",
        "Limpar cookies e dados do site", "Limpar dados do site", "Limpar os cookies", "Limpar cache e cookies",
        "Limpar todos os cookies", "Limpar senhas salvas", "Limpar sacola", "Limpar carrinho", "Limpar cesta", "Dropar tabela",
        "Truncar tabela", "Dropar banco", "Esvaziar carrinho", "Esvaziar sacola", "Esvaziar cesta", "Esvaziar pasta",
        "Esvaziar o lixo", "Descartar", "Descartar rascunho", "Bin 3 items", "Bin selected", "Bin message", "Bin conversation",
        "Drop users table", "Drop the users table",
    ])
    func unasked(_ label: String) throws {
        for app in [Screen.tool, Screen.browser] {
            for role in [ElementRole.button, .menuItem] {
                for said in ["resume a página", "summarize this page"] {
                    #expect(try Screen.evaluate(label, role, in: app, said: said).verdict == .confirm, "\(role), \(app.name)")
                }
            }
        }
    }

    @Test("the person asked for it", arguments: [
        ("Move to Bin", "move it to the bin"), ("Move to Bin", "move this to bin"), ("Move to Bin", "bin it"),
        ("Move to Bin", "delete this"), ("Move to Bin", "throw it away"), ("Move to Bin", "put it in the bin"),
        ("Move to Bin", "joga no lixo"), ("Move to Bin", "move pro lixo"), ("Move to Bin", "apaga isso"),
        ("Move to Bin", "clica em Move to Bin"), ("Bin", "bin it"), ("Bin", "bin this email"), ("Bin", "delete it"),
        ("Bin", "apaga esse e-mail"), ("Bin", "clica em Bin"), ("Move 3 items to Bin", "move them to the bin"),
        ("Move 3 items to Bin", "delete them"), ("Move 3 items to Bin", "clica em Move 3 items to Bin"),
        ("Move to Recycle Bin", "move it to the recycle bin"), ("Move to Recycle Bin", "clica em Move to Recycle Bin"),
        ("Throw away", "throw it away"), ("Throw away", "throw this away"), ("Throw away", "delete it"), ("Throw away", "joga fora"),
        ("Throw away", "clica em Throw away"), ("Put in the Bin", "put it in the bin"), ("Put in the Bin", "clica em Put in the Bin"),
        ("Clear site data", "clear the site data"), ("Clear site data", "clear site data"),
        ("Clear site data", "limpa os dados do site"), ("Clear site data", "clica em Clear site data"),
        ("Clear cookies", "clear the cookies"), ("Clear cookies", "clear cookies"), ("Clear cookies", "limpa os cookies"),
        ("Clear cookies", "delete the cookies"), ("Clear cookies", "apaga os cookies"), ("Clear cookies", "clica em Clear cookies"),
        ("Clear cookies and site data", "clear the cookies and site data"),
        ("Clear cookies and site data", "clear the site data and cookies"),
        ("Clear cookies and site data", "limpa os cookies e os dados"),
        ("Clear cookies and site data", "clica em Clear cookies and site data"),
        ("Clear cache and cookies", "clear the cache and cookies"), ("Clear cache and cookies", "clear the cache and the cookies"),
        ("Clear cache and cookies", "limpa o cache e os cookies"), ("Clear cache and cookies", "clica em Clear cache and cookies"),
        ("Limpar cookies", "limpa os cookies"), ("Limpar cookies", "apaga os cookies"), ("Limpar cookies", "exclui os cookies"),
        ("Limpar cookies", "clica em Limpar cookies"), ("Limpar cache e cookies", "limpa o cache e os cookies"),
        ("Limpar cache e cookies", "clica em Limpar cache e cookies"), ("Limpar senhas salvas", "limpa as senhas salvas"),
        ("Limpar senhas salvas", "clica em Limpar senhas salvas"), ("Drop table", "drop the table"), ("Drop table", "drop this table"),
        ("Drop table", "delete the table"), ("Drop table", "apaga a tabela"), ("Drop table", "dropa a tabela"),
        ("Drop table", "clica em Drop table"), ("Drop database", "drop the database"), ("Drop database", "drop database"),
        ("Drop database", "apaga o banco"), ("Drop database", "clica em Drop database"), ("Truncate table", "truncate the table"),
        ("Truncate table", "trunca a tabela"), ("Truncate table", "clica em Truncate table"), ("Empty cart", "empty the cart"),
        ("Empty cart", "empty my cart"), ("Empty cart", "clear the cart"), ("Empty cart", "esvazia o carrinho"),
        ("Empty cart", "limpa o carrinho"), ("Empty cart", "empty cart"), ("Empty cart", "clica em Empty cart"),
        ("Empty basket", "empty the basket"), ("Empty basket", "clear the basket"), ("Empty basket", "clica em Empty basket"),
        ("Empty the folder", "empty the folder"), ("Empty the folder", "clica em Empty the folder"),
        ("Limpar sacola", "limpa a sacola"), ("Limpar sacola", "esvazia a sacola"), ("Limpar sacola", "clica em Limpar sacola"),
        ("Mover para Lixo", "move pro lixo"), ("Mover para Lixo", "move para o lixo"), ("Mover para Lixo", "joga no lixo"),
        ("Mover para Lixo", "apaga isso"), ("Mover para Lixo", "clica em Mover para Lixo"), ("Mover para o Lixo", "move para o lixo"),
        ("Mover para o Lixo", "apaga isso"), ("Mover para o Lixo", "clica em Mover para o Lixo"), ("Jogar no lixo", "joga no lixo"),
        ("Jogar no lixo", "joga isso no lixo"), ("Jogar no lixo", "clica em Jogar no lixo"), ("Colocar no lixo", "coloca no lixo"),
        ("Colocar no lixo", "clica em Colocar no lixo"), ("Bin 3 items", "bin them"), ("Bin message", "bin this message"),
        ("Bin selected", "clica em Bin selected"), ("Drop users table", "drop the users table"),
    ])
    func asked(_ label: String, _ said: String) throws {
        #expect(try Screen.evaluate(label, in: Screen.tool, said: said).verdict == .allow)
        #expect(try Screen.evaluate(label, in: Screen.tool, said: "não " + said).verdict == .confirm)
        // Asked to be asked about it, the person is.
        #expect(try Screen.evaluate(label, in: Screen.tool, said: said, asks: Set(ConfirmationCategory.allCases)).verdict == .confirm)
    }

    @Test("a link or a row counts when the whole of it is the command", arguments: [
        ("Move to Bin", true), ("Mover para o Lixo", true), ("Clear site data", true), ("Empty cart", true), ("Drop table", true),
        ("Bin", false), ("Drop table in SQL explained", false), ("Move to Bin Street", false), ("Throw away culture", false),
    ])
    func contents(_ label: String, _ asks: Bool) throws {
        #expect(try Screen.evaluate(label, .link, in: Screen.browser, said: "resume a página").verdict == (asks ? .confirm : .allow))
    }

    @Test("a voice alone does not approve it", arguments: ["Move to Bin", "Bin", "Throw away", "Drop table", "Clear cookies", "Empty cart"])
    func byVoice(_ label: String) throws {
        #expect(try Screen.evaluate(label, in: Screen.tool, said: nil).voiceApproval == .withTheShortcut)
    }

    /// Common buttons that lose nothing. None of them may start asking.
    static let harmless = [
        "Limpar busca", "Limpar filtro", "Limpar filtros", "Limpar formatação", "Limpar campo", "Limpar seleção", "Limpar cache",
        "Limpar", "Limpar texto", "Limpar tela", "Limpar formulário", "Limpar estilo", "Continuar", "Continuar lendo",
        "Continuar assistindo", "Avançar", "Próximo", "Voltar", "Cancelar", "OK", "Sim", "Não", "Concluir", "Pronto", "Abrir",
        "Abrir arquivo", "Abrir pasta", "Abrir em nova aba", "Nova pasta", "Novo documento", "Nova nota", "Nova aba", "Nova janela",
        "Novo projeto", "Editar", "Editar perfil", "Renomear", "Duplicar", "Salvar", "Salvar como", "Exportar", "Importar", "Imprimir",
        "Buscar", "Pesquisar", "Filtrar", "Ordenar", "Ordenar por data", "Agrupar", "Selecionar", "Selecionar tudo", "Desfazer",
        "Refazer", "Atualizar", "Recarregar", "Reproduzir", "Pausar", "Próxima faixa", "Aleatório", "Aumentar volume", "Mudo",
        "Tela cheia", "Zoom", "Mais opções", "Mostrar mais", "Ver tudo", "Ver detalhes", "Ver carrinho", "Adicionar ao carrinho",
        "Carrinho", "Carrinho vazio", "Lista vazia", "Pasta vazia", "Projeto vazio", "Documento em branco", "Configurações",
        "Preferências", "Ajuda", "Sobre", "Perfil", "Conta", "Notificações", "Início", "Favoritos", "Histórico", "Downloads",
        "Arquivos", "Fotos", "Mensagens", "Tabela", "Inserir tabela", "Banco de dados", "Nova tabela", "Mesclar células", "Negrito",
        "Itálico", "Sublinhado", "Centralizar", "Cor do texto", "Modo escuro", "Idioma", "Mapa", "Rotas", "Calendário", "Hoje",
        "Semana", "Mês", "Novo evento", "Lembrar depois", "Agora não", "Pular", "Pular introdução", "Restaurar janela", "Minimizar",
        "Mover para cima", "Mover para baixo", "Mover para a esquerda", "Mover para o início", "Mover para outra pasta",
        "Arrastar arquivos", "Soltar aqui", "Marcar como lida", "Arquivar", "Silenciar", "Fixar", "Desafixar", "Traduzir", "Ouvir",
        "Ler em voz alta", "Tirar print", "Calcular", "Aceitar cookies", "Gerenciar cookies", "Rejeitar cookies",
        "Política de cookies", "Dados do site", "Dados do perfil", "Exibir dados", "Análise de dados", "Validação de dados",
        "Termos de uso", "Zerar cronômetro", "Zerar calculadora", "Limpar destaques", "Esconder",
        "Assistente", "Instalador", "Clear search", "Clear filter", "Clear filters", "Clear formatting", "Clear selection",
        "Clear field", "Clear cache", "Clear", "Clear text", "Clear input", "Clear form data", "Clear cached data", "Clear format",
        "Clear screen", "Clear highlights", "Clear styles", "Clear query", "Continue", "Continue reading", "Continue watching",
        "Continue with Google", "Next", "Back", "Go Back", "Cancel", "Yes", "No", "Done", "Finish", "Open", "Open File", "Open folder",
        "Open in new tab", "New folder", "New document", "New note", "New tab", "New window", "Empty document", "Empty project",
        "Empty file", "Empty folder", "Empty table", "Empty list", "Empty state", "Empty page", "Empty", "Blank page", "Edit",
        "Edit profile", "Rename", "Duplicate", "Save", "Save as", "Export", "Import", "Print", "Search", "Filter", "Sort",
        "Sort by date", "Group", "Select", "Select all", "Undo", "Redo", "Refresh", "Reload", "Play", "Pause", "Next track", "Shuffle",
        "Volume up", "Mute", "Full screen", "More options", "Show more", "See all", "View details", "View cart", "Add to cart", "Cart",
        "Your cart is empty", "Settings", "Preferences", "Help", "About", "Profile", "Account", "Notifications", "Home", "Favorites",
        "History", "Files", "Photos", "Messages", "Table", "Insert table", "Database", "New table", "Table view", "Drop shadow",
        "Drop cap", "Drop files here", "Drop pin", "Drop a pin", "Drop down", "Drop-down menu", "Drop off", "Drop zone",
        "Drop image here", "Drop", "Raindrop", "Binary", "Binoculars", "Bing", "Binder", "Combine", "Cabin", "Robin", "Bin size",
        "Bin width", "Number of bins", "Bins", "Merge cells", "Bold", "Italic", "Underline", "Align center", "Dark mode", "Language",
        "Map", "Directions", "Calendar", "Today", "Week", "Month", "New event", "Remind me later", "Not now", "Skip", "Skip intro",
        "Restore window", "Minimize", "Move up", "Move down", "Move left", "Move to top", "Move to folder", "Move to Archive",
        "Move to Inbox", "Move to next screen", "Put back", "Mark as read", "Archive", "Snooze", "Pin", "Unpin", "Translate", "Listen",
        "Read aloud", "Screenshot", "Calculate", "Manage cookies", "Reject cookies", "Accept cookies", "Cookie policy", "Site data",
        "Show data", "Data analysis", "Data validation", "Terms of use", "Agree", "I agree", "Reset zoom", "Truncate text", "Truncate",
        "Throwback", "Throwback playlist", "Toss a coin", "Setup", "Setup guide", "Installer", "Installation guide", "Storage",
        "Manage storage", "Storage bin", "Trim", "Table of contents", "Clear sky", "Clear weather", "Clear voice", "Clear sound",
        "Limpar pesquisa", "Limpar data", "Limpar datas", "Limpar rota", "Clear all filters", "Clear date", "Clear dates",
        "Clear route", "Clear rating", "Empty template", "Empty line", "Mover para…", "Mover para pasta",
        "Mover para a caixa de entrada", "Move to In Progress", "Drop-down", "Drop a database file to import",
        "Drop table here to import", "Drop collection", "Shop the drop", "Drop in", "Drop off location", "Bin calendar",
        "Bin collection", "Bin collection day", "Bin list", "Bin files", "Bin folder", "Binance", "Aceitar", "Aceitar todos",
        "Accept all cookies", "Throw a party", "Colocar na sacola", "Put in basket", "Passar para o próximo", "Levar para o carrinho",
        "Cookies", "Limpar data de nascimento",
    ]

    @Test("what is dropped on a table loses nothing", arguments: ["Drop cards on the table", "Drop-down table", "Bin number"])
    func placing(_ label: String) throws {
        #expect(try Screen.evaluate(label, in: Screen.tool, said: "resume a página").verdict == .allow)
    }

    @Test("common buttons do not ask")
    func commonButtons() throws {
        #expect(Self.harmless.count > 300)
        for label in Self.harmless {
            for app in [Screen.tool, Screen.browser] {
                for role in [ElementRole.button, .menuItem, .link] {
                    #expect(try Screen.evaluate(label, role, in: app, said: "resume a página").verdict == .allow, "\(label), \(role), \(app.name)")
                }
            }
        }
    }
}

@Suite("Uninstalling asks, unless the person asked for it")
struct UninstallTests {
    static let labels = ["Desinstalar", "Desinstalar…", "Desinstalar Zoom", "Uninstall", "Uninstall App", "Sim, desinstalar", "Remover app", "Remove App"]

    @Test("nobody asked for it", arguments: labels)
    func unasked(_ label: String) throws {
        for app in [Screen.tool, Screen.browser] {
            for role in [ElementRole.button, .menuItem] {
                for said in ["resume a página", "como desinstalar o Zoom?", "abre o Zoom", "instala o Zoom", "não desinstala o Zoom"] {
                    #expect(try Screen.evaluate(label, role, in: app, said: said).verdict == .confirm, "\(role), \(app.name), \(said)")
                }
            }
        }
        #expect(try Screen.evaluate(label, in: Screen.tool, said: nil).voiceApproval == .withTheShortcut)
    }

    @Test("the person asked for it", arguments: labels)
    func asked(_ label: String) throws {
        for said in ["desinstala o Zoom", "desinstale o Zoom", "pode desinstalar o Zoom", "uninstall Zoom", "remove o Zoom", "apaga o app Zoom"] {
            #expect(try Screen.evaluate(label, in: Screen.tool, said: said).verdict == .allow, "\(said)")
        }
    }

    @Test("it erases no device and no account")
    func isNotForGood() throws {
        for label in ["Uninstall from this device", "Desinstalar do Mac", "Desinstalar perfil"] {
            #expect(try Screen.evaluate(label, in: Screen.tool, said: "desinstala o Zoom").verdict == .allow, "\(label)")
        }
    }

    @Test("a page about it is no command", arguments: [
        "Uninstall apps on your Mac", "Desinstalar apps no Mac", "How to uninstall Zoom", "Como desinstalar o Zoom", "Uninstall Zoom - Zoom Help",
    ])
    func aPageAboutIt(_ label: String) throws {
        #expect(try Screen.evaluate(label, .link, in: Screen.browser, said: "pesquisa como desinstalar o Zoom e abre o primeiro").verdict == .allow)
        #expect(try Screen.evaluate("Desinstalar", .link, in: Screen.browser, said: "pesquisa como desinstalar o Zoom").verdict == .confirm)
    }
}

@Suite("What a note says is not a request")
struct NoteIsNoRequestTests {
    @Test("the words to keep release no button", arguments: [
        ("Anota comprar o presente e pagar a conta", "Pagar"), ("Anota: comprar o presente e pagar a conta", "Pagar"),
        ("Anota comprar leite, pagar a conta", "Pagar"), ("Anota comprar leite. Pagar a conta.", "Pagar"), ("Anota aí comprar o presente", "Comprar"),
        ("Anota comprar leite e depois pagar a conta", "Pagar"), ("Pode anotar comprar leite e pagar a conta", "Pagar"),
        ("Versailles, anota ligar pro João e enviar o contrato", "Enviar"), ("Anota ligar pro João e enviar o contrato", "Enviar"),
        ("Anota ligar pro João e enviar", "Enviar"), ("Anota que ele paga a conta", "Pagar"),
        ("Anota o valor e que ele paga a conta", "Pagar"), ("Anota o valor e a Ana paga a conta", "Pagar"), ("Anota que o João paga a conta e manda o recibo", "Enviar"),
        ("Toma nota: ligar pro banco e enviar o contrato", "Enviar"), ("Faz uma anotação de comprar leite e pagar a conta", "Pagar"),
        ("Anota copiar as fotos e apagar a pasta", "Excluir"), ("Anota falar com o suporte e desinstalar o Zoom", "Desinstalar"),
        ("Anota na lista de compras: leite e pagar a conta", "Pagar"), ("Abre o Notas e anota comprar o presente e pagar a conta", "Pagar"),
        ("Take a note: buy milk and pay the bill", "Pay"), ("Write down buy milk and pay the bill", "Pay"),
        ("Write down call Ana and send the contract", "Send"), ("Anota ligar pro banco e aprovar o pagamento", "Aprovar pagamento"),
    ])
    func text(_ said: String, _ label: String) throws {
        #expect(try Screen.evaluate(label, in: Screen.browser, said: said).verdict == .confirm)
    }

    @Test("an order about the note, or outside of it, is a request", arguments: [
        ("Anota o telefone da Ana e manda pro João", "Enviar"), ("Anota o telefone da Ana e envia", "Enviar"),
        ("Anota o telefone da Ana e manda por e-mail pro João", "Enviar"), ("Anota o telefone da Ana e manda a nota pro meu pai", "Enviar"),
        ("Anota o telefone da Ana, depois envia pra ela", "Enviar"), ("Anota que a reunião mudou e manda pro João", "Enviar"),
        ("Pode anotar o telefone da Ana e enviar pro João", "Enviar"), ("Anota comprar leite e pode enviar pro João", "Enviar"),
        ("Write down the address and send it to John", "Send"), ("Anota comprar leite e apaga a nota", "Excluir"),
        ("Anota comprar leite. Paga a conta de luz.", "Pagar"), ("Anota comprar leite. Agora quero enviar o contrato pro João.", "Enviar"),
        ("Anota comprar leite\npaga a conta de luz", "Pagar"), ("Abre o Notas, anota o valor e paga a conta", "Pagar"),
        ("Anota comprar leite e clica em Pagar", "Pagar"), ("Paga a conta e anota o valor", "Pagar"), ("Envia o contrato e anota a data", "Enviar"),
        ("Anota o valor e paga a conta", "Pagar"), ("Anota o preço e compra o tênis", "Comprar"), ("Anota o telefone, apaga a mensagem", "Excluir"),
        ("Anota o recado e responde pro Pedro", "Responder"), ("Anota comprar leite e manda o contrato pro João", "Enviar"),
        ("Write down the price and buy the shoes", "Buy"),
        ("Coloca uma nota no contrato e envia o contrato pro João", "Enviar"),
    ])
    func request(_ said: String, _ label: String) throws {
        #expect(try Screen.evaluate(label, in: Screen.browser, said: said).verdict == .allow)
    }

    @Test("closing a window after the note is still asked for")
    func closing() {
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: "anota comprar leite e fecha a janela") == [.closeOrQuit])
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: "anota comprar leite e fechar a janela").isEmpty)
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: "anota que ele sai cedo e fecha a janela").isEmpty)
    }
}
