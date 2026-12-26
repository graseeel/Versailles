import Foundation
import VersaillesCore
import VersaillesProviders

/// A body matching rule for `MockHTTPTransport`.
public enum MockHTTPBodyMatcher: Hashable, Sendable {
    case any
    case none
    case exact(Data)
}

/// One scripted HTTP route.
public struct MockHTTPRoute: Hashable, Sendable {
    public var url: URL
    public var bodyMatcher: MockHTTPBodyMatcher
    public var response: HTTPResponse?
    public var error: VersaillesError?
    public var streamChunks: [Data]?

    public init(
        url: URL,
        bodyMatcher: MockHTTPBodyMatcher = .any,
        response: HTTPResponse? = nil,
        error: VersaillesError? = nil,
        streamChunks: [Data]? = nil
    ) {
        self.url = url
        self.bodyMatcher = bodyMatcher
        self.response = response
        self.error = error
        self.streamChunks = streamChunks
    }
}

/// An HTTP transport fake that matches requests by URL and body and records every request.
public final class MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    private struct State {
        var routes: [MockHTTPRoute]
        var requests: [HTTPRequest] = []
    }

    private let state: LockedState<State>

    public init(routes: [MockHTTPRoute] = []) {
        self.state = LockedState(State(routes: routes))
    }

    /// Adds a scripted route; later routes win when several match.
    public func addRoute(_ route: MockHTTPRoute) {
        state.withValue { $0.routes.append(route) }
    }

    /// Adds a response route for a URL.
    public func addResponse(_ response: HTTPResponse, for url: URL, bodyMatcher: MockHTTPBodyMatcher = .any) {
        addRoute(MockHTTPRoute(url: url, bodyMatcher: bodyMatcher, response: response))
    }

    /// Returns requests received so far.
    public func recordedRequests() -> [HTTPRequest] {
        state.withValue { $0.requests }
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let route = try recordAndMatch(request)
        if let error = route.error {
            throw error
        }
        guard let response = route.response else {
            throw VersaillesError.invalidInput("MockHTTPTransport route has no response")
        }
        return response
    }

    public func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        let matchedRoute: MockHTTPRoute?
        do {
            matchedRoute = try recordAndMatch(request)
        } catch {
            matchedRoute = nil
        }

        return AsyncThrowingStream { continuation in
            guard let route = matchedRoute else {
                continuation.finish(throwing: VersaillesError.invalidInput("MockHTTPTransport has no matching route"))
                return
            }
            if let error = route.error {
                continuation.finish(throwing: error)
                return
            }
            if let response = route.response, !(200..<300).contains(response.statusCode) {
                let text = String(data: response.body.prefix(4096), encoding: .utf8) ?? ""
                continuation.finish(throwing: VersaillesError.http(
                    status: response.statusCode,
                    bodyPreview: Redactor.httpBodyPreview(text)
                ))
                return
            }
            if let chunks = route.streamChunks {
                for chunk in chunks {
                    continuation.yield(chunk)
                }
            } else if let body = route.response?.body, !body.isEmpty {
                continuation.yield(body)
            }
            continuation.finish()
        }
    }

    private func recordAndMatch(_ request: HTTPRequest) throws -> MockHTTPRoute {
        try state.withValue { value in
            value.requests.append(request)
            guard let route = value.routes.reversed().first(where: { route in
                guard route.url == request.url else { return false }
                switch route.bodyMatcher {
                case .any:
                    return true
                case .none:
                    return request.body == nil
                case let .exact(body):
                    return request.body == body
                }
            }) else {
                throw VersaillesError.invalidInput("MockHTTPTransport has no matching route")
            }
            return route
        }
    }
}
