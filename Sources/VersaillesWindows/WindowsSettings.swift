import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// Settings: what each page says and what each change does. The window only knows lines (`SettingsLine`).
public actor WindowsSettings {
    /// What the pages ask of the window, of the rest of the app and of Windows.
    struct Outside: Sendable {
        var open: @Sendable (_ description: String, SettingsSection?) -> Void = { _, _ in }
        var update: @Sendable (_ description: String) -> Void = { _ in }
        var setTheme: @Sendable (PillTheme) -> Void = { _ in }
        var microphone: @Sendable () async -> PermissionStatus = { .unknown }
        var openMicrophoneSettings: @Sendable () async -> Void = {}
        var computer: @Sendable () async -> HardwareInfo? = { nil }
        /// Of an installed app; a build made by hand has none.
        var version: String?
    }

    private enum Event { case open(welcome: Bool), change(String) }

    nonisolated(unsafe) let defaults: UserDefaults
    let languages: [String]
    let outside: Outside
    private let events: AsyncStream<Event>.Continuation
    private var welcome = false
    private var microphone = PermissionStatus.unknown
    private var computer: HardwareInfo?

    /// `settings`: a suite of its own instead of the app's, in tests.
    init(outside: Outside, settings: String? = nil, languages: [String] = Locale.preferredLanguages) {
        (self.outside, self.languages) = (outside, languages)
        defaults = settings.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        let (events, event) = AsyncStream<Event>.makeStream()
        self.events = event
        // One after the other, in the order of the clicks: a button must not run ahead of the field changed before it.
        Task { [weak self] in
            for await event in events {
                switch event {
                case let .open(welcome): await self?.show(welcome: welcome)
                case let .change(change): await self?.take(change)
                }
            }
        }
    }

    deinit { events.finish() }

    /// What `scripts/package-windows.ps1` wrote beside the program.
    static func installedVersion(beside program: URL? = Bundle.main.executableURL) -> String? {
        guard let file = program?.deletingLastPathComponent().appendingPathComponent("version.txt"),
              let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `welcome`: the first time, or asked for again.
    public nonisolated func open(welcome: Bool = false) { events.yield(.open(welcome: welcome)) }

    /// `WindowsUIAction.settingsChanged`.
    public nonisolated func heard(_ change: String) { events.yield(.change(change)) }

    func show(welcome: Bool) async {
        if welcome { self.welcome = true }
        await look()
        outside.open(SettingsLine.encode(lines), welcome ? .providers : nil)
    }

    /// One thing done in the window: `"id\tvalue"`.
    func take(_ change: String) async {
        let parts = change.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let (id, value) = (parts[0], parts.count > 1 ? parts[1] : "")
        let on = value == "1"
        switch id {
        case "window.activated": await look()
        case "window.closed": return welcome = false
        case "typing": TypingMode(rawValue: value).map { TypingSettings(mode: $0).save(to: defaults) }
        case "visibility": ActionVisibility(rawValue: value).map { ActionVisibilitySettings(visibility: $0).save(to: defaults) }
        case "confirm.restore": confirmations.save(.default)
        case let id where id.hasPrefix("confirm."): ask(on, before: ConfirmationCategory(rawValue: String(id.dropFirst("confirm.".count))))
        case "theme":
            guard let theme = PillTheme(rawValue: value) else { return }
            PillThemeSettings(theme: theme).save(to: defaults)
            outside.setTheme(theme)
        case "permission.microphone": return await outside.openMicrophoneSettings()
        case "privacy.history": PrivacySettings(useBrowserHistory: on).save(to: defaults)
        case "general.welcome": return await show(welcome: true)
        default: return
        }
        outside.update(SettingsLine.encode(lines))
    }

    /// What can change while nobody looks at the window.
    private func look() async {
        microphone = await outside.microphone()
        if computer == nil { computer = await outside.computer() }
    }

    private var confirmations: UserDefaultsConfirmationPreferencesStore { .init(defaults: defaults) }

    private func ask(_ on: Bool, before category: ConfirmationCategory?) {
        guard let category else { return }
        var preferences = confirmations.load()
        if on { preferences.asksBefore.insert(category) } else { preferences.asksBefore.remove(category) }
        confirmations.save(preferences)
    }
}

// MARK: - The pages

extension WindowsSettings {
    func text(_ portuguese: String, _ english: String) -> String { appText(portuguese, english, preferredLanguages: languages) }

    /// Every page, as the window draws them.
    var lines: [SettingsLine] {
        [.window(title: text("Configurações do Versailles", "Versailles Settings"))] + SettingsSection.allCases.flatMap { section in
            switch section {
            case .providers: providersPage
            case .voice: voicePage
            case .shortcut: shortcutPage
            case .actions: actionsPage
            case .confirmations: confirmationsPage
            case .appearance: appearancePage
            case .permissions: permissionsPage
            case .privacy: privacyPage
            case .general: generalPage
            }
        }
    }

    /// The choice the app comes with has a mark.
    private func option<Value: RawRepresentable<String>>(
        _ id: String, _ value: Value, now: Value, factory: Value, _ title: String, _ detail: String, sample: SettingsLine.Sample = .none
    ) -> SettingsLine {
        .option(id, value: value.rawValue, on: value.rawValue == now.rawValue, title: title, detail: detail,
                badge: value.rawValue == factory.rawValue ? text("Padrão", "Default") : "", sample: sample, word: sample == .none ? "" : text("Ouvindo", "Listening"))
    }

    private var providersPage: [SettingsLine] {
        [.page(.providers, title: text("Provedores", "Providers"),
               detail: text("Quem entende o pedido e escreve as respostas. Pode receber seu comando, textos e imagens da tela.",
                            "Who understands the request and writes the answers. It may get your command, texts and images of the screen."))]
            + (welcome ? [.note(text("Boas-vindas ao Versailles! Escolha seu provedor, cole a chave e clique em Salvar e testar. Depois, veja o atalho na seção Atalho.",
                                     "Welcome to Versailles! Choose your provider, paste the key and click Save and test. Then see your shortcut in the Shortcut section."))] : [])
    }

    private var voicePage: [SettingsLine] {
        [.page(.voice, title: text("Voz", "Voice"))]
    }

    private var shortcutPage: [SettingsLine] {
        [.page(.shortcut, title: text("Atalho", "Shortcut"),
               detail: text("Abre a barra do Versailles em qualquer programa. Ela já começa ouvindo, e você também pode digitar.",
                            "Opens the Versailles bar in any program. It is already listening, and you can type too."))]
    }

    private var actionsPage: [SettingsLine] {
        let typing = TypingSettings.load(from: defaults).mode, visibility = ActionVisibilitySettings.load(from: defaults).visibility
        return [
            .page(.actions, title: text("Ações", "Actions")),
            .group(text("Como escrever", "How to type")),
            option("typing", TypingMode.fastTyping, now: typing, factory: TypingSettings.defaultMode, text("Digitar rápido", "Type quickly"),
                   text("Escreve na tela em ritmo rápido para você acompanhar o texto aparecendo.",
                        "Types on screen at a fast pace so you can watch the text appear.")),
            option("typing", TypingMode.paste, now: typing, factory: TypingSettings.defaultMode, text("Só colar", "Paste only"),
                   text("Insere o texto de uma vez, sem digitar nem alterar sua área de transferência.",
                        "Inserts the text all at once, without typing or changing your clipboard.")),
            .note(text("Textos acima de 800 caracteres e programas que bloqueiam a inserção entram de uma vez pelo teclado.",
                       "Text longer than 800 characters, and programs that block insertion, get the text all at once from the keyboard.")),
            .group(text("Onde agir", "Where to act")),
            option("visibility", ActionVisibility.foreground, now: visibility, factory: ActionVisibilitySettings.defaultVisibility,
                   text("Agir na frente da tela", "Act in the foreground"),
                   text("Traz o programa para a frente e mostra o cursor azul antes de clicar.",
                        "Brings the program to the front and shows the blue pointer before clicking.")),
            option("visibility", ActionVisibility.background, now: visibility, factory: ActionVisibilitySettings.defaultVisibility,
                   text("Preferir segundo plano", "Prefer the background"),
                   text("Age sem tirar o foco da sua janela nem mostrar o cursor sempre que possível.",
                        "Acts without taking focus from your window or showing the pointer whenever possible.")),
            .note(text("Se a ação precisar de teclado ou mouse, o programa vem para a frente. Clicar ou digitar pausa o Versailles.",
                       "If an action needs the keyboard or mouse, the program comes to the front. Clicking or typing pauses Versailles.")),
        ]
    }

    private var confirmationsPage: [SettingsLine] {
        typealias Shared = ConfirmationPreferencesStrings
        let locale = OnboardingLocale.system(preferredLanguages: languages), preferences = confirmations.load()
        // Written for the Mac: its keys and its programs.
        func here(_ text: String) -> String {
            [("Cmd+W", "Ctrl+W"), ("Cmd+Q", "Alt+F4"), ("Ajustes do Sistema", "Configurações do Windows"), ("System Settings", "Windows Settings"),
             ("o app Senhas", "um gerenciador de senhas"), ("opening Passwords", "opening a password manager"),
             ("to Trash", "to the Recycle Bin"), ("the Trash", "the Recycle Bin")].reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
        }
        return [
            .page(.confirmations, title: Shared.tabTitle(locale: locale), detail: Shared.sectionFooter(locale: locale)),
            .group(Shared.sectionTitle(locale: locale)),
            .button("confirm.restore", Shared.restore(locale: locale), .link),
        ] + ConfirmationCategory.allCases.flatMap { category -> [SettingsLine] in
            [.row(here(Shared.title(category, locale: locale)), here(Shared.example(category, locale: locale))),
             .toggle("confirm.\(category.rawValue)", preferences.asks(before: category))]
        } + [
            .group(Shared.blockedTitle(locale: locale)),
            .row(Shared.blockedDetails(locale: locale), Shared.blockedFooter(locale: locale)),
        ]
    }

    private var appearancePage: [SettingsLine] {
        let theme = PillThemeSettings.load(from: defaults).theme, factory = PillThemeSettings.defaultTheme
        return [
            .page(.appearance, title: text("Aparência", "Appearance"),
                  detail: text("A barra que aparece quando o Versailles está ativo. A mudança é imediata.",
                               "The bar that appears while Versailles is active. The change takes effect right away.")),
            .group(text("Tema da barra", "Bar theme")),
            option("theme", PillTheme.liquidGlass, now: theme, factory: factory, text("Como o Windows", "Same as Windows"),
                   text("Vidro claro ou escuro, conforme o tema do Windows.", "Light or dark glass, following the Windows theme."), sample: .both),
            option("theme", PillTheme.dark, now: theme, factory: factory, text("Escuro", "Dark"),
                   text("Vidro escuro, sempre.", "Always dark glass."), sample: .dark),
            option("theme", PillTheme.light, now: theme, factory: factory, text("Claro", "Light"),
                   text("Vidro claro, sempre.", "Always light glass."), sample: .light),
            .note(text("Com os efeitos de transparência desligados no Windows, a barra usa fundo sólido.",
                       "With transparency effects off in Windows, the bar has a solid background.")),
        ]
    }

    private var permissionsPage: [SettingsLine] {
        let allowed = SettingsLine.status(.ok, text("Liberado", "Allowed"))
        let hears: SettingsLine = switch microphone {
        case .granted: allowed
        case .denied, .restricted: .status(.bad, text("Bloqueado", "Blocked"))
        case .notDetermined, .unknown: .status(.plain, text("Nenhum microfone encontrado", "No microphone found"))
        }
        return [
            .page(.permissions, title: text("Permissões", "Permissions")),
            .group(text("O que o Windows libera", "What Windows allows")),
            .row(text("Microfone", "Microphone"), text("Para ouvir seus pedidos.", "To hear your requests.")),
            hears,
            .button("permission.microphone", text("Abrir no Windows", "Open in Windows")),
            .row(text("Ler a tela, clicar e digitar", "Read the screen, click and type"),
                 text("O Windows não pede permissão para isto.", "Windows asks for no permission for this.")),
            allowed,
            .note(text("O Windows não deixa o Versailles mexer em programas abertos como administrador.",
                       "Windows does not let Versailles act on programs opened as administrator.")),
        ]
    }

    private var privacyPage: [SettingsLine] {
        [
            .page(.privacy, title: text("Privacidade", "Privacy")),
            .group(text("O que ele pode ler", "What it may read")),
            .row(text("Usar o histórico do navegador", "Use browser history"),
                 text("Para abrir sites pelo nome. A leitura é só neste computador e nada sai dele.",
                      "To open sites by name. It is read only on this computer, and nothing leaves it.")),
            .toggle("privacy.history", PrivacySettings.isUsingBrowserHistory(in: defaults)),
        ]
    }

    private var generalPage: [SettingsLine] {
        let about = computer.map { computer in
            let memory = (Double(computer.physicalMemoryBytes) / 1_073_741_824).rounded()
            return "\(computer.chip), \(Int(memory)) GB, Windows \(computer.osVersion.patch >= 22_000 ? 11 : 10)"
        }
        return [
            .page(.general, title: text("Geral", "General")),
            .group(text("Sobre", "About")),
            .row("Versailles", outside.version.map { text("Versão \($0)", "Version \($0)") } ?? text("Versão de desenvolvimento", "Development version")),
            .row(text("Este computador", "This computer"), about ?? ""),
            .row(text("Assistente inicial", "Welcome guide"), text("Refaz a primeira configuração.", "Goes through the first setup again.")),
            .button("general.welcome", text("Abrir", "Open")),
        ]
    }
}
