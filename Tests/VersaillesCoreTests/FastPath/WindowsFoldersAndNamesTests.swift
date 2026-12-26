import Foundation
import Testing
@testable import VersaillesCore

/// Installed applications of Windows as its catalog names them, by display name, alternate names and executable file.
private struct WindowsCatalogApps: FastPathApplicationResolving {
    struct Entry: Sendable {
        var display: String
        var path: String
        var alternates: [String] = []
        var app: FastPathApplication { FastPathApplication(displayName: display, bundleID: path) }
        var file: String { path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? path }
    }

    var entries: [Entry]
    /// Without the alternate names: only the display name and the executable file answer, as in a catalog that
    /// was read without its aliases.
    var bare = false

    static func fileName(of path: String) -> String {
        path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? path
    }

    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }

    func resolveExactApplication(named name: String) -> FastPathApplication? {
        let said = TextNormalizer.normalize(name)
        return entries.first { entry in
            entry.path == name || entry.file.caseInsensitiveCompare(name) == .orderedSame
                || TextNormalizer.normalize(entry.display) == said
                || !bare && entry.alternates.contains { TextNormalizer.normalize($0) == said }
        }?.app
    }

    static let standard: [Entry] = [
        Entry(display: "File Explorer", path: #"C:\Windows\explorer.exe"#,
              alternates: ["Explorer", "Explorador de Arquivos", "Explorador", "Finder"]),
        Entry(display: "Notepad", path: #"C:\Windows\System32\notepad.exe"#, alternates: ["Bloco de Notas"]),
        Entry(display: "Microsoft To Do", path: #"C:\Program Files\WindowsApps\Microsoft.Todo_1.0\Todo.exe"#,
              alternates: ["To Do", "Lembretes", "Tarefas"]),
        Entry(display: "Outlook", path: #"C:\Program Files\WindowsApps\Microsoft.OutlookForWindows_1.0\olk.exe"#,
              alternates: ["Mail", "Outlook Novo", "Calendário", "Calendar"]),
        Entry(display: "Microsoft Teams", path: #"C:\Users\Ana\AppData\Local\Microsoft\Teams\ms-teams.exe"#,
              alternates: ["Teams"]),
        Entry(display: "Phone Link", path: #"C:\Program Files\WindowsApps\Microsoft.YourPhone_1.0\PhoneExperienceHost.exe"#,
              alternates: ["Vincular ao Celular", "Seu Telefone"]),
        Entry(display: "Sound Recorder", path: #"C:\Program Files\WindowsApps\Microsoft.WindowsSoundRecorder_1.0\SoundRecorder.exe"#,
              alternates: ["Gravador de Som", "Gravador de Voz"]),
        Entry(display: "Windows Security", path: #"C:\Windows\System32\SecHealthUI.exe"#,
              alternates: ["Segurança do Windows"]),
        Entry(display: "Snipping Tool", path: #"C:\Program Files\WindowsApps\Microsoft.ScreenSketch_1.0\SnippingTool.exe"#,
              alternates: ["Ferramenta de Captura"]),
        Entry(display: "Photos", path: #"C:\Program Files\WindowsApps\Microsoft.Windows.Photos_1.0\Microsoft.Photos.exe"#,
              alternates: ["Fotos"]),
        Entry(display: "Media Player", path: #"C:\Program Files\WindowsApps\Microsoft.ZuneMusic_1.0\Microsoft.Media.Player.exe"#,
              alternates: ["Media Player", "Música"]),
        Entry(display: "Sticky Notes", path: #"C:\Program Files\WindowsApps\Microsoft.MicrosoftStickyNotes_1.0\Microsoft.Notes.exe"#,
              alternates: ["Notas Autoadesivas"]),
        Entry(display: "Settings", path: #"C:\Windows\ImmersiveControlPanel\SystemSettings.exe"#,
              alternates: ["Configurações", "System Settings"]),
        Entry(display: "Task Manager", path: #"C:\Windows\System32\taskmgr.exe"#, alternates: ["Gerenciador de Tarefas"]),
        Entry(display: "Terminal", path: #"C:\Program Files\WindowsApps\Microsoft.WindowsTerminal_1.0\WindowsTerminal.exe"#,
              alternates: ["Windows Terminal"]),
        Entry(display: "Microsoft Store", path: #"C:\Program Files\WindowsApps\Microsoft.WindowsStore_1.0\WinStore.App.exe"#,
              alternates: ["Loja"]),
        Entry(display: "Microsoft Edge", path: #"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"#,
              alternates: ["Edge"]),
        Entry(display: "Paint", path: #"C:\Windows\System32\mspaint.exe"#, alternates: ["Microsoft Paint"]),
    ]
}

/// The Mac's applications, by name and identifier, for the same phrases on that system.
private struct MacCatalogApps: FastPathApplicationResolving {
    var apps: [FastPathApplication] = [
        FastPathApplication(displayName: "Finder", bundleID: "com.apple.finder"),
        FastPathApplication(displayName: "Lembretes", bundleID: "com.apple.reminders"),
        FastPathApplication(displayName: "Calendário", bundleID: "com.apple.iCal"),
    ]

    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }

    func resolveExactApplication(named name: String) -> FastPathApplication? {
        let said = TextNormalizer.normalize(name)
        return apps.first { $0.bundleID == name || TextNormalizer.normalize($0.displayName) == said }
    }
}

/// "Abre a lixeira", "abre as notas autoadesivas", "abre os lembretes": on Windows they open the folder or the
/// application of the same name on the Mac, by the shell and the catalog of that system. On the Mac they are as before.
@Suite("Windows folders and customary names")
struct WindowsFoldersAndNamesTests {
    private func evaluate(
        _ text: String, system: HostSystem = .windows, apps: any FastPathApplicationResolving
    ) -> FastPathDecision {
        let now = Date()
        return FastPathEngine(appResolver: apps, system: system).evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now,
                                   updatedAt: now, providerID: FastPathEngine.typedProviderID),
            sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    private func lines(_ decision: FastPathDecision) -> [String] { decision.actions.compactMap { try? $0.line } }

    private func opening(_ name: String) -> String { try! Action.openApplication(name: name).line }

    private var windows: WindowsCatalogApps { WindowsCatalogApps(entries: WindowsCatalogApps.standard) }

    // MARK: - folders

    @Test("A system folder opens, said with “pasta” and by its own name", arguments: [
        ("abre a pasta Downloads", "shell:Downloads"), ("abre a pasta Documentos", "shell:Personal"),
        ("abre a pasta Mesa", "shell:Desktop"), ("abre a pasta da área de trabalho", "shell:Desktop"),
        ("abre a pasta Imagens", "shell:My Pictures"), ("abre a pasta Aplicativos", "shell:AppsFolder"),
        ("abre os downloads", "shell:Downloads"), ("open the documents folder", "shell:Personal"),
        ("abre a lixeira", "shell:RecycleBinFolder"), ("abre o lixo", "shell:RecycleBinFolder"),
        ("open the recycle bin", "shell:RecycleBinFolder"), ("open trash", "shell:RecycleBinFolder"),
        ("abre a pasta Música", "shell:My Music"), ("open the music folder", "shell:My Music"),
        ("abre meus vídeos", "shell:My Video"), ("abre a pasta Vídeos", "shell:My Video"),
        ("abre a pasta pessoal", "shell:Profile"), ("abre meu perfil", "shell:Profile"),
        ("open the home folder", "shell:Profile"),
        ("abre este computador", "shell:MyComputerFolder"), ("open this pc", "shell:MyComputerFolder"),
        ("abre o onedrive", "shell:OneDrive"), ("abre a rede", "shell:NetworkPlacesFolder"),
        ("open network places", "shell:NetworkPlacesFolder"),
        ("abre os recentes", "shell:Recent"), ("open recent items", "shell:Recent"),
        ("abre as capturas de tela", "shell:Screenshots"), ("open screenshots", "shell:Screenshots"),
    ])
    func folders(text: String, shell: String) {
        let decision = evaluate(text, apps: windows)
        #expect(decision.route == .local && lines(decision) == [opening(shell)], "\(text): \(decision.route) \(decision.actions)")
    }

    @Test("Any other folder goes to the planner on Windows too, never to an app of that name", arguments: [
        "abre a pasta Projetos", "open the taxes folder", "abre a pasta da reunião",
    ])
    func otherFolder(text: String) {
        let decision = evaluate(text, apps: windows)
        #expect(decision.route == .planner && decision.actions.isEmpty, "\(text): \(decision.route) \(decision.actions)")
    }

    @Test("On the Mac the same words are as before: its shortcuts, and no shell folder")
    func macUnchanged() {
        let mac = MacCatalogApps()
        for (text, shortcut) in [("abre a pasta Downloads", "press option+cmd+l"),
                                 ("abre a pasta Documentos", "press shift+cmd+o"),
                                 ("open the downloads folder", "press option+cmd+l")] {
            let decision = evaluate(text, system: .mac, apps: mac)
            let press = try! Action(line: shortcut)!.line
            #expect(lines(decision) == [opening("com.apple.finder"), press], "\(text): \(lines(decision))")
        }
        for text in ["abre a lixeira", "abre este computador", "abre o onedrive", "abre as capturas de tela"] {
            let decision = evaluate(text, system: .mac, apps: mac)
            #expect(!lines(decision).contains { $0.contains("shell:") }, "\(text): \(decision.route) \(decision.actions)")
        }
    }

    // MARK: - customary names of applications

    @Test("Each application by the name people give it, in Portuguese and in English", arguments: [
        ("abre o Finder", "File Explorer"), ("abre o explorador de arquivos", "File Explorer"),
        ("open the file explorer", "File Explorer"), ("abre o explorador", "File Explorer"),
        ("abre as notas autoadesivas", "Sticky Notes"), ("open sticky notes", "Sticky Notes"),
        ("abre os lembretes", "Microsoft To Do"), ("open microsoft to do", "Microsoft To Do"),
        ("abre o calendário", "Outlook"), ("open calendar", "Outlook"), ("abre o outlook", "Outlook"),
        ("abre o outlook clássico", "Outlook"), ("open new outlook", "Outlook"),
        ("abre o teams", "Microsoft Teams"), ("abre o vincular ao celular", "Phone Link"),
        ("open phone link", "Phone Link"),
        ("abre o gravador de som", "Sound Recorder"), ("open the sound recorder", "Sound Recorder"),
        ("abre a segurança do windows", "Windows Security"), ("open windows security", "Windows Security"),
        ("abre a ferramenta de captura", "Snipping Tool"), ("open the snipping tool", "Snipping Tool"),
        ("abre as fotos", "Photos"), ("open photos", "Photos"),
        ("abre a música", "Media Player"), ("open the media player", "Media Player"),
        ("abre o paint", "Paint"), ("abre o edge", "Microsoft Edge"), ("open microsoft edge", "Microsoft Edge"),
        ("abre a loja", "Microsoft Store"), ("open the microsoft store", "Microsoft Store"),
        ("abre as configurações", "Settings"), ("open settings", "Settings"),
        ("abre o gerenciador de tarefas", "Task Manager"), ("open the task manager", "Task Manager"),
        ("abre o terminal", "Terminal"), ("open windows terminal", "Terminal"),
        ("abre o bloco de notas", "Notepad"),
    ])
    func customaryNames(text: String, app: String) {
        let decision = evaluate(text, apps: windows)
        #expect(decision.route == .local && lines(decision) == [opening(app)], "\(text): \(decision.route) \(decision.actions)")
        // Without the catalog's alternate names, the grammar's own names of Windows lead there.
        let bare = WindowsCatalogApps(entries: WindowsCatalogApps.standard, bare: true)
        let byAlias = evaluate(text, apps: bare)
        #expect(lines(byAlias) == [opening(app)], "\(text) by alias: \(byAlias.route) \(byAlias.actions)")
    }

    @Test("The same name opens the application of its own system")
    func sameNameEachSystem() {
        #expect(lines(evaluate("abre o Finder", system: .mac, apps: MacCatalogApps())) == [opening("Finder")])
        #expect(lines(evaluate("abre o Finder", system: .windows, apps: windows)) == [opening("File Explorer")])
        #expect(lines(evaluate("abre os lembretes", system: .mac, apps: MacCatalogApps()))
            == [opening("Lembretes")])
    }

    @Test("A name of a thing, or of a specific one, opens no application and no folder", arguments: [
        "abre a nota Compras", "abre o lembrete de pagar o aluguel", "abre as fotos da praia",
        "abre a loja de departamentos", "abre o calendário de 2026", "abre um vídeo da festa",
        "abre a música nova da Ana", "abre o arquivo notas.txt",
    ])
    func nearMisses(text: String) {
        let decision = evaluate(text, apps: windows)
        // Nothing opens: no application, no folder, no address. (A name that is no app at all may be answered
        // with "not found", as on the Mac; what matters is that nothing of the wrong kind opens.)
        #expect(decision.actions.isEmpty, "\(text): \(decision.route) \(decision.actions) \(String(describing: decision.clarification))")
    }

    @Test("An application that is not installed is named, on Windows")
    func missingApplicationIsNamed() {
        let withoutToDo = WindowsCatalogApps(entries: WindowsCatalogApps.standard.filter { $0.display != "Microsoft To Do" })
        let reminders = evaluate("abre os lembretes", apps: withoutToDo)
        #expect(reminders.clarification == .applicationNotFound(name: "Microsoft To Do"), "\(reminders.clarification ?? .unsupportedAddress(scheme: "-"))")
        let withoutOutlook = WindowsCatalogApps(entries: WindowsCatalogApps.standard.filter { $0.display != "Outlook" })
        let calendar = evaluate("abre o calendário", apps: withoutOutlook)
        #expect(calendar.clarification == .applicationNotFound(name: "Outlook"), "\(calendar.clarification ?? .unsupportedAddress(scheme: "-"))")
        // Things stay things: with no player installed, "a música" is no missing app.
        let withoutPlayer = WindowsCatalogApps(entries: WindowsCatalogApps.standard.filter { $0.display != "Media Player" })
        let music = evaluate("abre a música", apps: withoutPlayer)
        #expect(music.clarification == nil && music.route != .local, "\(music.route) \(music.actions)")
        // On the Mac there is no such naming.
        let mac = evaluate("abre os lembretes", system: .mac, apps: MacCatalogApps(apps: []))
        #expect(mac.clarification == nil)
    }

    /// The Settings of Windows have a page for each thing: "as configurações do wi-fi" opens it, with no model asked.
    @Test("The settings of something open its page on Windows; on the Mac they are as before", arguments: [
        ("abre as configurações do wi-fi", "network-wifi"), ("open the wi-fi settings", "network-wifi"), ("abre a configuração do wifi", "network-wifi"),
        ("abre as configurações de rede", "network-status"), ("abre as configurações de internet", "network-status"),
        ("open the network settings", "network-status"),
        ("abre as configurações de bluetooth", "bluetooth"), ("open bluetooth settings", "bluetooth"),
        ("abre as configurações de som", "sound"), ("abre os ajustes de som", "sound"), ("open the sound settings", "sound"),
        ("abre as configurações da tela", "display"), ("open the display settings", "display"),
        ("abre as configurações de impressoras", "printers"), ("abre as configurações da impressora", "printers"), ("open printer settings", "printers"),
        ("abre as configurações de atualização do windows", "windowsupdate"), ("open the windows update settings", "windowsupdate"),
        ("abre as configurações de energia", "powersleep"), ("abre as configurações da bateria", "powersleep"),
        ("open the power settings", "powersleep"), ("open the battery settings", "powersleep"),
        ("abre as configurações de notificações", "notifications"), ("open notification settings", "notifications"),
        ("abre as configurações de data e hora", "dateandtime"), ("open the date and time settings", "dateandtime"),
        ("abre as configurações de aplicativos", "appsfeatures"), ("open the apps settings", "appsfeatures"),
        ("abre as configurações de armazenamento", "storagesense"), ("open the storage settings", "storagesense"),
        ("abre as configurações de personalização", "personalization"), ("open personalization settings", "personalization"),
        ("abre as configurações do papel de parede", "personalization-background"), ("open the wallpaper settings", "personalization-background"),
        ("abre a configuração do mouse", "mousetouchpad"), ("open the mouse settings", "mousetouchpad"),
        ("abre as configurações do teclado", "easeofaccess-keyboard"), ("open the keyboard settings", "easeofaccess-keyboard"),
        ("abre as configurações de idioma", "regionlanguage"), ("open the language settings", "regionlanguage"),
        ("por favor, abre as configurações do Wi-Fi, por favor", "network-wifi"),
    ])
    func settingsPages(text: String, page: String) {
        let decision = evaluate(text, apps: windows)
        guard decision.route == .local, decision.actions.count == 1, case let .openApplication(name) = decision.actions[0] else {
            Issue.record("\(text): \(decision.route) \(decision.actions)")
            return
        }
        #expect(!name.contains("ms-settings") && FastPathConfig.windowsSettingsPage(named: name) == "ms-settings:" + page, "\(text): \(name)")
        let mac = evaluate(text, system: .mac, apps: MacCatalogApps())
        #expect(!mac.actions.contains { if case .openApplication = $0 { true } else { false } }, "\(text) on the Mac: \(mac.actions)")
    }

    @Test("Any other settings go on to the model on Windows", arguments: [
        "abre as configurações do Chrome", "abre as configurações do Spotify", "abre as configurações do som do Zoom",
        "open the Chrome settings", "open the Zoom sound settings", "abre as configurações do meu wi-fi",
    ])
    func settingsOfSomethingElse(text: String) {
        let decision = evaluate(text, apps: windows)
        #expect(decision.route == .decision && decision.reason == .unresolvedTarget && decision.actions.isEmpty && decision.clarification == nil,
                "\(text): \(decision.route) \(decision.actions) \(String(describing: decision.clarification))")
    }

    @Test("What only mentions a page, or its address, opens none", arguments: [
        "desliga o bluetooth", "liga o wi-fi", "abre o bluetooth", "fecha as configurações do wi-fi", "abre ms-settings:bluetooth",
        "não abre as configurações do wi-fi", "o que são as configurações do wi-fi?",
    ])
    func noSettingsPage(text: String) {
        let actions = evaluate(text, apps: windows).actions
        #expect(!actions.contains { if case let .openApplication(name) = $0 { FastPathConfig.windowsSettingsPage(named: name) != nil } else { false } },
                "\(text): \(actions)")
    }

    @Test("With no Settings in the catalog no page opens")
    func settingsPageWithoutTheSettings() {
        let none = WindowsCatalogApps(entries: WindowsCatalogApps.standard.filter { $0.display != "Settings" })
        #expect(evaluate("abre as configurações do wi-fi", apps: none).actions.isEmpty)
    }

    @Test("The settings by themselves open, and a program that is not there is still named", arguments: [HostSystem.windows, .mac])
    func settingsAloneAndMissingPrograms(system: HostSystem) {
        let mac = MacCatalogApps(apps: [FastPathApplication(displayName: "Configurações", bundleID: "com.apple.systempreferences")])
        let apps: any FastPathApplicationResolving = system == .windows ? windows : mac
        let settings = system == .windows ? "Settings" : "Configurações"
        #expect(lines(evaluate("abre as configurações", system: system, apps: apps)) == [opening(settings)])
        for (text, name) in [("abre o Photoshop Mágico", "Photoshop Mágico"), ("abre o Zubilex", "Zubilex")] {
            #expect(evaluate(text, system: system, apps: apps).clarification == .applicationNotFound(name: name), "\(text)")
        }
    }
}
