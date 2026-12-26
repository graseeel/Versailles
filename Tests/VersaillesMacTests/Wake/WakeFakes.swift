import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

/// Time moves only when the test says so; a sleep ends when it comes due, or when its task is cancelled.
final class SteppedClock: WakeClock, @unchecked Sendable {
    private struct Sleeper { let due: ContinuousClock.Instant; let wake: CheckedContinuation<Void, Error> }
    private let lock = NSLock()
    private var current = ContinuousClock.now
    private var sleepers: [UUID: Sleeper] = [:]
    private var cancelled: Set<UUID> = []

    var now: ContinuousClock.Instant { lock.withLock { current } }
    /// Sleeps still pending that last at least `duration` from now.
    func pending(atLeast duration: Duration = .zero) -> Int {
        lock.withLock { sleepers.values.count { $0.due >= current + duration } }
    }

    func advance(by duration: Duration) {
        let due = lock.withLock { () -> [Sleeper] in
            current += duration
            let ready = sleepers.filter { $0.value.due <= current }
            for id in ready.keys { sleepers[id] = nil }
            return Array(ready.values)
        }
        for sleeper in due { sleeper.wake.resume() }
    }

    func sleep(for duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, Error>) in
                let refused = lock.withLock { () -> Bool in
                    if cancelled.remove(id) != nil { return true }
                    sleepers[id] = Sleeper(due: current + duration, wake: wake)
                    return false
                }
                if refused { wake.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeper = lock.withLock { () -> Sleeper? in
                if let sleeper = sleepers.removeValue(forKey: id) { return sleeper }
                cancelled.insert(id)
                return nil
            }
            sleeper?.wake.resume(throwing: CancellationError())
        }
    }
}

/// A microphone the test speaks into, and what was done to it, in order.
final class ScriptedWakeAudio: WakeAudioSource, @unchecked Sendable {
    let log = Locked<[String]>([])
    let fails = Locked(false)
    private let stream = Locked<AsyncStream<WakeAudioFrame>.Continuation?>(nil)

    var isOpen: Bool { stream.value != nil }
    func startWakeListening() async throws -> AsyncStream<WakeAudioFrame> {
        if fails.value { throw VersaillesError.providerUnavailable("no device") }
        let (frames, continuation) = AsyncStream<WakeAudioFrame>.makeStream()
        stream.value = continuation
        log.update { $0.append("open") }
        return frames
    }
    func stopWakeListening() async {
        let open = stream.update { current -> AsyncStream<WakeAudioFrame>.Continuation? in
            defer { current = nil }
            return current
        }
        guard let open else { return }
        open.finish()
        log.update { $0.append("close") }
    }
    func yieldWakeMicrophone() { log.update { $0.append("yield") } }
    /// 20 ms of sound.
    func say(level: Float) {
        let chunk = AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
                               data: Data(count: 640), hostTimeNanos: 0)
        stream.value?.yield(WakeAudioFrame(chunk: chunk, level: level))
    }
}

final class ScriptedWakeRecognizer: WakeRecognizer, @unchecked Sendable {
    final class Session: SpeechToTextSession, @unchecked Sendable {
        let transcripts: AsyncThrowingStream<Transcript, Error>
        private let words: AsyncThrowingStream<Transcript, Error>.Continuation
        init() { (transcripts, words) = AsyncThrowingStream<Transcript, Error>.makeStream() }
        func append(_ chunk: AudioChunk) async throws {}
        func finishInput() async throws {}
        func cancel() async { words.finish() }
        func hear(_ text: String, isFinal: Bool = true) {
            let now = Date()
            words.yield(Transcript(id: UUID(), text: text, isFinal: isFinal, locale: "pt-BR",
                                   startedAt: now, updatedAt: now, providerID: "fake"))
        }
        func fail() { words.finish(throwing: VersaillesError.providerUnavailable("gone")) }
    }
    let isOnDevice = true
    let sessions = Locked<[Session]>([])
    func makeWakeSession(locale: String, format: AudioFormat, contextualPhrases: [String]) async throws
        -> any SpeechToTextSession {
        let session = Session()
        sessions.update { $0.append(session) }
        return session
    }
}

/// The grammar of a request, as the app uses it to tell an order from talk.
func wakeFastPath(applications: InstalledAppsCatalog? = InstalledAppsCatalog()) -> FastPathEngine {
    #if canImport(AppKit)
    RoutingServices(registry: ProviderRegistry(), applications: applications).fastPath
    #else
    var config = FastPathConfig.default
    config.appAliases["calculadora"] = "com.apple.calculator"
    config.appAliases["calculator"] = "com.apple.calculator"
    return FastPathEngine(config: config, appResolver: applications)
    #endif
}

/// The session as the test wants it: signals sent by hand, facts read from here.
@MainActor
final class ScriptedPresence {
    let clock = SteppedClock()
    var facts = SessionPresence.Facts(locked: false, onScreen: true)
    private var sink: (@MainActor @Sendable (SessionPresence.Signal) -> Void)?
    private(set) lazy var presence = SessionPresence(
        observe: { [unowned self] deliver in
            sink = deliver
            return { [weak self] in self?.sink = nil }
        },
        read: { [unowned self] in facts },
        settle: .seconds(1), sleep: { [clock] in try await clock.sleep(for: $0) })

    func send(_ signal: SessionPresence.Signal) { sink?(signal) }
}
