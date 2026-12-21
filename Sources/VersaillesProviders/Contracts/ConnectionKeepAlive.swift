import Foundation

/// How long the transport keeps a provider's connection open after the app used it.
///
/// Measured 20/12/2026: an idle connection to the Jev and
/// QuebraGalho hosts (HTTP/3), and to OpenAI and Anthropic (HTTP/2), is reused after 115 s and gone after 120 s.
/// A new one costs 20–90 ms (TCP/QUIC + TLS with the edge). So one HEAD 90 s after the last use keeps the
/// connection for about 3.5 minutes; past `linger` nothing is sent and nothing runs.
public struct KeepAlivePolicy: Sendable, Hashable {
    /// Quiet time on a connection before a HEAD renews it; below the 115 s an idle connection was seen to last.
    public var interval: Duration
    /// How long after the last real request (or the pill opening) the connection is still kept.
    public var linger: Duration

    public init(interval: Duration, linger: Duration) {
        self.interval = interval
        self.linger = linger
    }

    /// While the person is using the app and for 2 minutes after.
    public static let standard = KeepAlivePolicy(interval: .seconds(90), linger: .seconds(120))
}

/// Renews the connections the app used, for a short while after their last use, then stops.
///
/// A real request or a warm-up is a *use*; the HEADs this sends are not, so the renewal ends by itself `linger`
/// after the last use. While nothing was used recently there is no task, no timer and no network.
actor ConnectionKeepAlive {
    struct Endpoint: Hashable, Sendable {
        var host: String
        var port: Int
    }

    private struct Activity {
        var lastUse: ContinuousClock.Instant
        var lastTraffic: ContinuousClock.Instant
    }

    nonisolated let policy: KeepAlivePolicy
    private let now: @Sendable () -> ContinuousClock.Instant
    private let sleep: @Sendable (ContinuousClock.Instant) async throws -> Void
    private let ping: @Sendable (Endpoint) async -> Void
    private var endpoints: [Endpoint: Activity] = [:]
    private var loop: Task<Void, Never>?
    private(set) var pings = 0

    init(
        policy: KeepAlivePolicy,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        sleep: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void = { try await Task.sleep(until: $0, clock: .continuous) },
        ping: @escaping @Sendable (Endpoint) async -> Void
    ) {
        self.policy = policy
        self.now = now
        self.sleep = sleep
        self.ping = ping
    }

    /// Whether a renewal is scheduled (false once every connection is past its linger).
    var isRunning: Bool { loop != nil }

    /// A request (or a warm-up) just went to `host`: keep its connection for `linger` from now.
    func noteUse(host: String, port: Int) {
        guard !host.isEmpty else { return }
        let instant = now()
        endpoints[Endpoint(host: host, port: port)] = Activity(lastUse: instant, lastTraffic: instant)
        if loop == nil {
            loop = Task { await self.run() }
        }
    }

    /// When the next HEAD is due, or nil when no connection is still within its linger.
    private func nextPing() -> ContinuousClock.Instant? {
        var next: ContinuousClock.Instant?
        for (endpoint, activity) in endpoints {
            let due = activity.lastTraffic.advanced(by: policy.interval)
            guard due <= activity.lastUse.advanced(by: policy.linger) else {
                endpoints[endpoint] = nil
                continue
            }
            next = next.map { min($0, due) } ?? due
        }
        return next
    }

    private func run() async {
        while let next = nextPing() {
            do { try await sleep(next) } catch { break }
            let instant = now()
            for (endpoint, activity) in endpoints where activity.lastTraffic.advanced(by: policy.interval) <= instant {
                await ping(endpoint)
                pings += 1
                endpoints[endpoint]?.lastTraffic = now()
            }
        }
        // No suspension between the last check and here: a use that arrives later starts a new loop.
        loop = nil
    }

    /// Stops renewing at once (the transport is going away).
    func stop() {
        loop?.cancel()
        loop = nil
        endpoints.removeAll()
    }
}
