import CWinNative
import Foundation
import VersaillesCore
import VersaillesRuntime

/// A speech model the person can download and use on this computer: one that hears, or the voice of the answers. All run in the
/// same engine.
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
    /// Another file, of which only some parts are kept.
    var package: Package?

    /// Each part, by its place in the folder, with its hash. `tool` takes them out of `file`, still called `.part`.
    struct Package: Equatable, Sendable {
        let file: File
        let parts: [String: String]
        let tool: String, arguments: String
    }

    static let enginePackage = Package(file: engine, parts: engineParts, tool: "tar.exe", arguments: "-xf \"\(engine.name).part\" --strip-components 2 "
        + engineParts.keys.map { "\"\(engineFolder)/\($0)\"" }.joined(separator: " "))
    var packages: [Package] { [Self.enginePackage] + (package.map { [$0] } ?? []) }

    var downloadBytes: Int64 { (packages.map(\.file) + files).reduce(0) { $0 + $1.bytes } }

    /// The engine both models run in. It goes beside the model, where `versailles_win_parakeet_load` looks for it.
    #if os(Windows)
    static let engine = File(
        name: "engine.tar.bz2",
        url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v1.12.37/sherpa-onnx-v1.12.36-win-x64-shared-MT-Release-no-tts.tar.bz2",
        bytes: 21_252_800, sha256: "8b0cc5f24d10af06b344a3b75b8c282e9b57521dc37ce3c3b306a9bb929aff20")
    static let engineFolder = "sherpa-onnx-v1.12.36-win-x64-shared-MT-Release-no-tts/lib"
    static let engineParts = [
        "sherpa-onnx-c-api.dll": "d349dfe3b1e05cd8fdafa79b990cb1e7c7c3b6b74bb04e5612a2f2132aa85345",
        "onnxruntime.dll": "102e19d55820d7609bb6deb67074a0a6cbfabb6be474b9b3013022b1459b71c7",
    ]
    #elseif arch(arm64)
    static let engine = File(
        name: "engine.tar.bz2",
        url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v1.12.37/sherpa-onnx-v1.12.36-linux-aarch64-shared-cpu-lib.tar.bz2",
        bytes: 11_553_512, sha256: "113545d556e294e22349044d87b6e31005422f5df20b06ee2e5826dfb38d7e07")
    static let engineFolder = "sherpa-onnx-v1.12.36-linux-aarch64-shared-cpu-lib/lib"
    static let engineParts = [
        "libsherpa-onnx-c-api.so": "4e6690da7c6ae66073990956a913e0d7ca4773916a24b76b746b8a7c9eaab91d",
        "libonnxruntime.so": "839a983b46b772db920c1568870fa34d8af5830c7df576e20d6d2dffc0990b99",
    ]
    #else
    static let engine = File(
        name: "engine.tar.bz2",
        url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v1.12.37/sherpa-onnx-v1.12.36-linux-x64-shared-no-tts-lib.tar.bz2",
        bytes: 8_313_997, sha256: "d9adecbf1f97583275d388bc705fd6f02c47d0583ab834c6e78f1f2c62b227b1")
    static let engineFolder = "sherpa-onnx-v1.12.36-linux-x64-shared-no-tts-lib/lib"
    static let engineParts = [
        "libsherpa-onnx-c-api.so": "295f7d328ad88f4aa56e3caf363cfdcb5bff4987ac4259fa8e1e5295b1a2ac3e",
        "libonnxruntime.so": "7a6019216c8b6194101291ab8cd1ad9803f087306b10f6f0ef384c52fe879138",
    ]
    #endif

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

    #if os(Linux)
    private static func piper(_ place: String, as name: String, _ bytes: Int64, _ sha256: String) -> File {
        File(name: name, url: "https://huggingface.co/rhasspy/piper-voices/resolve/6f75de497640247e030d7607ac2a5fe335b6f8e9/\(place)",
             bytes: bytes, sha256: sha256)
    }

    /// The voices of the answers, by language: Cadu and Norman, two men that sound alike. The recordings and what they were
    /// trained from have no conditions (CC0, public domain).
    static let answers = WindowsVoiceModel(id: "natural", name: "Piper", folderName: "piper", files: [
        piper("pt/pt_BR/cadu/medium/pt_BR-cadu-medium.onnx.json", as: "pt.json", 6_256, "28c27ae86debf5e304176c5be533bbb3a483e456f42272eeb7dbfede48dae741"),
        piper("pt/pt_BR/cadu/medium/pt_BR-cadu-medium.onnx", as: "pt.onnx", 63_221_984, "d5a662e3f606d5a49dd29ba9ce90c304ae45dd9543f8b0c773bcb0de282499de"),
        piper("en/en_US/norman/medium/en_US-norman-medium.onnx.json", as: "en.json", 4_968, "6c2db7f558a4a8deb9fe822583c1c5105f6c4e834dd0f9de8ad17a888ee9fe1d"),
        piper("en/en_US/norman/medium/en_US-norman-medium.onnx", as: "en.onnx", 63_531_379, "b9739443232a80a59c7d18810dd856899bf16a7964725f5ab81ea49b1351cb71"),
    ], package: pronunciation)

    /// How words sound in Portuguese for the eSpeak that Piper learned from, which is newer than Ubuntu's. With Ubuntu's, a
    /// recognizer missed 28 words in 276, and with this 6. In English the two are the same.
    private static let pronunciation: Package = {
        let parts = [
            "phondata": "e4e698524686da9e207c79c1e6c896a024b0b4412741cdd28f059ebae0a78112",
            "phonindex": "228460a9c89e0b9bf2439d5cc19b4a4799b096696c3a95d1dbcfe637582d205b",
            "phontab": "37d4ac19d889676ff6e48f10e1ca3d285c6ac59a923419c3a565af963a14b426",
            "intonations": "c4ff28c76c30cf7d9f07643e08ec39e68769ef648098269b5c0ab7731218e219",
            "pt_dict": "ba6655f595d14de610eaa954e5f87bf6da914e622763f92a3d987be4fb9a7125",
            "lang/roa/pt-BR": "66f6b3c65bcd8cc9d1f90d0862e60fe9da8cab8fc49af1b1680a2e6f2b2ef8cc",
        ]
        let named = Dictionary(uniqueKeysWithValues: parts.map { ("piper_tts/espeak-ng-data/\($0)", $1) })
        return Package(file: File(name: "pronunciation.zip",
                                  url: "https://files.pythonhosted.org/packages/3d/45/fc821cfc3d380a754f7056aebbaf89d3b836130466842d29870e347c8dd3/piper_tts-1.9.2-cp39-abi3-manylinux_2_17_x86_64.manylinux2014_x86_64.manylinux_2_28_x86_64.whl",
                                  bytes: 34_809_967, sha256: "d6a62533362dc536efba5a71723a53c12676466904bea0ffe0d9e731b2e212a5"),
                       parts: named, tool: "unzip", arguments: "-q -o pronunciation.zip.part " + named.keys.map { "\"\($0)\"" }.joined(separator: " "))
    }()
    #endif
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

    enum Failure: Error { case download, space, engine, removal }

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

    static let choiceKey = "Versailles.voiceModel", answerChoiceKey = "Versailles.answerVoice"
    static let off = "off"
    private nonisolated let key: String

    nonisolated let root: URL?
    private nonisolated(unsafe) let defaults: UserDefaults
    nonisolated let models: [WindowsVoiceModel]
    private(set) var phase = Phase.idle
    /// The download or the removal, which goes on by itself.
    private(set) var job: Task<Void, Never>?
    private var changed: (@Sendable () -> Task<Void, Never>)?
    private var moved: (@Sendable () -> Void)?

    /// `settings`: a suite of its own instead of the app's, in tests. `key`: where the choice is kept.
    init(root: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Versailles", isDirectory: true),
         settings: String? = nil, models: [WindowsVoiceModel] = WindowsVoiceModel.all, key: String = WindowsVoiceModels.choiceKey) {
        (self.root, self.models, self.key) = (root, models, key)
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
        return (model.files.map(\.name) + model.packages.flatMap(\.parts.keys))
            .allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }

    /// The one the person chose, or the first one here when they chose none that still is.
    nonisolated var inUse: WindowsVoiceModel? {
        let choice = defaults.string(forKey: key)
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

    @discardableResult
    private func choose(_ id: String) -> Task<Void, Never>? {
        defaults.set(id, forKey: key)
        // The download may end long after the window was closed: nothing else would write it.
        defaults.synchronize()
        if case .failed = phase { phase = .idle }
        return changed?()
    }

    private func end(of model: WindowsVoiceModel, _ failure: Failure?) {
        (phase, job) = (failure.map { .failed(model.id, $0) } ?? .idle, nil)
        moved?()
    }

    private func download(_ model: WindowsVoiceModel) async -> Failure? {
        do {
            try await fetch(model)
            choose(model.id)
        } catch is CancellationError {
        } catch {
            WindowsTrace.log("voice model \(model.id): \(error)")
            return error as? Failure ?? .download
        }
        return nil
    }

    /// Off first: the engine holds the files it reads. Its two libraries stay in memory until the app closes, so
    /// they may stay in the folder; without the model they count for nothing and the next download uses them.
    private func remove(_ model: WindowsVoiceModel) async -> Failure? {
        guard let folder = folder(of: model) else { return nil }
        if inUse == model { await choose(models.first { $0 != model && isInstalled($0) }?.id ?? Self.off)?.value }
        let files = FileManager.default
        var names = model.files.reversed().flatMap { [$0.name, $0.name + ".part"] }
        for package in model.packages {
            names += package.parts.keys.map { part in String(part.prefix { $0 != "/" }) }
            names.append(package.file.name + ".part")
        }
        for name in names {
            let url = folder.appendingPathComponent(name)
            for _ in 0..<10 where files.fileExists(atPath: url.path) {
                if (try? files.removeItem(at: url)) != nil || WindowsVoiceModel.engineParts[name] != nil { break }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        if (try? files.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try? files.removeItem(at: folder) }
        return isInstalled(model) ? .removal : nil
    }

    // MARK: - Download

    private func fetch(_ model: WindowsVoiceModel) async throws {
        guard let folder = folder(of: model) else { throw Failure.download }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var done: Int64 = 0
        let needed = model.downloadBytes - Self.size(of: folder)
        if let free = try? FileManager.default.attributesOfFileSystem(forPath: folder.path)[.systemFreeSize] as? NSNumber,
           free.int64Value < needed + 200_000_000 {
            throw Failure.space
        }
        for package in model.packages {
            func isThere() -> Bool { package.parts.allSatisfy { Self.sha256(folder.appendingPathComponent($0)) == $1 } }
            if !isThere() {
                let packed = try await fetch(package.file, into: folder, done: done, of: model)
                defer { try? FileManager.default.removeItem(at: packed) }
                guard try await Self.tool(package.tool, package.arguments, in: folder) == 0, isThere() else { throw Failure.engine }
            }
            done += package.file.bytes
        }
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
        guard let handle = versailles_win_tool_start(program, arguments, nativePath(folder)) else {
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
        }
    }
}
