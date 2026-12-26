import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestServer
import VersaillesTestSupport

@Test func mockHTTPTransportMatchesURLAndBodyAndRecordsRequests() async throws {
    let url = URL(string: "https://example.com/decision")!
    let body = Data("{\"question\":true}".utf8)
    let transport = MockHTTPTransport(routes: [
        MockHTTPRoute(
            url: url,
            bodyMatcher: .exact(body),
            response: HTTPResponse(statusCode: 200, headers: ["content-type": "application/json"], body: Data("{\"ok\":true}".utf8))
        ),
    ])
    let request = HTTPRequest(url: url, method: "post", headers: ["authorization": "Bearer redacted"], body: body)

    let response = try await transport.send(request)

    #expect(response.statusCode == 200)
    #expect(String(data: response.body, encoding: .utf8) == "{\"ok\":true}")
    #expect(transport.recordedRequests() == [request])
    #expect(transport.recordedRequests().first?.method == "POST")
}

@Test func mockHTTPTransportStreamsScriptedChunks() async throws {
    let url = URL(string: "https://example.com/stream")!
    let transport = MockHTTPTransport(routes: [
        MockHTTPRoute(
            url: url,
            response: HTTPResponse(statusCode: 200),
            streamChunks: [Data("data: one\n".utf8), Data("data: two\n".utf8)]
        ),
    ])

    var chunks: [String] = []
    for try await chunk in transport.stream(HTTPRequest(url: url)) {
        chunks.append(String(data: chunk, encoding: .utf8) ?? "")
    }

    #expect(chunks == ["data: one\n", "data: two\n"])
    #expect(transport.recordedRequests().count == 1)
}

@Test func mockHTTPTransportStreamEndsAsRedactedHTTPErrorForNon2xx() async throws {
    let url = URL(string: "https://example.com/unavailable")!
    let transport = MockHTTPTransport(routes: [
        MockHTTPRoute(url: url, response: HTTPResponse(
            statusCode: 503,
            body: Data("api_key=urlsessionsecretvalue123".utf8)
        )),
    ])
    var caught: VersaillesError?

    do {
        for try await _ in transport.stream(HTTPRequest(url: url)) {}
    } catch let error as VersaillesError {
        caught = error
    }

    guard case let .http(status, bodyPreview) = caught else {
        Issue.record("Expected redacted HTTP error, got \(String(describing: caught))")
        return
    }
    #expect(status == 503)
    #expect(!bodyPreview.contains("urlsessionsecretvalue123"))
    #expect(bodyPreview.contains("api_key=<redacted>"))
}

@Test func mockHTTPTransportThrowsWhenNoRouteMatches() async {
    let transport = MockHTTPTransport()
    do {
        _ = try await transport.send(HTTPRequest(url: URL(string: "https://example.com")!))
        Issue.record("Expected no matching route to throw")
    } catch {
        #expect(error is VersaillesError)
    }
}

@Test func httpRequestAndResponseDescriptionsAndDumpsRedactSensitiveMaterial() {
    let secretHeader = "headersecretvalue123"
    let secretCookie = "cookiesecretvalue123"
    let secretBody = "bodysecretvalue123"
    let request = HTTPRequest(
        url: URL(string: "https://user:passwordsecret123@example.com/path?api_key=querysecret123")!,
        method: "POST",
        headers: [
            "Authorization": "Bearer \(secretHeader)",
            "X-API-Key": secretHeader,
            "X-Goog-Api-Key": secretHeader,
            "Cookie": secretCookie,
            "Proxy-Authorization": "Basic \(secretHeader)",
        ],
        body: Data(secretBody.utf8)
    )
    let response = HTTPResponse(
        statusCode: 401,
        headers: ["X-API-Key": secretHeader],
        body: Data(secretBody.utf8)
    )

    var requestDump = ""
    var responseDump = ""
    dump(request, to: &requestDump)
    dump(response, to: &responseDump)
    let surfaces = [
        String(describing: request),
        String(reflecting: request),
        requestDump,
        String(describing: response),
        String(reflecting: response),
        responseDump,
    ]

    for surface in surfaces {
        for leaked in [secretHeader, secretCookie, secretBody, "passwordsecret123", "querysecret123"] {
            #expect(!surface.contains(leaked), "Leaked \(leaked) in \(surface)")
        }
    }

    let requestDescription = String(describing: request)
    for header in ["Authorization", "X-API-Key", "X-Goog-Api-Key", "Cookie", "Proxy-Authorization"] {
        #expect(requestDescription.contains("\(header): <redacted>"))
    }
    #expect(requestDump.contains("<redacted>"))
}


@Test func httpRequestEncodingRedactsSensitiveHeadersWithoutChangingTheRequest() throws {
    let authorization = "authorizationsecretvalue123"
    let apiKey = "apikeysecretvalue123"
    let googAPIKey = "googsecretvalue123"
    let cookie = "cookiesecretvalue456"
    let proxyAuthorization = "proxysecretvalue123"
    let body = Data(#"{"prompt":"hello"}"#.utf8)
    let request = HTTPRequest(
        url: URL(string: "https://example.com/v1/generate")!,
        method: "POST",
        headers: [
            "Authorization": "Bearer \(authorization)",
            "x-api-key": apiKey,
            "x-goog-api-key": googAPIKey,
            "Cookie": cookie,
            "Proxy-Authorization": "Basic \(proxyAuthorization)",
            "Content-Type": "application/json",
        ],
        body: body,
        timeout: .milliseconds(250)
    )

    let encoded = try JSONEncoder().encode(request)
    let jsonText = String(data: encoded, encoding: .utf8) ?? ""
    for secret in [authorization, apiKey, googAPIKey, cookie, proxyAuthorization] {
        #expect(!jsonText.contains(secret), "Encoded HTTPRequest leaked \(secret)")
    }

    let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
    let encodedHeaders = object?["headers"] as? [String: String]
    #expect(encodedHeaders?["Authorization"] == "<redacted>")
    #expect(encodedHeaders?["x-api-key"] == "<redacted>")
    #expect(encodedHeaders?["x-goog-api-key"] == "<redacted>")
    #expect(encodedHeaders?["Cookie"] == "<redacted>")
    #expect(encodedHeaders?["Proxy-Authorization"] == "<redacted>")
    #expect(encodedHeaders?["Content-Type"] == "application/json")

    #expect(request.headers["Authorization"] == "Bearer \(authorization)")
    #expect(request.headers["x-api-key"] == apiKey)
    #expect(request.headers["x-goog-api-key"] == googAPIKey)
    #expect(request.headers["Cookie"] == cookie)
    #expect(request.headers["Proxy-Authorization"] == "Basic \(proxyAuthorization)")

    let decoded = try JSONDecoder().decode(HTTPRequest.self, from: encoded)
    #expect(decoded.headers["Authorization"] == "<redacted>")
    #expect(decoded.headers["x-api-key"] == "<redacted>")
    #expect(decoded.headers["x-goog-api-key"] == "<redacted>")
    #expect(decoded.headers["Cookie"] == "<redacted>")
    #expect(decoded.headers["Proxy-Authorization"] == "<redacted>")
    #expect(decoded.headers["Content-Type"] == "application/json")
    #expect(decoded.body == body)
    #expect(decoded.timeout == request.timeout)
}

@Test func httpRequestAndResponseRoundTripThroughCodable() throws {
    let request = HTTPRequest(
        url: URL(string: "https://example.com/api?q=versailles")!,
        method: "post",
        headers: ["Content-Type": "application/json"],
        body: Data(#"{"hello":"world"}"#.utf8),
        timeout: .milliseconds(250)
    )
    let response = HTTPResponse(
        statusCode: 201,
        headers: ["Content-Type": "application/json"],
        body: Data(#"{"ok":true}"#.utf8)
    )

    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    #expect(try decoder.decode(HTTPRequest.self, from: encoder.encode(request)) == request)
    #expect(try decoder.decode(HTTPResponse.self, from: encoder.encode(response)) == response)
}

@Test func urlSessionTransportSendReturnsLoopbackResponse() async throws {
    let server = try LocalHTTPServer()
    defer { server.stop() }
    let transport = URLSessionTransport()

    let response = try await transport.send(HTTPRequest(url: server.url("/ok")))

    #expect(response.statusCode == 200)
    #expect(String(data: response.body, encoding: .utf8) == "ok")
}

@Test func urlSessionTransportStreamsLoopbackChunks() async throws {
    let server = try LocalHTTPServer()
    defer { server.stop() }
    let transport = URLSessionTransport()

    var received = Data()
    for try await chunk in transport.stream(HTTPRequest(url: server.url("/stream"))) {
        received.append(chunk)
    }

    #expect(String(data: received, encoding: .utf8) == "data: one\n\ndata: two\n\n")
}

@Test func urlSessionTransportStreamEndsAsRedactedHTTPErrorForNon2xx() async throws {
    let server = try LocalHTTPServer()
    defer { server.stop() }
    let transport = URLSessionTransport()
    var caught: VersaillesError?

    do {
        for try await _ in transport.stream(HTTPRequest(url: server.url("/teapot"))) {}
    } catch let error as VersaillesError {
        caught = error
    }

    guard case let .http(status, bodyPreview) = caught else {
        Issue.record("Expected redacted HTTP error, got \(String(describing: caught))")
        return
    }
    #expect(status == 418)
    #expect(!bodyPreview.contains("urlsessionsecretvalue123"))
    #expect(bodyPreview.contains("api_key=<redacted>"))
}

@Test func urlSessionTransportStreamCancellationReachesLoopbackConnection() async throws {
    let server = try LocalHTTPServer()
    defer { server.stop() }
    let transport = URLSessionTransport()
    let stream = transport.stream(HTTPRequest(url: server.url("/stream-endless")))
    let firstChunk = FirstChunkSignal()
    let consumer = Task {
        do {
            var signaledFirstChunk = false
            for try await _ in stream {
                if !signaledFirstChunk {
                    signaledFirstChunk = true
                    // Receiving a chunk proves the loopback connection is established
                    // and the server is inside its endless write loop.
                    await firstChunk.signal()
                }
            }
        } catch {
            // Cancellation is the expected outcome; the server-side close is asserted below.
        }
    }

    // Cancel only after the first chunk arrives: a fixed sleep can fire before the
    // connection starts on a slow/shared CI runner, in which case the server may
    // never attempt the write that would fail. The timeout is a deadline safety
    // net against a real hang, not an expected wait.
    let receivedFirstChunk = await httpTransportWaitUntil(timeout: .seconds(60)) {
        await firstChunk.hasSignaled
    }
    #expect(receivedFirstChunk)
    consumer.cancel()
    _ = await consumer.value

    // Deadline, not a fixed wait: polling stops as soon as the server observes the
    // closed connection, and the generous bound only guards against a real failure
    // (e.g. a transport that never cancels its network task) hanging forever.
    let observedClose = await httpTransportWaitUntil(timeout: .seconds(60)) {
        server.observedWriteFailures > 0
    }
    #expect(observedClose)
}

@Test func httpRequestEncodingStripsURLUserinfoButDecodesLegacyJSONWithUserinfo() throws {
    let user = "userinfouser123"
    let password = "userinfopassword123"
    let request = HTTPRequest(
        url: URL(string: "https://\(user):\(password)@example.com/v1/path?q=versailles")!,
        method: "POST",
        headers: ["Content-Type": "application/json"],
        body: Data(#"{"ok":true}"#.utf8)
    )
    let userOnly = HTTPRequest(url: URL(string: "https://\(user)@example.com/only")!)

    let encoded = try JSONEncoder().encode(request)
    let jsonText = String(data: encoded, encoding: .utf8) ?? ""
    #expect(!jsonText.contains(user), "Encoded HTTPRequest leaked the URL user")
    #expect(!jsonText.contains(password), "Encoded HTTPRequest leaked the URL password")
    #expect(!String(data: try JSONEncoder().encode(userOnly), encoding: .utf8)!.contains(user))

    // The in-memory request is untouched; only the encoded form loses userinfo.
    #expect(request.url.user == user)
    #expect(request.url.password == password)

    let decoded = try JSONDecoder().decode(HTTPRequest.self, from: encoded)
    #expect(decoded.url.user == nil)
    #expect(decoded.url.password == nil)
    #expect(decoded.url.host == "example.com")
    #expect(decoded.url.path == "/v1/path")
    #expect(decoded.url.query == "q=versailles")
    #expect(decoded.method == "POST")
    #expect(decoded.body == request.body)

    // Compatibility: JSON written before this fix, carrying userinfo, still decodes.
    let legacy = Data(#"{"url":"https://legacyuser:legacypass@example.com/ok","method":"GET","headers":{}}"#.utf8)
    let legacyDecoded = try JSONDecoder().decode(HTTPRequest.self, from: legacy)
    #expect(legacyDecoded.url.user == "legacyuser")
    #expect(legacyDecoded.url.host == "example.com")
}

@Test func crossOriginRedirectIsRefusedAndSecondServerReceivesNothing() async throws {
    let first = try LocalHTTPServer()
    defer { first.stop() }
    let second = try LocalHTTPServer()
    defer { second.stop() }
    first.redirectLocation = second.url("/target").absoluteString
    let transport = URLSessionTransport()
    let secrets = ["googsecretvalue123", "anthropicsecretvalue123", "bearersecretvalue123"]
    let request = HTTPRequest(
        url: first.url("/redirect-elsewhere"),
        headers: [
            "Authorization": "Bearer \(secrets[2])",
            "x-goog-api-key": secrets[0],
            "x-api-key": secrets[1],
            "anthropic-api-key": secrets[1],
        ]
    )

    var caught: VersaillesError?
    do {
        _ = try await transport.send(request)
        Issue.record("Expected the cross-origin redirect to be refused")
    } catch let error as VersaillesError {
        caught = error
    }

    guard case let .network(message) = caught else {
        Issue.record("Expected a clear network refusal, got \(String(describing: caught))")
        return
    }
    #expect(message.contains("redirect"))
    #expect(message.contains("another origin"))
    #expect(message.contains("refused"))
    for secret in secrets {
        #expect(!message.contains(secret))
    }
    // The decisive proof: the second origin never received any request.
    #expect(second.recordedRequests.isEmpty)
    #expect(first.recordedRequests.map(\.path) == ["/redirect-elsewhere"])
}

@Test func crossOriginRedirectIsRefusedForStreamingAndSecondServerReceivesNothing() async throws {
    let first = try LocalHTTPServer()
    defer { first.stop() }
    let second = try LocalHTTPServer()
    defer { second.stop() }
    first.redirectLocation = second.url("/stream").absoluteString
    let transport = URLSessionTransport()

    var caught: VersaillesError?
    do {
        for try await _ in transport.stream(HTTPRequest(
            url: first.url("/redirect-elsewhere"),
            headers: ["x-goog-api-key": "googsecretvalue123", "x-api-key": "anthropicsecretvalue123"]
        )) {}
        Issue.record("Expected the cross-origin redirect to be refused")
    } catch let error as VersaillesError {
        caught = error
    }

    guard case let .network(message) = caught else {
        Issue.record("Expected a clear network refusal, got \(String(describing: caught))")
        return
    }
    #expect(message.contains("redirect"))
    #expect(message.contains("refused"))
    #expect(second.recordedRequests.isEmpty)
}

@Test func sameOriginRedirectIsFollowedKeepingHeaders() async throws {
    let server = try LocalHTTPServer()
    defer { server.stop() }
    let transport = URLSessionTransport()

    let response = try await transport.send(HTTPRequest(
        url: server.url("/redirect-same"),
        headers: [
            "x-goog-api-key": "googsecretvalue123",
            "x-api-key": "anthropicsecretvalue123",
            "anthropic-api-key": "anthropicsecretvalue123",
            "X-Custom-Header": "customvalue123",
        ]
    ))

    #expect(response.statusCode == 200)
    #expect(String(data: response.body, encoding: .utf8) == "ok")
    #expect(server.recordedRequests.map(\.path) == ["/redirect-same", "/ok"])
    let followed = server.recordedRequests.last?.headers
    #expect(followed?["x-goog-api-key"] == "googsecretvalue123")
    #expect(followed?["x-api-key"] == "anthropicsecretvalue123")
    #expect(followed?["anthropic-api-key"] == "anthropicsecretvalue123")
    #expect(followed?["x-custom-header"] == "customvalue123")
}

@Test func httpsToHTTPRedirectIsRefused() async throws {
    // A plain loopback server cannot speak TLS, so the downgrade is exercised
    // through the redirect policy and the real delegate entry point with an
    // unresumed task carrying an https original request. The cross-origin
    // scheme-change path is the same refusal, proven against real servers above.
    let httpsURL = URL(string: "https://example.com:8443/v1")!
    let httpURL = URL(string: "http://example.com:8443/v1")!
    #expect(HTTPRedirectPolicy.refusalReason(from: httpsURL, to: httpURL)?.contains("https to http") == true)
    #expect(HTTPRedirectPolicy.sameOrigin(URL(string: "https://example.com/v1")!, httpsURL) == false)
    #expect(HTTPRedirectPolicy.sameOrigin(URL(string: "https://example.com/v1")!, URL(string: "https://EXAMPLE.com:443/other")!))
    #expect(HTTPRedirectPolicy.sameOrigin(URL(string: "http://example.com/v1")!, URL(string: "http://example.com:80/other")!))
    #expect(HTTPRedirectPolicy.refusalReason(from: httpsURL, to: URL(string: "https://example.com:8443/next")!) == nil)

    let delegate = HTTPStreamDelegate()
    let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
    var original = URLRequest(url: httpsURL)
    original.setValue("Bearer bearersecretvalue123", forHTTPHeaderField: "Authorization")
    let task = session.dataTask(with: original)
    defer { task.cancel() }
    let response = HTTPURLResponse(url: httpsURL, statusCode: 302, httpVersion: nil, headerFields: nil)!

    var downgradeCalled = false
    var downgradeCompleted: URLRequest?
    delegate.urlSession(
        session, task: task, willPerformHTTPRedirection: response,
        newRequest: URLRequest(url: httpURL)
    ) { downgradeCalled = true; downgradeCompleted = $0 }
    #expect(downgradeCalled)
    #expect(downgradeCompleted == nil)

    var sameOriginRequest = URLRequest(url: URL(string: "https://example.com:8443/next")!)
    sameOriginRequest.setValue("googsecretvalue123", forHTTPHeaderField: "x-goog-api-key")
    var sameOriginCalled = false
    var sameOriginCompleted: URLRequest?
    delegate.urlSession(
        session, task: task, willPerformHTTPRedirection: response,
        newRequest: sameOriginRequest
    ) { sameOriginCalled = true; sameOriginCompleted = $0 }
    #expect(sameOriginCalled)
    #expect(sameOriginCompleted?.value(forHTTPHeaderField: "x-goog-api-key") == "googsecretvalue123")
}

@Test func strippingSensitiveHeadersRemovesEveryCredentialHeader() {
    var request = URLRequest(url: URL(string: "https://example.com/v1")!)
    request.httpMethod = "POST"
    request.httpBody = Data("body".utf8)
    for (name, value) in [
        "Authorization": "Bearer bearersecretvalue123",
        "x-api-key": "anthropicsecretvalue123",
        "x-goog-api-key": "googsecretvalue123",
        "api-key": "apikeysecretvalue123",
        "anthropic-api-key": "anthropicsecretvalue123",
        "anthropic-version": "2023-06-01",
        "Cookie": "cookiesecretvalue123",
        "Proxy-Authorization": "Basic proxysecretvalue123",
        "X-Custom-Token": "tokensecretvalue123",
        "Content-Type": "application/json",
        "X-Custom-Header": "customvalue123",
    ] {
        request.setValue(value, forHTTPHeaderField: name)
    }

    let stripped = HTTPRedirectPolicy.requestByStrippingSensitiveHeaders(request)
    let remaining = stripped.allHTTPHeaderFields?.keys.map { $0.lowercased() } ?? []
    for sensitive in ["authorization", "x-api-key", "x-goog-api-key", "api-key", "anthropic-api-key", "anthropic-version", "cookie", "proxy-authorization", "x-custom-token"] {
        #expect(!remaining.contains(sensitive), "\(sensitive) survived stripping")
    }
    #expect(stripped.value(forHTTPHeaderField: "Content-Type") == "application/json")
    #expect(stripped.value(forHTTPHeaderField: "X-Custom-Header") == "customvalue123")
    #expect(stripped.httpMethod == "POST")
    #expect(stripped.httpBody == Data("body".utf8))
    #expect(stripped.url == request.url)
}

/// One-way signal set when the stream consumer receives its first chunk.
private actor FirstChunkSignal {
    private var signaled = false

    func signal() {
        signaled = true
    }

    var hasSignaled: Bool { signaled }
}

/// Polls `condition` until it holds or `timeout` elapses; returns the final value.
private func httpTransportWaitUntil(
    timeout: Duration = .seconds(60),
    _ condition: @Sendable () async -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}
