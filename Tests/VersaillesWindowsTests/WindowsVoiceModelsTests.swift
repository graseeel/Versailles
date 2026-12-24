import Foundation
import Testing
@testable import VersaillesWindows

extension WindowsVoiceModel {
    /// No disk has room for it, so its download ends before the internet.
    static let huge = WindowsVoiceModel(id: "enorme", name: "Enorme", folderName: "enorme",
                                        files: [File(name: "encoder.int8.onnx", url: "https://example.invalid/enorme", bytes: .max / 4, sha256: "")])
}

extension WindowsVoiceModels {
    /// As if it had been downloaded: empty files under its names.
    nonisolated func pretendToHave(_ model: WindowsVoiceModel) throws {
        let folder = try #require(folder(of: model))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in model.files.map(\.name) + WindowsVoiceModel.engineParts.keys { try Data().write(to: folder.appendingPathComponent(file)) }
    }
}

@Suite struct WindowsVoiceModelsTests {
    /// A folder and settings of its own, with the given models in place.
    private static func models(installed: [WindowsVoiceModel] = [], choice: String? = nil, of all: [WindowsVoiceModel] = WindowsVoiceModel.all) throws -> (WindowsVoiceModels, URL) {
        let name = "voz-\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        if let choice { try #require(UserDefaults(suiteName: name)).set(choice, forKey: WindowsVoiceModels.choiceKey) }
        let models = WindowsVoiceModels(root: root, settings: name, models: all)
        for model in installed { try models.pretendToHave(model) }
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
        await models.job?.value
        #expect(!FileManager.default.fileExists(atPath: try #require(models.folder(of: .parakeet)).path))
        #expect(models.inUse == .fluidPro)
        await models.perform(.remove("fluid-speech-pro"))
        await models.job?.value
        #expect(models.inUse == nil)
    }

    /// The engine reads the files of the model until the request under way ends.
    @Test func aRemovalWaitsForTheRequestAndNothingWaitsForIt() async throws {
        let (models, root) = try Self.models(installed: [.parakeet, .fluidPro], choice: "parakeet-v3")
        defer { try? FileManager.default.removeItem(at: root) }
        let (asks, ask) = AsyncStream<Void>.makeStream(), (ends, end) = AsyncStream<Void>.makeStream()
        let request = Task { for await _ in ends { break } }
        await models.connect(changed: { ask.yield(); return request }, moved: {})
        await models.perform(.remove("parakeet-v3"))
        for await _ in asks { break }
        #expect(models.inUse == .fluidPro && models.isInstalled(.parakeet))
        #expect(await models.phase == .removing("parakeet-v3"))
        await models.perform(.use("parakeet-v3"))
        await models.perform(.cancel)
        #expect(models.inUse == .fluidPro, "one that is going away does not come back into use")
        end.yield()
        await models.job?.value
        #expect(!models.isInstalled(.parakeet))
        #expect(await models.phase == .idle)
    }

    @Test func aModelThatDoesNotFitSaysSo() async throws {
        let (models, root) = try Self.models(of: [.huge])
        defer { try? FileManager.default.removeItem(at: root) }
        await models.perform(.download("enorme"))
        await models.job?.value
        #expect(await models.phase == .failed("enorme", .space))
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
        await models.connect(changed: { changed.yield(); return Task {} }, moved: {})
        await models.perform(.download(model.id))
        await models.job?.value
        #expect(await models.phase == .idle)
        for await _ in changes { break }
        #expect(models.inUse == model)
        let engine = WindowsParakeet(folder: try #require(models.folder(of: model)))
        #expect(try await engine.words(in: [WindowsParakeetTests.chunk([Int16](repeating: 0, count: 16_000))]).isEmpty)
    }
}
