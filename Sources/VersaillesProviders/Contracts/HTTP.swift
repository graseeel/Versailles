import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore

/// A portable HTTP request independent of URLSession types.
public struct HTTPRequest: Hashable, Sendable, Codable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var url: URL
    public var method: String
    public var headers: [String: String]
    public var body: Data?
    public var timeout: Duration?

    public init(
        url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: Duration? = nil
    ) {
        self.url = url
        self.method = method.uppercased()
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }

    private enum CodingKeys: String, CodingKey {
        case url
        case method
        case headers
        case body
        case timeout
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // Lossy like the redacted headers: userinfo (user:password@) is never
        // written to JSON. Decoding stays compatible with previously written
        // JSON that still carries userinfo; such a decoded request must not be
        // resent expecting the credentials to be intact.
        try container.encode(HTTPSafeDescription.urlWithoutUserinfo(url), forKey: .url)
        try container.encode(method, forKey: .method)
        try container.encode(HTTPSafeDescription.redactedHeaders(headers), forKey: .headers)
        try container.encodeIfPresent(body, forKey: .body)
        try container.encodeIfPresent(timeout, forKey: .timeout)
    }

    public var description: String { debugDescription }

    public var debugDescription: String {
        "HTTPRequest(method: \(method), url: \(HTTPSafeDescription.url(url)), headers: {\(HTTPSafeDescription.headers(headers))}, body: \(body?.count ?? 0) bytes)"
    }

    /// A mirror containing only redacted scalar values; the raw body is never reflected.
    public var customMirror: Mirror {
        let children: [(String, Any)] = [
            ("method", method),
            ("url", HTTPSafeDescription.url(url)),
            ("headers", HTTPSafeDescription.redactedHeaders(headers)),
            ("bodyByteCount", body?.count ?? 0),
        ]
        return Mirror(self, children: children, displayStyle: .struct)
    }
}

/// A portable HTTP response independent of URLSession types.
public struct HTTPResponse: Hashable, Sendable, Codable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var statusCode: Int
    public var headers: [String: String]
    public var body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    public var description: String { debugDescription }

    public var debugDescription: String {
        "HTTPResponse(statusCode: \(statusCode), headers: {\(HTTPSafeDescription.headers(headers))}, body: \(body.count) bytes)"
    }

    /// A mirror containing only redacted scalar values; the raw body is never reflected.
    public var customMirror: Mirror {
        let children: [(String, Any)] = [
            ("statusCode", statusCode),
            ("headers", HTTPSafeDescription.redactedHeaders(headers)),
            ("bodyByteCount", body.count),
        ]
        return Mirror(self, children: children, displayStyle: .struct)
    }
}

/// Formats HTTP values without exposing credentials, secrets, or body bytes.
private enum HTTPSafeDescription {
    private static let sensitiveFragments = ["authorization", "key", "token", "secret", "password", "cookie"]

    static func url(_ url: URL) -> String {
        Redactor.redact(url.absoluteString)
    }

    /// The URL without userinfo, for Codable persistence and diagnostics.
    static func urlWithoutUserinfo(_ url: URL) -> URL {
        guard url.user != nil || url.password != nil else { return url }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.user = nil
        components?.password = nil
        if let stripped = components?.url {
            return stripped
        }
        // Fallback: never encode the raw absolute string when components fail.
        return URL(string: Redactor.redact(url.absoluteString)) ?? url
    }

    /// Whether a header carries credentials. One definition shared by Codable
    /// redaction, log descriptions, and redirect header stripping.
    static func isSensitiveHeader(_ name: String) -> Bool {
        let lowercased = name.lowercased()
        return lowercased.hasPrefix("anthropic-")
            || sensitiveFragments.contains(where: { lowercased.contains($0) })
    }

    static func headers(_ headers: [String: String]) -> String {
        headers.keys.sorted().map { key in
            "\(key): \(redactedHeaders(headers)[key] ?? "<redacted>")"
        }.joined(separator: ", ")
    }

    static func redactedHeaders(_ headers: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (name, value) in headers {
            if isSensitiveHeader(name) {
                result[name] = "<redacted>"
            } else {
                result[name] = Redactor.redact(value)
            }
        }
        return result
    }
}

/// Redirect policy for API calls made through `URLSessionTransport`.
///
/// A redirect to another origin (scheme, host, or effective port differs) is
/// refused, as is any https-to-http downgrade: the second origin never
/// receives the request, so no credential header can leak to it. Same-origin
/// redirects are followed with headers intact. As defense in depth, if a
/// future code path ever follows a redirect to another origin, it must go
/// through ``requestByStrippingSensitiveHeaders(_:)`` first.
enum HTTPRedirectPolicy {
    /// Statuses URLSession would normally follow when a Location is present.
    static let redirectStatusCodes: Set<Int> = [301, 302, 303, 307, 308]

    static func effectivePort(for url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased()
            && effectivePort(for: lhs) == effectivePort(for: rhs)
    }

    static func isDowngrade(from original: URL, to target: URL) -> Bool {
        original.scheme?.lowercased() == "https" && target.scheme?.lowercased() == "http"
    }

    /// Nil when the redirect may be followed; otherwise a clear refusal reason.
    static func refusalReason(from original: URL, to target: URL) -> String? {
        if sameOrigin(original, target) { return nil }
        if isDowngrade(from: original, to: target) {
            return "The server tried to redirect from https to http; refused"
        }
        return "The server tried to redirect to another origin; refused"
    }

    /// A copy of the request without any credential-carrying header. Defense
    /// in depth for any path that might follow a cross-origin redirect: the
    /// current delegate refuses those instead of following them stripped.
    static func requestByStrippingSensitiveHeaders(_ request: URLRequest) -> URLRequest {
        guard let url = request.url else { return request }
        var stripped = URLRequest(url: url, cachePolicy: request.cachePolicy, timeoutInterval: request.timeoutInterval)
        stripped.httpMethod = request.httpMethod
        stripped.httpBody = request.httpBody
        if let bodyStream = request.httpBodyStream {
            stripped.httpBodyStream = bodyStream
        }
        for (name, value) in request.allHTTPHeaderFields ?? [:] where !HTTPSafeDescription.isSensitiveHeader(name) {
            stripped.setValue(value, forHTTPHeaderField: name)
        }
        return stripped
    }
}

/// A transport abstraction that makes provider implementations testable without network access.
public protocol HTTPTransport: Sendable {
    /// Sends one request and returns the complete response.
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
    /// Streams response bytes, suitable for server-sent events.
    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error>
    /// Opens a connection to `host` ahead of the first real request (TCP, TLS, HTTP/2), with no
    /// credentials, no body and no model usage. Wrappers forward it; the default does nothing.
    func warmUp(host: String, port: Int) async
}

public extension HTTPTransport {
    func warmUp(host: String, port: Int) async {}
}

/// A URLSession-backed transport that reuses one session so HTTP/2 connections can stay warm.
///
/// With a `KeepAlivePolicy` (the default), every https host it talks to keeps its connection open while the app
/// is in use and for `linger` after (one key-less HEAD when the connection has been quiet for `interval`); then
/// nothing more is sent. `nil` turns that off.
public final class URLSessionTransport: HTTPTransport, @unchecked Sendable {
    private let session: URLSession
    private let streamDelegate: HTTPStreamDelegate
    let keepAlive: ConnectionKeepAlive?

    public init(configuration: URLSessionConfiguration = .default, keepAlive policy: KeepAlivePolicy? = .standard) {
        let delegate = HTTPStreamDelegate()
        self.streamDelegate = delegate
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        self.session = session
        keepAlive = policy.map { policy in
            ConnectionKeepAlive(policy: policy, ping: { endpoint in
                await Self.head(session: session, host: endpoint.host, port: endpoint.port)
            })
        }
    }

    deinit {
        if let keepAlive { Task { await keepAlive.stop() } }
    }

    /// Tells the keep-alive that `url`'s host was just used. Only https: a local server needs no warm connection.
    private func noteUse(_ url: URL) {
        guard let keepAlive, url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else { return }
        let port = url.port ?? 443
        Task { await keepAlive.noteUse(host: host, port: port) }
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        noteUse(request.url)
        await Self.openFirst(for: request, session: session)
        let urlRequest = makeURLRequest(request)
        let (data, response) = try await session.data(for: urlRequest)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw VersaillesError.network("Response was not HTTP")
        }
        // A refused cross-origin redirect surfaces here as its unfollowed 3xx
        // response (the delegate is what stops the follow). Translate it into
        // a clear error instead of returning the redirect as a normal result.
        if HTTPRedirectPolicy.redirectStatusCodes.contains(httpResponse.statusCode),
           let location = Self.headerValue("Location", in: httpResponse),
           let target = URL(string: location, relativeTo: request.url)?.absoluteURL,
           let reason = HTTPRedirectPolicy.refusalReason(from: request.url, to: target) {
            throw VersaillesError.network(reason)
        }
        return HTTPResponse(
            statusCode: httpResponse.statusCode,
            headers: Self.headers(from: httpResponse),
            body: data
        )
    }

    public func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        noteUse(request.url)
        if HTTPConnectionScope.requiresFreshConnection {
            return freshStream(request)
        }
        return AsyncThrowingStream<Data, Error> { continuation in
            let task = self.session.dataTask(with: self.makeURLRequest(request))
            self.streamDelegate.register(continuation, for: task.taskIdentifier)
            continuation.onTermination = { _ in
                task.cancel()
                self.streamDelegate.unregister(task.taskIdentifier)
            }
            guard Self.mustOpenFirst(request) else { return task.resume() }
            Task { [session = self.session] in
                await Self.openFirst(for: request, session: session)
                task.resume()
            }
        }
    }

    /// Foundation on Windows never finishes sending a body over HTTP/2's first 64 KB window when it opens the
    /// connection: a request with a picture or a voice in it waits until its timeout. On a connection already open it goes.
    static func mustOpenFirst(_ request: HTTPRequest) -> Bool {
        #if os(Windows)
        request.url.scheme?.lowercased() == "https" && (request.body?.count ?? 0) > 60_000
        #else
        false
        #endif
    }

    private static func openFirst(for request: HTTPRequest, session: URLSession) async {
        guard mustOpenFirst(request), let host = request.url.host else { return }
        await head(session: session, host: host, port: request.url.port ?? 443)
    }

    /// How many requests went out on a session of their own (`HTTPConnectionScope`), for the tests.
    var freshSessionsOpened: Int { freshSessionsLock.withLock { freshSessions } }
    private let freshSessionsLock = NSLock()
    private var freshSessions = 0

    /// One request on a session made for it: a session keeps its own connections, so this one cannot land on
    /// the warm connection of `session`. Same configuration (proxy, timeouts) and the same redirect rules
    /// through a delegate of its own (task identifiers are per session). The session is let go once its one
    /// task ends.
    private func freshStream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        freshSessionsLock.withLock { freshSessions += 1 }
        let configuration: URLSessionConfiguration = session.configuration.copy() as? URLSessionConfiguration
            ?? .default
        let delegate = HTTPStreamDelegate()
        let freshSession = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let urlRequest = makeURLRequest(request)
        return AsyncThrowingStream<Data, Error> { continuation in
            let task = freshSession.dataTask(with: urlRequest)
            delegate.register(continuation, for: task.taskIdentifier)
            continuation.onTermination = { _ in
                task.cancel()
                delegate.unregister(task.taskIdentifier)
            }
            guard Self.mustOpenFirst(request) else {
                task.resume()
                return freshSession.finishTasksAndInvalidate()
            }
            Task {
                await Self.openFirst(for: request, session: freshSession)
                task.resume()
                freshSession.finishTasksAndInvalidate()
            }
        }
    }

    /// Establishes transport connectivity without credentials, a request body, or model usage. The pill opening
    /// counts as a use: the connection is then kept for the keep-alive's `linger`.
    public func warmUp(host: String, port: Int) async {
        guard !host.isEmpty else { return }
        await keepAlive?.noteUse(host: host, port: port)
        await Self.head(session: session, host: host, port: port)
    }

    /// One HEAD with no credentials and no body; its answer does not matter, only the connection it leaves open.
    static func head(session: URLSession, host: String, port: Int) async {
        guard !host.isEmpty else { return }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = port
        guard let url = components.url else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 3
        _ = try? await session.data(for: request)
    }

    private func makeURLRequest(_ request: HTTPRequest) -> URLRequest {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        if let timeout = request.timeout {
            urlRequest.timeoutInterval = Self.timeInterval(timeout)
        }
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        return urlRequest
    }

    private static func headerValue(_ name: String, in response: HTTPURLResponse) -> String? {
        for (key, value) in response.allHeaderFields where String(describing: key).lowercased() == name.lowercased() {
            return String(describing: value)
        }
        return nil
    }

    private static func headers(from response: HTTPURLResponse) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            result[String(describing: key)] = String(describing: value)
        }
        return result
    }

    private static func timeInterval(_ duration: Duration) -> TimeInterval {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000
    }
}

/// Multiplexes URLSession data-task callbacks into independent async streams.
final class HTTPStreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct Lane {
        var continuation: AsyncThrowingStream<Data, Error>.Continuation
        var errorBody = Data()
    }

    private let lock = NSLock()
    private var lanes: [Int: Lane] = [:]
    private var refusedRedirects: [Int: String] = [:]

    func register(_ continuation: AsyncThrowingStream<Data, Error>.Continuation, for taskIdentifier: Int) {
        lock.lock()
        lanes[taskIdentifier] = Lane(continuation: continuation)
        lock.unlock()
    }

    func unregister(_ taskIdentifier: Int) {
        lock.lock()
        lanes.removeValue(forKey: taskIdentifier)
        lock.unlock()
    }

    /// Refuses cross-origin redirects (and https-to-http downgrades) before
    /// URLSession issues the second request, so no credential header reaches
    /// the other origin. Same-origin redirects keep the proposed request and
    /// its headers. `session.data(for:)` consults this delegate too; the
    /// refusal then surfaces to `send` as the unfollowed 3xx response, which
    /// `URLSessionTransport.send` translates into the same clear error.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let target = request.url,
              let original = task.originalRequest?.url ?? task.currentRequest?.url else {
            completionHandler(nil)
            return
        }
        // Compare against both the first request and the current hop, so a
        // chain cannot drift origin one same-looking hop at a time.
        let reason = HTTPRedirectPolicy.refusalReason(from: original, to: target)
            ?? task.currentRequest?.url.flatMap { HTTPRedirectPolicy.refusalReason(from: $0, to: target) }
        if let reason {
            lock.lock()
            refusedRedirects[task.taskIdentifier] = reason
            lock.unlock()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard var lane = lanes[dataTask.taskIdentifier] else {
            lock.unlock()
            return
        }

        let statusCode = (dataTask.response as? HTTPURLResponse)?.statusCode
        if let statusCode, !(200..<300).contains(statusCode) {
            let remainingCapacity = max(0, 4096 - lane.errorBody.count)
            if remainingCapacity > 0 {
                lane.errorBody.append(data.prefix(remainingCapacity))
            }
            lanes[dataTask.taskIdentifier] = lane
            lock.unlock()
            return
        }
        lanes[dataTask.taskIdentifier] = lane
        let continuation = lane.continuation
        lock.unlock()

        continuation.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        lock.lock()
        guard let lane = lanes.removeValue(forKey: task.taskIdentifier) else {
            lock.unlock()
            return
        }
        let statusCode = (task.response as? HTTPURLResponse)?.statusCode
        let refusedReason = refusedRedirects.removeValue(forKey: task.taskIdentifier)
        lock.unlock()

        if let refusedReason {
            lane.continuation.finish(throwing: VersaillesError.network(refusedReason))
            return
        }
        if let error {
            lane.continuation.finish(throwing: error)
            return
        }
        if let statusCode, !(200..<300).contains(statusCode) {
            let text = String(data: lane.errorBody, encoding: .utf8) ?? ""
            lane.continuation.finish(throwing: VersaillesError.http(
                status: statusCode,
                bodyPreview: Redactor.httpBodyPreview(text)
            ))
            return
        }
        lane.continuation.finish()
    }
}
