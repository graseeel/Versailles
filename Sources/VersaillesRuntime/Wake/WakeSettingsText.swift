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
            "Por \(seconds) segundos depois de cada pedido, fale de novo sem dizer o nome. Clique no microfone para encerrar antes. "
                + "Uma frase curta dita logo depois, ou uma maior que peça algo ou liste itens, mesmo a outra pessoa, pode ir com a tela ao modelo de texto, que diz se era para o Versailles.",
            "For \(seconds) seconds after each request, speak again without the name. Click the microphone to end it early. "
                + "A short phrase said right after, or a longer one that asks for something or lists items, even to somebody else, may go with the screen to the text model, which tells whether it was for Versailles.",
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

    /// The same in a few words, for the menu: it opens Ajustes › Voz, where the sentence says what to do.
    public static func notListening(
        _ reason: WakeUnavailability, downloading progress: Double? = nil, preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        if let progress {
            return pick("Ainda não estou ouvindo: baixando a voz (\(percent(progress)))",
                        "Not listening yet: downloading the voice (\(percent(progress)))", preferredLanguages)
        }
        return notListeningTitle(preferredLanguages: preferredLanguages) + ": " + missing(reason, preferredLanguages)
    }

    public static func notListeningTitle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Não estou ouvindo", "I’m not listening", preferredLanguages)
    }

    /// Under ``notListeningTitle(preferredLanguages:)``, on the pill.
    public static func notListeningDetail(_ reason: WakeUnavailability, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let missing = missing(reason, preferredLanguages)
        return missing.prefix(1).uppercased() + missing.dropFirst()
            + pick(". Veja em Ajustes › Voz.", ". See Settings › Voice.", preferredLanguages)
    }

    private static func missing(_ reason: WakeUnavailability, _ preferredLanguages: [String]) -> String {
        switch reason {
        case .microphonePermission: pick("falta permitir o microfone", "the microphone is not allowed", preferredLanguages)
        case .speechModelNotInstalled: pick("falta o modelo de voz", "the speech model is missing", preferredLanguages)
        case .languageNotSupported: pick("este Mac não tem voz no seu idioma", "this Mac has no speech for your language", preferredLanguages)
        case .requiresNewerSystem: pick("precisa do macOS 26", "it needs macOS 26", preferredLanguages)
        case .microphoneUnavailable: pick("o microfone não abriu", "the microphone did not open", preferredLanguages)
        case .recognizerFailed: pick("a voz da Apple falhou", "Apple’s speech recognition failed", preferredLanguages)
        }
    }

    // MARK: The speech model on its way

    public static func downloading(_ progress: Double, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Baixando o modelo de voz da Apple · \(percent(progress))", "Downloading Apple’s speech model · \(percent(progress))",
             preferredLanguages)
    }

    public static func downloadProblem(_ problem: WakeDownloadProblem, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch problem {
        case .offline:
            pick("Ainda não posso ouvir: sem internet para baixar o modelo de voz da Apple.",
                 "I can’t listen yet: there is no internet to download Apple’s speech model.", preferredLanguages)
        case .noSpace:
            pick("Ainda não posso ouvir: falta espaço neste Mac para o modelo de voz da Apple.",
                 "I can’t listen yet: this Mac has no space for Apple’s speech model.", preferredLanguages)
        case .failed:
            pick("Ainda não posso ouvir: o modelo de voz da Apple não terminou de baixar.",
                 "I can’t listen yet: Apple’s speech model did not finish downloading.", preferredLanguages)
        }
    }

    public static func tryAgain(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Tentar de novo", "Try Again", preferredLanguages)
    }

    private static func percent(_ progress: Double) -> String {
        "\(progress.isFinite ? Int(min(1, max(0, progress)) * 100) : 0)%"
    }

    // MARK: The test

    public static func testTitle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Testar a voz", "Test your voice", preferredLanguages)
    }

    public static func testButton(isTesting: Bool, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isTesting ? pick("Encerrar", "Stop", preferredLanguages) : pick("Testar", "Test", preferredLanguages)
    }

    /// `name`: the first phrase of the list.
    public static func testHint(isTesting: Bool, name: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isTesting
            ? pick("Diga “\(name), que horas são?”. Nada é executado durante o teste.",
                   "Say “\(name), what time is it?”. Nothing is carried out during the test.", preferredLanguages)
            : pick("Veja se o microfone, as palavras e o nome chegam bem.",
                   "See whether the microphone, the words and the name come through.", preferredLanguages)
    }

    public static func testMicrophone(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Microfone", "Microphone", preferredLanguages)
    }

    public static func testMicrophoneState(isHeard: Bool, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isHeard ? pick("Ouvindo a sua voz", "Hearing your voice", preferredLanguages)
            : pick("Esperando a sua voz", "Waiting for your voice", preferredLanguages)
    }

    public static func testWords(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Palavras", "Words", preferredLanguages)
    }

    public static func testNoWords(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("O que você disser aparece aqui", "What you say appears here", preferredLanguages)
    }

    public static func testName(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Nome", "Name", preferredLanguages)
    }

    public static func testNameState(_ state: WakeVoiceTest.Name, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch state {
        case .waiting: pick("Esperando você chamar", "Waiting for you to call", preferredLanguages)
        case .recognized: pick("Reconheci a chamada", "I recognized the call", preferredLanguages)
        case .missed(let form?): pick("Escrevi “\(form)”", "I wrote “\(form)”", preferredLanguages)
        case .missed(nil): pick("Não reconheci o nome", "I did not recognize the name", preferredLanguages)
        }
    }

    public static func countAs(_ name: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Contar como \(name)", "Count as \(name)", preferredLanguages)
    }

    public static func voiceTooLow(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Sua voz chega baixa. Aumente a entrada em Ajustes do Sistema › Som.",
             "Your voice comes in low. Raise the input in System Settings › Sound.", preferredLanguages)
    }

    public static func noVoiceYet(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Ainda não ouvi sua voz.", "I haven't heard your voice yet.", preferredLanguages)
    }

    public static func noShortcutInTheTest(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Aqui não precisa segurar o atalho.", "No need to hold the shortcut here.", preferredLanguages)
    }

    public static func openSound(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Abrir Som", "Open Sound", preferredLanguages)
    }

    // MARK: The open window

    /// Why words heard in the open window were left alone; nil when there is nothing useful to say.
    public static func setAside(_ reason: WakeSetAsideReason, name: String?, preferredLanguages: [String] = Locale.preferredLanguages) -> String? {
        switch reason {
        case .notARequest: pick("Não entendi como um pedido", "That didn’t sound like a request", preferredLanguages)
        case .soundPlaying: name.map { pick("Com som tocando, diga \($0) antes", "While sound is playing, say \($0) first", preferredLanguages) }
        case .nameNotRecognized, .noWords: nil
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
