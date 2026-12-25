import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// What the Voice page remembers.
struct VoicePageState {
    /// The download or removal of a voice, as last heard of.
    var phase = WindowsVoiceModels.Phase.idle
    /// Models that failed to load and should be downloaded again.
    var damaged: Set<String> = []
    /// The voice over the internet as it is saved, and what was refused about it.
    var online: ConfiguredProvider?, refused: (model: String?, why: String)?
    var leftWordsOut = false
}

/// Voice: how it hears, and if it speaks.
extension WindowsSettings {
    func takeVoice(_ id: String, _ value: String) async -> Taken {
        let on = value == "1"
        switch id {
        case "speech.enabled": await changeSpeech(on: on)
        case "speech.model": await changeSpeech(model: value)
        case "speech.language":
            guard let language = SpeechLanguage(rawValue: value) else { return .quiet }
            defaults.set(language.rawValue, forKey: SpeechLanguage.defaultsKey)
            _ = outside.sessionPartsChanged()
        case "followUp.enabled": defaults.set(on, forKey: WakeSettings.followUpEnabledKey)
        case "followUp.seconds": Int(value).map { defaults.set(WakeSettings(followUpSeconds: $0).followUpSeconds, forKey: WakeSettings.followUpSecondsKey) }
        case "sound.lowers": defaults.set(on, forKey: ListeningVolume.enabledKey)
        case "words": keep(words: value)
        case "replies.silent":
            defaults.set(on, forKey: WindowsSessionAssembly.silentModeDefaultsKey)
            await outside.setSilent(on)
        case let id where id.hasPrefix("voice."):
            guard let command = WindowsVoiceModels.Command(String(id.dropFirst("voice.".count))) else { return .quiet }
            await voice.connect(changed: outside.sessionPartsChanged, moved: { [turns] in turns.yield { await $0.lookAtVoice() } })
            await voice.perform(command)
            hearing.phase = await voice.phase
            hearing.damaged = await voice.damaged
        default: return .elsewhere
        }
        return .shown
    }

    func closeVoice() { (hearing.refused, hearing.leftWordsOut) = (nil, false) }

    func readVoice() async {
        await voice.connect(changed: outside.sessionPartsChanged, moved: { [turns] in turns.yield { await $0.lookAtVoice() } })
        hearing.phase = await voice.phase
        hearing.damaged = await voice.damaged
    }

    private func lookAtVoice() async {
        hearing.phase = await voice.phase
        hearing.damaged = await voice.damaged
        showChanges()
    }

    /// There is where to send the sound to.
    private var canHearOnline: Bool { hearing.online?.baseURL != nil || lender.map(WindowsProviderForm.lends) ?? false }

    private func changeSpeech(on: Bool? = nil, model: String? = nil) async {
        guard canHearOnline, let before = try? store.load() else { return }
        do {
            try store.save(WindowsProviderForm.speech(on: on, model: model, in: before))
            hearing.refused = nil
            _ = outside.sessionPartsChanged()
        } catch {
            hearing.refused = (model, error is WindowsProviderForm.Problem ? badModel : notSaved)
        }
        await readProvider()
    }

    private func keep(words typed: String) {
        let entries = typed.split { $0 == "," || $0.isNewline }.map { PersonalWords.cleaned(String($0)) }, words = PersonalWords(entries)
        words.save(in: defaults)
        hearing.leftWordsOut = !Set(entries.filter { PersonalWords.problem(with: $0) != .noLetter }.map(PersonalWords.key))
            .isSubset(of: words.words.map(PersonalWords.key))
        _ = outside.sessionPartsChanged()
    }

    var voicePage: [SettingsLine] {
        let wake = WakeSettings.load(from: defaults)
        var lines: [SettingsLine] = [.page(.voice, title: text("Voz", "Voice")), .group(text("Voz neste computador", "Voice on this computer"))]
        lines += modelLines(hearing.phase, damaged: hearing.damaged) + [.group(text("Voz pela internet", "Voice over the internet"))] + speechLines
        lines += [
            .group(text("Enquanto você fala", "While you speak")),
            .row(SpeechLanguage.settingTitle(preferredLanguages: languages)),
            .list("speech.language", value: SpeechLanguage.current(in: defaults).rawValue, width: 200,
                  SpeechLanguage.allCases.map { .init(value: $0.rawValue, title: $0.title(preferredLanguages: languages)) }),
            .row(text("Continuar ouvindo depois do pedido", "Keep listening after a request"),
                 text("Fale de novo sem usar o atalho.", "Speak again without using the shortcut.")),
            .list("followUp.seconds", value: String(wake.followUpSeconds), width: 140,
                  Set([15, 30, 60, 120, 300, wake.followUpSeconds]).sorted().map { .init(value: String($0), title: time($0)) }),
            .toggle("followUp.enabled", wake.followUpEnabled),
            .row(text("Abaixar o som enquanto você fala", "Lower the sound while you speak"),
                 text("Ajuda o Versailles a ouvir você com música.", "Helps Versailles hear you over music.")),
            .toggle("sound.lowers", ListeningVolume.rule(defaults: defaults)()),
            .row(text("Palavras que você usa", "Words you use"),
                 text("Nomes que ele escreve errado, separados por vírgula. Só valem na voz pela internet.",
                      "Names it misspells, separated by commas. Only the voice over the internet uses them.")),
            .text("words", value: PersonalWords.load(from: defaults).words.joined(separator: ", "), width: 260, hint: ""),
        ]
        if hearing.leftWordsOut {
            lines += [.row(""), .status(.bad, text("Nem todas entraram: são até \(PersonalWords.maximumCount) palavras, de até \(PersonalWords.maximumLength) letras.",
                                                   "Some were left out: up to \(PersonalWords.maximumCount) words, of up to \(PersonalWords.maximumLength) letters."))]
        }
        return lines + [
            .group(text("Respostas", "Replies")),
            .row(text("Modo silencioso", "Silent mode"), text("Desativa as respostas faladas.", "Turns off spoken replies.")),
            .toggle("replies.silent", defaults.bool(forKey: WindowsSessionAssembly.silentModeDefaultsKey)),
        ]
    }

    private func time(_ seconds: Int) -> String {
        switch seconds {
        case 60: text("1 minuto", "1 minute")
        case let seconds where seconds.isMultiple(of: 60): text("\(seconds / 60) minutos", "\(seconds / 60) minutes")
        default: text("\(seconds) segundos", "\(seconds) seconds")
        }
    }

    /// One download or removal at a time: until it ends, the other models only go in and out of use.
    func modelLines(_ phase: WindowsVoiceModels.Phase, damaged: Set<String> = []) -> [SettingsLine] {
        voice.models.flatMap { model -> [SettingsLine] in
            let speed = model == .fluidPro ? text("Mais preciso, mais lento.", "More accurate, slower.") : text("Rápido.", "Fast.")
            let size = "\(model.downloadBytes / 1_000_000) MB"
            if case .downloading(model.id, let percent) = phase {
                return [.row(model.name, "\(speed) \(text("Baixando \(percent)% de \(size).", "Downloading \(percent)% of \(size)."))"), .progress(percent),
                        .button("voice.cancel", text("Cancelar", "Cancel"))]
            }
            var lines: [SettingsLine] = [.row(model.name, "\(speed) \(size). \(text("O áudio não sai deste computador.", "The audio does not leave this computer."))")]
            if phase == .removing(model.id) { return lines + [.status(.plain, text("Removendo…", "Removing…"))] }
            let isDamaged = damaged.contains(model.id) || phase == .failed(model.id, .damaged)
            if case .failed(model.id, let failure) = phase {
                lines.append(.status(.bad, failure.text(preferredLanguages: languages)))
            } else if isDamaged {
                lines.append(.status(.bad, WindowsVoiceModels.Failure.damaged.text(preferredLanguages: languages)))
            }
            let isFree = phase.model == nil
            guard voice.isInstalled(model) else {
                return isFree ? lines + [.button("voice.get:\(model.id)", text("Baixar", "Download"))] : lines
            }
            if isDamaged {
                return isFree ? lines + [.button("voice.get:\(model.id)", text("Baixar de novo", "Download again")),
                                         .button("voice.remove:\(model.id)", text("Remover", "Remove"))] : lines
            }
            if voice.inUse == model {
                lines += [.status(.ok, text("Em uso", "In use")), .button("voice.off", text("Não usar", "Do not use"))]
            } else {
                lines.append(.button("voice.use:\(model.id)", text("Usar", "Use")))
            }
            return isFree ? lines + [.button("voice.remove:\(model.id)", text("Remover", "Remove"))] : lines
        }
    }

    private var speechLines: [SettingsLine] {
        let title = text("Usar seu provedor como reserva", "Use your provider as a reserve")
        guard canHearOnline else {
            return [.row(title, lender == nil
                ? text("Salve antes um provedor, na seção Provedores.", "Save a provider first, in the Providers section.")
                : text("O Versailles não sabe mandar áudio para o seu provedor.", "Versailles does not know how to send audio to your provider."))]
        }
        return [
            .row(title, text("Quando não há modelo neste computador, ou ele falha. O áudio é enviado ao provedor.",
                             "When there is no model on this computer, or it fails. The audio is sent to the provider.")),
            .text("speech.model", value: hearing.refused?.model ?? hearing.online?.model ?? "", width: 150, hint: WindowsProviderForm.speechModel),
            .toggle("speech.enabled", hearing.online?.enabled ?? false),
        ] + (hearing.refused.map { [.row(""), .status(.bad, $0.why)] } ?? [])
    }
}
