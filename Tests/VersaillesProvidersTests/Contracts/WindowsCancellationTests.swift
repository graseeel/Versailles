#if os(Windows)
import Foundation
import FoundationNetworking
import Testing
import VersaillesCore
@testable import VersaillesProviders
import VersaillesTestServer

@Test(.timeLimit(.minutes(1)))
func windowsCancellationRacesCompletion() async throws {
    let (events, signal) = AsyncStream<Void>.makeStream()
    let server = try LocalHTTPServer { signal.yield(()) }
    defer {
        server.stop()
        signal.finish()
    }
    var iterator = events.makeAsyncIterator()
    let transport = URLSessionTransport(keepAlive: nil)
    // Cancel on server events, including the last write of an authentication challenge.
    // Every third request is buffered, the others stream on a new or a shared connection.
    for i in 0..<360 {
        let path = ["/race/start", "/race/middle", "/race/end", "/race/after", "/challenge"][i % 5]
        let request = HTTPRequest(url: server.url(path), timeout: .seconds(4))
        let consumer = Task {
            do {
                if i % 3 == 0 {
                    return try await transport.send(request).body
                }
                let stream = HTTPConnectionScope.$requiresFreshConnection.withValue(i % 3 == 1) {
                    transport.stream(request)
                }
                var body = Data()
                for try await chunk in stream { body.append(chunk) }
                return body
            } catch {
                // A connection error before the server saw this request must also wake the test.
                if case VersaillesError.http(status: 401, bodyPreview: _) = error, path == "/challenge" {
                    return Data()
                }
                if !Task.isCancelled { signal.finish() }
                throw error
            }
        }
        if path == "/race/after" {
            let body = try await consumer.value
            #expect(body == Data("ab".utf8))
            consumer.cancel()
        } else {
            guard await iterator.next() != nil else { _ = try await consumer.value; return }
            consumer.cancel()
            do {
                _ = try await consumer.value
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            }
        }
    }
    #expect(server.recordedRequests.count == 360)
}

@Test func windowsNeverReplaysReportsOrAcceptsRedirectCredentials() async throws {
    let server = try LocalHTTPServer()
    defer { server.stop() }
    let session = WindowsHTTPSession()
    let request = HTTPRequest(url: server.url("/redirect-same"), method: "POST", body: Data("test".utf8))
    let response = try await session.send(request, redirects: .refuse)
    #expect(response.statusCode == 302)
    #expect(server.recordedRequests.map(\.path) == ["/redirect-same"])
    server.redirectLocation = "http://user@127.0.0.1:\(server.port)/target"
    await #expect(throws: (any Error).self) {
        try await URLSessionTransport().send(HTTPRequest(url: server.url("/redirect-elsewhere")))
    }
    #expect(server.recordedRequests.map(\.path) == ["/redirect-same", "/redirect-elsewhere"])
}

@Test func windowsValidatesEachUpdateRedirectBeforeReadingTheBody() async throws {
    let server = try LocalHTTPServer()
    defer { server.stop() }
    let session = WindowsHTTPSession()
    let request = HTTPRequest(url: server.url("/redirect-same"))
    enum Stop: Error { case refused, tooLarge }
    await #expect(throws: Stop.refused) {
        try await session.download(request, redirects: .validate { _, _ in throw Stop.refused },
                                   headers: { _ in Issue.record("Unexpected headers") },
                                   chunk: { _ in Issue.record("Unexpected bytes") })
    }
    #expect(server.recordedRequests.count == 1)
    await #expect(throws: Stop.tooLarge) {
        try await session.download(request, redirects: .validate { _, _ in },
                                   headers: { response in
                                       #expect(response.statusCode == 200)
                                       throw Stop.tooLarge
                                   }, chunk: { _ in Issue.record("Read past the limit") })
    }
    #expect(server.recordedRequests.map(\.path) == ["/redirect-same", "/redirect-same", "/ok"])
}

@Test func windowsReusesTheConnectionWithoutCookiesOrCachedAnswers() async throws {
    let server = try LocalHTTPServer()
    defer { server.stop() }
    let transport = URLSessionTransport(keepAlive: nil)
    let request = HTTPRequest(url: server.url("/again"), timeout: .seconds(5))
    let first = try await transport.send(request)
    let second = try await transport.send(request)
    #expect(first.body == Data("one".utf8))
    #expect(second.body == Data("two".utf8))
    #expect(server.recordedRequests.map(\.path) == ["/again", "/again"])
    #expect(server.recordedRequests.last?.headers["cookie"] == nil)
}

/// Sending the same request twice is only for the failures that cannot have delivered it: WinHTTP asking to resent
/// (12032), or the connection dying before the send completed (12030 with nothing sent). Once sent, never again,
/// and never a second time.
@Test func windowsResendsOnlyWhatWasNotSent() {
    #expect(WinHTTPResend.allowed(code: 12032, sent: false, retried: false))
    #expect(WinHTTPResend.allowed(code: 12032, sent: true, retried: false))
    #expect(WinHTTPResend.allowed(code: 12030, sent: false, retried: false))
    #expect(!WinHTTPResend.allowed(code: 12030, sent: true, retried: false))
    #expect(!WinHTTPResend.allowed(code: 12032, sent: false, retried: true))
    #expect(!WinHTTPResend.allowed(code: 12030, sent: false, retried: true))
    #expect(!WinHTTPResend.allowed(code: 12002, sent: false, retried: false))
    #expect(!WinHTTPResend.allowed(code: 12029, sent: false, retried: false))
    #expect(!WinHTTPResend.allowed(code: 0, sent: false, retried: false))
}

/// Between two requests of a person the server closes the kept connection. The next request opens another by itself.
@Test(.timeLimit(.minutes(1))) func windowsSendsAgainAfterTheServerLeft() async throws {
    let (noticed, signal) = AsyncStream<Void>.makeStream()
    let server = try LocalHTTPServer { signal.yield(()) }
    defer { server.stop() }
    var iterator = noticed.makeAsyncIterator()
    let transport = URLSessionTransport(keepAlive: nil)
    for _ in 0..<20 {
        let request = HTTPRequest(url: server.url("/leaves"), method: "POST", body: Data("test".utf8), timeout: .seconds(5))
        #expect(try await transport.send(request).body == Data("ok".utf8))
        // One sent before Windows knows is lost with the connection, and is never sent twice.
        #expect(await iterator.next() != nil)
    }
    #expect(server.recordedRequests.count == 20)
}

/// The server sends one event and says nothing more until the client leaves. A read that waits for a full buffer,
/// or for the end of the answer, never sees the event: the server gives up after three seconds and nobody closed.
@Test func windowsGetsTheFirstEventWhileTheServerIsStillAnswering() async throws {
    let (closed, signal) = AsyncStream<Void>.makeStream()
    let server = try LocalHTTPServer { signal.yield(()) }
    defer { server.stop() }
    let consumer = Task {
        var pieces: [Data] = []
        let request = HTTPRequest(url: server.url("/pause"), timeout: .seconds(5))
        for try await piece in URLSessionTransport(keepAlive: nil).stream(request) {
            pieces.append(piece)
            withUnsafeCurrentTask { $0?.cancel() }
        }
        return pieces
    }
    #expect(try await consumer.value == [Data("first".utf8)])
    // A new complete request proves the serial server already left the paused connection.
    _ = try await URLSessionTransport().send(HTTPRequest(url: server.url("/ok"), timeout: .seconds(5)))
    signal.finish()
    var iterator = closed.makeAsyncIterator()
    #expect(await iterator.next() != nil)
    // Compression could hold an event back.
    #expect(server.recordedRequests.first?.headers["accept-encoding"] == nil)
}

/// The timeout is for silence, as in URLSession: an answer that keeps coming may take longer than it.
@Test func windowsTimeoutCountsSilenceNotTheWholeAnswer() async throws {
    let server = try LocalHTTPServer()
    defer { server.stop() }
    var body = Data()
    for try await piece in URLSessionTransport(keepAlive: nil)
        .stream(HTTPRequest(url: server.url("/slow"), timeout: .seconds(2))) { body.append(piece) }
    #expect(body == Data("123456".utf8))
    let error = await #expect(throws: URLError.self) {
        for try await _ in URLSessionTransport(keepAlive: nil)
            .stream(HTTPRequest(url: server.url("/pause"), timeout: .milliseconds(500))) {}
    }
    #expect(error?.code == .timedOut)
}

/// A local model usually listens on 127.0.0.1 only, while "localhost" is first ::1.
@Test func windowsReachesALocalServerByName() async throws {
    let server = try LocalHTTPServer()
    defer { server.stop() }
    let url = try #require(URL(string: "http://localhost:\(server.port)/ok"))
    let request = HTTPRequest(url: url, headers: ["User-Agent": "test"], timeout: .seconds(10))
    #expect(try await URLSessionTransport(keepAlive: nil).send(request).body == Data("ok".utf8))
    #expect(server.recordedRequests.first?.headers["user-agent"] == "test")
}

/// Explicit opt-in for the Windows machine. Never sends app data, not even its name.
@Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_TEST_PUBLIC_STREAM"] == "1"), arguments: [
    ("https://speed.cloudflare.com/__down?bytes=131072", 131_072, Duration.zero),
    // One byte every half second for three seconds: the first one cannot wait for the last.
    ("https://httpbin.org/drip?duration=3&numbytes=6&delay=0", 6, .seconds(1.5)),
])
func windowsPublicStream(address: String, bytes: Int, spread: Duration) async throws {
    let url = try #require(URL(string: address))
    let request = HTTPRequest(url: url, headers: ["User-Agent": "test"], timeout: .seconds(15))
    var count = 0
    var total = 0
    let start = ContinuousClock.now
    var first: Duration?
    for try await piece in URLSessionTransport(keepAlive: nil).stream(request) {
        first = first ?? start.duration(to: .now)
        count += 1
        total += piece.count
    }
    let all = start.duration(to: .now)
    print("Public stream: \(count) pieces, \(total) bytes, first after \(first ?? all), all after \(all)")
    #expect(total == bytes)
    #expect(count > 1)
    #expect(all - (first ?? all) >= spread)
}

/// A picture or a voice is more than the 64 KB that HTTP/2 lets go before the server answers. Foundation never finished
/// sending it on a connection just opened.
@Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_TEST_PUBLIC_STREAM"] == "1"))
func windowsSendsALargeBodyOverHTTP2OnAColdConnection() async throws {
    let request = HTTPRequest(url: try #require(URL(string: "https://httpbin.org/post")), method: "POST",
                              headers: ["User-Agent": "test", "Content-Type": "text/plain"],
                              body: Data(repeating: 65, count: 200_000), timeout: .seconds(20))
    let start = ContinuousClock.now
    let response = try await URLSessionTransport(keepAlive: nil).send(request)
    print("Public body: 200000 bytes answered \(response.statusCode) after \(start.duration(to: .now))")
    #expect(response.statusCode == 200)
    #expect(response.body.count > 200_000, "the server repeats what it got")
}
#endif
