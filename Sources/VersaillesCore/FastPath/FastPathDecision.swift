import Foundation

/// The destination decided for one utterance by the local FastPath.
public enum FastPathRoute: String, Sendable, Hashable, Codable, CaseIterable {
    case local
    case decision
    case planner
    case ignore
}

/// Why the FastPath reached its route; diagnostics for logs and tests.
public enum FastPathReason: String, Sendable, Hashable, Codable, CaseIterable {
    case stopPhrase
    case wakeWord
    case openSessionCommand
    case uniqueCommand
    case repeatLastAction
    case noMatch
    case multipleMatches
    case noReferent
    case compositeCommand
    /// The last words are an order, and the ones right before them deny or stop it ("acho que não rola para baixo").
    case deniedOrder
    case unresolvedTarget
    case incompleteUtterance
    case trivialFragment
    case notAddressed
    case openEndedTask
    /// Volume intent that the current `KeyName` enum cannot yet serialize
    /// (no volume keys exist — corpus drift, a known contract gap). Routed `.local`
    /// with no canonical action until the contract gains volume keys.
    case volumeUp
    case volumeDown
    case volumeMute
}

/// The outcome of one local FastPath evaluation.
public struct FastPathDecision: Sendable, Hashable {
    /// Whether the utterance is addressed to the assistant.
    public var addressed: Bool
    /// Whether the utterance is a stop/pause command (route stays `.local`, actions empty).
    public var stop: Bool
    /// The destination decided locally.
    public var route: FastPathRoute
    /// Canonical actions already parsed: the whole command for `.local` non-stop decisions, or the
    /// local first step of a compound `.planner` request (see `remainder`).
    public var actions: [Action]
    /// Diagnostic reason for the route.
    public var reason: FastPathReason?
    /// Set when the request must be answered with a question instead of an action (route stays `.local`
    /// with no actions, so nothing downstream asks a model or clicks).
    public var clarification: FastPathClarification?
    /// For a compound request whose first step closes locally ("abre o <navegador>, entra no <site> e…"):
    /// the rest of the request, in the person's own words. The route is then `.planner` and `actions`
    /// holds only that first step; the model does the rest from the screen the first step leaves.
    public var remainder: String?
    /// Explicit title attached to a new-item step in a compound request (for example
    /// "abre o Notas, cria uma nota com o título Compras e escreve …"). Only set when the title introducer
    /// appeared right after the new item, never inferred from inside a writing instruction.
    public var directWriteTitle: String?
    /// Generic item kind requested for each local action when known (parallel to `actions`, or `nil` for
    /// non-new-item actions). Used to check whether an app's Command-N menu item matches the requested kind.
    public var actionItemKinds: [NewItemKind?]
    /// A screen command closed locally but resolved on the screen by the caller (full screen, media, seek,
    /// continuous scroll). Set only with `route == .local`, `stop == false` and no `actions`.
    public var intent: ScreenIntent?
    /// Where dictated words go, when a place was said before them: "embaixo: ligar pro João". Nil: where the cursor is.
    public var textPlacement: TextPlacement?

    public init(
        addressed: Bool,
        stop: Bool,
        route: FastPathRoute,
        actions: [Action] = [],
        reason: FastPathReason? = nil,
        clarification: FastPathClarification? = nil,
        remainder: String? = nil,
        directWriteTitle: String? = nil,
        actionItemKinds: [NewItemKind?] = [],
        intent: ScreenIntent? = nil,
        textPlacement: TextPlacement? = nil
    ) {
        self.addressed = addressed
        self.stop = stop
        self.route = route
        self.actions = actions
        self.reason = reason
        self.clarification = clarification
        self.remainder = remainder
        self.directWriteTitle = directWriteTitle
        self.actionItemKinds = actionItemKinds
        self.intent = intent
        self.textPlacement = textPlacement
    }

    /// Whether it writes words of the request, or leaves some of them for the model.
    var holdsTheirWords: Bool {
        if remainder != nil || textPlacement != nil || directWriteTitle != nil { return true }
        if case let .item(item) = intent, item.text != nil { return true }
        return actions.contains { action in
            switch action {
            case .typeText, .setValue: true
            default: false
            }
        }
    }

    /// The canonical lines for `actions`, or empty when an action cannot serialize.
    public var actionLines: [String] {
        actions.compactMap { try? $0.line }
    }
}

/// An open request that is answered with a sentence instead of an action: nothing is clicked and no model is
/// asked, so nothing on the screen can be taken for what the person named.
///
/// Since 20/12/2026 an installed app opens without confirmation, so a name that only sounds like one opens the
/// closest app (`FastPathApplicationResolving.similarApplications`), and `confirmApplication` is no longer
/// produced (the router still reads it).
public enum FastPathClarification: Sendable, Hashable {
    /// One installed app sounds like the name heard. It opens only after the person confirms.
    case confirmApplication(heard: String, FastPathApplication)
    /// Several installed apps answer to the name equally well. Nothing happens until the person says which.
    case chooseApplication(heard: String, [FastPathApplication])
    /// The name asked for matches no installed app, not even by ear (issue #90). The name is as the person
    /// wrote or said it.
    case applicationNotFound(name: String)
    /// The app to close or quit is not running; it is not opened just to be closed.
    case applicationNotRunning(name: String)
    /// An address with a scheme other than http and https ("javascript:", "file:", "data:"): never opened.
    case unsupportedAddress(scheme: String)
}

/// Tunables for the local FastPath (docs/arquitetura/fastpath.md §1.2, §4, §7).
public struct FastPathConfig: Sendable, Hashable, Codable {
    /// Silence after which an open session expires; default 8 s.
    public var followUpTimeout: Duration
    /// Normalized wake-word variants accepted in wake position (pt-BR/en STT errors).
    public var wakeWordVariants: [String]
    /// Normalized spoken app name -> canonical app name (pt-BR/en aliases).
    public var appAliases: [String: String]
    /// Normalized stop phrases (verb position only, fastpath.md §2).
    public var stopPhrases: [String]
    /// Normalized folder name -> what opens it, where the file manager has no shortcut for that folder. The Windows
    /// assembly fills it from `windowsSystemFolders`; empty elsewhere, as before.
    public var systemFolders: [String: String] = [:]

    public init(
        followUpTimeout: Duration = .seconds(8),
        wakeWordVariants: [String] = FastPathConfig.defaultWakeWordVariants,
        appAliases: [String: String] = FastPathConfig.defaultAppAliases,
        stopPhrases: [String] = FastPathConfig.defaultStopPhrases
    ) {
        self.followUpTimeout = followUpTimeout
        self.wakeWordVariants = wakeWordVariants
        self.appAliases = appAliases
        self.stopPhrases = stopPhrases
    }

    /// Default config proposed in fastpath.md.
    public static let `default` = FastPathConfig()

    /// Wake-word variants from fastpath.md §1.1, already normalized.
    public static let defaultWakeWordVariants: [String] = [
        "versailles", "versai", "versaie", "versalhes", "velsailles", "versalies",
        "versails", "fersailles"
    ]

    /// App aliases from fastpath.md §4.5, keyed by normalized spoken name.
    public static let defaultAppAliases: [String: String] = [
        "chrome": "Google Chrome",
        "google chrome": "Google Chrome",
        "chyrome": "Google Chrome",
        "safari": "Safari",
        "saafari": "Safari",
        "configuracoes": "System Settings",
        "configuracao": "System Settings",
        "ajustes": "System Settings",
        "ajustes do sistema": "System Settings",
        "preferencias do sistema": "System Settings",
        "settings": "System Settings",
        "system settings": "System Settings",
        "zap": "WhatsApp",
        "whatsapp": "WhatsApp",
        "terminal": "Terminal",
        "terninal": "Terminal",
        "termimal": "Terminal",
        "word": "Microsoft Word",
        "microsoft word": "Microsoft Word",
        "excel": "Microsoft Excel",
        "microsoft excel": "Microsoft Excel",
        "xcode": "Xcode",
        "finder": "Finder",
        "mail": "Mail",
        "correio": "Mail",
        "spotify": "Spotify"
    ]

    /// The same customary names on Windows, by the name its catalog gives each application (pt-BR and English): the
    /// Finder is the Explorer there, reminders are Microsoft To Do, the calendar is Outlook. Read only on that system,
    /// over `defaultAppAliases`.
    public static let windowsAppAliases: [String: String] = [
        "finder": "File Explorer",
        "explorador": "File Explorer",
        "explorador de arquivos": "File Explorer",
        "file explorer": "File Explorer",
        "explorer": "File Explorer",
        "bloco de notas": "Notepad",
        "notepad": "Notepad",
        "calculadora": "Calculator",
        "calculator": "Calculator",
        "paint": "Paint",
        "microsoft paint": "Paint",
        "notas autoadesivas": "Sticky Notes",
        "nota autoadesiva": "Sticky Notes",
        "sticky notes": "Sticky Notes",
        "sticky note": "Sticky Notes",
        "lembretes": "Microsoft To Do",
        "tarefas": "Microsoft To Do",
        "to do": "Microsoft To Do",
        "microsoft to do": "Microsoft To Do",
        "calendario": "Outlook",
        "calendar": "Outlook",
        "outlook": "Outlook",
        "outlook novo": "Outlook",
        "new outlook": "Outlook",
        "outlook classico": "Outlook",
        "classic outlook": "Outlook",
        "correio": "Outlook",
        "mail": "Outlook",
        "teams": "Microsoft Teams",
        "microsoft teams": "Microsoft Teams",
        "vincular ao celular": "Phone Link",
        "phone link": "Phone Link",
        "seu telefone": "Phone Link",
        "your phone": "Phone Link",
        "gravador de som": "Sound Recorder",
        "gravador de voz": "Sound Recorder",
        "sound recorder": "Sound Recorder",
        "voice recorder": "Sound Recorder",
        "seguranca do windows": "Windows Security",
        "windows security": "Windows Security",
        "ferramenta de captura": "Snipping Tool",
        "snipping tool": "Snipping Tool",
        "fotos": "Photos",
        "photos": "Photos",
        "musica": "Media Player",
        "music": "Media Player",
        "media player": "Media Player",
        "microsoft media player": "Media Player",
        "windows media player": "Media Player",
        "configuracoes": "Settings",
        "configuracao": "Settings",
        "definicoes": "Settings",
        "ajustes": "Settings",
        "preferencias do sistema": "Settings",
        "settings": "Settings",
        "system settings": "Settings",
        "gerenciador de tarefas": "Task Manager",
        "task manager": "Task Manager",
        "terminal": "Terminal",
        "windows terminal": "Terminal",
        "prompt de comando": "Command Prompt",
        "command prompt": "Command Prompt",
        "powershell": "Windows PowerShell",
        "loja": "Microsoft Store",
        "microsoft store": "Microsoft Store",
        "loja da microsoft": "Microsoft Store",
        "windows store": "Microsoft Store",
        "edge": "Microsoft Edge",
        "microsoft edge": "Microsoft Edge",
        "word": "Microsoft Word",
        "microsoft word": "Microsoft Word",
        "excel": "Microsoft Excel",
        "microsoft excel": "Microsoft Excel",
        "powerpoint": "Microsoft PowerPoint",
        "microsoft powerpoint": "Microsoft PowerPoint",
        "onenote": "OneNote",
        "microsoft onenote": "OneNote",
        "evernote": "Evernote",
        "notion": "Notion",
        "obsidian": "Obsidian",
    ]

    /// The folders of the file manager of Windows, by the name people give them (normalized): what Explorer opens by
    /// its shell name, the Go menu of the Finder there. Read only on that system.
    public static let windowsSystemFolders: [String: String] = [
        "downloads": "shell:Downloads",
        "download": "shell:Downloads",
        "transferencias": "shell:Downloads",
        "transferencia": "shell:Downloads",
        "documentos": "shell:Personal",
        "documents": "shell:Personal",
        "mesa": "shell:Desktop",
        "area de trabalho": "shell:Desktop",
        "desktop": "shell:Desktop",
        "imagens": "shell:My Pictures",
        "fotos": "shell:My Pictures",
        "pictures": "shell:My Pictures",
        "images": "shell:My Pictures",
        "aplicativos": "shell:AppsFolder",
        "aplicacoes": "shell:AppsFolder",
        "apps": "shell:AppsFolder",
        "applications": "shell:AppsFolder",
        "lixeira": "shell:RecycleBinFolder",
        "lixo": "shell:RecycleBinFolder",
        "recycle bin": "shell:RecycleBinFolder",
        "trash": "shell:RecycleBinFolder",
        "musica": "shell:My Music",
        "musicas": "shell:My Music",
        "music": "shell:My Music",
        "videos": "shell:My Video",
        "filmes": "shell:My Video",
        "movies": "shell:My Video",
        "pessoal": "shell:Profile",
        "pasta pessoal": "shell:Profile",
        "perfil": "shell:Profile",
        "profile": "shell:Profile",
        "home": "shell:Profile",
        "este computador": "shell:MyComputerFolder",
        "meu computador": "shell:MyComputerFolder",
        "computador": "shell:MyComputerFolder",
        "this pc": "shell:MyComputerFolder",
        "this computer": "shell:MyComputerFolder",
        "my computer": "shell:MyComputerFolder",
        "pc": "shell:MyComputerFolder",
        "onedrive": "shell:OneDrive",
        "one drive": "shell:OneDrive",
        "rede": "shell:NetworkPlacesFolder",
        "network": "shell:NetworkPlacesFolder",
        "network places": "shell:NetworkPlacesFolder",
        "recentes": "shell:Recent",
        "recent": "shell:Recent",
        "recent items": "shell:Recent",
        "capturas de tela": "shell:Screenshots",
        "captura de tela": "shell:Screenshots",
        "screenshots": "shell:Screenshots",
        "screenshot": "shell:Screenshots",
    ]

    /// The pages of the Settings of Windows, by the name people give them (normalized), and the address of each. No address comes from
    /// anywhere else: not from what was said, nor from the screen or the model.
    public static let windowsSettingsPages: [String: String] = [
        "wi fi": "ms-settings:network-wifi",
        "wifi": "ms-settings:network-wifi",
        "rede": "ms-settings:network-status",
        "internet": "ms-settings:network-status",
        "rede e internet": "ms-settings:network-status",
        "network": "ms-settings:network-status",
        "network and internet": "ms-settings:network-status",
        "bluetooth": "ms-settings:bluetooth",
        "som": "ms-settings:sound",
        "audio": "ms-settings:sound",
        "sound": "ms-settings:sound",
        "tela": "ms-settings:display",
        "display": "ms-settings:display",
        "screen": "ms-settings:display",
        "impressora": "ms-settings:printers",
        "impressoras": "ms-settings:printers",
        "printer": "ms-settings:printers",
        "printers": "ms-settings:printers",
        "atualizacao do windows": "ms-settings:windowsupdate",
        "atualizacoes do windows": "ms-settings:windowsupdate",
        "windows update": "ms-settings:windowsupdate",
        "energia": "ms-settings:powersleep",
        "bateria": "ms-settings:powersleep",
        "power": "ms-settings:powersleep",
        "battery": "ms-settings:powersleep",
        "notificacoes": "ms-settings:notifications",
        "notification": "ms-settings:notifications",
        "notifications": "ms-settings:notifications",
        "data e hora": "ms-settings:dateandtime",
        "date and time": "ms-settings:dateandtime",
        "aplicativos": "ms-settings:appsfeatures",
        "apps": "ms-settings:appsfeatures",
        "armazenamento": "ms-settings:storagesense",
        "storage": "ms-settings:storagesense",
        "personalizacao": "ms-settings:personalization",
        "personalization": "ms-settings:personalization",
        "papel de parede": "ms-settings:personalization-background",
        "wallpaper": "ms-settings:personalization-background",
        "mouse": "ms-settings:mousetouchpad",
        "teclado": "ms-settings:easeofaccess-keyboard",
        "keyboard": "ms-settings:easeofaccess-keyboard",
        "idioma": "ms-settings:regionlanguage",
        "language": "ms-settings:regionlanguage",
    ]

    /// The address of the page that `name` is the whole name of: "configurações do wi-fi", "display settings".
    public static func windowsSettingsPage(named name: String) -> String? {
        var words = TextNormalizer.words(TextNormalizer.normalize(name))
        guard words.count > 1 else { return nil }
        if windowsAppAliases[words[0]] == "Settings" {
            words.removeFirst()
            if words.count > 1, ["de", "do", "da", "dos", "das"].contains(words[0]) { words.removeFirst() }
        } else if windowsAppAliases[words[words.count - 1]] == "Settings" {
            words.removeLast()
        } else {
            return nil
        }
        return windowsSettingsPages[words.joined(separator: " ")]
    }

    /// Stop phrases from fastpath.md §2 (normalized), verb position only.
    public static let defaultStopPhrases: [String] = [
        "para", "pare", "para tudo", "pare com isso", "para de agi", "para de agir",
        "chega", "chega de agir", "cancela", "cancela isso", "cancela tudo",
        "aborta", "interrompe", "interrompe isso",
        "pausa", "pausar", "espera", "espera ai", "espera um pouco", "aguenta ai", "segura ai",
        "pode parar", "pode parar agora",
        "stop", "stop it", "stop now", "halt", "cancel", "cancel that", "abort",
        "pause", "wait", "hold on", "hang on", "never mind"
    ]
}
