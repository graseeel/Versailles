import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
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
        /// Provider, words, voice and language are parts the session is built with. The task ends when it is built again.
        var sessionPartsChanged: @Sendable () -> Task<Void, Never> = { Task {} }
        /// The person's yes to the notice about their Claude plan.
        var acceptsClaudeRisk: @Sendable () async -> Bool = { false }
        var test: @Sendable (ConfiguredProvider) async -> ProviderConnectionReport
    }

    private enum Event { case open(welcome: Bool), change(String) }

    nonisolated(unsafe) let defaults: UserDefaults
    let languages: [String]
    let outside: Outside
    private let store: ConfigurationStore
    private let secrets: any SecretStore
    private let events: AsyncStream<Event>.Continuation
    private var welcome = false
    private var microphone = PermissionStatus.unknown
    private var computer: HardwareInfo?

    /// The provider as it is saved, and as the person left the fields. `draft` is nil while they are the same.
    private var saved = WindowsProviderForm(), draft: WindowsProviderForm?
    private var isUnreadable = false, hasSavedKey = false
    private var form: WindowsProviderForm { draft ?? saved }
    /// What the last save or test said, until something changes.
    private var result: SettingsLine?
    private(set) var test: Task<Void, Never>?

    /// `settings`: a suite of its own instead of the app's, in tests.
    init(store: ConfigurationStore, secrets: any SecretStore, outside: Outside, settings: String? = nil, languages: [String] = Locale.preferredLanguages) {
        (self.store, self.secrets, self.outside, self.languages) = (store, secrets, outside, languages)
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
        case "window.closed":
            welcome = false
            return await edit { $0 = saved }
        case "provider.type": await edit { $0.choose(value) }
        case "provider.model": await edit { $0.model = value }
        case "provider.key": await edit { $0.key = value.trimmingCharacters(in: .whitespacesAndNewlines) }
        case "provider.address": await edit { $0.address = value }
        case "provider.decides": await edit { $0.decides = on }
        case "provider.save": await save()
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
        await readProvider()
    }

    private var confirmations: UserDefaultsConfirmationPreferencesStore { .init(defaults: defaults) }

    private func ask(_ on: Bool, before category: ConfirmationCategory?) {
        guard let category else { return }
        var preferences = confirmations.load()
        if on { preferences.asksBefore.insert(category) } else { preferences.asksBefore.remove(category) }
        confirmations.save(preferences)
    }
}

// MARK: - The provider

extension WindowsSettings {
    private func readProvider() async {
        let configuration = try? store.loadIfPresent() ?? ProvidersConfiguration()
        isUnreadable = configuration == nil
        saved = WindowsProviderForm(configuration ?? ProvidersConfiguration())
        // Once another provider takes its place, nothing else says which server its key is for. The one of this page has the last word.
        for entry in (configuration?.providers ?? []) + [saved.saved].compactMap({ $0 }) {
            if let ref = entry.secretRef { defaults.set(entry.baseURL?.absoluteString ?? "", forKey: Self.addressKey(ref)) }
        }
        await lookForKey()
    }

    /// Of the provider that is chosen, not only of the saved one.
    private func lookForKey() async { hasSavedKey = await hasKey(form, in: (try? store.load()) ?? ProvidersConfiguration()) }

    /// One is saved that may go to the address of these fields.
    private func hasKey(_ form: WindowsProviderForm, in configuration: ProvidersConfiguration) async -> Bool {
        guard let ref = form.secretRef(in: configuration),
              form.mayUse(ref, in: configuration, typedFor: defaults.string(forKey: Self.addressKey(ref))) else { return false }
        return (try? await secrets.secret(for: ref)) ?? nil != nil
    }

    /// Where the address a key was typed for is kept.
    private static func addressKey(_ ref: SecretRef) -> String { "Versailles.keyAddress.\(ref.name)" }

    private func edit(_ change: (inout WindowsProviderForm) -> Void) async {
        var form = form
        change(&form)
        draft = form == saved ? nil : form
        // A test of what the fields no longer say is about something else.
        test?.cancel()
        (test, result) = (nil, nil)
        await lookForKey()
    }

    /// All of it or nothing, and then the test.
    private func save() async {
        guard test == nil else { return }
        guard let before = try? store.loadIfPresent() ?? ProvidersConfiguration() else { return isUnreadable = true }
        let form = form, ref = form.secretRef(in: before)
        do {
            let after = try form.apply(to: before, hasKey: await hasKey(form, in: before))
            if form.kind.entry.type == .claudeCodeSubscription, !(await outside.acceptsClaudeRisk()) {
                return refuse("Sem aceitar o risco, nada foi salvo.", "Without accepting the risk, nothing was saved.")
            }
            try store.save(after)
            if let ref, !form.key.isEmpty {
                do { try await secrets.setSecret(Secret(form.key), for: ref) } catch {
                    try store.save(before)
                    return refuse("O Windows não guardou a chave, e nada foi alterado.", "Windows did not store the key, and nothing was changed.")
                }
            }
        } catch WindowsProviderForm.Problem.noModel {
            return refuse("Escolha ou digite o modelo antes de salvar.", "Choose or enter the model before saving.")
        } catch WindowsProviderForm.Problem.model {
            return refuse("Esse nome de modelo não é aceito. Use letras, números e . _ : / @ + -, sem espaços.",
                          "That model name is not accepted. Use letters, numbers and . _ : / @ + -, without spaces.")
        } catch WindowsProviderForm.Problem.address {
            return refuse("Endereço não aceito. Use https://, sem espaços. http:// só vale para este computador.",
                          "Address not accepted. Use https://, without spaces. http:// only works for this computer.")
        } catch {
            return refuse("Não deu para salvar. Veja se há espaço no disco e tente de novo.", "Could not save. Check the space on the disk and try again.")
        }
        draft = nil
        await readProvider()
        _ = outside.sessionPartsChanged()
        guard let entry = saved.saved else { return }
        result = .status(.plain, text("Testando…", "Testing…"))
        test = Task {
            let report = await outside.test(entry)
            guard !Task.isCancelled else { return }
            (test, result) = (nil, .status(report.isSuccess ? .ok : .bad, report.messagePtBR))
            outside.update(SettingsLine.encode(lines))
        }
    }

    private func refuse(_ portuguese: String, _ english: String) { result = .status(.bad, text(portuguese, english)) }

    private var providerStatus: SettingsLine {
        if isUnreadable {
            let file = store.fileURL.path.replacingOccurrences(of: "/", with: "\\")
            return .status(.bad, text("Não deu para ler os provedores salvos, então nada muda. O arquivo é \(file)",
                                      "The saved providers could not be read, so nothing changes. The file is \(file)"))
        }
        return result ?? .status(.plain, draft == nil ? "" : text("Ainda não salvo", "Not saved yet"))
    }

    private var providersPage: [SettingsLine] {
        let form = form, kind = form.kind
        var lines: [SettingsLine] = [
            .page(.providers, title: text("Provedores", "Providers"),
                  detail: text("Quem entende o pedido e escreve as respostas. Pode receber seu comando, textos e imagens da tela.",
                               "Who understands the request and writes the answers. It may get your command, texts and images of the screen.")),
        ]
        if welcome {
            lines.append(.note(text("Boas-vindas ao Versailles! Escolha seu provedor, cole a chave e clique em Salvar e testar. Depois, veja o atalho na seção Atalho.",
                                    "Welcome to Versailles! Choose your provider, paste the key and click Save and test. Then see your shortcut in the Shortcut section.")))
        }
        lines += [
            .group(text("Seu provedor", "Your provider")),
            .row(text("Provedor", "Provider")),
            .list("provider.type", value: form.label, width: 318, form.choices.map { .init(value: $0.label, title: text($0.portuguese, $0.english)) }),
            .row(text("Modelo", "Model")),
            .text("provider.model", value: form.model, width: 318, hint: text("Nome do modelo", "Model name")),
        ]
        if kind.hasKey {
            lines += [
                .row(text("Chave de API", "API key"), text("Fica guardada no Gerenciador de Credenciais do Windows.", "Kept in the Windows Credential Manager.")),
                .secret("provider.key", typed: !form.key.isEmpty,
                        hint: hasSavedKey ? text("Chave salva. Deixe em branco para manter.", "Key saved. Leave blank to keep it.") : ""),
            ]
        }
        if kind.hasAddress {
            lines += [
                .row(text("Endereço da API", "API address")),
                .text("provider.address", value: form.address, width: 318, hint: kind.label == "openAICompatible" ? "https://" : text("Endereço padrão", "Default address")),
            ]
        }
        if form.service != nil {
            lines += [
                .row(text("Usar a mesma chave para decidir", "Use the same key to decide"),
                     text("Decidir é escolher o que fazer na tela.", "Deciding is choosing what to do on the screen.")),
                .toggle("provider.decides", form.decides),
            ]
        }
        return lines + [.row(""), providerStatus, .button("provider.save", text("Salvar e testar", "Save and test"), .main)]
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
