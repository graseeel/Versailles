// PORT: an older form of `VersaillesWindows/WindowsSharedSupport.swift`, until Linux has what that one asks of the system.
import Foundation
import CWinNative
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

// What the files shared with the Mac layer (see `Package.swift`) ask of the system, under the names they use.

enum ShortcutTrace {
    static func log(_ message: String, level: LogLevel = .info, category: String = "") { WindowsTrace.log(message) }

    /// Off unless `Versailles.debug.logTranscripts` is set on this computer.
    static let transcripts = TranscriptDebugLog(
        isEnabled: { UserDefaults.standard.bool(forKey: TranscriptDebugLog.defaultsKey) },
        write: { WindowsTrace.log($0) }
    )
}

/// The part of Apple's lock that the shared files use.
final class OSAllocatedUnfairLock<State>: @unchecked Sendable {
    private let lock = NSLock()
    private var state: State

    init(initialState: State) { state = initialState }

    func withLock<Result>(_ body: (inout State) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }
}

/// Apple's serial queue that is also the executor of an actor, over a plain one.
final class DispatchSerialQueue: SerialExecutor {
    private let queue: DispatchQueue

    init(label: String, qos: DispatchQoS) { queue = DispatchQueue(label: label, qos: qos) }

    func async(_ work: @escaping @Sendable () -> Void) { queue.async(execute: work) }
    func sync(_ work: () -> Void) { queue.sync(execute: work) }
    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedSerialExecutor()) }
    }
    /// What `assumeIsolated` asks when the work was put on the queue directly and not by the actor.
    func checkIsolated() { dispatchPrecondition(condition: .onQueue(queue)) }
}

// MARK: - Safety gate


// MARK: - Sound

/// Asks the audio engine which processes have a stream running, the assistant's own left out. No capture and no sound.
public struct CoreAudioPlaybackProbe: MediaPlaybackProbing {
    public init() {}

    public func isAudioPlaying() async -> Bool? {
        guard let playing = Self.processes(capturing: false) else { return nil }
        // Without the list of who has the microphone open a call could pass for music.
        guard let capturing = Self.processes(capturing: true) else { return nil }
        return playing.subtracting(capturing).contains { Self.countsAsMedia(path: processExecutablePath(pid: $0)) }
    }

    public func isAnySoundPlaying() async -> Bool? { Self.anotherProcessIsAudible() }

    /// Discord and live wallpapers keep a stream open that sends nothing anyone can hear: that is no sound.
    public static func anotherProcessIsAudible() -> Bool? { processes(capturing: false, audibleOnly: true).map { !$0.isEmpty } }

    /// The same answer: whether the sound goes to headphones is not looked at here.
    public static func anotherProcessIsPlaying() -> Bool? { anotherProcessIsAudible() }

    private static let callApps: Set<String> = [
        "zoom", "teams", "ms-teams", "discord", "slack", "whatsapp", "whatsapp.root", "skype", "ciscocollabhost", "webex", "signal",
    ]

    /// Whether the sound of a process is something to play or pause: not a call and not a game.
    static func countsAsMedia(path: String?) -> Bool {
        guard let path = path?.lowercased() else { return true }
        return !callApps.contains(executableStem(ofPath: path)) && !path.contains("\\steamapps\\") && !path.contains("/steamapps/")
    }

    private static func processes(capturing: Bool, audibleOnly: Bool = false) -> Set<Int32>? {
        var pids = [UInt32](repeating: 0, count: 64)
        let count = versailles_win_audio_processes(capturing ? 1 : 0, audibleOnly ? 1 : 0, &pids, Int32(pids.count))
        guard count >= 0 else { return nil }
        return Set(pids.prefix(Int(count)).map { Int32(bitPattern: $0) }).subtracting([ProcessInfo.processInfo.processIdentifier])
    }
}

/// The volume of the outputs of this computer, by the id Windows gives each.
public struct SystemSoundOutput: SoundOutput {
    public init() {}

    public func outputToLower() -> String? { nativeString(versailles_win_output_to_lower()) }

    public func volume(of output: String) -> Float? {
        let level = versailles_win_output_volume(output)
        return level >= 0 ? level : nil
    }

    public func setVolume(_ volume: Float, of output: String) -> Bool {
        versailles_win_set_output_volume(output, volume) != 0
    }
}

// MARK: - Browser history

