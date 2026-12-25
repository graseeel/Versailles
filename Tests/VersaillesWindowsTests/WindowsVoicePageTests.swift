import Foundation
import Testing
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
