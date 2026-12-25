#if os(Windows)
import CWinNative
import Dispatch
import Foundation
import FoundationNetworking
import VersaillesCore

/// Whether WinHTTP may be asked to send the same request again on the same handle, answered once per request.
///
/// 12032 (`ERROR_WINHTTP_RESEND_REQUEST`) is WinHTTP itself saying the function can be retried on the same handle.
/// 12030 (`ERROR_WINHTTP_CONNECTION_ERROR`) is only retried when the send had not completed: the failure replaced
/// the send completion, so the transport failed instead of handing the request over. A request the server had
/// already received and was acting on would have completed its send first, and its failure would arrive after
/// that, on the receive side. The common case is a pooled connection the server closed while idle: its side was
/// already closed before this request was written, so the server application never reads it.
enum WinHTTPResend {
    static func allowed(code: UInt32, sent: Bool, retried: Bool) -> Bool {
        guard !retried else { return false }
        return code == 12032 || (code == 12030 && !sent)
    }
}

/// A session owns the connection pool. A fresh attempt gets its own pool, including for its redirects.
package final class WindowsHTTPSession: Sendable {
    package enum Redirects: Sendable {
        case sameOrigin
        case refuse
        /// Throws to refuse going from the first address to the second.
        case validate(@Sendable (_ from: URL, _ to: URL) throws -> Void)
    }

    private final class Pool: @unchecked Sendable {
        private let lock = NSLock()
        private var sessions: [Bool: UnsafeMutableRawPointer] = [:]

        /// A server on this computer is reached without the proxy of the system.
        func session(direct: Bool) -> UnsafeMutableRawPointer? {
            lock.withLock {
                if let session = sessions[direct] { return session }
                let session = versailles_http_session(direct ? 1 : 0)
                sessions[direct] = session
                return session
            }
        }

        deinit { sessions.values.forEach(versailles_http_end_session) }
    }

    private let pool = Pool()
    private let timeout: TimeInterval

    package init(timeout: TimeInterval = 60) {
        self.timeout = timeout
    }

    func stream(_ request: HTTPRequest, fresh: Bool) -> AsyncThrowingStream<Data, Error> {
        let session = fresh ? WindowsHTTPSession(timeout: timeout) : self
        return session.responseStream(request)
    }

    private func responseStream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let producer = Task {
                do {
                    let response = try await transfer(request, redirects: .sameOrigin, sink: .stream(continuation))
                    guard (200..<300).contains(response.statusCode) else {
                        let text = String(data: response.body, encoding: .utf8) ?? ""
                        throw VersaillesError.http(status: response.statusCode, bodyPreview: Redactor.httpBodyPreview(text))
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { reason in
                if case .cancelled = reason { producer.cancel() }
            }
        }
    }

    package func send(_ request: HTTPRequest, redirects: Redirects = .sameOrigin) async throws -> HTTPResponse {
        try await transfer(request, redirects: redirects, sink: .collect)
    }

    /// A bounded download validates the headers before any bytes are written. A thrown error stops this request.
    package func download(_ request: HTTPRequest, redirects: Redirects,
                          headers: @escaping @Sendable (HTTPResponse) throws -> Void,
                          chunk: @escaping @Sendable (Data) throws -> Void) async throws {
        _ = try await transfer(request, redirects: redirects, sink: .download(headers, chunk))
    }

    private enum Sink: Sendable {
        case collect
        case stream(AsyncThrowingStream<Data, Error>.Continuation)
        case download(@Sendable (HTTPResponse) throws -> Void, @Sendable (Data) throws -> Void)
    }

    private func transfer(_ original: HTTPRequest, redirects: Redirects, sink: Sink) async throws -> HTTPResponse {
        var request = original
        for _ in 0...10 {
            try Task.checkCancellation()
            let operation = Operation(pool: pool, request: request, sink: sink)
            let response = try await operation.run(timeout: request.timeout ?? .seconds(timeout))
            guard let location = response.redirectLocation else { return response }
            if case .refuse = redirects { return response }
            guard let target = URL(string: location, relativeTo: request.url)?.absoluteURL,
                  target.user == nil, target.password == nil else { throw URLError(.badURL) }
            switch redirects {
            case .sameOrigin:
                if let reason = HTTPRedirectPolicy.refusalReason(from: original.url, to: target)
                    ?? HTTPRedirectPolicy.refusalReason(from: request.url, to: target) {
                    throw VersaillesError.network(reason)
                }
            case .validate(let validate): try validate(request.url, target)
            case .refuse: return response
            }
            if (response.statusCode == 303 && request.method != "HEAD")
                || ([301, 302].contains(response.statusCode) && request.method == "POST") {
                request.method = "GET"
                request.body = nil
                request.headers = request.headers.filter { !["content-type", "content-length"].contains($0.key.lowercased()) }
            }
            request.url = target
        }
        throw URLError(.httpTooManyRedirects)
    }

    /// Exactly one hop. The queue owns the handle, result and timer. Even a synchronous WinHTTP callback
    /// must enqueue the next call so the preceding native function has returned before we read or close.
    private final class Operation: @unchecked Sendable {
        let queue = DispatchQueue(label: "Versailles.WinHTTP.request")
        let pool: Pool
        let request: HTTPRequest
        let sink: Sink
        // WinHTTP can still be using this pointer after cancellation, up to HANDLE_CLOSING.
        let upload: NSData?
        var handle: UnsafeMutableRawPointer?
        var continuation: CheckedContinuation<HTTPResponse, Error>?
        /// As in URLSession, the timeout is how long the server may stay quiet, not how long the answer may take.
        var timer: DispatchSourceTimer?
        var quiet = DispatchTimeInterval.never
        var headers: [UInt16] = []
        var resent = false
        var sent = false
        var cancelled = false
        var response = HTTPResponse(statusCode: 0)

        init(pool: Pool, request: HTTPRequest, sink: Sink) {
            self.pool = pool
            self.request = request
            self.sink = sink
            upload = request.body as NSData?
        }

        func run(timeout: Duration) async throws -> HTTPResponse {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    queue.async { [self] in
                        self.continuation = continuation
                        do { try start(timeout: timeout) }
                        catch { finish(.failure(error)) }
                    }
                }
            } onCancel: {
                self.queue.async { [self] in
                    cancelled = true
                    finish(.failure(CancellationError()))
                }
            }
        }

        private func start(timeout: Duration) throws {
            guard !cancelled else { throw CancellationError() }
            guard timeout > .zero else { throw URLError(.timedOut) }
            let interval = min(timeout, .milliseconds(Int32.max)).components
            let ms = Int32(max(1, interval.seconds * 1000 + interval.attoseconds / 1_000_000_000_000_000))
            guard let parts = URLComponents(url: request.url, resolvingAgainstBaseURL: true),
                  let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = request.url.host, !host.isEmpty, !host.utf8.contains(0),
                  parts.user == nil, parts.password == nil,
                  let port = UInt16(exactly: parts.port ?? (scheme == "https" ? 443 : 80)), port != 0,
                  UInt32(exactly: upload?.length ?? 0) != nil else { throw URLError(.badURL) }
            let isLocal = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
            guard let session = pool.session(direct: isLocal) else { throw URLError(.cannotConnectToHost) }
            var path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
            if let query = parts.percentEncodedQuery { path += "?" + query }
            headers = try request.headers.map { name, value in
                guard !name.isEmpty, !name.contains(":"), !(name + value).utf8.contains(where: { [0, 10, 13].contains($0) })
                else { throw URLError(.badURL) }
                return "\(name): \(value)\r\n"
            }.joined().wide
            // Windows takes an IPv6 address in brackets only.
            let name = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
            var options = scheme == "https" ? VHTTP_SECURE : 0
            // A compressed stream could hold an event back, and a compressed file has another length.
            if case .collect = sink { options |= VHTTP_COMPRESSED }
            // Nothing tells how much of the body has gone, so a large one gets a second more for every 64 KB.
            let sending = Int32(clamping: Int(ms) + (upload?.length ?? 0) / 64)
            let context = Unmanaged.passRetained(self)
            guard let handle = versailles_http_open(session, name.wide, port, Int32(options),
                                                    request.method.wide, path.wide, ms, sending, { raw, event, bytes, count in
                guard let raw else { return }
                let owner = Unmanaged<Operation>.fromOpaque(raw).takeUnretainedValue()
                if event == VHTTP_CLOSED {
                    // The last owner of a pool closes its session: not from inside the callback of its request.
                    owner.queue.async { Unmanaged.passUnretained(owner).release() }
                    return
                }
                let data = bytes.map { Data(bytes: $0, count: Int(count)) } ?? Data()
                owner.queue.async { owner.receive(event, data: data, value: count) }
            }, context.toOpaque()) else {
                context.release()
                throw URLError(.cannotConnectToHost)
            }
            self.handle = handle
            quiet = .milliseconds(Int(ms))
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self] in self?.finish(.failure(URLError(.timedOut))) }
            timer.schedule(deadline: .now() + .milliseconds(Int(sending)))
            self.timer = timer
            timer.resume()
            try send(handle)
        }

        private func send(_ handle: UnsafeMutableRawPointer) throws {
            let code = versailles_http_send(handle, headers, upload?.bytes, UInt32(upload?.length ?? 0))
            if code != 0, WinHTTPResend.allowed(code: code, sent: sent, retried: resent) {
                resent = true
                return try send(handle)
            }
            try check(code)
        }

        private func receive(_ event: Int32, data: Data, value: UInt32) {
            guard let handle else { return }
            timer?.schedule(deadline: .now() + quiet)
            do {
                switch Int(event) {
                case VHTTP_SENT:
                    sent = true
                    try check(versailles_http_receive(handle))
                    return
                case VHTTP_HEADERS:
                    var raw = [UInt16](repeating: 0, count: 65_536)
                    let status = versailles_http_headers(handle, &raw, UInt32(raw.count))
                    guard status > 0 else { throw URLError(.badServerResponse) }
                    response.statusCode = Int(status)
                    let text = String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF16.self)
                    for line in text.components(separatedBy: "\r\n").dropFirst() {
                        guard let colon = line.firstIndex(of: ":") else { continue }
                        let name = String(line[..<colon])
                        let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                        response.headers[name] = response.headers[name].map { "\($0), \(value)" } ?? value
                    }
                    if response.redirectLocation != nil { return finish(.success(response)) }
                    if case .download(let validate, _) = sink { try validate(response) }
                case VHTTP_AVAILABLE:
                    try check(versailles_http_read(handle, value))
                    return
                case VHTTP_READ:
                    if data.isEmpty { return finish(.success(response)) }
                    switch sink {
                    case .collect: response.body.append(data)
                    case .download(_, let write): try write(data)
                    case .stream(let stream):
                        if (200..<300).contains(response.statusCode) {
                            if case .terminated = stream.yield(data) { throw CancellationError() }
                        } else {
                            response.body.append(data.prefix(4096 - response.body.count))
                            if response.body.count == 4096 { return finish(.success(response)) }
                        }
                    }
                case VHTTP_ERROR:
                    if WinHTTPResend.allowed(code: value, sent: sent, retried: resent) {
                        resent = true
                        return try send(handle)
                    }
                    try check(value)
                    return
                default: return
                }
                try check(versailles_http_available(handle))
            } catch { finish(.failure(error)) }
        }

        private func check(_ error: UInt32) throws {
            switch error {
            case 0: return
            case 12002: throw URLError(.timedOut)
            case 12007: throw URLError(.cannotFindHost)
            case 12029: throw URLError(.cannotConnectToHost)
            case 12175: throw URLError(.secureConnectionFailed)
            default: throw URLError(.networkConnectionLost)
            }
        }

        private func finish(_ result: Result<HTTPResponse, Error>) {
            guard let continuation else { return }
            self.continuation = nil
            timer?.cancel()
            timer = nil
            if let handle {
                self.handle = nil
                versailles_http_close(handle)
            }
            continuation.resume(with: result)
        }
    }
}

private extension String {
    var wide: [UInt16] { Array(utf16) + [0] }
}

private extension HTTPResponse {
    var redirectLocation: String? {
        guard HTTPRedirectPolicy.redirectStatusCodes.contains(statusCode) else { return nil }
        return headers.first { $0.key.lowercased() == "location" }?.value
    }
}
#endif
