import Foundation
import VersaillesCore
import VersaillesPlatform

/// Supported onboarding UI languages.
public enum OnboardingLocale: String, CaseIterable, Hashable, Codable, Sendable {
    case ptBR = "pt-BR"
    case en = "en"

    /// The language of this Mac, by the rule of `appText`.
    public static func system(preferredLanguages: [String] = Locale.preferredLanguages) -> OnboardingLocale {
        appText("pt-BR", "en", preferredLanguages: preferredLanguages) == "en" ? .en : .ptBR
    }
}

/// Short, jargon-free localized strings for the onboarding flow (consumed by the UI layer).
public enum OnboardingStrings: Sendable {
    /// macOS Settings pane name matching the host OS version.
    public static func systemProtectionPanelName(for osVersion: OSVersion, locale: OnboardingLocale) -> String {
        if osVersion.major > 27 || (osVersion.major == 27 && osVersion.minor >= 3) {
            switch locale {
            case .ptBR: return "Ignorar Proteção do Sistema e dos Apps"
            case .en: return "System & App Protection Override"
            }
        }
        if osVersion.major == 27 && osVersion.minor <= 2 {
            switch locale {
            case .ptBR: return "Controle de Dispositivo e Acesso a Dados"
            case .en: return "Device Control and Data Access"
            }
        }
        switch locale {
        case .ptBR: return "Acessibilidade"
        case .en: return "Accessibility"
        }
    }

    public static func stepTitle(_ step: OnboardingStep, locale: OnboardingLocale) -> String {
        switch (step, locale) {
        case (.welcome, .ptBR): return "Bem-vindo ao Versailles"
        case (.welcome, .en): return "Welcome to Versailles"
        case (.permissions, .ptBR): return "Permissões"
        case (.permissions, .en): return "Permissions"
        case (.voice, .ptBR): return "Voz"
        case (.voice, .en): return "Voice"
        case (.providers, .ptBR): return "Provedores e chaves"
        case (.providers, .en): return "Providers and keys"
        case (.shortcutAndDemo, .ptBR): return "Atalho e teste final"
        case (.shortcutAndDemo, .en): return "Shortcut and final test"
        case (.completed, .ptBR): return "Tudo pronto"
        case (.completed, .en): return "All set"
        }
    }

    public static func stepBody(_ step: OnboardingStep, locale: OnboardingLocale, on system: HostSystem = .current) -> String {
        let names = SystemNames.on(system)
        switch (step, locale) {
        case (.welcome, .ptBR):
            return "O Versailles vê a sua tela e age por você. Você interrompe a qualquer hora com Esc×2, voz ou mouse. Antes de apagar algo para sempre, ele pergunta."
        case (.welcome, .en):
            return "Versailles sees your screen and acts for you. Stop anytime with Esc×2, voice, or mouse. It asks before deleting anything permanently."
        case (.permissions, .ptBR):
            if system == .windows {
                return "O Versailles já pode ler a tela, clicar e digitar. Só o microfone depende de você, e só para usar a voz."
            }
            return "Ative as permissões \(names.inSystemSettings). O Versailles nunca aprova nada sozinho e revalida quando você volta ao app."
        case (.permissions, .en):
            if system == .windows {
                return "Versailles can already read the screen, click and type. Only the microphone depends on you, and only to use your voice."
            }
            return "Enable permissions in \(names.englishSystemSettings). Versailles never approves anything on its own and rechecks when you return to the app."
        case (.voice, .ptBR):
            return "Escolha como transformar sua fala em texto. Nenhuma opção vem marcada: veja a recomendação para o seu \(names.computer) ou pule e use só texto."
        case (.voice, .en):
            return "Choose how to turn your speech into text. Nothing is preselected: check the recommendation for your \(names.computer), or skip and use text only."
        case (.providers, .ptBR):
            return "Para entender pedidos, o Versailles precisa de uma chave de decisão: Jev, Gemini, OpenCode ou QuebraGalho. Sem ela, só comandos simples funcionam. Texto e voz são opcionais."
        case (.providers, .en):
            return "To understand requests, Versailles needs a decision key: Jev, Gemini, OpenCode, or QuebraGalho. Without one, only simple commands work. Text and voice are optional."
        case (.shortcutAndDemo, .ptBR):
            return "Defina o atalho global e faça um teste seguro, como \"abre a Calculadora\". Segure o atalho para falar; um toque rápido abre o campo para digitar."
        case (.shortcutAndDemo, .en):
            return "Set your global shortcut and run a safe test, like \"open Calculator\". Hold the shortcut to speak; a quick tap opens the field to type."
        case (.completed, .ptBR):
            return "Configuração concluída. Segure o atalho e fale, ou toque nele para digitar."
        case (.completed, .en):
            return "Setup complete. Hold your shortcut and speak, or tap it to type."
        }
    }

    public static func primaryActionLabel(_ step: OnboardingStep, locale: OnboardingLocale) -> String {
        switch (step, locale) {
        case (.welcome, .ptBR): return "Começar"
        case (.welcome, .en): return "Get Started"
        case (.permissions, .ptBR): return "Continuar"
        case (.permissions, .en): return "Continue"
        case (.voice, .ptBR): return "Salvar voz"
        case (.voice, .en): return "Save Voice"
        case (.providers, .ptBR): return "Continuar"
        case (.providers, .en): return "Continue"
        case (.shortcutAndDemo, .ptBR): return "Concluir"
        case (.shortcutAndDemo, .en): return "Finish"
        case (.completed, .ptBR): return "Abrir Versailles"
        case (.completed, .en): return "Open Versailles"
        }
    }

    public static func skipActionLabel(_ step: OnboardingStep, locale: OnboardingLocale) -> String? {
        switch (step, locale) {
        case (.voice, .ptBR): return "Pular por enquanto"
        case (.voice, .en): return "Skip for Now"
        case (.providers, .ptBR): return "Usar só modo local"
        case (.providers, .en): return "Use Local-Only Mode"
        case (.shortcutAndDemo, .ptBR): return "Pular teste"
        case (.shortcutAndDemo, .en): return "Skip Test"
        default: return nil
        }
    }

    /// The name macOS gives the permission, for any sentence that mentions it: written here only.
    public static func permissionName(_ permission: Permission, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        permissionTitle(permission, locale: .system(preferredLanguages: preferredLanguages))
    }

    /// The name in the list of Privacy & Security, as macOS writes it in each language.
    public static func permissionTitle(_ permission: Permission, locale: OnboardingLocale) -> String {
        switch (permission, locale) {
        case (.accessibility, .ptBR): return "Acessibilidade"
        case (.accessibility, .en): return "Accessibility"
        case (.screenRecording, .ptBR): return "Gravação do Áudio do Sistema e da Tela"
        case (.screenRecording, .en): return "Screen & System Audio Recording"
        case (.inputMonitoring, .ptBR): return "Monitoração de Entrada"
        case (.inputMonitoring, .en): return "Input Monitoring"
        case (.microphone, .ptBR): return "Microfone"
        case (.microphone, .en): return "Microphone"
        case (.speechRecognition, .ptBR): return "Reconhecimento de Fala"
        case (.speechRecognition, .en): return "Speech Recognition"
        }
    }

    public static func permissionReason(_ permission: Permission, locale: OnboardingLocale, on system: HostSystem = .current) -> String {
        let computer = SystemNames.on(system).computer
        switch (permission, locale) {
        case (.accessibility, .ptBR): return "Lê botões e campos da janela atual e executa cliques seguros."
        case (.accessibility, .en): return "Reads buttons and fields in the active window and performs safe clicks."
        case (.screenRecording, .ptBR): return "Vê a tela quando um comando precisa de contexto visual e ouve você melhor com música tocando no \(computer)."
        case (.screenRecording, .en): return "Sees the screen when a command needs visual context, and hears you better while music plays on your \(computer)."
        case (.inputMonitoring, .ptBR): return "Detecta Esc×2, mouse e teclado para parar na hora."
        case (.inputMonitoring, .en): return "Detects Esc×2, mouse, and keyboard so you can stop immediately."
        case (.microphone, .ptBR): return "Ouve seus comandos de voz quando você aciona o app."
        case (.microphone, .en): return "Listens to your voice commands when you invoke the app."
        case (.speechRecognition, .ptBR): return "Transcreve sua fala no próprio \(computer), sem enviar áudio."
        case (.speechRecognition, .en): return "Transcribes your speech on-device without uploading audio."
        }
    }

    public static func permissionPanelName(
        _ permission: Permission,
        osVersion: OSVersion,
        locale: OnboardingLocale
    ) -> String {
        switch permission {
        case .accessibility:
            return systemProtectionPanelName(for: osVersion, locale: locale)
        case .screenRecording:
            if osVersion.major > 27 || (osVersion.major == 27 && osVersion.minor >= 3) {
                return systemProtectionPanelName(for: osVersion, locale: locale)
            }
            return permissionTitle(.screenRecording, locale: locale)
        case .inputMonitoring:
            if osVersion.major > 27 || (osVersion.major == 27 && osVersion.minor >= 3) {
                return systemProtectionPanelName(for: osVersion, locale: locale)
            }
            return permissionTitle(.inputMonitoring, locale: locale)
        case .microphone, .speechRecognition:
            return permissionTitle(permission, locale: locale)
        }
    }

    public static func openSettingsLabel(locale: OnboardingLocale, on system: HostSystem = .current) -> String {
        switch locale {
        case .ptBR: return "Abrir \(SystemNames.on(system).settings)"
        case .en: return "Open Settings"
        }
    }

    /// Label of the explicit paid Jev check (also exposed by `ProviderConnectionTester`).
    public static func testConnectionWithRealCallLabel(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "Testar com chamada real (pode custar centavos)"
        case .en: return "Test with a Real Call (May Cost a Few Cents)"
        }
    }

    public static func testConnectionLabel(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "Testar conexão"
        case .en: return "Test Connection"
        }
    }

    public static func demoCommand(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "abre a Calculadora"
        case .en: return "open Calculator"
        }
    }

    public static func comingSoonBadge(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "em breve"
        case .en: return "coming soon"
        }
    }

    public static func recommendedBadge(locale: OnboardingLocale, on system: HostSystem = .current) -> String {
        let computer = SystemNames.on(system).computer
        return switch locale {
        case .ptBR: "recomendado para o seu \(computer)"
        case .en: "recommended for your \(computer)"
        }
    }

    public static func unavailableBadge(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "indisponível"
        case .en: return "unavailable"
        }
    }

    public static func speechNoDefaultNotice(locale: OnboardingLocale, on system: HostSystem = .current) -> String {
        switch (system, locale) {
        case (.mac, .ptBR):
            return "Nenhuma voz vem selecionada. A recomendação considera o chip, a memória e a versão do macOS deste Mac."
        case (.mac, .en):
            return "No voice is preselected. The recommendation checks your Mac's chip, memory, and macOS version."
        case (.windows, .ptBR), (.linux, .ptBR):
            return "Nenhuma voz vem selecionada. A recomendação considera a memória deste PC."
        case (.windows, .en), (.linux, .en):
            return "No voice is preselected. The recommendation checks this PC's memory."
        }
    }

    public static func appleSpeechUnavailableNote(locale: OnboardingLocale, on system: HostSystem = .current) -> String {
        switch (system, locale) {
        case (.mac, .ptBR): return "Exige macOS 26 ou mais novo."
        case (.mac, .en): return "Requires macOS 26 or newer."
        case (.windows, .ptBR), (.linux, .ptBR): return "Não existe neste PC."
        case (.windows, .en), (.linux, .en): return "Not available on this PC."
        }
    }

    public static func speechRecommendationReason(
        recommended: SpeechEngineOption,
        chip: String,
        osVersion: OSVersion,
        supportsAppleSpeech: Bool,
        isAppleSiliconWithANE: Bool,
        supportsParakeet: Bool,
        roundedGB: Int,
        formattedInstalledSize: String?,
        locale: OnboardingLocale,
        on system: HostSystem = .current
    ) -> String {
        if system == .windows {
            return windowsSpeechReason(recommended: recommended, roundedGB: roundedGB, formattedInstalledSize: formattedInstalledSize, locale: locale)
        }
        switch recommended {
        case .parakeetLocal:
            if let formattedInstalledSize {
                if supportsAppleSpeech {
                    return locale == .ptBR
                        ? "Seu \(chip) com \(roundedGB) GB roda “Apple + Parakeet” com folga, e o modelo já está neste Mac (\(formattedInstalledSize))."
                        : "Your \(chip) with \(roundedGB) GB runs “Apple + Parakeet” with headroom, and the model is already on this Mac (\(formattedInstalledSize))."
                }
                return locale == .ptBR
                    ? "A voz da Apple exige macOS 26+. Seu \(chip) (\(roundedGB) GB) roda o Parakeet local, que já está neste Mac (\(formattedInstalledSize))."
                    : "The Apple voice requires macOS 26+. Your \(chip) (\(roundedGB) GB) runs Parakeet locally, already on this Mac (\(formattedInstalledSize))."
            }
            if supportsAppleSpeech {
                return locale == .ptBR
                    ? "Seu \(chip) com \(roundedGB) GB roda “Apple + Parakeet” com folga, sem chave de API (download único)."
                    : "Your \(chip) with \(roundedGB) GB runs “Apple + Parakeet” with headroom, with no API key (one-time download)."
            }
            return locale == .ptBR
                ? "A voz da Apple exige macOS 26+. Seu \(chip) (\(roundedGB) GB) roda o Parakeet local no Neural Engine, sem chave de API."
                : "The Apple voice requires macOS 26+. Your \(chip) (\(roundedGB) GB) runs Parakeet locally on the Neural Engine, with no API key."
        case .appleSpeech:
            if supportsParakeet {
                return locale == .ptBR
                    ? "Seu Mac tem macOS \(osVersion.major).\(osVersion.minor) e \(roundedGB) GB de memória: a voz da Apple já vem no sistema e pesa pouco na memória."
                    : "Your Mac runs macOS \(osVersion.major).\(osVersion.minor) with \(roundedGB) GB of memory: the Apple voice is built in and light on memory."
            }
            if !isAppleSiliconWithANE {
                return locale == .ptBR
                    ? "Seu macOS \(osVersion.major).\(osVersion.minor) já traz a voz da Apple, sem chave. O Parakeet exige Apple Silicon com Neural Engine."
                    : "macOS \(osVersion.major).\(osVersion.minor) includes the Apple voice, with no key. Parakeet requires Apple Silicon with Neural Engine."
            }
            return locale == .ptBR
                ? "Seu macOS \(osVersion.major).\(osVersion.minor) já traz a voz da Apple, sem chave. O Parakeet exige pelo menos 8 GB de memória."
                : "macOS \(osVersion.major).\(osVersion.minor) includes the Apple voice, with no key. Parakeet requires at least 8 GB of memory."
        case .cloudBYOK:
            if !isAppleSiliconWithANE {
                return locale == .ptBR
                    ? "A voz da Apple exige macOS 26+ e o Parakeet exige Apple Silicon com Neural Engine. Por enquanto, recomendamos nuvem com sua própria chave."
                    : "The Apple voice requires macOS 26+ and Parakeet requires Apple Silicon with Neural Engine. For now, cloud with your own key is recommended."
            }
            return locale == .ptBR
                ? "A voz da Apple exige macOS 26+ e o Parakeet exige pelo menos 8 GB de memória. Por enquanto, recomendamos nuvem com sua própria chave."
                : "The Apple voice requires macOS 26+ and Parakeet requires at least 8 GB of memory. For now, cloud with your own key is recommended."
        }
    }

    /// A PC has no Apple voice and no Neural Engine: only the memory counts.
    private static func windowsSpeechReason(
        recommended: SpeechEngineOption, roundedGB: Int, formattedInstalledSize: String?, locale: OnboardingLocale
    ) -> String {
        let portuguese = locale == .ptBR
        switch recommended {
        case .parakeetLocal:
            if let formattedInstalledSize {
                return portuguese
                    ? "Seu PC tem \(roundedGB) GB de memória e roda o Parakeet local, que já está neste PC (\(formattedInstalledSize))."
                    : "Your PC has \(roundedGB) GB of memory and runs Parakeet locally, already on this PC (\(formattedInstalledSize))."
            }
            return portuguese
                ? "Seu PC tem \(roundedGB) GB de memória e roda o Parakeet local, sem chave de API (download único)."
                : "Your PC has \(roundedGB) GB of memory and runs Parakeet locally, with no API key (one-time download)."
        case .appleSpeech:
            return appleSpeechUnavailableNote(locale: locale, on: .windows)
        case .cloudBYOK:
            let minimum = SpeechRecommendation.formatMinimumMemoryGB(SpeechRecommendation.parakeetMinimumMemoryGiB(on: .windows))
            return portuguese
                ? "O Parakeet local pede pelo menos \(minimum) de memória. Por enquanto, recomendamos a nuvem com sua própria chave."
                : "Local Parakeet needs at least \(minimum) of memory. For now, cloud with your own key is recommended."
        }
    }

    public static func parakeetHardwareNote(
        isAppleSiliconWithANE: Bool,
        hasSufficientMemory: Bool,
        hasComfortableMemory: Bool,
        chip: String,
        roundedGB: Int,
        formattedInstalledSize: String?,
        locale: OnboardingLocale,
        on system: HostSystem = .current
    ) -> String {
        let computer = SystemNames.on(system).computer
        guard isAppleSiliconWithANE || system == .windows else {
            return locale == .ptBR
                ? "Exige Apple Silicon com Neural Engine e pelo menos 8 GB de memória."
                : "Requires Apple Silicon with Neural Engine and at least 8 GB of memory."
        }
        guard hasSufficientMemory else {
            let minimum = SpeechRecommendation.formatMinimumMemoryGB(SpeechRecommendation.parakeetMinimumMemoryGiB(on: system))
            return locale == .ptBR
                ? "Exige pelo menos \(minimum) de memória (este \(computer) tem \(roundedGB) GB)."
                : "Requires at least \(minimum) of memory (this \(computer) has \(roundedGB) GB)."
        }
        let sizeSuffix: String
        if let formattedInstalledSize {
            sizeSuffix = locale == .ptBR
                ? " Já está neste \(computer) (\(formattedInstalledSize))."
                : " Already on this \(computer) (\(formattedInstalledSize))."
        } else {
            sizeSuffix = locale == .ptBR
                ? " Requer download único do modelo."
                : " Requires a one-time model download."
        }
        if hasComfortableMemory {
            // A PC names its processor with a long technical line, which helps nobody choose a voice.
            let machine = system == .mac ? chip : computer
            return (locale == .ptBR
                ? "Ótimo para este \(machine) (\(roundedGB) GB)."
                : "Great fit for this \(machine) (\(roundedGB) GB).") + sizeSuffix
        }
        return (locale == .ptBR
            ? "Funciona com \(roundedGB) GB, mas o modelo usa até cerca de 1,3 GB de memória."
            : "Works on \(roundedGB) GB, though the model uses up to about 1.3 GB of memory.") + sizeSuffix
    }

    /// `appleVoice`: this macOS has the Apple voice. Then `parakeetLocal` listens with both, and its name says so.
    public static func speechOptionTitle(_ option: SpeechEngineOption, appleVoice: Bool, locale: OnboardingLocale,
                                         on system: HostSystem = .current) -> String {
        let appleVoice = appleVoice && system == .mac
        switch (option, locale) {
        case (.appleSpeech, .ptBR) where system != .mac: return "Voz do sistema"
        case (.appleSpeech, .en) where system != .mac: return "System voice"
        case (.appleSpeech, _): return "Apple"
        case (.parakeetLocal, _): return appleVoice ? "Apple + Parakeet" : "Parakeet"
        case (.cloudBYOK, .ptBR): return "Nuvem (sua chave)"
        case (.cloudBYOK, .en): return "Cloud (your key)"
        }
    }

    /// What the two voices do together.
    public static func bothVoicesBenefit(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "As duas conferem uma à outra e entendem mais pedidos, principalmente pelo nome."
        case .en: return "The two check each other and understand more requests, especially by name."
        }
    }

    /// What the second voice takes from this Mac.
    public static func bothVoicesMemory(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "Usa até 1,3 GB de memória ao falar; solta em ~1 minuto."
        case .en: return "Uses up to 1.3 GB of memory as you speak, freed in ~1 minute."
        }
    }

    public static func bothVoicesCost(locale: OnboardingLocale) -> String {
        (locale == .ptBR ? "Baixa o Parakeet uma vez. " : "Downloads Parakeet once. ") + bothVoicesMemory(locale: locale)
    }

    public static func speechOptionSummary(_ option: SpeechEngineOption, appleVoice: Bool, locale: OnboardingLocale,
                                           on system: HostSystem = .current) -> String {
        let appleVoice = appleVoice && system == .mac
        switch (option, locale) {
        case (.appleSpeech, _) where system != .mac:
            return appleSpeechUnavailableNote(locale: locale, on: system)
        case (.parakeetLocal, .ptBR) where system != .mac:
            return "Transcrição local, sem chave e sem nuvem. O modelo é baixado uma vez e fica neste PC."
        case (.parakeetLocal, .en) where system != .mac:
            return "Local transcription, no key and no cloud. The model is downloaded once and stays on this PC."
        case (.appleSpeech, .ptBR) where appleVoice:
            return "Já vem no Mac: leve e sem chave. Pode baixar o idioma uma vez."
        case (.appleSpeech, .en) where appleVoice:
            return "Built into your Mac: light, no key. May download the language once."
        case (.parakeetLocal, _) where appleVoice:
            return bothVoicesBenefit(locale: locale) + " " + bothVoicesCost(locale: locale)
        case (.appleSpeech, .ptBR):
            return "Já vem no macOS 26+, sem chave e sem servidor. O macOS pode baixar o idioma uma vez."
        case (.appleSpeech, .en):
            return "Built into macOS 26+: no API key and no server. macOS may download the language once."
        case (.parakeetLocal, .ptBR):
            return "Transcrição local no Neural Engine, sem chave e sem nuvem. O modelo é baixado uma vez e fica neste Mac."
        case (.parakeetLocal, .en):
            return "Local transcription on the Neural Engine, no key and no cloud. The model is downloaded once and stays on this Mac."
        case (.cloudBYOK, .ptBR):
            return "Usa sua própria chave de API em um serviço compatível com OpenAI."
        case (.cloudBYOK, .en):
            return "Uses your own API key with an OpenAI-compatible service."
        }
    }
}
