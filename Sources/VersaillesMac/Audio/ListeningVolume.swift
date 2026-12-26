import Foundation

/// The volume of the outputs of this Mac, by the unique name each keeps across launches. `SystemSoundOutput` is the real one.
public protocol SoundOutput: Sendable {
    /// The output in use, when lowering it helps the microphone and can be undone. Nil for headphones, for one with no
    /// volume of its own and while it is muted.
    func outputToLower() -> String?
    /// From 0 to 1; nil when the output is not connected.
    func volume(of output: String) -> Float?
    func setVolume(_ volume: Float, of output: String) -> Bool
}

/// Lowers the sound of the Mac while the person speaks, so the microphone hears them and not the music, and gives the
/// volume back after. Only when the person wants it, or, while they have not chosen, when the app cannot hear the Mac's
/// sound to take the music out of the microphone (``MusicFilter``).
///
/// The Mac must never be left low. What was lowered is written down before it is touched and erased once given back, so
/// the next launch gives back what a crash left behind. It is only given back while it is still where it was put: a
/// volume changed meanwhile is the person's choice.
///
/// Runs on a queue of its own: Core Audio may take long to answer, and quitting waits for this one in turn.
public actor ListeningVolume {
    /// What has to be given back to one output.
    struct Lowered: Codable, Equatable {
        var before: Float
        /// Where it was put; while `moving`, the lowest it goes.
        var put: Float
        /// It was on its way down or up: anywhere between the two is where it was put.
        var moving: Bool
    }

    /// Where `Lowered` survives the app, by output.
    struct Record: Sendable {
        var load: @Sendable () -> [String: Lowered]
        var save: @Sendable ([String: Lowered]) -> Void

        static let key = "Versailles.loweredVolume"
        static let standard = kept(in: .standard)

        static func kept(in defaults: UserDefaults) -> Record {
            // `UserDefaults` is thread safe, but not marked `Sendable`.
            nonisolated(unsafe) let store = defaults
            return Record(
                load: { store.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Lowered].self, from: $0) } ?? [:] },
                save: { lowered in
                    #if !canImport(Darwin)
                    // Foundation keeps it in memory here until it is told to write it.
                    defer { store.synchronize() }
                    #endif
                    guard !lowered.isEmpty, let data = try? JSONEncoder().encode(lowered) else {
                        return store.removeObject(forKey: key)
                    }
                    store.set(data, forKey: key)
                })
        }
    }

    /// `UserDefaults` key of "Abaixar o som enquanto você fala". Absent until the person chooses.
    public static let enabledKey = "Versailles.lowersSoundWhileListening"
    static func choice(in defaults: UserDefaults) -> Bool? { defaults.object(forKey: enabledKey) as? Bool }

    /// The choice of the person rules. Without one, the sound goes down only when the voice cannot be told from the
    /// music. `separatesVoice` is not asked when there is a choice.
    static func isEnabled(choice: Bool?, separatesVoice: @autoclosure () -> Bool) -> Bool { choice ?? !separatesVoice() }

    /// The rule as each listening asks it. `separatesVoice` reads permissions only: it captures and asks for nothing.
    static func rule(
        defaults: UserDefaults = .standard,
        separatesVoice: @escaping @Sendable () -> Bool = {
            #if os(macOS) || os(Windows)
            SystemAudioReference.Driver.live.mayCapture()
            #else
            false
            #endif
        }
    ) -> @Sendable () -> Bool {
        // `UserDefaults` is thread safe, but not marked `Sendable`.
        nonisolated(unsafe) let store = defaults
        return { isEnabled(choice: choice(in: store), separatesVoice: separatesVoice()) }
    }

    static let share: Float = 0.2
    static let downTime: Duration = .milliseconds(80)
    static let upTime: Duration = .milliseconds(250)
    static let step: Duration = .milliseconds(16)
    /// Below this there is nothing worth lowering.
    static let quietest: Float = 0.05
    /// An output may round what it is given. One press of a volume key is 0.06, and 0.016 with ⌥⇧.
    static let tolerance: Float = 0.005

    nonisolated let queue = DispatchSerialQueue(label: "dev.versailles.listening-volume", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let output: any SoundOutput
    private let anotherAppIsAudible: @Sendable () -> Bool?
    private let isEnabled: @Sendable () -> Bool
    private let record: Record
    private let sleep: @Sendable (Duration) async throws -> Void

    /// The output lowered now, until its volume is back. `last`: where this put it.
    private var lowered: (output: String, before: Float, last: Float)?
    /// On its way back: being told so again does not start it over.
    private var isRaising = false
    private var waiting: Task<Void, Never>?
    private var movement: Task<Void, Never>?

    public init(output: any SoundOutput = SystemSoundOutput(),
                anotherAppIsAudible: @escaping @Sendable () -> Bool? = { CoreAudioPlaybackProbe.anotherProcessIsPlaying() }) {
        self.init(output: output, anotherAppIsAudible: anotherAppIsAudible, isEnabled: Self.rule(), record: .standard)
    }

    init(output: any SoundOutput, anotherAppIsAudible: @escaping @Sendable () -> Bool?,
         isEnabled: @escaping @Sendable () -> Bool, record: Record,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.output = output
        self.anotherAppIsAudible = anotherAppIsAudible
        self.isEnabled = isEnabled
        self.record = record
        self.sleep = sleep
    }

    // MARK: What the app says, in the order it says it

    /// The person is about to speak. `delay`: how long until it is known that they are (a tap of the shortcut is not speech).
    public nonisolated func listeningBegan(after delay: Duration = .zero) {
        queue.async { self.assumeIsolated { $0.wait(delay) } }
    }

    /// The person finished, gave up, or could not be heard. Any number of times.
    public nonisolated func listeningEnded() {
        queue.async { self.assumeIsolated { $0.raise() } }
    }

    /// Gives back what an earlier launch left low.
    public nonisolated func recover() {
        queue.async { self.assumeIsolated { $0.giveBackLeftovers() } }
    }

    /// The app is quitting: returns with the volume back.
    public nonisolated func giveBackBeforeQuitting() {
        queue.sync { self.assumeIsolated { $0.giveBackNow() } }
    }

    /// The volume is about to change by request ("abaixa o volume"): it changes from what it was, not from the lowered one.
    public func giveBackNow() {
        waiting?.cancel()
        movement?.cancel()
        guard let now = lowered else { return }
        lowered = nil
        guard let volume = output.volume(of: now.output) else { return }
        if isSame(volume, now.last), !output.setVolume(now.before, of: now.output) { return }
        write(nil, for: now.output)
    }

    /// Returns when nothing is waiting or moving (read by tests).
    func settled() async {
        await waiting?.value
        await movement?.value
    }

    // MARK: Down and up

    private func wait(_ delay: Duration) {
        guard isEnabled() else { return }
        waiting?.cancel()
        waiting = Task {
            if delay > .zero { try? await sleep(delay) }
            guard !Task.isCancelled else { return }
            lower()
        }
    }

    private func lower() {
        guard anotherAppIsAudible() == true, let current = output.outputToLower() else { return }
        // Lowered again before the volume was all the way back: what it was before still counts.
        if let now = lowered, now.output != current || output.volume(of: current).map({ isSame($0, now.last) }) != true {
            giveBackNow()
        }
        movement?.cancel()
        if lowered == nil {
            giveBackLeftovers()
            guard let volume = output.volume(of: current), volume >= Self.quietest else { return }
            lowered = (current, volume, volume)
        }
        guard let now = lowered else { return }
        isRaising = false
        let goal = now.before * Self.share
        write(Lowered(before: now.before, put: goal, moving: true), for: current)
        movement = Task {
            guard await move(to: goal, in: Self.downTime), let now = lowered else { return }
            write(Lowered(before: now.before, put: now.last, moving: false), for: now.output)
            ShortcutTrace.log("listening volume: lowered to \(Int(now.last * 100)) from \(Int(now.before * 100))", category: "audio")
        }
    }

    private func raise() {
        waiting?.cancel()
        guard let now = lowered, !isRaising else { return }
        isRaising = true
        movement?.cancel()
        write(Lowered(before: now.before, put: now.before * Self.share, moving: true), for: now.output)
        movement = Task {
            guard await move(to: now.before, in: Self.upTime) else { return }
            lowered = nil
            write(nil, for: now.output)
            ShortcutTrace.log("listening volume: back to \(Int(now.before * 100))", category: "audio")
        }
    }

    /// False when it did not arrive: another movement took over, the person changed the volume, or the output is gone.
    private func move(to goal: Float, in time: Duration) async -> Bool {
        guard let start = lowered?.last else { return false }
        let steps = max(1, Int(time / Self.step))
        for step in 1...steps {
            guard !Task.isCancelled, let now = lowered else { return false }
            guard let volume = output.volume(of: now.output) else {
                // Unplugged: written down, it gets its volume back the next time it is there.
                lowered = nil
                return false
            }
            guard isSame(volume, now.last) else {
                ShortcutTrace.log("listening volume: changed by the person, left alone", category: "audio")
                lowered = nil
                write(nil, for: now.output)
                return false
            }
            let next = step == steps ? goal : start + (goal - start) * Float(step) / Float(steps)
            guard output.setVolume(next, of: now.output) else {
                lowered = nil
                return false
            }
            lowered?.last = output.volume(of: now.output) ?? next
            if step < steps { try? await sleep(Self.step) }
        }
        return true
    }

    // MARK: What is written down

    private func giveBackLeftovers() {
        for (name, left) in record.load() where name != lowered?.output {
            // Not connected: stays written down.
            guard let volume = output.volume(of: name) else { continue }
            let untouched = left.moving
                ? volume >= left.put - Self.tolerance && volume <= left.before + Self.tolerance
                : isSame(volume, left.put)
            if untouched {
                guard output.setVolume(left.before, of: name) else { continue }
                ShortcutTrace.log("listening volume: gave back \(Int(left.before * 100)) left low earlier", category: "audio")
            }
            write(nil, for: name)
        }
    }

    private func write(_ value: Lowered?, for name: String) {
        var all = record.load()
        all[name] = value
        record.save(all)
    }

    private func isSame(_ one: Float, _ other: Float) -> Bool { abs(one - other) <= Self.tolerance }
}
