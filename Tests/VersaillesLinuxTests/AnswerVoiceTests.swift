import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesLinux

@Suite struct AnswerVoiceTests {
    @Test func aSentenceAtATimeIsSaid() {
        #expect(LinuxAnswerVoice.sentences(of: "Abri a página. Quer que eu leia? São 3.5 GB…\nE só!")
            == ["Abri a página.", "Quer que eu leia?", "São 3.5 GB…", "E só!"])
        #expect(LinuxAnswerVoice.sentences(of: "O Dr. Ana e a Sra. Souza. Pronto.") == ["O Dr. Ana e a Sra. Souza.", "Pronto."])
        #expect(LinuxAnswerVoice.sentences(of: " … \n").isEmpty)
    }

    @Test func thePausesOfTheTextStay() {
        let clauses = PiperVoice.clauses(of: "Pronto, a janela – a azul – ficou; (e agora)?")
        #expect(clauses == ["Pronto,", "a janela,", "a azul,", "ficou;", "(e agora)?"])
        #expect(PiperVoice.phrase("a\nb\n\n(en)c(pt-br)\nd\ne\n", clauses: clauses) == "a, b, c, d; e?")
        #expect(PiperVoice.phrase(" doutor\nana \nveio\n", clauses: ["O Dr. Ana,", "veio."]) == "doutor ana veio.")
    }

    @Test func everySoundHasItsNumberAndAPauseBesideIt() {
        let map: [String: [Int64]] = ["a": [14], "ɪ": [74], "aɪ": [161], "̃": [141], "v": [34], ".": [10]]
        #expect(PiperVoice.numbers(of: "vaɪ.", in: map) == [1, 0, 34, 0, 161, 0, 10, 0, 2])
        #expect(PiperVoice.numbers(of: "vã#", in: map) == [1, 0, 34, 0, 14, 0, 141, 0, 2], "what it does not know is left out")
    }

    @Test(arguments: ["pt-BR", "es-ES"]) func whatItCannotSayTheSystemSays(_ locale: String) async throws {
        let voice = LinuxAnswerVoice(folder: URL(fileURLWithPath: "/nonexistent/versailles"))
        var bytes = 0
        for try await sound in voice.synthesize("Pronto. Sim.", voice: nil, locale: locale) { bytes += sound.data.count }
        #expect(bytes > 10_000)
    }

    /// Downloads for real, about 170 MB: `VERSAILLES_VOICE_DOWNLOAD_TEST=<folder>`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_VOICE_DOWNLOAD_TEST"] != nil)) func downloadsAndSpeaks() async throws {
        let base = try #require(ProcessInfo.processInfo.environment["VERSAILLES_VOICE_DOWNLOAD_TEST"]), settings = "voz-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: settings) }
        let models = WindowsVoiceModels(root: URL(fileURLWithPath: base).appendingPathComponent("José São"), settings: settings, models: [.answers])
        await models.perform(.download(WindowsVoiceModel.answers.id))
        await models.job?.value
        #expect(await models.phase == .idle)
        let folder = try #require(models.inUse.flatMap(models.folder(of:)))
        for (language, text) in [("pt", "Abri a página, e pronto."), ("en", "I opened the page.")] {
            let sound = try #require(PiperVoice(language, in: folder)?.say(text))
            #expect(sound.format.sampleRate == 22_050 && sound.data.count > 40_000)
        }
    }
}
