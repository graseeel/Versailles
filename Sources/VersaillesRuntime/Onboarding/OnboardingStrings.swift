import Foundation
import VersaillesCore
import VersaillesPlatform

/// Supported onboarding UI languages.
public enum OnboardingLocale: String, CaseIterable, Hashable, Codable, Sendable {
    case ptBR = "pt-BR"
    case en = "en"
}

/// Short, jargon-free localized strings for the onboarding flow (consumed by the UI layer).
public enum OnboardingStrings: Sendable {
    /// macOS Settings pane name matching the host OS version (per Vauban and Le Nôtre notes).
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

    public static func stepBody(_ step: OnboardingStep, locale: OnboardingLocale) -> String {
        switch (step, locale) {
        case (.welcome, .ptBR):
            return "O Versailles vê a sua tela e age por você. Você interrompe a qualquer hora com Esc×2, voz ou mouse, e ações arriscadas pedem confirmação."
        case (.welcome, .en):
            return "Versailles sees your screen and acts for you. Stop anytime with Esc×2, voice, or mouse, and risky actions always ask for confirmation."
        case (.permissions, .ptBR):
            return "Ative as permissões nos Ajustes do Sistema. O Versailles nunca aprova nada sozinho e revalida quando você volta ao app."
        case (.permissions, .en):
            return "Enable permissions in System Settings. Versailles never approves anything on its own and rechecks when you return to the app."
        case (.voice, .ptBR):
            return "Escolha como transformar sua fala em texto. Você pode pular agora e usar só texto."
        case (.voice, .en):
            return "Choose how to turn your speech into text. You can skip this now and use text only."
        case (.providers, .ptBR):
            return "Adicione uma chave para a decisão (Jev ou Gemini Decision) ou ative o modo local (FastPath). Texto e voz são opcionais: você pode usar um provedor compatível com OpenAI, como o QuebraGalho, com a sua chave."
        case (.providers, .en):
            return "Add a key for Jev 1.16 (default decision) or enable local-only mode (FastPath). Text generators are optional."
        case (.shortcutAndDemo, .ptBR):
            return "Defina o atalho global e faça um teste seguro, como \"abre a Calculadora\"."
        case (.shortcutAndDemo, .en):
            return "Set your global shortcut and run a safe test, like \"open Calculator\"."
        case (.completed, .ptBR):
            return "Configuração concluída. Chame o Versailles pelo atalho quando quiser."
        case (.completed, .en):
            return "Setup complete. Invoke Versailles with your shortcut whenever you're ready."
        }
    }

    public static func primaryActionLabel(_ step: OnboardingStep, locale: OnboardingLocale) -> String {
        switch (step, locale) {
        case (.welcome, .ptBR): return "Começar"
        case (.welcome, .en): return "Get started"
        case (.permissions, .ptBR): return "Continuar"
        case (.permissions, .en): return "Continue"
        case (.voice, .ptBR): return "Salvar voz"
        case (.voice, .en): return "Save voice"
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
        case (.voice, .en): return "Skip for now"
        case (.providers, .ptBR): return "Usar só modo local"
        case (.providers, .en): return "Use local-only mode"
        default: return nil
        }
    }

    public static func permissionTitle(_ permission: Permission, locale: OnboardingLocale) -> String {
        switch (permission, locale) {
        case (.accessibility, .ptBR): return "Acessibilidade"
        case (.accessibility, .en): return "Accessibility"
        case (.screenRecording, .ptBR): return "Gravação de Tela"
        case (.screenRecording, .en): return "Screen Recording"
        case (.inputMonitoring, .ptBR): return "Monitoramento de Entrada"
        case (.inputMonitoring, .en): return "Input Monitoring"
        case (.microphone, .ptBR): return "Microfone"
        case (.microphone, .en): return "Microphone"
        case (.speechRecognition, .ptBR): return "Reconhecimento de Fala"
        case (.speechRecognition, .en): return "Speech Recognition"
        }
    }

    public static func permissionReason(_ permission: Permission, locale: OnboardingLocale) -> String {
        switch (permission, locale) {
        case (.accessibility, .ptBR): return "Lê botões e campos da janela atual e executa cliques seguros."
        case (.accessibility, .en): return "Reads buttons and fields in the active window and performs safe clicks."
        case (.screenRecording, .ptBR): return "Vê a tela quando um comando precisa de contexto visual."
        case (.screenRecording, .en): return "Sees the screen when a command needs visual context."
        case (.inputMonitoring, .ptBR): return "Detecta Esc×2, mouse e teclado para parar na hora."
        case (.inputMonitoring, .en): return "Detects Esc×2, mouse, and keyboard so you can stop immediately."
        case (.microphone, .ptBR): return "Ouve seus comandos de voz quando você aciona o app."
        case (.microphone, .en): return "Listens to your voice commands when you invoke the app."
        case (.speechRecognition, .ptBR): return "Transcreve sua fala no próprio Mac, sem enviar áudio."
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

    public static func openSettingsLabel(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "Abrir Ajustes"
        case .en: return "Open Settings"
        }
    }

    /// Label of the explicit paid Jev check (also exposed by `ProviderConnectionTester`).
    public static func testConnectionWithRealCallLabel(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "Testar com chamada real (pode custar centavos)"
        case .en: return "Test with a real call (may cost a few cents)"
        }
    }

    public static func testConnectionLabel(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "Testar conexão"
        case .en: return "Test connection"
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

    public static func recommendedBadge(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "recomendado"
        case .en: return "recommended"
        }
    }

    public static func speechOptionTitle(_ option: SpeechEngineOption, locale: OnboardingLocale) -> String {
        switch (option, locale) {
        case (.appleSpeech, .ptBR): return "Apple Speech (no Mac)"
        case (.appleSpeech, .en): return "Apple Speech (on-device)"
        case (.parakeetLocal, .ptBR): return "Parakeet local"
        case (.parakeetLocal, .en): return "Parakeet local"
        case (.cloudBYOK, .ptBR): return "Nuvem (sua chave)"
        case (.cloudBYOK, .en): return "Cloud (your key)"
        }
    }

    public static func speechOptionSummary(_ option: SpeechEngineOption, locale: OnboardingLocale) -> String {
        switch (option, locale) {
        case (.appleSpeech, .ptBR):
            return "Funciona direto no macOS 26+, sem chave, sem servidor e sem download."
        case (.appleSpeech, .en):
            return "Built into macOS 26+: no API key, no server, and no download."
        case (.parakeetLocal, .ptBR):
            return "Transcrição local no Neural Engine, sem chave e sem nuvem. O modelo é baixado uma vez e fica neste Mac."
        case (.parakeetLocal, .en):
            return "Local transcription on the Neural Engine, no key and no cloud. The model is downloaded once and stays on this Mac."
        case (.cloudBYOK, .ptBR):
            return "Usa sua própria chave de API compatível com OpenAI."
        case (.cloudBYOK, .en):
            return "Uses your own OpenAI-compatible API key."
        }
    }
}
