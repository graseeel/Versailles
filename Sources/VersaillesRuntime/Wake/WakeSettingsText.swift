import Foundation

/// The words of the "Acionar pela voz" section in Ajustes, in Portuguese and English, chosen
/// by the system language like the rest of the app.
public enum WakeSettingsText {
    public static func title(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Acionar pela voz", "Wake by voice", preferredLanguages)
    }

    public static func toggle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Ouvir quando eu chamar o Versailles", "Listen when I call Versailles", preferredLanguages)
    }

    /// Under the switch. Says the microphone stays on and that nothing leaves the Mac.
    public static func explanation(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick(
            "Diga uma das frases abaixo, como “Versailles, abre o YouTube”, e o Versailles abre no modo de fala. "
                + "Com isto ligado, o microfone fica ligado enquanto o app está aberto (o macOS mostra o ponto laranja). "
                + "Tudo é ouvido e conferido neste Mac: nenhum áudio sai daqui antes de você chamar.",
            "Say one of the phrases below, like “Versailles, open YouTube”, and Versailles opens in speech mode. "
                + "With this on, the microphone stays on while the app is open (macOS shows the orange dot). "
                + "Everything is heard and checked on this Mac: no audio leaves it before you call.",
            preferredLanguages
        )
    }

    public static func phrasesTitle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Frases de ativação", "Wake phrases", preferredLanguages)
    }

    public static func phrasesHint(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick(
            "Só vale no começo da fala: “o time do Versailles” não chama.",
            "Only at the start of what you say: “the Versailles team” does not call it.",
            preferredLanguages
        )
    }

    public static func addPhrase(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Adicionar frase", "Add phrase", preferredLanguages)
    }

    public static func restoreSuggested(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Voltar às sugeridas", "Restore suggested", preferredLanguages)
    }

    public static func followUpToggle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Continuar ouvindo depois do pedido", "Keep listening after a request", preferredLanguages)
    }

    public static func followUpExplanation(seconds: Int, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick(
            "Por \(seconds) segundos depois de cada pedido, fale de novo sem dizer o nome. Clique no microfone para encerrar antes.",
            "For \(seconds) seconds after each request, speak again without the name. Click the microphone to end it early.",
            preferredLanguages
        )
    }

    public static func followUpSeconds(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Tempo (segundos)", "Time (seconds)", preferredLanguages)
    }

    public static func sensitivityTitle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Tolerância com o nome", "Name tolerance", preferredLanguages)
    }

    public static func sensitivity(_ value: WakeSensitivity, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch value {
        case .strict: return pick("Exata", "Exact", preferredLanguages)
        case .balanced: return pick("Normal", "Normal", preferredLanguages)
        case .lenient: return pick("Flexível (pode acordar à toa)", "Flexible (may wake by mistake)", preferredLanguages)
        }
    }

    public static func problem(_ problem: WakePhraseProblem, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch problem {
        case .empty:
            return pick("Escreva uma frase.", "Type a phrase.", preferredLanguages)
        case .tooLong:
            return pick(
                "Use até \(WakeSettings.maximumPhraseLength) caracteres.",
                "Use up to \(WakeSettings.maximumPhraseLength) characters.",
                preferredLanguages
            )
        case .tooManyWords:
            return pick(
                "Use até \(WakeSettings.maximumPhraseWords) palavras.",
                "Use up to \(WakeSettings.maximumPhraseWords) words.",
                preferredLanguages
            )
        case .noNameWord:
            return pick(
                "Inclua um nome com pelo menos \(WakeSettings.minimumNameLetters) letras; só “oi” ou “ok” acordaria à toa.",
                "Include a name of at least \(WakeSettings.minimumNameLetters) letters; just “hey” or “ok” would wake by mistake.",
                preferredLanguages
            )
        case .duplicate:
            return pick("Essa frase já está na lista.", "That phrase is already on the list.", preferredLanguages)
        }
    }

    /// One sentence under the switch when the listening is on and cannot run.
    public static func unavailable(
        _ reason: WakeUnavailability, preferredLanguages: [String] = Locale.preferredLanguages,
        locale: String = WakeSettings.recognizerLocale()
    ) -> String {
        let hearsPortuguese = locale.hasPrefix("pt")
        switch reason {
        case .microphonePermission:
            return pick(
                "Ainda não posso ouvir: libere o microfone para o Versailles em Ajustes do Sistema, Privacidade e Segurança.",
                "I can’t listen yet: allow the microphone for Versailles in System Settings, Privacy & Security.",
                preferredLanguages
            )
        case .speechModelNotInstalled:
            return pick(
                "Ainda não posso ouvir: falta o modelo de voz da Apple em \(hearsPortuguese ? "português" : "inglês").",
                "I can’t listen yet: Apple’s \(hearsPortuguese ? "Portuguese" : "English") speech model is missing.",
                preferredLanguages
            )
        case .languageNotSupported:
            return pick(
                "Não posso ouvir: a voz da Apple não oferece \(hearsPortuguese ? "português" : "inglês") neste Mac.",
                "I can’t listen: Apple’s speech recognition does not offer \(hearsPortuguese ? "Portuguese" : "English") on this Mac.",
                preferredLanguages
            )
        case .requiresNewerSystem:
            return pick(
                "Não posso ouvir: acionar pela voz precisa do macOS 26 ou mais novo.",
                "I can’t listen: wake by voice needs macOS 26 or later.",
                preferredLanguages
            )
        case .microphoneUnavailable:
            return pick(
                "Não estou ouvindo: o microfone não abriu, e vou tentar de novo em instantes.",
                "I’m not listening: the microphone did not open, and I will try again shortly.",
                preferredLanguages
            )
        case .recognizerFailed:
            return pick(
                "Não estou ouvindo: a voz da Apple falhou neste Mac, e vou tentar de novo em instantes.",
                "I’m not listening: Apple’s speech recognition failed on this Mac, and I will try again shortly.",
                preferredLanguages
            )
        }
    }

    /// The open-window indicator: what to do, and that the microphone is open.
    public static func followUpTitle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Pode falar", "Go ahead", preferredLanguages)
    }

    public static func followUpDetail(seconds: Int, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Microfone aberto · \(seconds) s", "Microphone open · \(seconds) s", preferredLanguages)
    }

    /// Spoken/accessibility label of the open-window indicator.
    public static func followUpIndicator(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Microfone aberto. Clique para encerrar.", "Microphone open. Click to end.", preferredLanguages)
    }

    private static func pick(_ portuguese: String, _ english: String, _ preferredLanguages: [String]) -> String {
        WakeSettings.languageCode(preferredLanguages) == "pt" ? portuguese : english
    }
}
