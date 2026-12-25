import CWinNative
import Foundation
import VersaillesCore
import VersaillesRuntime

/// A speech model the person can download and use on this computer. Both run in the same engine and know Portuguese.
struct WindowsVoiceModel: Equatable, Sendable {
    struct File: Equatable, Sendable {
        let name: String
        let url: String
        let bytes: Int64
        let sha256: String
    }

    let id: String
    let name: String
    let folderName: String
    let files: [File]

    var downloadBytes: Int64 { files.reduce(Self.engine.bytes) { $0 + $1.bytes } }

    /// The engine both models run in. It goes beside the model, where `versailles_win_parakeet_load` looks for it.
    static let engine = File(
        name: "engine.tar.bz2",
        url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v1.12.37/sherpa-onnx-v1.12.36-win-x64-shared-MT-Release-no-tts.tar.bz2",
        bytes: 21_252_800, sha256: "8b0cc5f24d10af06b344a3b75b8c282e9b57521dc37ce3c3b306a9bb929aff20")
    static let engineFolder = "sherpa-onnx-v1.12.36-win-x64-shared-MT-Release-no-tts/lib"
    static let engineParts = [
        "sherpa-onnx-c-api.dll": "d349dfe3b1e05cd8fdafa79b990cb1e7c7c3b6b74bb04e5612a2f2132aa85345",
        "onnxruntime.dll": "102e19d55820d7609bb6deb67074a0a6cbfabb6be474b9b3013022b1459b71c7",
    ]

    private static func parakeet(_ name: String, _ bytes: Int64, _ sha256: String) -> File {
        File(name: name, url: "https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/resolve/47ae16ffe8296c615b38407145d645adf5f9e8c0/\(name)",
             bytes: bytes, sha256: sha256)
    }

    private static func fluid(_ remote: String, as name: String? = nil, _ bytes: Int64, _ sha256: String) -> File {
        File(name: name ?? remote, url: "https://huggingface.co/FluidVoice-Labs/fluid-speech-pro-onnx/resolve/fa588e9f87f1b9ad0ca2e2d8f7eaf84dc3803581/\(remote)",
             bytes: bytes, sha256: sha256)
    }

    private static let tokensHash = "d58544679ea4bc6ac563d1f545eb7d474bd6cfa467f0a6e2c1dc1c7d37e3c35d"

    /// The encoder comes last in each: with it there, everything is.
    static let parakeet = WindowsVoiceModel(id: "parakeet-v3", name: "Parakeet v3", folderName: "parakeet-tdt-0.6b-v3", files: [
        parakeet("tokens.txt", 93_939, tokensHash),
        parakeet("joiner.int8.onnx", 6_355_277, "cbd02f3696e9944970111fb439d9c3fd365a80374565f13f2b9c7007d253fc98"),
        parakeet("decoder.int8.onnx", 11_845_274, "0222a86147299d4dee90edf95b6d13827edb42ad8b7c9cf0b2582f030937c0b5"),
        parakeet("encoder.int8.onnx", 653_312_901, "269c3819b33395c9a85b68afa6378d76cb52ccb2f38cb9e657285c23e0a1ebe8"),
    ])

    /// The `.data` names are written inside the `.onnx` files, so those keep theirs.
    static let fluidPro = WindowsVoiceModel(id: "fluid-speech-pro", name: "Fluid Speech Pro", folderName: "fluid-speech-pro", files: [
        fluid("vocab.txt", as: "tokens.txt", 93_939, tokensHash),
        fluid("joiner.int8.onnx.data", 6_564_352, "7473427ab99417fae8cf7025ba11507cb5dcc223194bae2f79064dde0936d0af"),
        fluid("joiner.int8.onnx", 2_754, "c0e995b659ed5e15fc0c38408ee56cd9a03e6d3329f304c32b9d5017c8cdd381"),
        fluid("decoder.int8.onnx.data", 47_251_456, "632c3cbf59d3e52d2f7f4dda3bf8e28c045f7a3bb3dbef0f44529ba63926efaa"),
        fluid("decoder.int8.onnx", 4_797, "0bd3e225124a8a90373e500f62516270fd85fdf42237aa569489b232d21cac08"),
        fluid("encoder-model.int8.onnx.data", 745_971_712, "d2f8bfbb1fa399f207cde85aa3fabee0d67f6730cb31cbf31832c10de69f9c3c"),
        fluid("encoder-model.int8.onnx", as: "encoder.int8.onnx", 955_592, "07ad77459bd3bb165c2c53e978ed1dfd64c6e129b18af2ec5ee38343be1d4451"),
    ])

    static let all = [parakeet, fluidPro]
}

/// The models on this computer, the one in use, and the download or removal under way.
actor WindowsVoiceModels {
    /// One thing at a time. Each names its model.
    enum Phase: Equatable, Sendable {
        case idle
        case downloading(String, percent: Int)
        case removing(String)
        case failed(String, Failure)
    }

    enum Failure: Error { case download, space, engine, removal, damaged }

    enum Command: Equatable {
        case use(String), download(String), remove(String), cancel, off

        init?(_ text: String) {
            let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
            switch (parts.first, parts.count == 2 ? parts[1] : nil) {
            case let ("use", id?): self = .use(id)
            case let ("get", id?): self = .download(id)
            case let ("remove", id?): self = .remove(id)
            case ("cancel", nil): self = .cancel
            case ("off", nil): self = .off
            default: return nil
            }
        }
    }

    static let choiceKey = "Versailles.voiceModel"
    static let off = "off"

    nonisolated let root: URL?
    private nonisolated(unsafe) let defaults: UserDefaults
    nonisolated let models: [WindowsVoiceModel]
    private(set) var phase = Phase.idle
    /// Models whose files failed to load and need to be downloaded again.
    private(set) var damaged: Set<String> = []
    /// The download or the removal, which goes on by itself.
    private(set) var job: Task<Void, Never>?
    private var changed: (@Sendable () -> Task<Void, Never>)?
    /// Until it ends, the session may still hold the model that was put out of use.
    private var lettingGo: Task<Void, Never>?
    private var moved: (@Sendable () -> Void)?

    /// `settings`: a suite of its own instead of the app's, in tests.
    init(root: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Versailles", isDirectory: true),
         settings: String? = nil, models: [WindowsVoiceModel] = WindowsVoiceModel.all) {
        (self.root, self.models) = (root, models)
        defaults = settings.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    /// `changed`: another model, or none, is in use from now on; its task ends when nobody holds the one before.
    /// `moved`: `phase` is another one.
    func connect(changed: @escaping @Sendable () -> Task<Void, Never>, moved: @escaping @Sendable () -> Void) {
        (self.changed, self.moved) = (changed, moved)
    }

    nonisolated func folder(of model: WindowsVoiceModel) -> URL? {
        root?.appendingPathComponent(model.folderName, isDirectory: true)
    }

    nonisolated func isInstalled(_ model: WindowsVoiceModel) -> Bool {
        guard let folder = folder(of: model) else { return false }
        return (model.files.map(\.name) + WindowsVoiceModel.engineParts.keys)
            .allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }

    /// The one the person chose, or the first one here when they chose none that still is.
    nonisolated var inUse: WindowsVoiceModel? {
        let choice = defaults.string(forKey: Self.choiceKey)
        guard choice != Self.off else { return nil }
        let here = models.filter(isInstalled)
        return here.first { $0.id == choice } ?? here.first
    }

    /// Does not wait for the download, nor for the request under way to let go of a model.
    func perform(_ command: Command) {
        switch command {
        case let .use(id):
            guard models.contains(where: { $0.id == id }), phase != .removing(id) else { return }
            choose(id)
        case .off:
            choose(Self.off)
        case let .download(id):
            guard job == nil, let model = models.first(where: { $0.id == id }) else { return }
            phase = .downloading(id, percent: 0)
            job = Task { await self.end(of: model, self.download(model)) }
        case .cancel:
            if case .downloading = phase { job?.cancel() }
        case let .remove(id):
            guard job == nil, let model = models.first(where: { $0.id == id }) else { return }
            phase = .removing(id)
            job = Task { await self.end(of: model, self.remove(model)) }
        }
        moved?()
    }

    private func choose(_ id: String) {
        defaults.set(id, forKey: Self.choiceKey)
        // The download may end long after the window was closed: nothing else would write it.
        defaults.synchronize()
        if case .failed = phase { phase = .idle }
        lettingGo = changed?()
    }

    /// Marks the model in `folder` as unable to load so Settings offers "Download again".
    func markDamaged(folder: URL) {
        let key = WindowsParakeet.folderKey(folder)
        guard let model = models.first(where: { self.folder(of: $0).map(WindowsParakeet.folderKey) == key }) else { return }
        markDamaged(model.id)
    }

    func markDamaged(_ id: String) {
        guard models.contains(where: { $0.id == id }) else { return }
        damaged.insert(id)
        if phase == .idle { phase = .failed(id, .damaged) }
        moved?()
    }

    private func end(of model: WindowsVoiceModel, _ failure: Failure?) {
        if let failure {
            phase = .failed(model.id, failure)
        } else {
            phase = damaged.contains(model.id) ? .failed(model.id, .damaged) : .idle
        }
        job = nil
        moved?()
    }

    private func download(_ model: WindowsVoiceModel) async -> Failure? {
        do {
            try await fetch(model)
            damaged.remove(model.id)
            choose(model.id)
        } catch is CancellationError {
        } catch {
            WindowsTrace.log("voice model \(model.id): \(error)")
            return error as? Failure ?? .download
        }
        return nil
    }

    /// Off first: the engine holds the files it reads. Wait for any load of this folder to finish before deleting files.
    /// Its two libraries stay in memory until the app closes, so they may stay in the folder; without the model they
    /// count for nothing and the next download uses them.
    private func remove(_ model: WindowsVoiceModel) async -> Failure? {
        guard let folder = folder(of: model) else { return nil }
        if inUse == model { choose(models.first { $0 != model && isInstalled($0) }?.id ?? Self.off) }
        await lettingGo?.value
        await WindowsParakeet.beginRemoval(of: folder)
        defer { WindowsParakeet.endRemoval(of: folder) }
        let files = FileManager.default
        for name in model.files.reversed().flatMap({ [$0.name, $0.name + ".part"] }) + WindowsVoiceModel.engineParts.keys + [WindowsVoiceModel.engine.name + ".part"] {
            let url = folder.appendingPathComponent(name)
            for _ in 0..<10 where files.fileExists(atPath: url.path) {
                if (try? files.removeItem(at: url)) != nil || WindowsVoiceModel.engineParts[name] != nil { break }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        if (try? files.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try? files.removeItem(at: folder) }
        guard !isInstalled(model) else { return .removal }
        damaged.remove(model.id)
        return nil
    }

    // MARK: - Download

    /// True when every engine DLL and model file in `folder` exists with the pinned size and SHA-256.
    /// Checked before calling sherpa-onnx because it calls `exit(-1)` on malformed tokens or swapped models.
    static func hasValidFiles(of model: WindowsVoiceModel, in folder: URL) -> Bool {
        let files = FileManager.default
        for (name, sha) in WindowsVoiceModel.engineParts {
            let url = folder.appendingPathComponent(name)
            guard files.fileExists(atPath: url.path), Self.sha256(url) == sha else { return false }
        }
        for file in model.files {
            let url = folder.appendingPathComponent(file.name)
            guard files.fileExists(atPath: url.path),
                  Self.bytes(at: url) == file.bytes,
                  Self.sha256(url) == file.sha256 else { return false }
        }
        return true
    }

    /// Deletes any engine or model file in `folder` whose size or SHA-256 does not match the manifest, so a damaged
    /// model is really downloaded again instead of skipped as "already exists".
    static func removeMismatchedFiles(of model: WindowsVoiceModel, in folder: URL) async throws {
        let files = FileManager.default
        await WindowsParakeet.beginRemoval(of: folder)
        defer { WindowsParakeet.endRemoval(of: folder) }
        for (name, sha) in WindowsVoiceModel.engineParts {
            let url = folder.appendingPathComponent(name)
            if files.fileExists(atPath: url.path), Self.sha256(url) != sha {
                try? files.removeItem(at: url)
            }
        }
        for file in model.files {
            let url = folder.appendingPathComponent(file.name)
            guard files.fileExists(atPath: url.path),
                  Self.bytes(at: url) != file.bytes || Self.sha256(url) != file.sha256 else { continue }
            for _ in 0..<10 where files.fileExists(atPath: url.path) {
                if (try? files.removeItem(at: url)) != nil { break }
                try? await Task.sleep(for: .milliseconds(300))
            }
            if files.fileExists(atPath: url.path) { throw Failure.removal }
        }
    }

    private func fetch(_ model: WindowsVoiceModel) async throws {
        guard let folder = folder(of: model) else { throw Failure.download }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await Self.removeMismatchedFiles(of: model, in: folder)
        var done: Int64 = 0
        let needed = model.downloadBytes - Self.size(of: folder)
        if let free = try? FileManager.default.attributesOfFileSystem(forPath: folder.path)[.systemFreeSize] as? NSNumber,
           free.int64Value < needed + 200_000_000 {
            throw Failure.space
        }
        if !WindowsVoiceModel.engineParts.allSatisfy({ Self.sha256(folder.appendingPathComponent($0)) == $1 }) {
            let packed = try await fetch(WindowsVoiceModel.engine, into: folder, done: done, of: model)
            defer { try? FileManager.default.removeItem(at: packed) }
            let names = WindowsVoiceModel.engineParts.keys.map { "\"\(WindowsVoiceModel.engineFolder)/\($0)\"" }.joined(separator: " ")
            guard try await Self.tool("tar.exe", "-xf \"\(packed.lastPathComponent)\" --strip-components 2 \(names)", in: folder) == 0,
                  WindowsVoiceModel.engineParts.allSatisfy({ Self.sha256(folder.appendingPathComponent($0)) == $1 }) else {
                throw Failure.engine
            }
        }
        done += WindowsVoiceModel.engine.bytes
        for file in model.files {
            let final = folder.appendingPathComponent(file.name)
            if !FileManager.default.fileExists(atPath: final.path) {
                try FileManager.default.moveItem(at: try await fetch(file, into: folder, done: done, of: model), to: final)
            }
            done += file.bytes
        }
    }

    /// The whole file, checked, still under its `.part` name. What an earlier try left goes on from where it stopped.
    private func fetch(_ file: WindowsVoiceModel.File, into folder: URL, done: Int64, of model: WindowsVoiceModel) async throws -> URL {
        let part = folder.appendingPathComponent(file.name + ".part")
        let arguments = "--fail --silent --location --proto =https --proto-redir =https --ssl-revoke-best-effort --connect-timeout 20 "
            + "--speed-limit 1000 --speed-time 60 --continue-at - --output \"\(part.lastPathComponent)\" \"\(file.url)\""
        for attempt in 0..<5 {
            if attempt > 0 { try await Task.sleep(for: .seconds(2)) }
            if Self.bytes(at: part) > file.bytes { try? FileManager.default.removeItem(at: part) }
            if Self.bytes(at: part) < file.bytes {
                _ = try await Self.tool("curl.exe", arguments, in: folder) {
                    await self.progress((done + Self.bytes(at: part)) * 100 / max(1, model.downloadBytes), of: model)
                }
            }
            guard Self.bytes(at: part) == file.bytes else { continue }
            if Self.sha256(part) == file.sha256 { return part }
            try? FileManager.default.removeItem(at: part)
        }
        throw Failure.download
    }

    private func progress(_ percent: Int64, of model: WindowsVoiceModel) {
        let now = Phase.downloading(model.id, percent: Int(min(99, percent)))
        guard now != phase else { return }
        phase = now
        moved?()
    }

    private static func tool(_ program: String, _ arguments: String, in folder: URL, tick: @Sendable () async -> Void = {}) async throws -> Int32 {
        guard let handle = versailles_win_tool_start(program, arguments, folder.path.replacingOccurrences(of: "/", with: "\\")) else {
            WindowsTrace.log("voice model: \(program) did not start")
            throw Failure.download
        }
        defer { versailles_win_tool_end(handle) }
        while true {
            let code = versailles_win_tool_wait(handle, 0)
            if code >= 0 { return code }
            try await Task.sleep(for: .milliseconds(300))
            await tick()
        }
    }

    static func sha256(_ file: URL) -> String? {
        var hex = [CChar](repeating: 0, count: 65)
        return versailles_win_sha256(file.path, &hex) == 1 ? String(decoding: hex.prefix(64).map(UInt8.init(bitPattern:)), as: UTF8.self) : nil
    }

    private static func bytes(at file: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private static func size(of folder: URL) -> Int64 {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .reduce(0) { $0 + bytes(at: folder.appendingPathComponent($1)) }
    }
}

extension WindowsVoiceModels.Phase {
    /// The model being downloaded or removed.
    var model: String? {
        switch self {
        case let .downloading(id, _), let .removing(id): id
        case .idle, .failed: nil
        }
    }
}

extension WindowsVoiceModels.Failure {
    func text(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch self {
        case .download: appText("Não deu para baixar. Veja a internet e tente de novo.", "Could not download. Check the internet and try again.",
                                preferredLanguages: preferredLanguages)
        case .space: appText("Falta espaço no disco.", "There is not enough space on the disk.", preferredLanguages: preferredLanguages)
        case .engine: appText("O motor de voz não abriu. Tente baixar de novo.", "The voice engine did not open. Try the download again.",
                              preferredLanguages: preferredLanguages)
        case .removal: appText("Não deu para remover. Feche o Versailles, abra de novo e tente outra vez.",
                               "Could not remove it. Close Versailles, open it and try again.", preferredLanguages: preferredLanguages)
        case .damaged: appText("Não deu para carregar esta voz. Os arquivos podem estar estragados.",
                               "Could not load this voice. The files may be damaged.", preferredLanguages: preferredLanguages)
        }
    }
}
