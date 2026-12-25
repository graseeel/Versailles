import Foundation
import Testing
#if os(Windows)
@testable import VersaillesWindows
#else
@testable import VersaillesLinux
#endif

extension WindowsVoiceModel {
    /// No disk has room for it, so its download ends before the internet.
    static let huge = WindowsVoiceModel(id: "enorme", name: "Enorme", folderName: "enorme",
                                        files: [File(name: "encoder.int8.onnx", url: "https://example.invalid/enorme", bytes: .max / 4, sha256: "")])
}

extension WindowsVoiceModels {
    /// As if it had been downloaded: empty files under its names.
    nonisolated func pretendToHave(_ model: WindowsVoiceModel) throws {
        let folder = try #require(folder(of: model))
        for file in model.files.map(\.name) + model.packages.flatMap(\.parts.keys) {
            let url = folder.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
    }
}

@Suite final class WindowsVoiceModelsTests {
    private var made: [URL] = []

    deinit {
        for root in made {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: root.lastPathComponent)
        }
    }

    /// A folder and settings of its own, with the given models in place. They go away with the test.
    private func models(installed: [WindowsVoiceModel] = [], choice: String? = nil, of all: [WindowsVoiceModel] = WindowsVoiceModel.all) throws -> WindowsVoiceModels {
        let name = "voz-\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        made.append(root)
        if let choice { try #require(UserDefaults(suiteName: name)).set(choice, forKey: WindowsVoiceModels.choiceKey) }
        let models = WindowsVoiceModels(root: root, settings: name, models: all)
        for model in installed { try models.pretendToHave(model) }
        return models
    }

    @Test func nothingDownloadedIsNoVoice() throws {
        let models = try models(choice: "parakeet-v3")
        #expect(models.inUse == nil)
    }

    @Test func theChosenModelIsUsedAndAnotherOneHereWhenItIsGone() throws {
        let both = [WindowsVoiceModel.parakeet, .fluidPro]
        #expect(try models(installed: both, choice: "fluid-speech-pro").inUse == .fluidPro)
        #expect(try models(installed: both).inUse == .parakeet)
        #expect(try models(installed: [.fluidPro], choice: "parakeet-v3").inUse == .fluidPro)
        #expect(try models(installed: both, choice: WindowsVoiceModels.off).inUse == nil)
    }

    @Test func theChoiceIsThereTheNextTimeTheAppOpens() async throws {
        let models = try models()
        await models.perform(.off)
        #expect(try UserDefaults.written(#require(models.root).lastPathComponent)[WindowsVoiceModels.choiceKey] as? String == WindowsVoiceModels.off)
    }

    @Test func aModelWithoutItsLastFileIsNotInstalled() throws {
        let models = try models(installed: [.parakeet])
        try FileManager.default.removeItem(at: #require(models.folder(of: .parakeet)).appendingPathComponent("encoder.int8.onnx"))
        #expect(!models.isInstalled(.parakeet))
    }

    @Test func removingTheOneInUseGoesToTheOther() async throws {
        let models = try models(installed: [.parakeet, .fluidPro], choice: "parakeet-v3")
        await models.perform(.remove("parakeet-v3"))
        await models.job?.value
        #expect(!FileManager.default.fileExists(atPath: try #require(models.folder(of: .parakeet)).path))
        #expect(models.inUse == .fluidPro)
        await models.perform(.remove("fluid-speech-pro"))
        await models.job?.value
        #expect(models.inUse == nil)
    }

    /// What came inside another file goes too, with its folders.
    @Test func removingLeavesNothing() async throws {
        let part = WindowsVoiceModel.Package(file: .init(name: "a.zip", url: "", bytes: 1, sha256: ""), parts: ["a/b/c": ""], tool: "", arguments: "")
        let model = WindowsVoiceModel(id: "a", name: "A", folderName: "a", files: [], package: part), models = try models(of: [model])
        try models.pretendToHave(model)
        #expect(models.inUse == model)
        await models.perform(.remove("a"))
        await models.job?.value
        #expect(!FileManager.default.fileExists(atPath: try #require(models.folder(of: model)).path))
    }

    /// The engine reads the files of the model until the request under way ends.
    @Test func aRemovalWaitsForTheRequestAndNothingWaitsForIt() async throws {
        let models = try models(installed: [.parakeet, .fluidPro], choice: "parakeet-v3")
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
        let models = try models(of: [.huge])
        await models.perform(.download("enorme"))
        await models.job?.value
        #expect(await models.phase == .failed("enorme", .space))
        #expect(models.inUse == nil)
    }

    @Test(arguments: ["use:a", "get:a", "remove:a", "cancel", "off"])
    func everyCommandOfThePageIsKnown(_ text: String) { #expect(WindowsVoiceModels.Command(text) != nil) }

    @Test(arguments: ["", "use", "cancel:a", "rm:a"])
    func anythingElseIsNot(_ text: String) { #expect(WindowsVoiceModels.Command(text) == nil) }

    @Test func everyFileIsPinnedAndTheEncoderIsLast() {
        for model in WindowsVoiceModel.all {
            #expect(model.files.last?.name == "encoder.int8.onnx")
            #expect(Self.isPinned(model))
        }
        #if os(Linux)
        #expect(Self.isPinned(.answers))
        #endif
    }

    private static func isPinned(_ model: WindowsVoiceModel) -> Bool {
        (model.files + model.packages.map(\.file)).allSatisfy { $0.sha256.count == 64 && $0.url.hasPrefix("https://") && !$0.url.contains("/main/") }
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
        let settings = "voz-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: settings) }
        let models = WindowsVoiceModels(root: URL(fileURLWithPath: base).appendingPathComponent("José São"), settings: settings)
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
