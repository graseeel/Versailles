import Foundation
import Testing
import VersaillesCore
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
            #expect(model.files.allSatisfy { $0.sha256.count == 64 && $0.url.hasPrefix("https://") && !$0.url.contains("/main/") })
        }
    }

    @Test func theHashIsSha256() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("São-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("abc".utf8).write(to: file)
        #expect(WindowsVoiceModels.sha256(file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func aDamagedModelIsTrackedInPlainWordsAndClearedOnRemoval() async throws {
        let models = try models(installed: [.parakeet], choice: "parakeet-v3")
        let folder = try #require(models.folder(of: .parakeet))
        await models.markDamaged(folder: folder)
        #expect(await models.damaged == ["parakeet-v3"])
        #expect(await models.phase == .failed("parakeet-v3", .damaged))
        let pt = WindowsVoiceModels.Failure.damaged.text(preferredLanguages: ["pt-BR"])
        let en = WindowsVoiceModels.Failure.damaged.text(preferredLanguages: ["en-US"])
        #expect(pt.contains("Não deu para carregar esta voz"))
        #expect(en.contains("Could not load this voice"))
        #expect(!pt.contains("Mac") && !en.contains("Mac") && !pt.contains("C++") && !en.contains("C++"))
        await models.perform(.remove("parakeet-v3"))
        await models.job?.value
        #expect(await models.damaged.isEmpty)
        #expect(await models.phase == .idle)
    }

    @Test func redownloadRemovesTruncatedSwappedAndBadEngineFiles() async throws {
        let contentA = Data("good-model-content".utf8)
        let contentB = Data("swap-model-content".utf8)
        #expect(contentA.count == contentB.count)
        let realSha = try #require(WindowsVoiceModels.sha256(writeTemp(contentA)))
        let model = WindowsVoiceModel(id: "tiny", name: "Tiny", folderName: "tiny", files: [
            .init(name: "good.onnx", url: "https://example.invalid/good", bytes: Int64(contentA.count), sha256: realSha),
            .init(name: "truncated.onnx", url: "https://example.invalid/trunc", bytes: Int64(contentA.count), sha256: realSha),
            .init(name: "swapped.onnx", url: "https://example.invalid/swap", bytes: Int64(contentA.count), sha256: realSha),
        ])
        let models = try models(of: [model])
        let folder = try #require(models.folder(of: model))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try contentA.write(to: folder.appendingPathComponent("good.onnx"))
        try Data("short".utf8).write(to: folder.appendingPathComponent("truncated.onnx"))
        try contentB.write(to: folder.appendingPathComponent("swapped.onnx"))
        try Data("not-a-dll".utf8).write(to: folder.appendingPathComponent("sherpa-onnx-c-api.dll"))

        try await WindowsVoiceModels.removeMismatchedFiles(of: model, in: folder)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("good.onnx").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("truncated.onnx").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("swapped.onnx").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("sherpa-onnx-c-api.dll").path))
    }

    @Test func hasValidFilesRefusesTruncatedAndSwappedBeforeCallingTheEngine() async throws {
        let good = Data("good-model-content".utf8)
        let swapped = Data("swap-model-content".utf8)
        let sha = try #require(WindowsVoiceModels.sha256(writeTemp(good)))
        let model = WindowsVoiceModel(id: "tiny", name: "Tiny", folderName: "tiny", files: [
            .init(name: "tokens.txt", url: "https://example.invalid/tokens", bytes: Int64(good.count), sha256: sha),
        ])
        let models = try models(of: [model])
        let folder = try #require(models.folder(of: model))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Missing engine DLLs must fail verification.
        try good.write(to: folder.appendingPathComponent("tokens.txt"))
        #expect(!WindowsVoiceModels.hasValidFiles(of: model, in: folder))
        // When invoked via WindowsParakeet, verify failure marks failedToLoad and invokes onLoadFailed without touching sherpa-onnx.
        let (failed, fail) = AsyncStream<Void>.makeStream()
        let engine = WindowsParakeet(folder: folder,
                                     verify: { WindowsVoiceModels.hasValidFiles(of: model, in: folder) },
                                     onLoadFailed: { fail.yield() })
        let loaded = await engine.waitUntilLoaded()
        #expect(!loaded && engine.didFailToLoad)
        for await _ in failed { break }
        // Truncated and same-size swapped model files must both fail verification.
        try Data("short".utf8).write(to: folder.appendingPathComponent("tokens.txt"))
        #expect(!WindowsVoiceModels.hasValidFiles(of: model, in: folder))
        try swapped.write(to: folder.appendingPathComponent("tokens.txt"))
        #expect(!WindowsVoiceModels.hasValidFiles(of: model, in: folder))
    }

    private func writeTemp(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sha-\(UUID().uuidString)")
        made.append(url)
        try data.write(to: url)
        return url
    }

    @Test func aMissingOrBrokenLibraryFailsCleanlyWithoutCrashing() async throws {
        let models = try models(installed: [.parakeet], choice: "parakeet-v3")
        let folder = try #require(models.folder(of: .parakeet))
        // Empty placeholder DLL: LoadLibraryExW fails and must return nil without crashing.
        let (failed, fail) = AsyncStream<Void>.makeStream()
        let engine = WindowsParakeet(folder: folder, onLoadFailed: { fail.yield() })
        let loaded = await engine.waitUntilLoaded()
        #expect(!loaded)
        #expect(engine.didFailToLoad)
        for await _ in failed { break }
        await #expect(throws: VersaillesError.self) {
            try await engine.words(in: [WindowsParakeetTests.chunk([Int16](repeating: 0, count: 160))])
        }
    }

    @Test func removalBlocksAndWaitsForAnActiveLoad() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gate-\(UUID().uuidString)", isDirectory: true)
        let key = WindowsParakeet.folderKey(folder)
        #expect(WindowsParakeet.enterLoad(key: key))
        let (waiting, wait) = AsyncStream<Void>.makeStream()
        let (removed, done) = AsyncStream<Void>.makeStream()
        let remover = Task {
            wait.yield()
            await WindowsParakeet.beginRemoval(of: folder)
            done.yield()
        }
        for await _ in waiting { break }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!WindowsParakeet.enterLoad(key: key), "new loads must wait while removal is pending")
        WindowsParakeet.leaveLoad(key: key)
        for await _ in removed { break }
        await remover.value
        #expect(!WindowsParakeet.enterLoad(key: key))
        WindowsParakeet.endRemoval(of: folder)
        #expect(WindowsParakeet.enterLoad(key: key))
        WindowsParakeet.leaveLoad(key: key)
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
