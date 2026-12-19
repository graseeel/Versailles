import Foundation

/// Milestones emitted by `SessionCoordinator` to measure turn latency (`ciclo.md` §5).
public enum LoopTimingStage: String, CaseIterable, Hashable, Codable, Sendable {
    case trigger
    case firstPartial
    case speculation
    case speechEnded
    case routeDecided
    case firstPlannerLine
    case gateEvaluated
    case actionStarted
    case actionFinished
    case snapshotUpdated
    case turnFinished
}

/// One monotonic timing measurement for a turn stage.
///
/// `detail` carries only short redacted tokens (route kind, gate verdict, outcome tag),
/// never raw user utterances or typed payloads.
public struct LoopTimingEvent: Hashable, Sendable {
    public var turnID: UUID
    public var stage: LoopTimingStage
    public var timestamp: ContinuousClock.Instant
    public var elapsedSinceTurnStart: Duration
    public var elapsedSinceSpeechEnded: Duration?
    public var detail: String?

    public init(
        turnID: UUID,
        stage: LoopTimingStage,
        timestamp: ContinuousClock.Instant,
        elapsedSinceTurnStart: Duration,
        elapsedSinceSpeechEnded: Duration? = nil,
        detail: String? = nil
    ) {
        self.turnID = turnID
        self.stage = stage
        self.timestamp = timestamp
        self.elapsedSinceTurnStart = elapsedSinceTurnStart
        self.elapsedSinceSpeechEnded = elapsedSinceSpeechEnded
        self.detail = detail
    }
}

/// Multi-subscriber stream bus for monotonic `LoopTimingEvent` values.
public actor LoopTimingBus {
    private var subscribers: [UUID: AsyncStream<LoopTimingEvent>.Continuation] = [:]
    private let bufferSize: Int

    public init(bufferSize: Int = 256) {
        self.bufferSize = max(1, bufferSize)
    }

    public func publish(_ event: LoopTimingEvent) {
        for continuation in subscribers.values {
            continuation.yield(event)
        }
    }

    public func subscribe() -> AsyncStream<LoopTimingEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: LoopTimingEvent.self,
            bufferingPolicy: .bufferingNewest(bufferSize)
        )
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscription(id) }
        }
        subscribers[id] = continuation
        return stream
    }

    private func removeSubscription(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }
}
