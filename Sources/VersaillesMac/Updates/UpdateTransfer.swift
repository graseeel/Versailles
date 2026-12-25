#if canImport(CryptoKit)
import CryptoKit
#elseif canImport(CWinNative)
import CWinNative
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(Windows)
import VersaillesProviders
#endif
import VersaillesRuntime

enum UpdateTransferError: Error, Equatable {
    /// An address outside the source, also after a redirect.
    case foreignAddress
    case refusedByServer
    case wrongSize
    case wrongDigest
    /// The signature of the digest list is not of who publishes.
    case brokenSignature
    /// A metered network, or Low Data Mode.
    case networkNotForThis
}

/// The digest of what was brought, on this computer.
enum UpdateDigest {
    private static let chunkBytes = 1 << 20

    static func sha256(_ data: Data) -> String {
        #if canImport(CryptoKit)
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #else
        data.withUnsafeBytes { bytes in
            var hex = [CChar](repeating: 0, count: 65)
            let ok = bytes.baseAddress.map {
                versailles_win_sha256_bytes($0.assumingMemoryBound(to: UInt8.self), bytes.count, &hex)
            } ?? versailles_win_sha256_bytes(nil, 0, &hex)
            return ok == 1 ? String(decoding: hex.prefix(64).map { UInt8(bitPattern: $0) }, as: UTF8.self) : ""
        }
        #endif
    }

    static func sha256(of file: URL) throws -> String {
        #if canImport(CryptoKit)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: chunkBytes) }), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        #else
        var hex = [CChar](repeating: 0, count: 65)
        let ok = file.path.withCString { versailles_win_sha256($0, &hex) == 1 }
        guard ok else { throw CocoaError(.fileReadUnknown) }
        return String(decoding: hex.prefix(64).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #endif
    }
}

/// Brings the feed and the image: no cookies, no cache, no credentials, nothing about the person, and never from
/// outside `source`.
struct UpdateTransfer: Sendable {
    let source: UpdateSource
    var protocols: [AnyClass] = []
    /// Who signed the `.sha256` file, given by whoever calls. Empty: a signed offer is not brought.
    var publicKey: [UInt8] = UpdateReleaseSignature.publicKey

    func offer() async throws -> UpdateOffer? {
        let (data, _) = try await run(source.feed, limit: UpdateFeed.maximumBytes, file: nil, metered: true)
        return try UpdateFeed.offer(from: data, source: source, on: .current)
    }

    /// The bytes of a small file of the source: a list, or its signature.
    func data(from url: URL, limit: Int = 4_096) async throws -> Data {
        try await run(url, limit: limit, file: nil, metered: false).0
    }

    /// Downloads the image to `file` and checks its size and digest. A signed list is checked before the image is asked for.
    func download(_ image: UpdateOffer.Image, to file: URL) async throws {
        let expected: String
        switch image.digest {
        case let .sha256(value): expected = value
        case let .listed(url):
            let (list, _) = try await run(url, limit: 4_096, file: nil, metered: false)
            guard let value = UpdateFeed.digest(of: image.name, in: list) else { throw UpdateTransferError.wrongDigest }
            expected = value
        case let .signed(listURL, signatureURL):
            let (list, _) = try await run(listURL, limit: 4_096, file: nil, metered: false)
            let (signature, _) = try await run(signatureURL, limit: 4_096, file: nil, metered: false)
            guard UpdateReleaseSignature.verify(message: list, signature: signature, publicKey: publicKey) else {
                throw UpdateTransferError.brokenSignature
            }
            guard let value = UpdateFeed.digest(of: image.name, in: list) else { throw UpdateTransferError.wrongDigest }
            expected = value
        }
        let (_, received) = try await run(image.url, limit: image.size, file: file, metered: false)
        guard received.bytes == image.size else { throw UpdateTransferError.wrongSize }
        guard received.sha256 == expected else { throw UpdateTransferError.wrongDigest }
    }

    private func run(_ url: URL, limit: Int, file: URL?, metered: Bool) async throws -> (Data, Receiver.Received) {
        guard source.allows(url) else { throw UpdateTransferError.foreignAddress }
        #if !os(macOS)
        if url.isFileURL { return try read(url, limit: limit, file: file) }
        #endif
        if !metered, UpdateNetwork.isMetered() { throw UpdateTransferError.networkNotForThis }
        let receiver = try Receiver(source: source, limit: limit, file: file)
        #if os(Windows)
        // Injected URL protocols answer the shared tests in memory. All real Windows transfers use WinHTTP.
        if protocols.isEmpty {
            var headers = ["User-Agent": "Versailles", "Accept-Language": "en"]
            if file == nil { headers["Accept"] = "application/vnd.github+json, */*" }
            let request = HTTPRequest(url: url, headers: headers)
            do {
                try await WindowsHTTPSession(timeout: 30).download(request, redirects: .validate { previous, target in
                    guard source.allowsRedirect(from: previous, to: target) else { throw UpdateTransferError.foreignAddress }
                }, headers: { response in
                    let length = response.headers.first { $0.key.lowercased() == "content-length" }?.value
                    try receiver.validate(status: response.statusCode, length: length.flatMap(Int64.init) ?? -1)
                }, chunk: { try receiver.append($0) })
            } catch {
                receiver.close()
                throw error
            }
            receiver.close()
            return try receiver.result()
        }
        #endif
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.networkServiceType = .background
        configuration.timeoutIntervalForRequest = 30
        #if os(macOS)
        configuration.allowsExpensiveNetworkAccess = metered
        configuration.allowsConstrainedNetworkAccess = false
        #endif
        if !protocols.isEmpty { configuration.protocolClasses = protocols }
        // Fixed: the system's own would tell the versions of the app and of the system.
        configuration.httpAdditionalHeaders = ["User-Agent": "Versailles", "Accept-Language": "en"]
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        if file == nil { request.setValue("application/vnd.github+json, */*", forHTTPHeaderField: "Accept") }
        let session = URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        #if os(macOS)
        task.priority = URLSessionTask.lowPriority
        #endif
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { receiver.start(task, $0) }
        } onCancel: { task.cancel() }
    }

    #if !os(macOS)
    /// A feed of this computer, read as a file: URLSession does not open every file URL the same way on every system.
    private func read(_ url: URL, limit: Int, file: URL?) throws -> (Data, Receiver.Received) {
        let data = try Data(contentsOf: url)
        guard data.count <= limit else { throw UpdateTransferError.wrongSize }
        if let file {
            try write(data, to: file)
            return (Data(), .init(bytes: data.count, sha256: UpdateDigest.sha256(data)))
        }
        return (data, .init(bytes: data.count, sha256: UpdateDigest.sha256(data)))
    }

    private func write(_ data: Data, to file: URL) throws {
        try data.write(to: file, options: .atomic)
    }
    #endif
}

/// Whether this network is one the person pays for by the amount, or asked to spare.
enum UpdateNetwork {
    static func isMetered() -> Bool {
        #if os(Windows)
        versailles_win_network_metered() == 1
        #else
        false
        #endif
    }
}

/// Only the serial delegate or WinHTTP queue touches the receiver during a transfer.
private final class Receiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Received { let bytes: Int; let sha256: String }

    private let source: UpdateSource
    private let limit: Int
    private let file: FileHandle?
    #if canImport(CryptoKit)
    private var digest = SHA256()
    #else
    private let written: URL?
    #endif
    private var data = Data()
    private var bytes = 0
    private var failure: (any Error)?
    private var continuation: CheckedContinuation<(Data, Received), any Error>?

    init(source: UpdateSource, limit: Int, file: URL?) throws {
        self.source = source
        self.limit = limit
        #if !canImport(CryptoKit)
        written = file
        #endif
        if let file {
            #if os(macOS)
            guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown) }
            #else
            guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            #endif
            self.file = try FileHandle(forWritingTo: file)
        } else { self.file = nil }
    }

    func start(_ task: URLSessionTask, _ continuation: CheckedContinuation<(Data, Received), any Error>) {
        self.continuation = continuation
        task.resume()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if let url = request.url, source.allowsRedirect(from: task.originalRequest?.url ?? url, to: url) {
            return completionHandler(request)
        }
        failure = UpdateTransferError.foreignAddress
        completionHandler(nil)
        task.cancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do { try validate(status: (response as? HTTPURLResponse)?.statusCode, length: response.expectedContentLength) }
        catch { failure = failure ?? error }
        completionHandler(failure == nil ? .allow : .cancel)
    }

    func validate(status: Int?, length: Int64) throws {
        if let status, status != 200 { throw UpdateTransferError.refusedByServer }
        guard length <= Int64(limit) else { throw UpdateTransferError.wrongSize }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive piece: Data) {
        guard failure == nil else { return }
        do { try append(piece) } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func append(_ piece: Data) throws {
        bytes += piece.count
        guard bytes <= limit else { throw UpdateTransferError.wrongSize }
        if let file {
            try file.write(contentsOf: piece)
            #if canImport(CryptoKit)
            digest.update(data: piece)
            #endif
        } else { data.append(piece) }
    }

    func close() { try? file?.close() }

    func result() throws -> (Data, Received) {
        #if canImport(CryptoKit)
        let sha256 = file == nil ? UpdateDigest.sha256(data) : digest.finalize().map { String(format: "%02x", $0) }.joined()
        #else
        let sha256 = if let written {
            try UpdateDigest.sha256(of: written)
        } else {
            UpdateDigest.sha256(data)
        }
        #endif
        return (data, Received(bytes: bytes, sha256: sha256))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        close()
        #if os(macOS)
        let blocked = (error as? URLError)?.networkUnavailableReason
        let ending = failure ?? (blocked == .expensive || blocked == .constrained
            ? UpdateTransferError.networkNotForThis : error)
        #else
        let ending = failure ?? error
        #endif
        if let ending {
            continuation?.resume(throwing: ending)
        } else {
            do { continuation?.resume(returning: try result()) }
            catch { continuation?.resume(throwing: error) }
        }
        continuation = nil
    }
}
