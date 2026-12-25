#if os(Windows)
import Foundation
import FoundationNetworking
import Testing
import VersaillesCore
@testable import VersaillesProviders

@Test(.timeLimit(.minutes(1)))
func windowsCancellationRacesCompletion() async throws {
    let (events, signal) = AsyncStream<Void>.makeStream()
    let server = try LocalHTTPServer { signal.yield(()) }
    defer { server.stop(); signal.finish() }
    var iterator = events.makeAsyncIterator()
    let transport = URLSessionTransport(keepAlive: nil)
    for i in 0..<360 {
        let path = ["/race/start", "/race/middle", "/race/end", "/race/after", "/challenge"][i % 5]
        let request = HTTPRequest(url: server.url(path), timeout: .seconds(4))
        let consumer = Task {
            if i % 3 == 0 {
                return try await transport.send(request).body
            }
            let stream = HTTPConnectionScope.$requiresFreshConnection.withValue(i % 3 == 1) {
                transport.stream(request)
            }
            var body = Data()
            for try await chunk in stream { body.append(chunk) }
            return body
        }
        if path == "/race/after" {
            let body = try await consumer.value
            #expect(body == Data("ab".utf8))
            consumer.cancel()
        } else {
            _ = await iterator.next()
            consumer.cancel()
            do {
                _ = try await consumer.value
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch VersaillesError.http(status: 401, bodyPreview: _) where path == "/challenge" {
            }
        }
    }
    #expect(server.recordedRequests.count == 360)
}
#endif
