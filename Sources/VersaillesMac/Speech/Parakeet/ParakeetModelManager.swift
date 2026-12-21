import Foundation
import VersaillesCore

/// Observable lifecycle of the optional local model.
public enum ParakeetModelState: Hashable, Sendable {
    case notDownloaded
    case downloading(progress: Double)
    case ready
    case error(String)
}

/// Manages verified, explicit downloads of the Parakeet Ultra model.
public actor ParakeetModelManager {
    public nonisolated let modelDirectory: URL
    public nonisolated let expectedDownloadSize: Int64
    private let files: [ParakeetModelFile]
    private let remoteBaseURL: URL
    private let fileManager: FileManager
    private let session: URLSession
    private var currentState: ParakeetModelState = .notDownloaded
    private var continuations: [UUID: AsyncStream<ParakeetModelState>.Continuation] = [:]
    private var downloadTask: Task<Void, Error>?
    /// Files whose SHA-256 was verified, keyed by manifest path. A file is trusted again only while
    /// its size, modification time and inode are unchanged (see `FileSignature`). Persisted next to
    /// the model (`ParakeetVerificationStamps`) so a relaunch does not re-read the 600 MB.
    private var verified: [String: FileSignature] = [:]
    private var stampsLoaded = false
    private var stampedDigests: [String: String] = [:]
    private let verify: @Sendable (ParakeetModelFile, URL, FileManager) throws -> Void

    public init(modelDirectory: URL? = nil) {
        self.init(modelDirectory: modelDirectory, files: nil)
    }

    init(
        modelDirectory: URL? = nil,
        remoteBaseURL: URL = URL(string: "https://huggingface.co")!,
        session: URLSession = .shared,
        fileManager: FileManager = .default,
        files: [ParakeetModelFile]? = nil,
        verify: @escaping @Sendable (ParakeetModelFile, URL, FileManager) throws -> Void = { try ParakeetIntegrity.verify(file: $0, at: $1, fileManager: $2) }
    ) {
        self.verify = verify
        let files = files ?? ParakeetModelManifest.files
        self.files = files
        expectedDownloadSize = files.reduce(Int64(0)) { $0 + $1.size }
        self.modelDirectory = modelDirectory ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Versailles/Models/parakeet-ultra-coreml", isDirectory: true)
        self.remoteBaseURL = remoteBaseURL
        self.session = session
        self.fileManager = fileManager
    }

    /// Current state; checks integrity on disk without performing network access.
    ///
    /// Cheap: the SHA-256 of every file is computed once (first read, or after a download), recorded
    /// in a stamp file next to the model, and trusted across launches while each file's size,
    /// modification time and inode are unchanged. A missing or stale stamp triggers a full hash on a
    /// utility-priority task (the actor stays responsive meanwhile).
    /// A read cancelled while hashing returns the last known state and writes nothing; use
    /// ``refreshedState()`` to observe the cancellation.
    public var state: ParakeetModelState {
        get async {
            if case .downloading = currentState { return currentState }
            guard let refreshed = try? await validatedState() else { return currentState }
            currentState = refreshed
            return refreshed
        }
    }

    /// Like ``state`` but propagates `CancellationError` instead of falling back.
    public func refreshedState() async throws -> ParakeetModelState {
        if case .downloading = currentState { return currentState }
        let refreshed = try await validatedState()
        currentState = refreshed
        return refreshed
    }

    /// A new independent stream of lifecycle updates, starting with the current state.
    public var states: AsyncStream<ParakeetModelState> {
        let id = UUID()
        let initial = currentState
        return AsyncStream(bufferingPolicy: .bufferingNewest(32)) { continuation in
            continuation.yield(initial)
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    private func removeContinuation(_ id: UUID) { continuations[id] = nil }

    /// Starts or resumes a download. This is the only method that performs network access.
    public func download() async throws {
        if let downloadTask { return try await downloadTask.value }
        if case .ready = try await validatedState() {
            publish(.ready)
            return
        }
        let task = Task { try await performDownload() }
        downloadTask = task
        defer { downloadTask = nil }
        do {
            try await task.value
            publish(.ready)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                // A cancelled transfer leaves partial files; never leave `.downloading` behind.
                publish((try? await validatedState()) ?? .notDownloaded)
                throw VersaillesError.cancelled
            }
            publish(.error(error.localizedDescription))
            throw error
        }
    }

    /// Cancels the transfer but preserves verified partial bytes for a later Range request.
    public func cancelDownload() {
        downloadTask?.cancel()
    }

    /// Removes this model's directory, including any partial downloads.
    public func remove() throws {
        guard downloadTask == nil else {
            throw VersaillesError.invalidInput("Cancel the Parakeet download before removing the model")
        }
        verified.removeAll()
        stampedDigests.removeAll()
        stampsLoaded = false
        if fileManager.fileExists(atPath: modelDirectory.path) {
            try fileManager.removeItem(at: modelDirectory)
        }
        publish(.notDownloaded)
    }

    private func performDownload() async throws {
        // Validate every destination before touching the disk or the network.
        let destinations = try files.map { try ParakeetPathGuard.destination(for: $0.path, in: modelDirectory, fileManager: fileManager) }
        publish(.downloading(progress: 0))
        for (file, destination) in zip(files, destinations) {
            try Task.checkCancellation()
            if try await isVerified(file, at: destination) { continue }
            try await download(file: file, to: destination)
        }
        try Task.checkCancellation()
    }

    private func download(file: ParakeetModelFile, to destination: URL) async throws {
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = destination.appendingPathExtension("partial")
        let offset = (try? fileManager.attributesOfItem(atPath: partial.path)[.size] as? NSNumber)?.int64Value ?? 0
        if offset >= file.size, fileManager.fileExists(atPath: partial.path) { try fileManager.removeItem(at: partial) }
        var request = URLRequest(url: ParakeetModelManifest.remoteURL(for: file, baseURL: remoteBaseURL))
        if offset > 0, offset < file.size { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            if offset > 0, (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw error
        }
        guard let http = response as? HTTPURLResponse else {
            throw VersaillesError.network("Parakeet download returned an invalid response")
        }
        let resumed = offset > 0 && offset < file.size && http.statusCode == 206
        guard http.statusCode == 200 || resumed else {
            throw VersaillesError.http(status: http.statusCode, bodyPreview: "Parakeet model download")
        }
        if resumed {
            if !fileManager.fileExists(atPath: partial.path) {
                throw VersaillesError.network("Parakeet partial download disappeared before resuming")
            }
            let range = http.value(forHTTPHeaderField: "Content-Range")
            guard range?.hasPrefix("bytes \(offset)-") == true else {
                throw VersaillesError.network("Parakeet server returned an invalid resume range")
            }
        }
        if !resumed, fileManager.fileExists(atPath: partial.path) { try fileManager.removeItem(at: partial) }
        if !fileManager.fileExists(atPath: partial.path) {
            guard fileManager.createFile(atPath: partial.path, contents: nil) else {
                throw VersaillesError.providerUnavailable("Could not create the Parakeet partial download")
            }
        }
        let handle = try FileHandle(forWritingTo: partial)
        var written = resumed ? offset : 0
        var lastPublished = written
        do {
            if resumed { try handle.seekToEnd() }
            var buffer = Data()
            buffer.reserveCapacity(64 * 1024)
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count < 64 * 1024 { continue }
                try Task.checkCancellation()
                try handle.write(contentsOf: buffer)
                written += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                if written - lastPublished >= 4 * 1024 * 1024 || written == file.size {
                    lastPublished = written
                    publish(.downloading(progress: progress(completedFile: file, currentBytes: written)))
                }
            }
            if !buffer.isEmpty {
                try Task.checkCancellation()
                try handle.write(contentsOf: buffer)
                written += Int64(buffer.count)
            }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        guard written == file.size else {
            throw VersaillesError.network("Parakeet download ended early; start again to resume")
        }
        try await hashOffActor(file, at: partial)
        if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
        try fileManager.moveItem(at: partial, to: destination)
        // The partial was just hashed; the move keeps the inode, so stamp it without a second pass.
        try stamp(file, at: destination)
    }

    private func progress(completedFile: ParakeetModelFile, currentBytes: Int64) -> Double {
        let preceding = files.prefix { $0 != completedFile }.reduce(Int64(0)) { $0 + $1.size }
        return min(1, Double(preceding + currentBytes) / Double(expectedDownloadSize))
    }

    /// Throws only `CancellationError`; any other problem means "not ready".
    private func validatedState() async throws -> ParakeetModelState {
        loadStampsIfNeeded()
        do {
            for file in files {
                let destination = try ParakeetPathGuard.destination(for: file.path, in: modelDirectory, fileManager: fileManager)
                guard try await isVerified(file, at: destination) else { return .notDownloaded }
            }
            return .ready
        } catch is CancellationError { throw CancellationError() } catch { return .notDownloaded }
    }

    /// True when the file matches the manifest: from the stamp while its signature is unchanged,
    /// otherwise by hashing it (and recording the result).
    private func isVerified(_ file: ParakeetModelFile, at url: URL) async throws -> Bool {
        let previous = verified[file.path]
        verified[file.path] = nil
        guard let signature = FileSignature(url: url, fileManager: fileManager), signature.size == file.size else { return false }
        if let cached = previous, cached == signature, stampedDigests[file.path] == file.sha256 {
            verified[file.path] = cached
            return true
        }
        do { try await remember(file, at: url) } catch is CancellationError { throw CancellationError() } catch { return false }
        return true
    }

    /// Hashes `url` against the manifest and records its signature on success. The hash runs on a
    /// utility-priority task so it never competes with the UI and the actor can serve other calls.
    private func remember(_ file: ParakeetModelFile, at url: URL) async throws {
        try await hashOffActor(file, at: url)
        try stamp(file, at: url)
    }

    private func hashOffActor(_ file: ParakeetModelFile, at url: URL) async throws {
        let verify = self.verify
        // `FileManager` is not Sendable; the hash only needs a plain instance for attribute reads.
        let hashing = Task.detached(priority: .utility) { try verify(file, url, FileManager()) }
        try await withTaskCancellationHandler { try await hashing.value } onCancel: { hashing.cancel() }
    }

    /// Records an already verified file's current signature (no hashing) and persists the stamps.
    private func stamp(_ file: ParakeetModelFile, at url: URL) throws {
        guard let signature = FileSignature(url: url, fileManager: fileManager) else {
            throw VersaillesError.providerUnavailable("Parakeet model file is missing")
        }
        verified[file.path] = signature
        stampedDigests[file.path] = file.sha256
        saveStamps()
    }

    private var stampsURL: URL { modelDirectory.appendingPathComponent(ParakeetVerificationStamps.fileName) }

    private func loadStampsIfNeeded() {
        guard !stampsLoaded else { return }
        stampsLoaded = true
        guard let stamps = ParakeetVerificationStamps.load(from: stampsURL) else { return }
        for entry in stamps.entries where verified[entry.path] == nil {
            verified[entry.path] = entry.signature
            stampedDigests[entry.path] = entry.sha256
        }
    }

    /// Best effort: a failed write only costs one more full verification next launch.
    private func saveStamps() {
        let entries = files.compactMap { file -> ParakeetVerificationStamps.Entry? in
            guard let signature = verified[file.path], let digest = stampedDigests[file.path] else { return nil }
            return .init(path: file.path, sha256: digest, signature: signature)
        }
        ParakeetVerificationStamps(entries: entries).save(to: stampsURL, fileManager: fileManager)
    }

    private func publish(_ state: ParakeetModelState) {
        currentState = state
        for continuation in continuations.values { continuation.yield(state) }
    }
}

/// Confines manifest paths to the model directory.
enum ParakeetPathGuard {
    /// Returns the destination URL for a manifest path, or throws when the path is empty, absolute,
    /// contains `.`/`..`/empty components or NUL, or when `root`/any existing component below it
    /// (including the `.partial` sibling) is a symbolic link. Components that do not exist yet are
    /// fine: they will be created as plain directories and files.
    static func destination(for path: String, in root: URL, fileManager: FileManager = .default) throws -> URL {
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"), !path.contains("\\"),
            !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
        else { throw VersaillesError.invalidInput("Unsafe Parakeet manifest path: \(path)") }
        try rejectLink(at: root, path: path, fileManager: fileManager)
        var current = root
        for name in components {
            current = current.appendingPathComponent(name)
            try rejectLink(at: current, path: path, fileManager: fileManager)
        }
        try rejectLink(at: current.appendingPathExtension("partial"), path: path, fileManager: fileManager)
        let result = current.standardizedFileURL
        guard result.path.hasPrefix(root.standardizedFileURL.path + "/") else {
            throw VersaillesError.invalidInput("Parakeet manifest path escapes the model directory: \(path)")
        }
        return current
    }

    private static func rejectLink(at url: URL, path: String, fileManager: FileManager) throws {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path) else { return }
        if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
            throw VersaillesError.invalidInput("Parakeet manifest path crosses a symbolic link: \(path)")
        }
    }
}

/// Identity of a file's contents as far as the file system tells cheaply: size, modification time
/// (nanoseconds) and inode. Replacing or editing a file changes at least one of them in practice;
/// a deliberate same-size, same-mtime, same-inode in-place tamper is not detected between full
/// checks, which is the accepted trade-off for a cheap `state` (the model directory is user-owned).
struct FileSignature: Equatable, Sendable, Codable {
    let size: Int64
    let modified: Int64
    let inode: UInt64

    init?(url: URL, fileManager: FileManager) {
        var info = stat()
        guard stat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        size = Int64(info.st_size)
        modified = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        inode = UInt64(info.st_ino)
    }
}

/// Persistent record of the last successful full verification, one entry per manifest file:
/// the SHA-256 that was checked plus the file's `FileSignature` at that moment. Opening the app
/// compares these with the current `stat` data (microseconds) instead of re-reading the model.
///
/// Limit: a stamp proves "the bytes had this hash when size, mtime and inode were these". Replacing,
/// truncating or editing a file through normal means changes at least one attribute and forces a
/// full re-hash. Someone who edits in place and then restores size and mtime on purpose (and keeps the
/// inode) is not caught until the next full verification; the same user could equally forge the stamp
/// file. That attacker already owns the user-writable model directory (and the app itself), so the
/// check protects against corruption and accidental replacement, not against a local adversary.
struct ParakeetVerificationStamps: Codable, Equatable, Sendable {
    static let fileName = ".integrity-stamps.json"
    static let currentVersion = 1

    struct Entry: Codable, Equatable, Sendable {
        let path: String
        let sha256: String
        let signature: FileSignature
    }

    var version = ParakeetVerificationStamps.currentVersion
    var entries: [Entry]

    init(entries: [Entry]) { self.entries = entries }

    static func load(from url: URL) -> ParakeetVerificationStamps? {
        guard let data = try? Data(contentsOf: url),
            let stamps = try? JSONDecoder().decode(ParakeetVerificationStamps.self, from: data),
            stamps.version == currentVersion
        else { return nil }
        return stamps
    }

    func save(to url: URL, fileManager: FileManager) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return }
        try? fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
