import Foundation
import Testing
@testable import VersaillesProviders

/// M1 (21/12/2026): the planner's one new try after a late first text goes out on a session of its
/// own, so it cannot wait on the warm connection the first call waited on.
@Suite("HTTPConnectionScope")
struct FreshConnectionTests {
    @Test("Inside the scope a stream uses a session of its own and reads the same bytes")
    func freshScopeUsesItsOwnSession() async throws {
        let server = try LocalHTTPServer()
        defer { server.stop() }
        let transport = URLSessionTransport(keepAlive: nil)

        var warm = Data()
        for try await chunk in transport.stream(HTTPRequest(url: server.url("/stream"))) { warm.append(chunk) }
        #expect(transport.freshSessionsOpened == 0)

        let fresh = try await HTTPConnectionScope.$requiresFreshConnection.withValue(true) {
            // Started inside the scope, as a generator's request task is.
            try await Task {
                var received = Data()
                for try await chunk in transport.stream(HTTPRequest(url: server.url("/stream"))) { received.append(chunk) }
                return received
            }.value
        }
        #expect(transport.freshSessionsOpened == 1)
        #expect(fresh == warm)
        #expect(String(data: fresh, encoding: .utf8) == "data: one\n\ndata: two\n\n")

        // Outside the scope again: back on the warm session.
        for try await _ in transport.stream(HTTPRequest(url: server.url("/stream"))) {}
        #expect(transport.freshSessionsOpened == 1)
    }
}
