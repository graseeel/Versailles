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
    /// Files whose SHA-256 was verified in this process, keyed by manifest path. A file is trusted
    /// again only while its size, modification time and inode are unchanged (see `FileSignature`).
    private var verified: [String: FileSignature] = [:]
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
    /// Cheap: the SHA-256 of every file is computed once per process (first read, or after a
    /// download) and trusted while each file's size, modification time and inode are unchanged.
    /// A read cancelled while hashing returns the last known state and writes nothing; use
    /// ``refreshedState()`` to observe the cancellation.
    public var state: ParakeetModelState {
        get async {
            if case .downloading = currentState { return currentState }
            guard let refreshed = try? validatedState() else { return currentState }
            currentState = refreshed
            return refreshed
        }
    }

    /// Like ``state`` but propagates `CancellationError` instead of falling back.
    public func refreshedState() async throws -> ParakeetModelState {
        if case .downloading = currentState { return currentState }
        let refreshed = try validatedState()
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
        if case .ready = try validatedState() {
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
                publish((try? validatedState()) ?? .notDownloaded)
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
            if try isVerified(file, at: destination) { continue }
            try await download(file: file, to: destination)
            try remember(file, at: destination)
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
        try ParakeetIntegrity.verify(file: file, at: partial, fileManager: fileManager)
        if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
        try fileManager.moveItem(at: partial, to: destination)
    }

    private func progress(completedFile: ParakeetModelFile, currentBytes: Int64) -> Double {
        let preceding = files.prefix { $0 != completedFile }.reduce(Int64(0)) { $0 + $1.size }
        return min(1, Double(preceding + currentBytes) / Double(expectedDownloadSize))
    }

    /// Throws only `CancellationError`; any other problem means "not ready".
    private func validatedState() throws -> ParakeetModelState {
        do {
            for file in files {
                let destination = try ParakeetPathGuard.destination(for: file.path, in: modelDirectory, fileManager: fileManager)
                guard try isVerified(file, at: destination) else { return .notDownloaded }
            }
            return .ready
        } catch is CancellationError { throw CancellationError() } catch { return .notDownloaded }
    }

    /// True when the file matches the manifest: from the cache while its signature is unchanged,
    /// otherwise by hashing it (and caching the result).
    private func isVerified(_ file: ParakeetModelFile, at url: URL) throws -> Bool {
        let previous = verified[file.path]
        verified[file.path] = nil
        guard let signature = FileSignature(url: url, fileManager: fileManager), signature.size == file.size else { return false }
        if let cached = previous, cached == signature { verified[file.path] = cached; return true }
        do { try remember(file, at: url) } catch is CancellationError { throw CancellationError() } catch { return false }
        return true
    }

    /// Hashes `url` against the manifest and caches its signature on success.
    private func remember(_ file: ParakeetModelFile, at url: URL) throws {
        try verify(file, url, fileManager)
        guard let signature = FileSignature(url: url, fileManager: fileManager) else {
            throw VersaillesError.providerUnavailable("Parakeet model file is missing")
        }
        verified[file.path] = signature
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
struct FileSignature: Equatable, Sendable {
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
