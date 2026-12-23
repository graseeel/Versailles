import Foundation
import Testing
@testable import VersaillesWindows

@Suite struct WindowsVoiceModelsTests {
    /// A folder and settings of its own, with the given models in place (empty files).
    private static func models(installed: [WindowsVoiceModel] = [], choice: String? = nil) throws -> (WindowsVoiceModels, URL) {
        let name = "voz-\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        if let choice { try #require(UserDefaults(suiteName: name)).set(choice, forKey: WindowsVoiceModels.choiceKey) }
        let models = WindowsVoiceModels(root: root, settings: name)
        for model in installed {
            let folder = try #require(models.folder(of: model))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in model.files.map(\.name) + WindowsVoiceModel.engineParts.keys {
                try Data().write(to: folder.appendingPathComponent(file))
            }
        }
        return (models, root)
    }

    @Test func nothingDownloadedIsNoVoice() throws {
        let (models, _) = try Self.models(choice: "parakeet-v3")
        #expect(models.inUse == nil)
    }

    @Test func theChosenModelIsUsedAndAnotherOneHereWhenItIsGone() throws {
        let both = [WindowsVoiceModel.parakeet, .fluidPro]
        #expect(try Self.models(installed: both, choice: "fluid-speech-pro").0.inUse == .fluidPro)
        #expect(try Self.models(installed: both).0.inUse == .parakeet)
        #expect(try Self.models(installed: [.fluidPro], choice: "parakeet-v3").0.inUse == .fluidPro)
        #expect(try Self.models(installed: both, choice: WindowsVoiceModels.off).0.inUse == nil)
    }

    @Test func aModelWithoutItsLastFileIsNotInstalled() throws {
        let (models, _) = try Self.models(installed: [.parakeet])
        try FileManager.default.removeItem(at: #require(models.folder(of: .parakeet)).appendingPathComponent("encoder.int8.onnx"))
        #expect(!models.isInstalled(.parakeet))
    }

    @Test func removingTheOneInUseGoesToTheOther() async throws {
        let (models, root) = try Self.models(installed: [.parakeet, .fluidPro], choice: "parakeet-v3")
        defer { try? FileManager.default.removeItem(at: root) }
        await models.perform(.remove("parakeet-v3"))
        #expect(!FileManager.default.fileExists(atPath: try #require(models.folder(of: .parakeet)).path))
        #expect(models.inUse == .fluidPro)
        await models.perform(.remove("fluid-speech-pro"))
        #expect(models.inUse == nil)
    }

    @Test func theMenuSaysWhatCanBeDone() {
        let all = WindowsVoiceModel.all
        let empty = WindowsVoiceModels.menu(models: all, installed: [], inUse: nil, phase: .idle)
        #expect(empty.status == "Nenhum modelo baixado")
        #expect(empty.menu.contains("\tget:parakeet-v3\tBaixar Parakeet v3") && !empty.menu.contains("remove:"))

        let one = WindowsVoiceModels.menu(models: all, installed: ["parakeet-v3"], inUse: "parakeet-v3", phase: .downloading("fluid-speech-pro", percent: 42))
        #expect(one.status == "Baixando: 42%")
        #expect(one.menu.contains("c\tuse:parakeet-v3\t") && one.menu.contains("\tcancel\t") && !one.menu.contains("get:"))
    }

    @Test(arguments: ["use:a", "get:a", "remove:a", "cancel", "off"])
    func everyCommandOfTheMenuIsKnown(_ text: String) { #expect(WindowsVoiceModels.Command(text) != nil) }

    @Test(arguments: ["", "use", "cancel:a", "rm:a"])
    func anythingElseIsNot(_ text: String) { #expect(WindowsVoiceModels.Command(text) == nil) }

    @Test func everyFileIsPinnedAndTheEncoderIsLast() {
        for model in WindowsVoiceModel.all {
            #expect(model.files.last?.name == "encoder.int8.onnx")
            #expect(model.files.allSatisfy { $0.sha256.count == 64 && $0.url.hasPrefix("https://") && !$0.url.contains("/main/") })
        }
    }

    @Test func theHashIsSha256() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("São-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("abc".utf8).write(to: file)
        #expect(WindowsVoiceModels.sha256(file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    /// Downloads for real, about 690 MB each: `VERSAILLES_VOICE_DOWNLOAD_TEST=<folder>`. Puts it under an accented name.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_VOICE_DOWNLOAD_TEST"] != nil), arguments: WindowsVoiceModel.all)
    func downloadsAndLoads(_ model: WindowsVoiceModel) async throws {
        let base = try #require(ProcessInfo.processInfo.environment["VERSAILLES_VOICE_DOWNLOAD_TEST"])
        let models = WindowsVoiceModels(root: URL(fileURLWithPath: base).appendingPathComponent("José São"), settings: "voz-\(UUID().uuidString)")
        let (changes, changed) = AsyncStream<Void>.makeStream()
        await models.connect(changed: { changed.yield() }, show: { status, _ in if !status.hasPrefix("Baixando") { changed.yield() } })
        await models.perform(.download(model.id))
        for await _ in changes { break }
        #expect(models.inUse == model)
        let engine = WindowsParakeet(folder: try #require(models.folder(of: model)))
        #expect(try await engine.words(in: [WindowsParakeetTests.chunk([Int16](repeating: 0, count: 16_000))]).isEmpty)
    }
}
