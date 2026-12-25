import Foundation
import Testing
@testable import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
#if os(Windows)
@testable import VersaillesWindows
#else
@testable import VersaillesLinux
#endif

// What each system calls the same: its keys, its bin, its name.
#if os(Windows)
private let (keyC, keyF9, keyF10) = (67, 120, 121), notOfHere = ["System Settings", "Trash"], systemName = "Windows", keeper = "Windows"
private let downloads = (parakeet: 692, fluid: 822), version = (OSVersion(major: 10, minor: 0, patch: 26_100), "Windows 11")
#else
private let (keyC, keyF9, keyF10) = (99, 65478, 65479), notOfHere = ["Windows"], systemName = "sistema", keeper = "chaveiro do sistema"
private let downloads = (parakeet: 679, fluid: 809), version = (OSVersion(major: 26, minor: 4, patch: 0), "Ubuntu 26.04")
#endif

/// What the pages asked of the rest of the app, in order.
final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    func note(_ what: String) { lock.withLock { all.append(what) } }
    func take() -> [String] { lock.withLock { defer { all = [] }; return all } }
}

extension UserDefaults {
    /// What the next opening of the app finds.
    static func written(_ suite: String) throws -> [String: Any] {
        #if os(Windows)
        let folder = try #require(ProcessInfo.processInfo.environment["LOCALAPPDATA"])
        #else
        let folder = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"] ?? NSHomeDirectory() + "/.config"
        #endif
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: folder).appendingPathComponent(suite + ".plist")) else { return [:] }
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }
}

/// Settings that save apart from the person's, with a provider that always answers.
struct Bench {
    let suite = "ajustes-\(UUID().uuidString)"
    let asked = Asked()
    let store: ConfigurationStore
    let secrets: any SecretStore
    let voice: WindowsVoiceModels, answers: WindowsVoiceModels
    let settings: WindowsSettings
    var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

    init(languages: [String] = ["pt-BR"], saved: [ConfiguredProvider]? = nil, secrets: any SecretStore = InMemorySecretStore(),
         voices: [WindowsVoiceModel] = WindowsVoiceModel.all, answers: [WindowsVoiceModel] = [], _ change: (inout WindowsSettings.Outside) -> Void = { _ in }) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json"))
        self.secrets = secrets
        voice = WindowsVoiceModels(root: folder.appendingPathComponent("voz", isDirectory: true), settings: suite, models: voices)
        self.answers = WindowsVoiceModels(root: voice.root, settings: suite, models: answers, key: WindowsVoiceModels.answerChoiceKey)
        if let saved { try store.save(ProvidersConfiguration(providers: saved)) }
        var outside = WindowsSettings.Outside(test: { ProviderConnectionReport(providerID: $0.id, isSuccess: true, messagePtBR: "Funciona") })
        outside.open = { [asked] description, section in asked.note("open \(section?.rawValue ?? "-") \(description.contains("\nnote\tBoas-vindas"))") }
        outside.setTheme = { [asked] in asked.note("theme \($0.rawValue)") }
        outside.sessionPartsChanged = { [asked] in
            asked.note("session")
            return Task {}
        }
        outside.setSilent = { [asked] in asked.note("silent \($0)") }
        outside.voiceSettingsChanged = { [asked] in asked.note("voice") }
        change(&outside)
        settings = WindowsSettings(store: store, secrets: secrets, voice: voice, answers: self.answers, outside: outside, settings: suite, languages: languages)
    }

    func end() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: store.fileURL.deletingLastPathComponent())
    }

    func take(_ changes: String...) async { for change in changes { await settings.take(change) } }

    /// What is beside "Salvar e testar".
    var status: SettingsLine? { get async { await settings.lines.first { if case .status = $0 { true } else { false } } } }
    func key(_ name: String) async throws -> String? { try await secrets.secret(for: SecretRef(name: name))?.reveal() }
    var saysAKeyIsSaved: Bool {
        get async { await settings.lines.contains(.secret("provider.key", typed: false, hint: "Chave salva. Deixe em branco para manter.")) }
    }
    /// The recognizer the app would find.
    var speech: ConfiguredProvider? { (try? store.load()).flatMap(WindowsProviderForm.speech) }
}

private extension SettingsLine {
    var id: String? {
        switch self {
        case let .toggle(id, _), let .option(id, _, _, _, _, _, _, _), let .list(id, _, _, _), let .text(id, _, _, _), let .secret(id, _, _),
             let .button(id, _, _), let .recorder(id, _, _): id
        default: nil
        }
    }

    /// What the person could change it to.
    var another: String? {
        switch self {
        case let .toggle(_, on): on ? "0" : "1"
        case let .option(_, value, on, _, _, _, _, _): on ? nil : value
        case let .list(_, value, _, choices): choices.first { $0.value != value }?.value
        case .text: "Exemplo"
        default: nil
        }
    }
}

@Suite struct WindowsSettingsTests {
    @Test(arguments: ["pt-BR", "en-US"]) func theSectionsAreTheOnesOfTheMacWithTheTextsOfWindows(_ language: String) async throws {
        let bench = try Bench(languages: [language])
        defer { bench.end() }
        let lines = await bench.settings.lines
        #expect(lines.compactMap { if case let .page(section, _, _) = $0 { section } else { nil } } == SettingsSection.allCases)
        let texts = SettingsLine.encode(lines).replacingOccurrences(of: "Português", with: "")
        for word in ["Mac", "Cmd", "Safari", "Finder", "Ajustes", "app Senhas"] + notOfHere { #expect(!texts.contains(word), "\(word)") }
        #expect(texts.contains { "ãçéêíóõú".contains($0) } == (language == "pt-BR"), "a text is in one language only")
    }

    /// What the app reads, by the control that changes it. A new control has to come in here.
    private static let read: [String: @Sendable (Bench) -> String] = {
        var read: [String: @Sendable (Bench) -> String] = [
            "speech.enabled": { $0.speech?.enabled == true ? "1" : "0" },
            "speech.model": { $0.speech?.model ?? "" },
            "speech.language": { SpeechLanguage.current(in: $0.defaults).rawValue },
            "followUp.enabled": { WakeSettings.load(from: $0.defaults).followUpEnabled ? "1" : "0" },
            "followUp.seconds": { String(WakeSettings.load(from: $0.defaults).followUpSeconds) },
            "sound.lowers": { ListeningVolume.rule(defaults: $0.defaults)() ? "1" : "0" },
            "words": { PersonalWords.load(from: $0.defaults).words.joined(separator: ", ") },
            "replies.silent": { $0.defaults.bool(forKey: WindowsSessionAssembly.silentModeDefaultsKey) ? "1" : "0" },
            "typing": { TypingSettings.load(from: $0.defaults).mode.rawValue },
            "visibility": { ActionVisibilitySettings.load(from: $0.defaults).visibility.rawValue },
            "theme": { PillThemeSettings.load(from: $0.defaults).theme.rawValue },
            "privacy.history": { PrivacySettings.isUsingBrowserHistory(in: $0.defaults) ? "1" : "0" },
        ]
        for category in ConfirmationCategory.allCases {
            read["confirm.\(category.rawValue)"] = { UserDefaultsConfirmationPreferencesStore(defaults: $0.defaults).load().asks(before: category) ? "1" : "0" }
        }
        read["confirm.withoutShortcut"] = { UserDefaultsConfirmationPreferencesStore(defaults: $0.defaults).load().asksWithoutShortcut ? "1" : "0" }
        return read
    }()

    /// The provider has a button, and tests of its own.
    @Test func eachControlChangesWhatTheAppReadsAndNothingElse() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        // One that was used before: the first time there is a model to save too.
        await bench.take("speech.enabled\t1", "speech.enabled\t0")
        var changed: Set<String> = []
        for line in await bench.settings.lines {
            guard let id = line.id, !id.hasPrefix("provider."), let value = line.another else { continue }
            changed.insert(id)
            let (before, had) = (await bench.settings.lines, Self.read.mapValues { $0(bench) })
            await bench.settings.take("\(id)\t\(value)")
            let (after, has) = (await bench.settings.lines, Self.read.mapValues { $0(bench) })
            #expect(has == had.merging([id: value]) { $1 }, "\(id)")
            // Asked about every time, there is nothing left to choose for what is said without the shortcut.
            if id == "confirm.sendOrPublish" {
                #expect(after.count == before.count - 2 && !after.contains { $0.id == "confirm.withoutShortcut" })
                continue
            }
            #expect(before.count == after.count && zip(before, after).allSatisfy { $0 == $1 || $0.id == id }, "\(id)")
        }
        #expect(changed == Set(Self.read.keys), "the table has what the window has")
    }

    /// Foundation keeps a change in memory here until it is told to write it: the app opened again as if nothing had been chosen.
    @Test func whatWasChosenIsThereTheNextTimeTheAppOpens() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.take("theme\tdark", "typing\tpaste")
        #expect(try UserDefaults.written(bench.suite)[PillThemeSettings.themeKey] as? String == "dark")
        #expect(try UserDefaults.written(bench.suite)[TypingSettings.typingModeKey] as? String == "paste")
    }

    /// The volume to give back after a crash is worth nothing in the memory of the app that crashed.
    @Test func theVolumeToGiveBackIsWrittenBeforeItIsLowered() throws {
        let bench = try Bench()
        defer { bench.end() }
        let record = ListeningVolume.Record.kept(in: bench.defaults)
        record.save(["saída": .init(before: 0.8, put: 0.16, moving: true)])
        #expect(try UserDefaults.written(bench.suite)[ListeningVolume.Record.key] != nil)
        record.save([:])
        #expect(try UserDefaults.written(bench.suite)[ListeningVolume.Record.key] == nil)
    }

    @Test func restoringPutsTheQuestionsBack() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let factory = await bench.settings.lines
        await bench.settings.take("confirm.payOrBuy\t1")
        await bench.settings.take("confirm.deletePermanently\t0")
        #expect(await bench.settings.lines != factory)
        await bench.settings.take("confirm.restore\t")
        #expect(await bench.settings.lines == factory)
    }

    @Test func whatTheWindowDoesNotKnowChangesNothing() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let before = await bench.settings.lines
        for change in ["", "typing", "typing\tslow", "theme\tblue", "confirm.everything\t1", "nothing\t1"] { await bench.settings.take(change) }
        #expect(await bench.settings.lines == before)
    }

    @Test func whatThisComputerSaysIsReadWhenTheWindowComesBack() async throws {
        let microphone = Asked()
        let bench = try Bench {
            $0.microphone = { microphone.take().isEmpty ? .granted : .denied }
            $0.computer = { HardwareInfo(chip: "Chip de exemplo", architecture: "x86_64", physicalMemoryBytes: 34_250_000_000, hasNeuralEngine: false,
                                         osName: String(version.1.prefix { $0 != " " }), osVersion: version.0) }
            $0.version = "9.8.7"
        }
        defer { bench.end() }
        #expect(await bench.settings.lines.contains(.status(.plain, "Nenhum microfone encontrado")))
        await bench.settings.show(welcome: false)
        let lines = await bench.settings.lines
        #expect(lines.contains(.status(.ok, "Liberado")))
        #expect(!lines.contains(.status(.plain, "Nenhum microfone encontrado")))
        #expect(lines.contains(.row("Este computador", "Chip de exemplo, 32 GB, \(version.1)")))
        #expect(lines.contains(.row("Versailles", "Versão 9.8.7")))
        #if os(Windows)
        #expect(lines.filter { $0 == .status(.ok, "Liberado") }.count == 2)
        microphone.note("the person blocked it")
        await bench.settings.take("window.activated\t")
        #expect(await bench.settings.lines.contains(.status(.bad, "Bloqueado")))
        #endif
    }

    @Test(arguments: [
        (0.2, "abre a porta", .status(.ok, "Ouvi: “abre a porta”")), (0.2, nil, .status(.ok, "Ouvi você.")),
        (0.001, nil, .status(.bad, "Não ouvi nada. Veja qual microfone está escolhido no sistema, e o volume dele.")),
        (nil, nil, .status(.bad, "Não foi possível testar o microfone.")),
    ] as [(Float?, String?, SettingsLine)])
    func theMicrophoneIsTested(level: Float?, words: String?, answer: SettingsLine) async throws {
        let bench = try Bench {
            $0.microphone = { .granted }
            $0.hearMicrophone = { level.map { ($0, words) } }
        }
        defer { bench.end() }
        #expect(await !bench.settings.lines.contains(.button("permission.hear", "Testar")), "no microphone, nothing to test")
        await bench.settings.show(welcome: false)
        #expect(await bench.settings.lines.contains(.button("permission.hear", "Testar")))
        await bench.take("permission.hear\t")
        await bench.settings.hearing?.value
        let lines = await bench.settings.lines
        #expect(lines.contains(answer) && lines.contains(.button("permission.hear", "Testar")))
        await bench.take("window.closed\t")
        #expect(await !bench.settings.lines.contains(answer))
    }

    @Test func theVersionIsTheOneBesideTheProgram() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versão-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("Versailles.exe")
        #expect(WindowsSettings.installedVersion(beside: program) == nil)
        try Data("9.8.7\r\n".utf8).write(to: folder.appendingPathComponent("version.txt"))
        #expect(WindowsSettings.installedVersion(beside: program) == "9.8.7")
    }

    @Test func theWelcomeIsThereUntilTheWindowCloses() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.settings.take("general.welcome\t")
        await bench.settings.show(welcome: false)
        await bench.settings.take("window.closed\t")
        await bench.settings.show(welcome: false)
        #expect(bench.asked.take() == ["open - false", "open providers true", "open - true", "open - false"])
    }

    @Test func changesAreHeardInTheOrderOfTheClicks() async throws {
        let (updates, update) = AsyncStream<Void>.makeStream()
        let bench = try Bench { $0.update = { _ in update.yield() } }
        defer { bench.end() }
        let clicks = (0..<30).map { PillTheme.allCases[$0 % PillTheme.allCases.count].rawValue }
        for theme in clicks { bench.settings.heard("theme\t\(theme)") }
        var left = clicks.count
        for await _ in updates { left -= 1; if left == 0 { break } }
        #expect(bench.asked.take() == clicks.map { "theme \($0)" })
    }
}

@Suite struct WindowsVoiceSettingsTests {
    @Test func eachModelSaysHowItIsAndWhatCanBeDone() async throws {
        let bench = try Bench()
        defer { bench.end() }
        try bench.voice.pretendToHave(.parakeet)
        func model(_ name: String, _ phase: WindowsVoiceModels.Phase) async -> [SettingsLine] {
            let lines = await bench.settings.modelLines(phase, of: bench.voice), first = lines.firstIndex { if case .row(name, _) = $0 { true } else { false } }!
            return Array(lines[first...].dropFirst().prefix { if case .row = $0 { false } else { true } })
        }
        let get = SettingsLine.button("voice.get:fluid-speech-pro", "Baixar"), used = [SettingsLine.status(.ok, "Em uso"), .button("voice.off", "Não usar")]
        #expect(await model("Parakeet v3", .idle) == used + [.button("voice.remove:parakeet-v3", "Remover")])
        #expect(await model("Fluid Speech Pro", .idle) == [get])
        #expect(await model("Fluid Speech Pro", .downloading("fluid-speech-pro", percent: 42)) == [.progress(42), .button("voice.cancel", "Cancelar")])
        #expect(await model("Parakeet v3", .downloading("fluid-speech-pro", percent: 42)) == used, "one thing at a time")
        #expect(await model("Fluid Speech Pro", .failed("fluid-speech-pro", .space)) == [.status(.bad, "Falta espaço no disco."), get])
        #expect(await model("Parakeet v3", .removing("parakeet-v3")) == [.status(.plain, "Removendo…")])
        await bench.take("voice.off")
        #expect(await model("Parakeet v3", .idle) == [.button("voice.use:parakeet-v3", "Usar"), .button("voice.remove:parakeet-v3", "Remover")])
        #expect(bench.asked.take() == ["session"])
        let lines = await bench.settings.modelLines(.downloading("fluid-speech-pro", percent: 42), of: bench.voice)
        #expect(lines.contains(.row("Fluid Speech Pro", "Mais preciso, mais lento. Baixando 42% de \(downloads.fluid) MB.")))
        #expect(lines.contains(.row("Parakeet v3", "Rápido. \(downloads.parakeet) MB. O áudio não sai deste computador.")))
    }

    @Test func theVoiceOfTheAnswersIsChosenApart() async throws {
        let answers = WindowsVoiceModel(id: "natural", name: "Piper", folderName: "piper", files: [.init(name: "pt.onnx", url: "", bytes: 1_000_000, sha256: "")])
        let bench = try Bench(answers: [answers])
        defer { bench.end() }
        #expect(await bench.settings.lines.contains(.button("answers.get:natural", "Baixar")))
        try bench.voice.pretendToHave(.parakeet)
        try bench.answers.pretendToHave(answers)
        await bench.take("answers.off")
        #expect(bench.answers.inUse == nil && bench.voice.inUse == .parakeet)
        #expect(await bench.settings.lines.contains(.button("answers.use:natural", "Usar")))
        await bench.take("answers.use:natural", "voice.off")
        #expect(bench.answers.inUse == answers && bench.voice.inUse == nil)
        #expect(bench.asked.take() == ["session", "session", "session"], "the next answer is said by it")
    }

    /// What is said to nobody is heard only on this computer, so without a model here there is nothing to turn on.
    @Test func theVoiceThatStaysReadyNeedsAModelOnThisComputer() async throws {
        let bench = try Bench()
        defer { bench.end() }
        func has(_ id: String) async -> Bool { await bench.settings.lines.contains { $0.id == id } }
        await bench.settings.show(welcome: false)
        #expect(await !has("voiceModel.kept"))
        #expect(await !has("wake.enabled"))
        try bench.voice.pretendToHave(.parakeet)
        #expect(await bench.settings.lines.contains(.toggle("voiceModel.kept", false)))
        await bench.take("voiceModel.kept\t1")
        #expect(VoiceModelResidency.keepVoiceModelLoaded(in: bench.defaults))
        #if os(Linux)
        #expect(await bench.settings.lines.contains(.toggle("wake.enabled", false)))
        #expect(await !has("wake.phrases"))
        await bench.take("wake.enabled\t1", "wake.phrases\tVersailles, Ei computador", "wake.sensitivity\tstrict")
        var wake = WakeSettings.load(from: bench.defaults)
        #expect(wake.isActive && wake.phrases == ["Versailles", "Ei computador"] && wake.sensitivity == .strict)
        await bench.take("wake.phrases\t ")
        wake = WakeSettings.load(from: bench.defaults)
        #expect(!wake.phrases.isEmpty, "with none, nothing calls it")
        #expect(bench.asked.take() == ["open - false"] + Array(repeating: "voice", count: 5), "the session goes on")
        #endif
    }

    /// With a request under way, the model it uses takes long to leave. The window goes on.
    @Test func nothingInTheWindowWaitsForAVoiceThatIsLeaving() async throws {
        let (ends, end) = AsyncStream<Void>.makeStream(), (updates, update) = AsyncStream<String>.makeStream()
        let request = Task { for await _ in ends { break } }
        let bench = try Bench { $0.sessionPartsChanged = { request }; $0.update = { update.yield($0) } }
        defer { bench.end() }
        try bench.voice.pretendToHave(.parakeet)
        await bench.take("voice.remove:parakeet-v3", "typing\tpaste")
        #expect(await bench.settings.lines.contains(.status(.plain, "Removendo…")))
        #expect(TypingSettings.load(from: bench.defaults).mode == .paste)
        end.yield()
        for await lines in updates where lines.contains("voice.get:parakeet-v3") { break }
        #expect(!bench.voice.isInstalled(.parakeet))
    }

    @Test func aDownloadThatFailsSaysSoByItself() async throws {
        let (updates, update) = AsyncStream<String>.makeStream()
        let bench = try Bench(voices: [.huge]) { $0.update = { update.yield($0) } }
        defer { bench.end() }
        bench.settings.heard("voice.get:enorme\t")
        for await lines in updates where lines.contains("Falta espaço no disco.") { break }
        #expect(await bench.settings.lines.contains(.button("voice.get:enorme", "Baixar")))
        #expect(bench.asked.take().isEmpty)
    }

    @Test func theVoiceOverTheInternetGoesWithTheProvider() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        #expect(await bench.settings.lines.contains(.text("speech.model", value: "", width: 150, hint: "whisper-1")))
        await bench.take("speech.enabled\t1")
        let first = try #require(bench.speech)
        #expect(first.id.rawValue == "primary-stt" && first.enabled && first.priority == 1 && first.model == "whisper-1")
        #expect(first.baseURL?.absoluteString == "https://api.quebragalho.dev/v1" && first.secretRef?.name == "provider.quebragalho.apiKey")
        await bench.take("speech.model\toutro-exemplo", "provider.type\topenAICompatible", "provider.address\thttps://meu.exemplo/v1", "provider.model\tmodelo-x",
                         "provider.key\tchave-inventada", "provider.save\t")
        let second = try #require(bench.speech)
        #expect(second.enabled && second.model == "outro-exemplo")
        #expect(second.baseURL?.absoluteString == "https://meu.exemplo/v1" && second.secretRef?.name == "provider.openaicompatible.apikey")
        // This one has no address to lend. The voice goes on where it was, and can still be turned off.
        await bench.take("provider.type\tgemini", "provider.model\tgemini-exemplo", "provider.save\t")
        #expect(bench.speech == second)
        await bench.take("speech.enabled\t0")
        #expect(try bench.store.load().providers.map(\.enabled) == [true, false])
        await bench.take("speech.enabled\t1")
        #expect(bench.speech == second)
        #expect(bench.asked.take().filter { $0 == "session" }.count == 6)
    }

    /// The voice stays at the server before when the provider has no address to lend. The key typed now is not for that one.
    @Test func aNewKeyDoesNotGoToTheServerTheVoiceStayedAt() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.take("provider.type\tgemini", "provider.address\thttps://meu.exemplo/v1", "provider.model\tmodelo-x", "provider.key\tdo-meu", "provider.save\t",
                         "speech.enabled\t1")
        let before = try #require(bench.speech)
        #expect(before.baseURL?.host == "meu.exemplo" && before.secretRef?.name == "provider.gemini.apikey")
        await bench.take("provider.address\t", "provider.save\t")
        #expect(bench.speech == before, "the saved key is still the one of that server")
        await bench.take("provider.key\tdo-google", "provider.save\t")
        #expect(bench.speech?.baseURL == before.baseURL && bench.speech?.secretRef == nil)
    }

    @Test(arguments: [
        (nil, "Salve antes um provedor, na seção Provedores."),
        (ConfiguredProvider.claudeCodeSubscription(), "O Versailles não sabe mandar áudio para o seu provedor."),
    ]) func withNowhereToSendTheSoundTheRowSaysWhy(_ provider: ConfiguredProvider?, _ why: String) async throws {
        let bench = try Bench(saved: provider.map { [$0] })
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        #expect(await bench.settings.lines.contains(.row("Usar seu provedor como reserva", why)))
        #expect(await !bench.settings.lines.contains { $0.id?.hasPrefix("speech.e") == true || $0.id == "speech.model" })
        await bench.take("speech.enabled\t1")
        #expect(bench.speech == nil)
    }

    /// Written by hand, with an address and a key of its own.
    @Test func turningItOffStopsEveryRecognizerAndKeepsWhatTheyHave() async throws {
        func mine(_ id: String, on: Bool = true) -> ConfiguredProvider {
            ConfiguredProvider(id: ProviderID(rawValue: id), type: .openAISpeech, capabilities: [.speechToText, .audioInput], priority: 5, enabled: on,
                               baseURL: URL(string: "https://voz.exemplo"), model: "voz-exemplo", secretRef: SecretRef(name: "minha-chave"))
        }
        let speaker = ConfiguredProvider(id: ProviderID(rawValue: "fala"), type: .openAISpeech, capabilities: [.textToSpeech], priority: 5, model: "tts-exemplo")
        let bench = try Bench(saved: [.quebraGalho(), mine("uma"), mine("outra"), speaker])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("speech.enabled\t0")
        #expect(try bench.store.load().providers.map(\.enabled) == [true, false, false, true])
        await bench.take("speech.enabled\t1")
        #expect(try bench.store.load().providers == [.quebraGalho(), mine("uma"), mine("outra", on: false), speaker])
    }

    @Test func aModelNameThatIsNotAcceptedStaysInTheFieldToBeCorrected() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("speech.enabled\t1", "speech.model\tcom espaço")
        let why = SettingsLine.status(.bad, "Esse nome de modelo não é aceito. Use letras, números e . _ : / @ + -, sem espaços.")
        #expect(await bench.settings.lines.contains(.text("speech.model", value: "com espaço", width: 150, hint: "whisper-1")))
        #expect(await bench.settings.lines.contains(why))
        #expect(bench.speech?.model == "whisper-1")
        await bench.take("speech.model\t ")
        #expect(await bench.settings.lines.contains(.text("speech.model", value: "whisper-1", width: 150, hint: "whisper-1")))
        #expect(await !bench.settings.lines.contains(why))
    }

    /// On a Mac the time is any number of seconds.
    @Test func aSavedTimeThatIsNotAChoiceIsOne() async throws {
        let bench = try Bench()
        defer { bench.end() }
        bench.defaults.set(45, forKey: WakeSettings.followUpSecondsKey)
        let list = await bench.settings.lines.first { $0.id == "followUp.seconds" }
        guard case let .list(_, value, _, choices) = list else { Issue.record("no list"); return }
        #expect(value == "45")
        #expect(choices.map(\.title) == ["15 segundos", "30 segundos", "45 segundos", "1 minuto", "2 minutos", "5 minutos"])
        await bench.take("followUp.seconds\t999999", "followUp.seconds\tmuito")
        #expect(WakeSettings.load(from: bench.defaults).followUpSeconds == 300)
    }

    @Test func theWordsAreCleanedAndWhatDoesNotFitIsSaid() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let before = await bench.settings.lines.count
        await bench.take("words\t GitHub ,, Fulana\r\nde Exemplo, github, -")
        #expect(PersonalWords.load(from: bench.defaults).words == ["GitHub", "Fulana", "de Exemplo"])
        #expect(await bench.settings.lines.count == before)
        await bench.take("words\tGitHub, \(String(repeating: "a", count: 61))")
        #expect(PersonalWords.load(from: bench.defaults).words == ["GitHub"])
        #expect(await bench.settings.lines.contains(.status(.bad, "Nem todas entraram: são até 100 palavras, de até 60 letras.")))
        await bench.take("words\t\((0...100).map { "palavra\($0)" }.joined(separator: ","))")
        #expect(PersonalWords.load(from: bench.defaults).words.count == 100)
        #expect(await bench.settings.lines.count == before + 2)
        await bench.take("words\t")
        #expect(PersonalWords.load(from: bench.defaults).isEmpty)
        #expect(await bench.settings.lines.count == before)
    }

    @Test func onlyWhatTheSessionIsBuiltWithBuildsItAgain() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.take("followUp.enabled\t0", "followUp.seconds\t120", "sound.lowers\t0", "replies.silent\t1")
        #expect(bench.asked.take() == ["silent true"])
        await bench.take("speech.language\tenglish", "words\tFulana")
        #expect(bench.asked.take() == ["session", "session"])
    }
}

/// With Ctrl+Shift, which writes nothing on any keyboard.
@Suite struct WindowsShortcutSettingsTests {
    /// Windows, where other programs have the `taken` ones.
    private static func bench(saved: String? = nil, taken: Set<String> = []) throws -> (Bench, Asked) {
        let asked = Asked(), bench = try Bench {
            $0.setShortcut = { shortcut, name in
                asked.note("\(shortcut.text) \(name)")
                return !taken.contains(shortcut.text)
            }
        }
        if let saved { bench.defaults.set(saved, forKey: WindowsShortcut.defaultsKey) }
        return (bench, asked)
    }

    private static func page(_ bench: Bench) async -> (keys: [String]?, problem: String?, canRestore: Bool) {
        let lines = await bench.settings.lines, first = lines.firstIndex { if case .page(.shortcut, _, _) = $0 { true } else { false } }!
        let page = lines[first...].dropFirst().prefix { if case .page = $0 { false } else { true } }
        return (page.lazy.compactMap { if case let .keys(names) = $0 { names } else { nil } }.first,
                page.lazy.compactMap { if case let .status(.bad, why) = $0 { why } else { nil } }.first, page.contains { $0.id == "shortcut.restore" })
    }

    @Test func theAppOpensWithTheSavedOnesInForce() async throws {
        let (bench, asked) = try Self.bench(saved: "6,\(keyF9)")
        defer { bench.end() }
        PillThemeSettings(theme: .dark).save(to: bench.defaults)
        await bench.settings.start()
        #expect(asked.take() == ["6,\(keyF9) Ctrl+Shift+F9"] && bench.asked.take() == ["theme dark"])
        #expect(await Self.page(bench) == (["Ctrl", "Shift", "F9"], nil, true))
    }

    @Test func theFactoryOnesAreForWhoRecordedNone() async throws {
        let (bench, asked) = try Self.bench(taken: ["3,32"])
        defer { bench.end() }
        await bench.settings.start()
        #expect(asked.take() == ["3,32 Ctrl+Alt+Espaço", "6,32 Ctrl+Shift+Espaço"])
        #expect(await Self.page(bench) == (["Ctrl", "Shift", "Espaço"], nil, false))
    }

    @Test func aSavedOneThatAnotherProgramTookIsSaidAndKept() async throws {
        let (bench, _) = try Self.bench(saved: "6,\(keyF9)", taken: ["6,\(keyF9)"])
        defer { bench.end() }
        await bench.settings.start()
        #expect(await Self.page(bench) == (["Ctrl", "Alt", "Espaço"], "Outro programa já usa Ctrl+Shift+F9. Tente outra combinação.", true))
        #expect(bench.defaults.string(forKey: WindowsShortcut.defaultsKey) == "6,\(keyF9)", "for when that program is gone")
        await bench.take("shortcut.restore\t")
        #expect(await Self.page(bench) == (["Ctrl", "Alt", "Espaço"], nil, false))
    }

    @Test func theOneRecordedIsInForceAndSaved() async throws {
        let (bench, asked) = try Self.bench()
        defer { bench.end() }
        await bench.settings.start()
        await bench.take("shortcut.record\t", "shortcut.record\t6,\(keyF9)")
        #expect(asked.take().last == "6,\(keyF9) Ctrl+Shift+F9")
        #expect(await Self.page(bench) == (["Ctrl", "Shift", "F9"], nil, true))
        #expect(bench.defaults.string(forKey: WindowsShortcut.defaultsKey) == "6,\(keyF9)")
        await bench.take("shortcut.record\t3,32")
        #expect(await Self.page(bench) == (["Ctrl", "Alt", "Espaço"], nil, false))
        #expect(bench.defaults.string(forKey: WindowsShortcut.defaultsKey) == nil)
    }

    @Test(arguments: [
        ("2,\(keyC)", "Essa combinação é do \(systemName) ou dos programas. Use duas entre Ctrl, Alt e Shift com outra tecla, ou só uma de F1 a F11."),
        ("6,\(keyF9)", "Outro programa já usa Ctrl+Shift+F9. Tente outra combinação."),
        ("6,0", "Outro programa já usa essa combinação com Ctrl+Shift. Tente outra."),
    ]) func aRefusedOneChangesNothingAndTheReasonIsThereUntilTheNextAnswer(_ pressed: String, _ why: String) async throws {
        let (bench, _) = try Self.bench(taken: ["6,\(keyF9)"])
        defer { bench.end() }
        await bench.settings.start()
        await bench.take("shortcut.record\t\(pressed)")
        #expect(await Self.page(bench) == (["Ctrl", "Alt", "Espaço"], why, false))
        #expect(bench.defaults.string(forKey: WindowsShortcut.defaultsKey) == nil)
        let refused = await bench.settings.lines
        await bench.take("shortcut.record\t")
        #expect(await bench.settings.lines == refused, "with other lines the window makes the page again, and gives up the recording")
        await bench.take("shortcut.record\t5,\(keyF10)")
        #expect(await Self.page(bench) == (["Alt", "Shift", "F10"], nil, true))
    }

    @Test func withoutAnyThePageSaysSo() async throws {
        let (bench, _) = try Self.bench(taken: ["3,32", "6,32"])
        defer { bench.end() }
        await bench.settings.start()
        #expect(await Self.page(bench) == (nil, nil, false))
        #expect(await bench.settings.lines.contains(.row("Nenhum", "Outros programas já usam os de fábrica. Grave um seu.")))
        await bench.take("shortcut.record\t6,\(keyF9)", "shortcut.restore\t")
        #expect(await Self.page(bench) == (["Ctrl", "Shift", "F9"], "Outro programa já usa Ctrl+Alt+Espaço. Tente outra combinação.", true), "the recorded one stays")
    }
}

/// Provedores: nothing changes before the button, and then all of it or nothing.
@Suite struct WindowsProviderSettingsTests {
    @Test func whoNeverChoseOneStartsWithQuebraGalho() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        let lines = await bench.settings.lines
        #expect(lines.contains { if case let .list("provider.type", value, _, _) = $0 { value == "QuebraGalho" } else { false } })
        #expect(lines.contains(.text("provider.model", value: "muse-ember-1.1", width: 318, hint: "Nome do modelo")))
        #expect(lines.contains(.text("provider.address", value: "https://api.quebragalho.dev/v1", width: 318, hint: "Endereço padrão")))
        #expect(lines.contains(.secret("provider.key", typed: false, hint: "")))
        #expect(await bench.status == .status(.plain, ""))
    }

    @Test func nothingIsSavedBeforeTheButtonAndClosingForgetsIt() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let before = await bench.settings.lines
        await bench.take("provider.type\tanthropic", "provider.model\tmodelo-x", "provider.key\tchave-inventada")
        #expect(await bench.status == .status(.plain, "Ainda não salvo"))
        #expect(try bench.store.loadIfPresent() == nil)
        #expect(try await bench.key("provider.anthropic.apikey") == nil)
        #expect(await !SettingsLine.encode(bench.settings.lines).contains("chave-inventada"), "a key is never said back")
        await bench.take("window.closed\t")
        #expect(await bench.settings.lines == before)
        #expect(bench.asked.take().isEmpty)
    }

    @Test(arguments: WindowsProviderForm.kinds.map(\.label)) func eachProviderIsFoundAgainAfterItIsSaved(_ label: String) async throws {
        let bench = try Bench { $0.acceptsClaudeRisk = { true } }
        defer { bench.end() }
        let kind = try #require(WindowsProviderForm.kinds.first { $0.label == label })
        // From another one: the first is there without choosing.
        await bench.take("provider.type\t\(label == "gemini" ? "jev" : "gemini")", "provider.type\t\(label)", "provider.model\tclaude-exemplo", "provider.key\t \nchave-inventada\r\n",
                         "provider.save\t")
        let all = try bench.store.load().providers, entry = try #require(all.first)
        #expect(all.count == 1)
        #expect(entry.id == kind.entry.id && entry.type == kind.entry.type && entry.baseURL == kind.entry.baseURL && entry.priority == kind.entry.priority)
        #expect(entry.model == "claude-exemplo" && entry.secretRef == kind.entry.secretRef)
        if let ref = kind.entry.secretRef { #expect(try await bench.key(ref.name) == "chave-inventada", "without what came around it") }
        #expect(WindowsProviderForm(try bench.store.load()).label == label)
        #expect(bench.asked.take() == ["session"])
        #expect(await !SettingsLine.encode(bench.settings.lines).contains("chave-inventada"))
    }

    @Test func anotherProviderTakesThePlaceOfTheOneBefore() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.take("provider.key\tuma", "provider.decides\t1", "provider.save\t")
        #expect(try bench.store.load().providers.map(\.id.rawValue) == ["quebragalho", "quebragalho-decision"])
        await bench.take("provider.type\tQuebraGalho (Anthropic)", "provider.key\toutra", "provider.save\t")
        let two = try bench.store.load().providers
        #expect(two.map(\.id.rawValue) == ["quebragalho-anthropic", "quebragalho-decision"])
        #expect(two.allSatisfy { $0.secretRef?.name == "provider.quebragalho-anthropic.apiKey" }, "both with the key of now")
        await bench.take("provider.type\tanthropic", "provider.model\tclaude-exemplo", "provider.save\t")
        #expect(try bench.store.load().providers.map(\.id.rawValue) == ["primary"], "this one lends no key to decide")
        #expect(try await bench.key("provider.quebragalho.apiKey") == "uma", "each keeps its key")
    }

    @Test func openCodeIsSpokenToAsItsModelNeedsAndLendsItsKey() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.take("provider.type\tOpenCode", "provider.key\tchave-inventada", "provider.decides\t1", "provider.save\t")
        var all = try bench.store.load().providers
        #expect(all.map(\.id.rawValue) == ["opencode", "opencode-decision"] && all.allSatisfy { $0.openCodePlan == .balance })
        #expect(all[0].type == .anthropic && all[1].secretRef?.name == "provider.opencode.apiKey")
        all[1].model = "jev-exemplo" // chosen by hand
        try bench.store.save(ProvidersConfiguration(providers: all))
        await bench.take("provider.type\tOpenCode (Plano Go)", "provider.model\tgpt-exemplo", "provider.save\t")
        all = try bench.store.load().providers
        #expect(all.map(\.id.rawValue) == ["opencode", "opencode-decision"] && all.allSatisfy { $0.openCodePlan == .go })
        #expect(all[0].type == .openAICompatible && all[0].baseURL?.absoluteString == "https://opencode.ai/inference/go/openai/v1")
        #expect(all[1].model == "jev-exemplo")
        await bench.take("provider.decides\t0", "provider.save\t")
        #expect(try bench.store.load().providers.map(\.id.rawValue) == ["opencode"])
    }

    /// Entries written by hand, or on a Mac.
    @Test func whatTheWindowDoesNotShowStaysAsItIs() async throws {
        let mine = ConfiguredProvider(
            id: ProviderID(rawValue: "minha"), type: .openAICompatible, displayName: "Minha", capabilities: [.textInput, .textGeneration, .streamingOutput], priority: 40,
            baseURL: URL(string: "http://localhost:11434/v1"), model: "local-exemplo", secretRef: SecretRef(name: "minha-chave"),
            limits: ProviderLimits(timeoutSeconds: 120), options: ["localServer": "ollama"])
        let reserve = ConfiguredProvider.anthropic(priority: 10), decides = ConfiguredProvider.openCodeDecision()
        let bench = try Bench(saved: [reserve, mine, decides])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("provider.model\toutro-exemplo", "provider.save\t")
        #expect(try bench.store.load().providers == [reserve, mine.withModel("outro-exemplo"), decides], "the one the app uses first, and only its model")
        await bench.take("provider.type\tQuebraGalho", "provider.save\t")
        let after = try bench.store.load().providers
        #expect(after.map(\.id.rawValue) == [reserve.id.rawValue, "quebragalho", "minha", "opencode-decision"])
        #expect(WindowsProviderForm(try bench.store.load()).label == "QuebraGalho", "the one just chosen is the first the app uses")
    }

    @Test func aProviderTheListDoesNotHaveIsThereWhenItIsTheSavedOne() async throws {
        let bench = try Bench(saved: [.chatGPTSubscription()])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        let lines = await bench.settings.lines
        #expect(lines.contains { if case let .list("provider.type", value, _, choices) = $0 { choices.map(\.value).contains(value) && value == "chatGPTSubscription" } else { false } })
        #expect(!lines.contains { $0.id == "provider.key" || $0.id == "provider.address" })
        await bench.take("provider.type\tQuebraGalho", "provider.type\tchatGPTSubscription")
        #expect(await bench.settings.lines == lines)
    }

    @Test func theirOwnAddressSurvivesAnotherProvider() async throws {
        let bench = try Bench()
        defer { bench.end() }
        func address() async -> String? {
            await bench.settings.lines.lazy.compactMap { if case let .text("provider.address", value, _, _) = $0 { value } else { nil } }.first
        }
        await bench.take("provider.type\tanthropic")
        #expect(await address() == "https://api.anthropic.com")
        await bench.take("provider.address\thttps://meu.exemplo/v1", "provider.type\tOpenCode")
        #expect(await address() == nil)
        await bench.take("provider.type\topenAICompatible")
        #expect(await address() == "https://meu.exemplo/v1")
        await bench.take("provider.address\t", "provider.type\tOpenRouter")
        #expect(await address() == "https://openrouter.ai/api/v1")
    }

    @Test func whatIsSavedForOneProviderDoesNotGoToAnother() async throws {
        let mine = ConfiguredProvider(id: ProviderID(rawValue: "primary"), type: .openAICompatible, capabilities: [.textInput, .textGeneration], priority: 0,
                                      baseURL: URL(string: "https://meu.exemplo/v1"), model: "modelo-x", secretRef: SecretRef(name: "provider.openaicompatible.apikey"))
        let bench = try Bench(saved: [mine])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        let before = await bench.settings.lines
        await bench.take("provider.type\tgemini")
        #expect(await bench.settings.lines.contains(.text("provider.address", value: "", width: 318, hint: "Endereço padrão")))
        #expect(await bench.settings.lines.contains(.text("provider.model", value: "", width: 318, hint: "Nome do modelo")))
        await bench.take("provider.type\topenAICompatible")
        #expect(await bench.settings.lines == before, "back to the saved one, as it was")
    }

    @Test func aSavedKeyDoesNotGoToAnotherServer() async throws {
        let bench = try Bench()
        defer { bench.end() }
        func reference() throws -> String? { try bench.store.load().providers.first?.secretRef?.name }
        await bench.take("provider.type\topenAICompatible", "provider.address\thttps://meu.exemplo/v1", "provider.model\tmodelo-x", "provider.key\tchave-inventada",
                         "provider.save\t", "provider.address\thttps://meu.exemplo/v2")
        #expect(await bench.saysAKeyIsSaved, "only the path is another")
        await bench.take("provider.save\t")
        #expect(try reference() == "provider.openaicompatible.apikey")

        await bench.take("provider.address\thttps://outro.exemplo/v1")
        #expect(await !bench.saysAKeyIsSaved)
        await bench.take("provider.save\t")
        #expect(try reference() == nil)
        #expect(await !bench.saysAKeyIsSaved, "nor once it is saved")

        await bench.take("provider.address\thttps://meu.exemplo/v1")
        #expect(await bench.saysAKeyIsSaved, "the server it was typed for")
        await bench.take("provider.save\t")
        #expect(try reference() == "provider.openaicompatible.apikey")

        // Through another provider the address comes back as the one of the factory, which the key is not for.
        await bench.take("provider.type\tQuebraGalho", "provider.save\t", "provider.type\topenAICompatible")
        #expect(await !bench.saysAKeyIsSaved)
    }

    /// The window before this one kept no note of the server a key was typed for.
    @Test func aKeyFromBeforeIsUsedOnlyWhereTheListSaysItGoes() async throws {
        let secrets = InMemorySecretStore()
        for name in ["provider.quebragalho.apiKey", "provider.openaicompatible.apikey"] { try await secrets.setSecret(Secret("de-antes"), for: SecretRef(name: name)) }
        let bench = try Bench(saved: [.quebraGalho()], secrets: secrets)
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        #expect(await bench.saysAKeyIsSaved)
        await bench.take("provider.type\topenAICompatible")
        #expect(await !bench.saysAKeyIsSaved, "it may be of a server that is no longer in the list")
        await bench.take("provider.model\tmodelo-x", "provider.key\tchave-inventada", "provider.save\t", "provider.type\tQuebraGalho")
        #expect(await bench.saysAKeyIsSaved, "its server was in the list when the window opened")
    }

    /// One that only decides goes beside a text provider written by hand, and the page stays with that one.
    @Test func theServerOfAKeyIsKnownEvenWhenThePageShowsAnotherProvider() async throws {
        let mine = ConfiguredProvider(id: ProviderID(rawValue: "minha"), type: .openAICompatible, capabilities: [.textInput, .textGeneration], priority: 40,
                                      baseURL: URL(string: "http://localhost:11434/v1"), model: "local-exemplo")
        let bench = try Bench(saved: [mine])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("provider.type\tjev", "provider.model\tjev-exemplo", "provider.key\tchave-inventada", "provider.save\t",
                         "provider.type\tanthropic", "provider.model\tclaude-exemplo", "provider.save\t", "provider.type\tjev")
        #expect(await bench.saysAKeyIsSaved)
    }

    /// A service may also be reached through a server of the person's own. The key of that one is not for the service.
    @Test func theKeyOfAnotherServerDoesNotDecideAtTheService() async throws {
        let bench = try Bench()
        defer { bench.end() }
        func servers() throws -> [String?] { try bench.store.load().providers.map(\.baseURL?.host) }
        func canDecide() async -> Bool { await bench.settings.lines.contains { $0.id == "provider.decides" } }
        await bench.take("provider.key\tdo-servico", "provider.decides\t1", "provider.save\t")
        #expect(try servers() == ["api.quebragalho.dev", "api.quebragalho.dev"])
        await bench.take("provider.address\thttps://meu.exemplo/v1", "provider.key\tchave-inventada")
        #expect(await !canDecide())
        await bench.take("provider.save\t")
        #expect(try servers() == ["meu.exemplo"])
        await bench.take("provider.address\t")
        #expect(await canDecide(), "the address of the factory is the service")
    }

    /// Entries written by hand can read the same key at two servers.
    @Test func aNewKeyLeavesWhoHasThatNameAtAnotherServerWithoutOne() async throws {
        let name = SecretRef(name: "minha-chave")
        func mine(_ id: String, _ address: String, priority: Int) -> ConfiguredProvider {
            ConfiguredProvider(id: ProviderID(rawValue: id), type: .openAICompatible, capabilities: [.textInput, .textGeneration], priority: priority,
                               baseURL: URL(string: address), model: "modelo-x", secretRef: name)
        }
        let first = mine("uma", "https://meu.exemplo/v1", priority: 9), same = mine("duas", "https://meu.exemplo/v2", priority: 5)
        var other = mine("outra", "https://outro.exemplo/v1", priority: 1)
        let bench = try Bench(saved: [first, same, other])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("provider.model\tmodelo-y", "provider.save\t")
        #expect(try bench.store.load().providers == [first.withModel("modelo-y"), same, other], "the key is still the same")
        await bench.take("provider.key\tchave-inventada", "provider.save\t")
        other.secretRef = nil
        #expect(try bench.store.load().providers == [first.withModel("modelo-y"), same, other])
    }

    /// OpenCode has no field for the address, but one typed for another provider waits for its return.
    @Test func anAddressOutOfSightDoesNotHideASavedKey() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.take("provider.address\thttps://meu.exemplo/v1", "provider.type\tOpenCode", "provider.key\tchave-inventada", "provider.save\t",
                         "provider.type\tQuebraGalho", "provider.address\thttps://meu.exemplo/v1", "provider.type\tOpenCode")
        #expect(await bench.saysAKeyIsSaved)
        await bench.take("provider.type\tanthropic", "provider.address\t", "provider.model\tclaude-exemplo", "provider.save\t", "provider.type\tOpenCode")
        #expect(await bench.saysAKeyIsSaved, "it was typed for OpenCode, whatever the hidden address said")
    }

    @Test(arguments: [
        ("provider.model\t ", "Escolha ou digite o modelo antes de salvar."),
        ("provider.model\tcom espaço", "Esse nome de modelo não é aceito. Use letras, números e . _ : / @ + -, sem espaços."),
        ("provider.address\t", "Endereço não aceito. Use https://, sem espaços. http:// só vale para este computador."),
        ("provider.address\thttp://192.168.0.10/v1", "Endereço não aceito. Use https://, sem espaços. http:// só vale para este computador."),
        ("provider.address\thttps://um exemplo/v1", "Endereço não aceito. Use https://, sem espaços. http:// só vale para este computador."),
        ("provider.address\tapi.exemplo.com", "Endereço não aceito. Use https://, sem espaços. http:// só vale para este computador."),
    ]) func whatCannotBeUsedIsSaidAndNothingIsSaved(_ change: String, _ why: String) async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.take("provider.type\topenAICompatible", "provider.model\tmodelo-x", "provider.key\tchave-inventada", change, "provider.save\t")
        #expect(await bench.status == .status(.bad, why))
        #expect(try bench.store.loadIfPresent() == nil)
        #expect(try await bench.key("provider.openaicompatible.apikey") == nil)
        #expect(bench.asked.take().isEmpty)
        await bench.take("provider.model\tmodelo-y")
        #expect(await bench.status == .status(.plain, "Ainda não salvo"), "until it is corrected")
    }

    @Test func aBlankKeyKeepsTheSavedOne() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.take("provider.key\tchave-inventada", "provider.save\t")
        #expect(await bench.saysAKeyIsSaved)
        await bench.take("provider.model\toutro", "provider.save\t")
        #expect(try await bench.key("provider.quebragalho.apiKey") == "chave-inventada")
        #expect(try bench.store.load().providers.first?.secretRef?.name == "provider.quebragalho.apiKey")
        await bench.take("provider.type\tanthropic")
        #expect(await bench.settings.lines.contains(.secret("provider.key", typed: false, hint: "")), "the other one has none")
    }

    @Test func refusingTheRiskSavesNothing() async throws {
        let bench = try Bench { $0.acceptsClaudeRisk = { false } }
        defer { bench.end() }
        await bench.take("provider.type\tClaude (assinatura)", "provider.save\t")
        #expect(await bench.status == .status(.bad, "Sem aceitar o risco, nada foi salvo."))
        #expect(try bench.store.loadIfPresent() == nil)
    }

    private struct FullSecretStore: SecretStore {
        func secret(for ref: SecretRef) async throws -> Secret? { nil }
        func setSecret(_ secret: Secret, for ref: SecretRef) async throws { throw VersaillesError.system(operation: "exemplo", code: 1) }
        func removeSecret(for ref: SecretRef) async throws {}
    }

    @Test func aKeyThatWindowsDoesNotKeepUndoesTheRest() async throws {
        let before = [ConfiguredProvider.quebraGalho(model: "modelo-x")]
        let bench = try Bench(saved: before, secrets: FullSecretStore())
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("provider.model\toutro", "provider.key\tchave-inventada", "provider.save\t")
        #expect(await bench.status == .status(.bad, "O \(keeper) não guardou a chave, e nada foi alterado."))
        #expect(try bench.store.load().providers == before)
        #expect(!bench.asked.take().contains("session"))
    }

    @Test func whatCannotBeReadIsNotWrittenOver() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let broken = Data("{ \"version\": 1, \"providers\": [ nada".utf8)
        try broken.write(to: bench.store.fileURL)
        await bench.settings.show(welcome: false)
        await bench.take("provider.key\tchave-inventada", "provider.save\t")
        guard case let .status(.bad, why) = await bench.status else { Issue.record("says nothing"); return }
        #expect(why.contains("providers.json") && why.hasPrefix("Não deu para ler"))
        #expect(try Data(contentsOf: bench.store.fileURL) == broken)
        #expect(try await bench.key("provider.quebragalho.apiKey") == nil)
    }

    /// A provider that answers when told to.
    private final class SlowProvider: Sendable {
        let (asked, ask) = AsyncStream<String>.makeStream()
        let (answers, answer) = AsyncStream<Bool>.makeStream()
        func test(_ entry: ConfiguredProvider) async -> ProviderConnectionReport {
            ask.yield(entry.model)
            var works = false
            for await answer in answers { works = answer; break }
            return ProviderConnectionReport(providerID: entry.id, isSuccess: works, messagePtBR: works ? "Funciona" : "Não funciona")
        }
        func isAsked() async -> String? { for await model in asked { return model }; return nil }
    }

    @Test func theAnswerOfTheTestComesByItselfAndUndoesNothing() async throws {
        let provider = SlowProvider(), shown = Asked()
        let bench = try Bench { $0.test = { await provider.test($0) }; $0.update = { shown.note($0) } }
        defer { bench.end() }
        await bench.take("provider.model\tmodelo-x", "provider.save\t")
        #expect(await bench.status == .status(.plain, "Testando…"))
        #expect(await provider.isAsked() == "modelo-x")
        await bench.take("provider.save\t") // a second click, while it waits
        let test = await bench.settings.test
        provider.answer.yield(false)
        await test?.value
        #expect(shown.take().last?.contains("Não funciona") == true)
        #expect(try bench.store.load().providers.first?.model == "modelo-x")
        #expect(bench.asked.take() == ["session"], "saved and tested once")
    }

    @Test(arguments: ["provider.model\toutro", "window.closed\t"]) func anAnswerAboutWhatIsGoneIsNotShown(_ change: String) async throws {
        let provider = SlowProvider(), shown = Asked()
        let bench = try Bench { $0.test = { await provider.test($0) }; $0.update = { shown.note($0) } }
        defer { bench.end() }
        await bench.take("provider.save\t")
        _ = await provider.isAsked()
        let test = await bench.settings.test
        await bench.take(change)
        provider.answer.yield(true)
        await test?.value
        #expect(!shown.take().contains { $0.contains("unciona") })
        #expect(await bench.settings.test == nil)
    }
}

@Suite struct SessionPartsTests {
    /// Every building of the session reads the provider's key once.
    private actor CountingSecretStore: SecretStore {
        private(set) var reads = 0
        func secret(for ref: SecretRef) async throws -> Secret? { reads += 1; return Secret("chave-inventada") }
        func setSecret(_ secret: Secret, for ref: SecretRef) async throws {}
        func removeSecret(for ref: SecretRef) async throws {}
    }

    @Test func changesInARowBuildTheSessionAgainTogether() async throws {
        let bench = try Bench(saved: [.quebraGalho()]), secrets = CountingSecretStore()
        defer { bench.end() }
        let assembly = WindowsSessionAssembly(secrets: secrets, configurationStore: bench.store)
        assembly.voiceModels = bench.voice
        await assembly.start()
        let once = await secrets.reads
        #expect(once > 0)
        for change in (0..<6).map({ _ in assembly.sessionPartsChanged() }) { await change.value }
        // The first may already be at it when the others come.
        #expect(await [2, 3].contains(secrets.reads / once))
        await assembly.sessionPartsChanged().value
        #expect(await [3, 4].contains(secrets.reads / once), "and a later one does it again")
        await assembly.stop()
    }

    /// The shortcut pressed as soon as the app opens: the bar has to open listening, and the session comes meanwhile.
    @Test func aRecognizerIsKnownBeforeTheFirstSession() throws {
        let hears = try Bench(saved: [.openAISpeechToText(enabled: true)]), writes = try Bench(saved: [.quebraGalho()])
        defer { hears.end(); writes.end() }
        #expect(WindowsSessionAssembly(secrets: hears.secrets, configurationStore: hears.store).hearsSpeech)
        let assembly = WindowsSessionAssembly(secrets: writes.secrets, configurationStore: writes.store)
        #expect(assembly.hearsSpeech == (assembly.voiceModels.inUse != nil), "a voice downloaded on this computer counts too")
    }

    /// A request typed as soon as the app opens: with two sessions, the voice being pressed is not the one that listens.
    @Test func whoCallsWhileTheSessionIsBuiltWaitsForTheSameOne() async throws {
        let bench = try Bench(saved: [.quebraGalho()]), secrets = CountingSecretStore()
        defer { bench.end() }
        let assembly = WindowsSessionAssembly(secrets: secrets, configurationStore: bench.store)
        assembly.voiceModels = bench.voice
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<3 { group.addTask { await assembly.start() } }
        }
        let together = await secrets.reads
        await assembly.sessionPartsChanged().value
        #expect(await secrets.reads == together * 2, "the three were one building, as this one")
        await assembly.stop()
    }
}
