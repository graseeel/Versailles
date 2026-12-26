import CWinNative
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

/// Removing a voice: what it takes away are hundreds of MB.
@Suite struct WindowsVoiceRemovalTests {
    private static let asks: [SettingsLine] = [
        .row(""), .status(.plain, "Remover o modelo Parakeet v3 deste computador? Para usar de novo, será preciso baixar 692 MB."),
        .button("voice.remove:parakeet-v3", "Remover modelo"), .button("voice.keep", "Cancelar"),
    ]

    private static func isAsking(_ bench: Bench) async -> Bool {
        let page = await bench.settings.voicePage
        return page.indices.contains { page[$0...].starts(with: asks) }
    }

    @Test func aVoiceGoesOnlyAfterTheAnswer() async throws {
        let bench = try Bench()
        defer { bench.end() }
        try bench.voice.pretendToHave(.parakeet)
        await bench.take("voice.off", "voice.ask:parakeet-v3")
        #expect(await Self.isAsking(bench) && bench.voice.isInstalled(.parakeet))
        await bench.take("voice.keep")
        #expect(await !Self.isAsking(bench) && bench.voice.isInstalled(.parakeet))
        await bench.take("voice.ask:parakeet-v3", "voice.remove:parakeet-v3")
        await bench.voice.job?.value
        #expect(await !Self.isAsking(bench) && !bench.voice.isInstalled(.parakeet))
    }

    /// It is the one the person chose, but no request can use it: there is no "Não usar" to click first.
    @Test func aDamagedVoiceIsAskedAboutToo() async throws {
        let bench = try Bench()
        defer { bench.end() }
        try bench.voice.pretendToHave(.parakeet)
        await bench.take("voice.use:parakeet-v3")
        await bench.voice.markDamaged("parakeet-v3")
        await bench.settings.show()
        #expect(await bench.settings.modelLines(bench.voice.phase, damaged: bench.voice.damaged).prefix(5) == [
            .row("Parakeet v3", "Rápido. 692 MB. O áudio não sai deste computador."),
            .button("voice.ask:parakeet-v3", "Remover"), .button("voice.get:parakeet-v3", "Baixar de novo"),
            .row(""), .status(.bad, "Não deu para carregar esta voz. Os arquivos podem estar estragados."),
        ])
        await bench.take("voice.remove:parakeet-v3")
        #expect(bench.voice.isInstalled(.parakeet))
        await bench.take("voice.ask:parakeet-v3")
        #expect(await Self.isAsking(bench) && bench.voice.isInstalled(.parakeet))
        await bench.take("voice.remove:parakeet-v3")
        await bench.voice.job?.value
        #expect(!bench.voice.isInstalled(.parakeet) && bench.voice.inUse == nil)
    }

    /// The answer counts for the question that is on the page, and for no other.
    @Test(arguments: [
        ["voice.off", "voice.remove:parakeet-v3"],
        ["voice.off", "voice.ask:fluid-speech-pro", "voice.remove:parakeet-v3"],
        ["voice.off", "voice.ask:parakeet-v3", "voice.keep", "voice.remove:parakeet-v3"],
        ["voice.off", "voice.ask:parakeet-v3", "voice.use:parakeet-v3", "voice.remove:parakeet-v3"],
        ["voice.off", "voice.ask:parakeet-v3", "window.closed", "voice.remove:parakeet-v3"],
        ["voice.ask:parakeet-v3", "voice.remove:parakeet-v3"],
    ]) func nothingElseTakesAVoiceAway(_ clicks: [String]) async throws {
        let bench = try Bench()
        defer { bench.end() }
        for model in WindowsVoiceModel.all { try bench.voice.pretendToHave(model) }
        for click in clicks { await bench.take(click) }
        await bench.voice.job?.value
        #expect(WindowsVoiceModel.all.allSatisfy(bench.voice.isInstalled))
    }

    /// "Cancelar" is the last of its row while a voice is downloaded. What comes to its place at the end must not take it away.
    @Test(arguments: [true, false]) func whereCancelWasNothingRemoves(_ inUse: Bool) async throws {
        let bench = try Bench()
        defer { bench.end() }
        try bench.voice.pretendToHave(.parakeet)
        if !inUse { await bench.take("voice.off") }
        func last(_ phase: WindowsVoiceModels.Phase) async -> String? {
            await bench.settings.modelLines(phase).prefix { if case .row("Fluid Speech Pro", _) = $0 { false } else { true } }.compactMap(\.id).last
        }
        #expect(await last(.downloading("parakeet-v3", percent: 99)) == "voice.cancel")
        #expect(await last(.idle) == (inUse ? "voice.off" : "voice.use:parakeet-v3"))
    }

    @Test func theCreditOpensTheLicense() async throws {
        let opened = Asked(), bench = try Bench { $0.openPage = { opened.note($0.absoluteString) } }
        defer { bench.end() }
        let page = await bench.settings.voicePage, credit = try #require(page.firstIndex { $0.id == "voice.credit" })
        guard case let .row(_, who) = page[credit - 1] else { Issue.record("no words"); return }
        for name in ["NVIDIA", "sherpa-onnx", "FluidVoice"] { #expect(who.contains(name)) }
        await bench.take("voice.credit")
        #expect(opened.take() == ["https://creativecommons.org/licenses/by/4.0/"])
    }
}

/// It begins silent, as on the Mac. The first versions here began speaking.
@Suite struct WindowsSilentRepliesTests {
    /// What each name had saved, if there was a provider, and how it is from then on.
    private static let beginnings: [(Bool?, Bool?, Bool, Bool)] = [
        (nil, nil, false, true), (nil, nil, true, false), // someone new, and someone who heard it speak until now
        (nil, true, true, true), (nil, false, false, false),
        (true, false, true, true), (false, true, false, false),
    ]

    @Test(arguments: beginnings) func whoAlreadyUsesItGoesOnAsBefore(_ now: Bool?, _ older: Bool?, _ uses: Bool, _ isSilent: Bool) async throws {
        let bench = try Bench(saved: uses ? [.quebraGalho()] : nil)
        defer { bench.end() }
        if let now { bench.defaults.set(now, forKey: SilentReplies.key) }
        if let older { bench.defaults.set(older, forKey: SilentReplies.olderKey) }
        let before = SilentReplies.isOn(in: bench.defaults)
        await bench.settings.start()
        #expect(SilentReplies.isOn(in: bench.defaults) == isSilent)
        #expect(await bench.settings.voicePage.contains(.toggle("replies.silent", isSilent)))
        #expect(bench.asked.take().filter { $0.hasPrefix("silent") } == (before == isSilent ? [] : ["silent \(isSilent)"]), "the session was already put together")
    }

    /// With a provider saved later, someone who began silent looks like someone from before.
    @Test func theBeginningIsDecidedOnce() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.settings.start()
        try bench.store.save(ProvidersConfiguration(providers: [.quebraGalho()]))
        await bench.settings.start()
        #expect(SilentReplies.isOn(in: bench.defaults))
        #expect(try UserDefaults.written(bench.suite)[SilentReplies.key] as? Bool == true)
    }

    @Test func theNameIsTheOneOfTheMac() { #expect(SilentReplies.key == "Versailles.silent") }
}

@Suite struct WindowsVoiceTroubleTests {
    private static let online = ConfiguredProvider(
        id: ProviderID(rawValue: "primary-stt"), type: .openAISpeech, displayName: "Um provedor", capabilities: [.speechToText, .audioInput], priority: 1,
        model: "voz-exemplo", secretRef: SecretRef(name: "minha-chave"))

    private static func known(hasVoice: Bool = true, online: ConfiguredProvider? = nil, hasItsKey: Bool = false, _ microphone: PermissionStatus = .granted,
                              _ language: String = "pt-BR") -> VoiceTrouble? {
        VoiceTrouble.known(hasVoice: hasVoice, online: online, hasItsKey: hasItsKey, microphone: microphone, languages: [language])
    }

    @Test func theFirstThingToFixIsSaid() {
        #expect(Self.known() == nil && Self.known(.notDetermined) == nil)
        #expect(Self.known(.denied) == VoiceTrouble("Falta a permissão de microfone. Ative em Configurações do Windows › Privacidade e segurança › Microfone.", isTheMicrophone: true))
        #expect(Self.known(.unknown) == VoiceTrouble("Nenhum microfone encontrado. Conecte um e tente de novo.", isTheMicrophone: true))
        // Without a voice, the microphone comes later.
        #expect(Self.known(hasVoice: false, .denied) == VoiceTrouble("Nenhuma voz escolhida. Escolha uma em Configurações."))
        #expect(Self.known(hasVoice: false, online: Self.online) == VoiceTrouble("Falta a chave do provedor Um provedor. Adicione em Configurações › Provedores."))
        #expect(Self.known(hasVoice: false, online: Self.online, hasItsKey: true) == VoiceTrouble("Não foi possível preparar a escuta. Tente de novo."))
        var off = Self.online
        off.enabled = false
        #expect(Self.known(hasVoice: false, online: off) == Self.known(hasVoice: false))
    }

    @Test(arguments: ["pt-BR", "en-US"]) func itSpeaksOfWindows(_ language: String) {
        let all = [Self.known(.denied, language), Self.known(.restricted, language), Self.known(.unknown, language), Self.known(hasVoice: false, .granted, language),
                   Self.known(hasVoice: false, online: Self.online, .granted, language), Self.known(hasVoice: false, online: Self.online, hasItsKey: true, .granted, language)]
        for trouble in all {
            let why = trouble?.why ?? ""
            #expect(!why.isEmpty && MacWords.found(in: why).isEmpty, "\(why)")
        }
    }

    /// The pill is gone in seconds.
    @Test func settingsSaysItAgainAtTheTopOfThePageAndOpensThere() async throws {
        let last = LastVoiceTrouble(), bench = try Bench { $0.voiceTrouble = { last.trouble }; $0.microphone = { .denied } }
        defer { bench.end() }
        let before = await bench.settings.voicePage
        last.keep(VoiceTrouble("Um motivo", isTheMicrophone: true))
        await bench.settings.show()
        let says: [SettingsLine] = [.group("Da última vez, a voz não funcionou"), .row(""), .status(.bad, "Um motivo"), .button("permission.microphone", "Abrir no Windows")]
        #expect(await bench.settings.voicePage == [before[0]] + says + before.dropFirst())
        await bench.settings.show()
        last.keep(VoiceTrouble("Outro motivo"))
        await bench.settings.show(section: .providers)
        await bench.settings.show()
        last.forget()
        await bench.settings.show()
        #expect(await bench.settings.voicePage == before)
        #expect(bench.asked.take() == ["open voice false", "open - false", "open providers false", "open voice false", "open - false"], "once for each, and never instead of what was asked for")
    }

    @Test func whatCameLaterIsNotTakenForTheOneBefore() {
        let last = LastVoiceTrouble(), first = last.keep(VoiceTrouble("Um motivo"))
        #expect(last.isStill(first))
        let second = last.keep(VoiceTrouble("Um motivo"))
        #expect(!last.isStill(first) && last.isStill(second))
        last.forget()
        #expect(!last.isStill(second) && last.trouble == nil)
    }
}

/// Among the tests of the windows: the real Settings needs the window host, and two of them at once take the whole program down.
extension WindowsPillTests {
    /// The real parts, on a computer without a microphone, where nothing is opened.
    @Test(.enabled(if: versailles_win_has_microphone() == 0), .timeLimit(.minutes(2))) func whatTheSessionFoundIsInSettingsUntilSomethingChanges() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("motivo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let assembly = WindowsSessionAssembly(secrets: InMemorySecretStore(), configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")), voicesFolder: folderWithNoVoices())
        let host = WindowsUIHost()
        defer { host.stop() }
        let settings = WindowsSettings(assembly: assembly, host: host), before = await settings.voicePage
        await assembly.startListening()
        let trouble = try #require(assembly.lastVoiceTrouble.trouble)
        #expect(await settings.voicePage.contains(.status(.bad, trouble.why)))
        await assembly.sessionPartsChanged().value
        #expect(await settings.voicePage == before)
        await assembly.stop()
    }
}
