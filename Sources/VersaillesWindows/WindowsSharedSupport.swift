import Foundation
import WinSDK
import CWinNative
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

// What the files shared with the Mac layer (see `Package.swift`) ask of the system, under the names they use.

enum ShortcutTrace {
    /// Who also gets each line, without its time: the recorded agent test, for its report. Nobody otherwise.
    private static let observer = OSAllocatedUnfairLock<(@Sendable (_ message: String, _ category: String) -> Void)?>(initialState: nil)

    static func observe(_ line: (@Sendable (_ message: String, _ category: String) -> Void)?) {
        observer.withLock { $0 = line }
    }

    static func log(_ message: String, level: LogLevel = .info, category: String = "") {
        WindowsTrace.log(message)
        observer.withLock { $0 }?(message, category)
    }

    /// The error's type and, for `VersaillesError`, its case name. Never its associated text.
    static func describe(_ error: any Error) -> String {
        if let error = error as? VersaillesError {
            let mirror = Mirror(reflecting: error)
            return "VersaillesError.\(mirror.children.first?.label ?? String(describing: error))"
        }
        return String(describing: type(of: error))
    }

    /// Off unless `Versailles.debug.logTranscripts` is set on this computer.
    /// Wake refusals keep only the stage, reason and character count: never the words said before the call.
    static let transcripts = TranscriptDebugLog(
        isEnabled: { UserDefaults.standard.bool(forKey: TranscriptDebugLog.defaultsKey) },
        writing: { stage, text, reason in
            WindowsTrace.log(ShortcutTrace.transcriptLine(stage, text, reason: reason))
        }
    )

    /// On Windows a wake refusal never writes the words: only where they went, why and how many characters.
    static func transcriptLine(_ stage: TranscriptDebugLog.Stage, _ text: String, reason: String?) -> String {
        guard stage == .wake else { return TranscriptDebugLog.line(stage, text, reason: reason) }
        return "transcript stage=wake\(reason.map { " by=\($0)" } ?? "") chars=\(text.count)"
    }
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

extension SessionGateEnrichment {
    public static func generalPasteboardText() -> String? {
        guard OpenClipboard(nil) else { return nil }
        defer { _ = CloseClipboard() }
        guard let handle = GetClipboardData(UINT(CF_UNICODETEXT)), let memory = GlobalLock(handle) else {
            // Files, pictures and what could not be read stay unknown, and the gate asks.
            return CountClipboardFormats() == 0 ? "" : nil
        }
        defer { _ = GlobalUnlock(handle) }
        let units = UnsafeRawBufferPointer(start: memory, count: Int(GlobalSize(handle))).bindMemory(to: WCHAR.self)
        return String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
    }
}

/// Whether a file is signed by Microsoft, remembered by file and by its modification date: the check walks the
/// trust provider and the system's catalogs, far too slow to repeat at every step the gate judges.
private final class MicrosoftSignature: @unchecked Sendable {
    static let shared = MicrosoftSignature()

    private let lock = NSLock()
    private var remembered: [String: (modified: TimeInterval, signed: Bool)] = [:]

    func isSignedByMicrosoft(_ path: String) -> Bool {
        let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        let key = path.lowercased()
        let stamp = modified?.timeIntervalSinceReferenceDate ?? -1
        if let hit = lock.withLock({ remembered[key] }), hit.modified == stamp { return hit.signed }
        let signed = versailles_win_is_microsoft_signed(path) == 1
        lock.withLock { remembered[key] = (stamp, signed) }
        return signed
    }
}

extension ApplicationDeclaration {
    /// Programs whose whole purpose is conversation. Windows programs declare nothing of the kind, so they are listed.
    private static let conversations: Set<String> = [
        "whatsapp", "whatsapp.root", "telegram", "discord", "discordptb", "discordcanary", "slack", "ms-teams", "teams", "outlook",
        "olk", "hxoutlook", "thunderbird", "signal", "messenger", "skype", "wechat", "weixin", "line", "viber", "element", "zoom",
    ]
    private static let editors: Set<String> = [
        "notepad", "notepad++", "winword", "excel", "powerpnt", "onenote", "code", "devenv", "sublime_text", "wordpad",
        "soffice.bin", "obsidian", "mspaint", "photoshop", "illustrator", "gimp", "acrobat", "explorer",
    ]
    private static let remoteDesktopHosts: Set<String> = [
        "mstsc", "msra", "wwahost", "applicationframehost",
    ]

    @Sendable
    public static func installed(_ app: AppRef) async -> ApplicationDeclaration? {
        // One of the system's own: in the Windows folder (or a Store package that is the system's own, by the
        // closed list) and signed by Microsoft — never by name. A signed copy in Downloads is not one, and an
        // unsigned program sitting in the folder is not one either. Every other Store app keeps its declaration
        // below: WhatsApp from the Store is still a conversation.
        if let path = app.bundleID,
           KnownApplications.comesWithWindows(path) || KnownApplications.isSystemStoreProgram(path) {
            guard MicrosoftSignature.shared.isSignedByMicrosoft(path) else { return nil }
            guard !remoteDesktopHosts.contains(executableStem(ofPath: path).lowercased()) else { return nil }
            return .init(category: nil, editsDocuments: true, isSystemProgram: true)
        }
        let stem = executableStem(ofPath: app.bundleID ?? app.name).lowercased()
        if conversations.contains(stem) { return .init(category: "public.app-category.social-networking") }
        if editors.contains(stem) { return .init(category: "public.app-category.productivity", editsDocuments: true) }
        return nil
    }
}

extension WebPageReader {
    @Sendable
    public static func read(_ app: AppRef) async -> WebPageFacts? {
        WindowsAccessibilityReader.page(of: app).map { WebPageFacts(url: $0.url, title: $0.title) }
    }
}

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
    /// Headphones and a muted output are no sound either: the microphone does not hear them.
    public static func anotherProcessIsAudible() -> Bool? {
        isAudible(anotherProcessIsPlaying(), output: WindowsSystemOutput.current())
    }

    /// Whether another process is sending sound out, wherever it comes out.
    public static func anotherProcessIsPlaying() -> Bool? {
        processes(capturing: false, audibleOnly: true).map { !$0.isEmpty }
    }

    /// `output`: nil when there is none. Headphones and mute are silence for the microphone.
    static func isAudible(_ playing: Bool?, output: SystemOutput?) -> Bool? {
        guard playing == true else { return playing }
        guard let output else { return playing }
        if output.isHeadphones || output.gain == 0 { return false }
        return true
    }

    /// Whether another process currently has an active audio capture stream.
    public static func anotherProcessUsesInput() -> Bool? { processes(capturing: true).map { !$0.isEmpty } }

    private static let callApps: Set<String> = [
        "zoom", "teams", "ms-teams", "discord", "slack", "whatsapp", "whatsapp.root", "skype", "ciscocollabhost", "webex", "signal",
    ]

    /// Whether the sound of a process is something to play or pause: not a call and not a game.
    static func countsAsMedia(path: String?) -> Bool {
        guard let path = path?.lowercased() else { return true }
        return !callApps.contains(executableStem(ofPath: path)) && !path.contains("\\steamapps\\")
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

/// Finds history databases by their shape in the person's application data.
enum BrowserHistorySources {
    static func locate(environment: [String: String] = ProcessInfo.processInfo.environment) -> [URL] {
        let manager = FileManager.default
        func folders(in folder: URL) -> [URL] {
            ((try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        }
        var found: [URL] = []
        for variable in ["LOCALAPPDATA", "APPDATA"] {
            guard let root = environment[variable].map({ URL(fileURLWithPath: $0, isDirectory: true) }) else { continue }
            // <vendor>\[<product>\]; the vendor's own folder counts too, for a product without one.
            for holder in folders(in: root).flatMap({ [$0] + folders(in: $0) }) {
                // Chromium family: User Data\<profile>\History; Opera keeps its profile in the product's folder.
                for profile in folders(in: holder.appendingPathComponent("User Data")) + [holder, holder.appendingPathComponent("Default")] {
                    let name = profile.lastPathComponent
                    if name == "Default" || name.hasPrefix("Profile ") || name.hasPrefix("Opera ") {
                        found.append(profile.appendingPathComponent("History"))
                    }
                }
                // Firefox family: Profiles\<profile>\places.sqlite.
                found += folders(in: holder.appendingPathComponent("Profiles")).map { $0.appendingPathComponent("places.sqlite") }
            }
        }
        var seen: Set<URL> = []
        return found.filter { seen.insert($0).inserted && manager.fileExists(atPath: $0.path) }
    }
}
