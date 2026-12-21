import Foundation
import VersaillesCore
import VersaillesProviders

/// One scripted step executed by `ScriptedSSEHTTPTransport.stream(_:)`.
public enum ScriptedSSEStep: Sendable {
    /// Yields one raw byte chunk to the consumer.
    case chunk(Data)
    /// Waits for `duration` before executing the next step (cancellation-aware).
    case delay(Duration)
    /// Suspends until the consumer cancels the stream (useful for testing immediate cancellation).
    case waitUntilCancelled
    /// Terminates the stream by throwing an error.
    case fail(any Error)

    /// Convenience helper for yielding a UTF-8 string chunk.
    public static func text(_ string: String) -> ScriptedSSEStep {
        .chunk(Data(string.utf8))
    }
}

/// An HTTP transport fake built for deterministic SSE streaming and cancellation tests.
public final class ScriptedSSEHTTPTransport: HTTPTransport, @unchecked Sendable {
    private struct State {
        var steps: [ScriptedSSEStep]
        var sendHandler: (@Sendable (HTTPRequest) async throws -> HTTPResponse)?
        var requests: [HTTPRequest] = []
        var startedStreams = 0
        var cancelledStreams = 0
        var terminatedStreams = 0
        var cancellationWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    }

    private let state: LockedState<State>

    public init(
        steps: [ScriptedSSEStep] = [],
        sendHandler: (@Sendable (HTTPRequest) async throws -> HTTPResponse)? = nil
    ) {
        self.state = LockedState(State(steps: steps, sendHandler: sendHandler))
    }

    /// Splits UTF-8 text into fixed-size byte chunks (can intentionally split multi-byte UTF-8 and CRLF).
    public static func chunkedSteps(from text: String, byteChunkSize: Int) -> [ScriptedSSEStep] {
        let data = Data(text.utf8)
        let size = max(1, byteChunkSize)
        var steps: [ScriptedSSEStep] = []
        var offset = data.startIndex
        while offset < data.endIndex {
            let end = data.index(offset, offsetBy: size, limitedBy: data.endIndex) ?? data.endIndex
            steps.append(.chunk(Data(data[offset..<end])))
            offset = end
        }
        return steps
    }

    /// Splits UTF-8 text at explicit byte offsets (useful for reproducing exact mid-event splits).
    public static func splitSteps(from text: String, atByteOffsets offsets: [Int]) -> [ScriptedSSEStep] {
        let bytes = Array(text.utf8)
        let sortedOffsets = offsets.filter { $0 > 0 && $0 < bytes.count }.sorted()
        var steps: [ScriptedSSEStep] = []
        var start = 0
        for cut in sortedOffsets where cut > start {
            steps.append(.chunk(Data(bytes[start..<cut])))
            start = cut
        }
        if start < bytes.count {
            steps.append(.chunk(Data(bytes[start..<bytes.count])))
        }
        return steps
    }

    /// Replaces the scripted steps for subsequent `stream(_:)` calls.
    public func setSteps(_ steps: [ScriptedSSEStep]) {
        state.withValue { $0.steps = steps }
    }

    /// Returns all requests received so far.
    public func recordedRequests() -> [HTTPRequest] {
        state.withValue { $0.requests }
    }

    /// Returns how many streams were started.
    public func startedStreamCount() -> Int {
        state.withValue { $0.startedStreams }
    }

    /// Returns how many streams were terminated via cancellation.
    public func cancelledStreamCount() -> Int {
        state.withValue { $0.cancelledStreams }
    }

    /// Returns how many streams terminated (naturally, with error, or via cancellation).
    public func terminatedStreamCount() -> Int {
        state.withValue { $0.terminatedStreams }
    }

    /// Waits until at least `count` stream cancellations have been observed. Also returns when the waiting task is
    /// cancelled, so a test's time limit ends the wait for a cancellation that never comes; the caller's check on
    /// `cancelledStreamCount()` is what fails then.
    public func waitForCancellation(count: Int = 1) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let shouldResumeImmediately = state.withValue { value -> Bool in
                    if value.cancelledStreams >= count || Task.isCancelled {
                        return true
                    }
                    value.cancellationWaiters[id] = continuation
                    return false
                }
                if shouldResumeImmediately {
                    continuation.resume()
                }
            }
        } onCancel: {
            state.withValue { $0.cancellationWaiters.removeValue(forKey: id) }?.resume()
        }
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let handler = state.withValue { value -> (@Sendable (HTTPRequest) async throws -> HTTPResponse)? in
            value.requests.append(request)
            return value.sendHandler
        }
        guard let handler else {
            throw VersaillesError.unsupported("ScriptedSSEHTTPTransport has no send handler")
        }
        return try await handler(request)
    }

    public func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        let steps = state.withValue { value -> [ScriptedSSEStep] in
            value.requests.append(request)
            value.startedStreams += 1
            return value.steps
        }

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for step in steps {
                        if Task.isCancelled {
                            throw VersaillesError.cancelled
                        }
                        switch step {
                        case let .chunk(data):
                            continuation.yield(data)
                        case let .delay(duration):
                            try await Task.sleep(for: duration)
                        case .waitUntilCancelled:
                            while !Task.isCancelled {
                                try await Task.sleep(for: .seconds(60))
                            }
                            throw VersaillesError.cancelled
                        case let .fail(error):
                            throw error
                        }
                    }
                    continuation.finish()
                } catch {
                    if Task.isCancelled || error is CancellationError {
                        continuation.finish(throwing: VersaillesError.cancelled)
                    } else {
                        continuation.finish(throwing: error)
                    }
                }
            }

            continuation.onTermination = { termination in
                task.cancel()
                let waiters = self.state.withValue { value -> [CheckedContinuation<Void, Never>] in
                    value.terminatedStreams += 1
                    if case .cancelled = termination {
                        value.cancelledStreams += 1
                        let pending = Array(value.cancellationWaiters.values)
                        value.cancellationWaiters.removeAll()
                        return pending
                    }
                    return []
                }
                for waiter in waiters {
                    waiter.resume()
                }
            }
        }
    }
}
