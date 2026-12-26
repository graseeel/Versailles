// PORT: listens for the name in its own way, until Linux uses the Mac's (`VersaillesMac/AppShell/WakeController.swift`), as Windows does.
import CWinNative
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// "Versailles, abre o YouTube" with no key pressed, off until the person turns it on: the Mac's `WakeController` in small, over
/// the same `WakeListener`. The microphone is open while nothing else goes on, and what it hears is read only by the model on
/// this computer. The window after a request is not here: the session's own conversation has it (`OpenConversation`).
actor NameListening {
    struct App: Sendable {
        var settings: @Sendable () -> WakeSettings = { .load() }
        var locale: @Sendable () -> String = { WakeSettings.recognizerLocale() }
        /// Nil with no model on this computer: nothing else may hear what was said to nobody.
        var recognizer: @Sendable () -> (any WakeRecognizer)?
        var microphone: @Sendable () -> any WakeAudioSource
        var soundPlaying: @Sendable () async -> Bool?
        /// Of a call said over that.
        var whoSaid: @Sendable (WakeActivation) async -> MeasuredVoice? = { _ in nil }
        /// "Versailles abriu notas", with an application called so.
        var isOrder: @Sendable (String) -> Bool = { _ in false }
        /// What knows the name by its sound, for when it is written as something else, and whether the grammar does words now.
        var nameSound: (any NameSoundScoring)?
        var actsAtOnce: (@Sendable (String) -> Bool)?
        /// The name was heard and the person still speaks: what was said after it so far.
        var show: @Sendable (_ request: String?) -> Void = { _ in }
        var level: @Sendable (Float) -> Void = { _ in }
        var hide: @Sendable () -> Void = {}
        /// Does what was asked, or listens to it. False: something else was going on.
        var open: @Sendable (WakeActivation) async -> Bool
        /// Nothing asked is being done or heard.
        var isResting: @Sendable () async -> Bool
        /// The microphone of the request gives sound: until then the one of the name stays open.
        var requestMicrophoneOpened: @Sendable () async -> Void = {}
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        /// When each piece of sound was heard.
        var clock: any WakeClock = ContinuousWakeClock()
    }

    /// Between two requests of a conversation the session rests for a moment.
    static let rest: Duration = .milliseconds(600)
    /// The microphone of a request takes about 0.2 s to open.
    static let handover: Duration = .seconds(2)

    private let app: App
    private let tail: MicrophoneTail
    private var listener: WakeListener?, locale = ""
    /// Until the app says that there is somebody, and where to show that it listens.
    private var isAway = true, isBusy = false
    /// Of the microphone, in a row.
    private var failures = 0
    private var ending: Task<Void, Never>?, retrying: Task<Void, Never>?
    /// One thing at a time, in the order they came.
    private var last: Task<Void, Never>?

    init(app: App, tail: MicrophoneTail) { (self.app, self.tail) = (app, tail) }

    private func enqueue(_ work: @escaping @Sendable (isolated NameListening) async -> Void) {
        last = Task { [last] in
            await last?.value
            await work(self)
        }
    }

    /// Waits for what was asked so far.
    func settle() async { await last?.value }

    // MARK: On and off

    /// Settings, the model, the language or the lock of the screen changed.
    func apply() { enqueue { names in await names.reconcile() } }

    /// The screen locked: nothing is heard behind it.
    func personLeft() { isAway = true; apply() }
    func personReturned() { isAway = false; apply() }

    /// Closes everything.
    func stop() async {
        isAway = true
        apply()
        await settle()
    }

    private func reconcile() async {
        var settings = app.settings()
        settings.followUpEnabled = false
        let wanted = settings.isActive && !isAway ? app.recognizer() : nil
        if wanted == nil || locale != app.locale() { await release() }
        guard let wanted else {
            retrying?.cancel()
            return
        }
        if let listener {
            await listener.update(settings: settings)
            return
        }
        locale = app.locale()
        tail.keep(true)
        let made = WakeListener(
            settings: settings, audio: app.microphone(), recognizer: wanted, handler: Handler(names: self), locale: locale,
            clock: app.clock, soundPlaying: app.soundPlaying, isOrder: app.isOrder, tail: tail,
            handingOver: { [app] call in
                // With the request already heard, no other microphone opens.
                guard call.request == nil else { return nil }
                return { await Self.opened(app) }
            },
            nameSound: app.nameSound, actsAtOnce: app.actsAtOnce,
            onReport: { [weak self] report in
                switch report {
                case .microphoneFailed: Task { await self?.microphoneFailed() }
                // It hears: the next failure is another one.
                case .state(.recognizing): Task { await self?.microphoneWorks() }
                case let .recognizerFailed(error): WindowsTrace.log("name: recognizer failed \(error)")
                default: break
                }
            })
        listener = made
        await made.start()
        WindowsTrace.log("name: listening")
        if isBusy { await made.requestStarted() }
    }

    private func release() async {
        guard let listener else { return }
        self.listener = nil
        await listener.shutdown()
        tail.keep(false)
        WindowsTrace.log("name: not listening")
    }

    private func microphoneWorks() { failures = 0 }

    private func microphoneFailed() {
        guard retrying == nil, listener != nil else { return }
        // With no microphone at all, less and less often: 5 s, 10 s… 5 min.
        let wait = min(300, 5 << min(failures, 6))
        failures += 1
        WindowsTrace.log("name: no microphone, again in \(wait) s")
        retrying = Task {
            try? await app.sleep(.seconds(wait))
            retrying = nil
            guard !Task.isCancelled else { return }
            enqueue { names in
                await names.release()
                await names.reconcile()
            }
        }
    }

    // MARK: Requests

    /// From the session, whoever asked.
    func changed(to state: AgentState) {
        guard ![.idle, .interrupted, .error].contains(state) else { return rests() }
        ending?.cancel()
        guard !isBusy else { return }
        isBusy = true
        enqueue { [app] names in
            // Only the microphone of a request takes this one's place.
            if state == .listening {
                await names.listener?.requestStarted(closingAfter: { await Self.opened(app) })
            } else {
                await names.listener?.requestStarted()
            }
        }
    }

    private static func opened(_ app: App) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await app.requestMicrophoneOpened() }
            group.addTask { try? await app.sleep(handover) }
            await group.next()
            group.cancelAll()
        }
    }

    /// Listens again once nothing goes on and the assistant's own voice is over.
    private func rests() {
        ending?.cancel()
        guard isBusy else { return }
        ending = Task { [app, tail] in
            do {
                try await app.sleep(Self.rest)
                while tail.isHearingTheAssistant { try await app.sleep(.milliseconds(200)) }
            } catch { return }
            guard !Task.isCancelled, await app.isResting(), !Task.isCancelled else { return }
            isBusy = false
            enqueue { names in await names.listener?.requestDismissed() }
        }
    }

    private func called(_ call: WakeActivation) {
        // Heard as the screen locked or the switch went off.
        guard listener != nil, !isAway, app.settings().isActive else { return app.hide() }
        WindowsTrace.log("name: called words=\(call.request?.split(separator: " ").count ?? 0) sound=\(call.soundWhileSaid.map(String.init) ?? "?") written=\(!call.isByTheSound)")
        isBusy = true
        ending?.cancel()
        // The listener goes on without waiting for the request.
        Task { [app] in
            var call = call
            if call.soundWhileSaid != false { call.measured = await app.whoSaid(call) }
            // Over what this computer plays a name nobody wrote is no proof that a person said it.
            let isProven = !call.isByTheSound || call.soundWhileSaid == false || call.measured?.isSomebodyNear == true, opened = isProven ? await app.open(call) : false
            if !opened { app.hide() }
            rests()
        }
    }

    private struct Handler: WakeActivationHandler {
        weak var names: NameListening?

        func prepareVoiceMode(_ call: WakeActivation) async { names?.app.show(call.request) }
        func dismissPreparedVoiceMode() async { names?.app.hide() }
        func voiceLevelChanged(_ level: Float) { names?.app.level(level) }
        func openVoiceMode(_ activation: WakeActivation) async { await names?.called(activation) }
        func followUpWindowChanged(isOpen _: Bool, until _: ContinuousClock.Instant?) async {}
    }
}

/// The microphone while the app waits for its name, joined to the one of the requests by the tail: whoever says the name and
/// goes on is heard from the word after it.
final class NameMicrophone: WakeAudioSource, @unchecked Sendable {
    private let microphone: any AudioInput
    private let tail: MicrophoneTail
    private let mayOpen: @Sendable () -> Bool
    private let lock = NSLock()
    private var reading: Task<Void, Never>?
    private var gaveWay = false

    init(_ microphone: any AudioInput = WindowsAudioInput(), tail: MicrophoneTail,
         mayOpen: @escaping @Sendable () -> Bool = { versailles_win_has_microphone() != 0 }) {
        (self.microphone, self.tail, self.mayOpen) = (microphone, tail, mayOpen)
    }

    func startWakeListening() async throws -> AsyncStream<WakeAudioFrame> {
        await stopWakeListening()
        guard mayOpen() else { throw VersaillesError.permissionDenied(.microphone) }
        tail.opening(.wake)
        let sound: AsyncThrowingStream<AudioChunk, Error>
        do { sound = try await microphone.start(AudioInputConfiguration(voiceProcessing: false)) } catch {
            tail.closed(.wake)
            throw error
        }
        let (frames, frame) = AsyncStream<WakeAudioFrame>.makeStream(bufferingPolicy: .bufferingNewest(MicrophoneTail.piecesWaiting))
        let task = Task { [tail] in
            do {
                for try await chunk in sound {
                    let gaveWay = self.lock.withLock { self.gaveWay }
                    let heard = tail.take(chunk, level: ChunkRMSLevel.level(of: chunk), from: .wake, keeps: tail.isKept, isRead: !gaveWay)
                    guard !gaveWay, let end = heard.last?.chunk.hostTimeNanos else { continue }
                    for piece in heard {
                        let age = end - min(end, piece.chunk.hostTimeNanos)
                        frame.yield(WakeAudioFrame(chunk: piece.chunk, level: piece.level, age: .nanoseconds(Int64(clamping: age))))
                    }
                }
            } catch {}
            tail.closed(.wake)
            frame.finish()
        }
        lock.withLock { (reading, gaveWay) = (task, false) }
        return frames
    }

    func stopWakeListening() async {
        let reading = lock.withLock { () -> Task<Void, Never>? in
            defer { self.reading = nil }
            return self.reading
        }
        guard let reading else { return }
        await microphone.stop()
        await reading.value
    }

    func yieldWakeMicrophone() { lock.withLock { gaveWay = true } }
}
