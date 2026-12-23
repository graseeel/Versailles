import CryptoKit
import Foundation
import VersaillesRuntime

enum UpdateTransferError: Error, Equatable {
    /// An address outside the source, also after a redirect.
    case foreignAddress
    case refusedByServer
    case wrongSize
    case wrongDigest
    /// A metered network, or Low Data Mode.
    case networkNotForThis
}

/// Brings the feed and the image: no cookies, no cache, no credentials, nothing about the person, and never from
/// outside `source`.
struct UpdateTransfer: Sendable {
    let source: UpdateSource
    var protocols: [AnyClass] = []

    func offer() async throws -> UpdateOffer? {
        let (data, _) = try await run(source.feed, limit: UpdateFeed.maximumBytes, file: nil, metered: true)
        return try UpdateFeed.offer(from: data, source: source)
    }

    /// Downloads the image to `file` and checks its size and digest.
    func download(_ image: UpdateOffer.Image, to file: URL) async throws {
        let expected: String
        switch image.digest {
        case let .sha256(value): expected = value
        case let .listed(url):
            let (list, _) = try await run(url, limit: 4_096, file: nil, metered: false)
            guard let value = UpdateFeed.digest(of: image.name, in: list) else { throw UpdateTransferError.wrongDigest }
            expected = value
        }
        let (_, received) = try await run(image.url, limit: image.size, file: file, metered: false)
        guard received.bytes == image.size else { throw UpdateTransferError.wrongSize }
        guard received.sha256 == expected else { throw UpdateTransferError.wrongDigest }
    }

    private func run(_ url: URL, limit: Int, file: URL?, metered: Bool) async throws -> (Data, Receiver.Received) {
        guard source.allows(url) else { throw UpdateTransferError.foreignAddress }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.networkServiceType = .background
        configuration.timeoutIntervalForRequest = 30
        configuration.allowsExpensiveNetworkAccess = metered
        configuration.allowsConstrainedNetworkAccess = false
        if !protocols.isEmpty { configuration.protocolClasses = protocols }
        // Fixed: the system's own would tell the versions of the app and of macOS.
        configuration.httpAdditionalHeaders = ["User-Agent": "Versailles", "Accept-Language": "en"]
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        if file == nil { request.setValue("application/vnd.github+json, */*", forHTTPHeaderField: "Accept") }
        let receiver = try Receiver(source: source, limit: limit, file: file)
        let session = URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        task.priority = URLSessionTask.lowPriority
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { receiver.start(task, $0) }
        } onCancel: { task.cancel() }
    }
}

/// Its state is only touched on the session's serial delegate queue, and by `start` before the task runs.
private final class Receiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Received { let bytes: Int; let sha256: String }

    private let source: UpdateSource
    private let limit: Int
    private let file: FileHandle?
    private var data = Data()
    private var bytes = 0
    private var digest = SHA256()
    private var failure: (any Error)?
    private var continuation: CheckedContinuation<(Data, Received), any Error>?

    init(source: UpdateSource, limit: Int, file: URL?) throws {
        self.source = source
        self.limit = limit
        if let file {
            guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown) }
            self.file = try FileHandle(forWritingTo: file)
        } else { self.file = nil }
    }

    func start(_ task: URLSessionTask, _ continuation: CheckedContinuation<(Data, Received), any Error>) {
        self.continuation = continuation
        task.resume()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if let url = request.url, source.allows(url) { return completionHandler(request) }
        failure = UpdateTransferError.foreignAddress
        completionHandler(nil)
        task.cancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            failure = failure ?? UpdateTransferError.refusedByServer
        } else if response.expectedContentLength > Int64(limit) {
            failure = UpdateTransferError.wrongSize
        }
        completionHandler(failure == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive piece: Data) {
        guard failure == nil else { return }
        bytes += piece.count
        guard bytes <= limit else {
            failure = UpdateTransferError.wrongSize
            return dataTask.cancel()
        }
        guard let file else { return data.append(piece) }
        digest.update(data: piece)
        do { try file.write(contentsOf: piece) } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        try? file?.close()
        let blocked = (error as? URLError)?.networkUnavailableReason
        let ending = failure ?? (blocked == .expensive || blocked == .constrained
            ? UpdateTransferError.networkNotForThis : error)
        if let ending { continuation?.resume(throwing: ending) } else {
            let sha256 = digest.finalize().map { String(format: "%02x", $0) }.joined()
            continuation?.resume(returning: (data, Received(bytes: bytes, sha256: sha256)))
        }
        continuation = nil
    }
}
