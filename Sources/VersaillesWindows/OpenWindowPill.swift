import Observation
import VersaillesRuntime

/// What the pill of the open window says: how long it still listens, the words as they come, and why some of them were no request. The
/// rule and its times are the ones of the Mac's indicator (`OpenWindowHearing`). The one who waits hears them, and not the session.
@MainActor
final class OpenWindowPill {
    struct Shown: Equatable {
        var remaining: Int, total: Int
        var face: OpenWindowHearing.Face
    }

    private let status: WakeStatusModel
    /// The phrase that calls, said in the reason that asks for it.
    private let name: @MainActor () -> String?
    private let now: @Sendable () -> ContinuousClock.Instant
    private let sleep: @Sendable (Duration) async throws -> Void
    /// Nil: the window is over.
    private let show: @MainActor (Shown?) -> Void
    private let voice: @MainActor (_ level: Double) -> Void
    private var hearing = OpenWindowHearing()
    private var window: (until: ContinuousClock.Instant, total: Int)?
    private var isFollowing = false
    private var reading: Task<Void, Never>?

    init(status: WakeStatusModel, name: @escaping @MainActor () -> String?, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         voice: @escaping @MainActor (_ level: Double) -> Void = { _ in }, show: @escaping @MainActor (Shown?) -> Void) {
        (self.status, self.name, self.now, self.sleep, self.voice, self.show) = (status, name, now, sleep, voice, show)
    }

    /// `total`: the whole window in seconds, for the ring.
    func windowChanged(until: ContinuousClock.Instant?, total: Int) {
        guard let until else {
            window = nil
            voice(0)
            return show(nil)
        }
        window = (until, total)
        hearing.windowOpened(until: until)
        follow()
        draw()
    }

    /// From the first window on. It costs nothing at rest: nothing is heard then. Words may be judged, and refused, with the window closed
    /// meanwhile.
    private func follow() {
        guard !isFollowing else { return }
        isFollowing = true
        withObservationTracking { _ = status.hearing } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isFollowing = false
                self.follow()
                self.heard(self.status.hearing)
            }
        }
    }

    private func heard(_ heard: WakeHearing) {
        // The test in Settings says what it hears itself.
        guard !status.isTesting else { return }
        let before = hearing, explains = hearing.hear(heard, name: name())
        if window != nil, hearing.level != before.level { voice(hearing.level) }
        if hearing.face != before.face { draw() }
        guard explains else { return }
        reading?.cancel()
        reading = Task { [weak self, sleep] in
            guard (try? await sleep(OpenWindowHearing.readingTime)) != nil, let self, !Task.isCancelled else { return }
            hearing.explanationRead()
            draw()
        }
    }

    private func draw() {
        guard let window else { return }
        // Rounded up: all of it when it opens, and 0 only once it is over.
        let left = max(0, Int(((window.until - now()) / .seconds(1)).rounded(.up)))
        show(Shown(remaining: min(left, window.total), total: window.total, face: hearing.face))
    }
}
