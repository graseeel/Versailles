import Foundation
import VersaillesCore

/// Launch options for the one-shot agent test mode.
///
/// The mode is active only when `VERSAILLES_AGENT_TEST=1` is in the environment *and*
/// `--agent-test-report` is on the command line with one of `--agent-test-command` or
/// `--agent-test-audio`. Anything less leaves the app unchanged. The mode never listens on a port or
/// socket: it runs one typed command (or one recording in the microphone's place), writes a report
/// and quits.
public struct AgentTestOptions: Hashable, Sendable {
    public static let environmentFlag = "VERSAILLES_AGENT_TEST"
    public static let providerVariable = "VERSAILLES_AGENT_TEST_PROVIDER"
    public static let timeoutVariable = "VERSAILLES_AGENT_TEST_TIMEOUT"
    public static let commandFlag = "--agent-test-command"
    public static let reportFlag = "--agent-test-report"
    public static let keysFlag = "--agent-test-keys"
    public static let audioFlag = "--agent-test-audio"
    public static let audioModeFlag = "--agent-test-audio-mode"
    public static let releaseAfterFlag = "--agent-test-release-after"
    public static let voiceFlag = "--agent-test-voice"
    static let voices: [String: SpeechEngineOption] = ["apple": .appleSpeech, "parakeet": .parakeetLocal]
    public static let maximumReleaseAfterMs = 60_000
    public static let defaultTimeout: Duration = .seconds(60)
    public static let maximumTimeout: Duration = .seconds(600)

    /// The typed command, exactly as the "Digitar comando…" field would receive it.
    public var command: String
    /// Absolute directory that receives `before.png`, `after.png`, `result.json` and `log.txt`.
    public var reportDirectory: URL
    /// Absolute path of a scripted provider file; `nil` uses the configured providers.
    public var providerScript: URL?
    /// Ceiling for the whole run, after which the session is interrupted.
    public var timeout: Duration
    /// Load `VERSAILLES_*` keys from `~/.config/versailles/keys.env` into an in-memory overlay.
    public var loadKeys: Bool

    /// A recording that takes the microphone's place; `command` is then empty.
    public var audio: AgentTestAudioOptions?

    public init(command: String, reportDirectory: URL, providerScript: URL? = nil,
                timeout: Duration = AgentTestOptions.defaultTimeout,
                loadKeys: Bool = false, audio: AgentTestAudioOptions? = nil) {
        self.audio = audio
        self.command = command
        self.reportDirectory = reportDirectory
        self.providerScript = providerScript
        self.timeout = timeout
        self.loadKeys = loadKeys
    }

    public enum Parsed: Hashable, Sendable {
        /// Normal app launch.
        case disabled
        /// Test mode with validated options.
        case enabled(AgentTestOptions)
        /// Test mode was requested but an option is malformed; the app reports and quits.
        case invalid(String)
    }

    /// `system`: whose paths these are.
    public static func parse(arguments: [String], environment: [String: String], on system: HostSystem = .current) -> Parsed {
        guard environment[environmentFlag] == "1" else { return .disabled }
        var command: String?
        var report: String?
        var loadKeys = false
        var audioValues: [String: String] = [:]
        let audioFlags = [audioFlag, audioModeFlag, releaseAfterFlag, voiceFlag]
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            if argument == keysFlag {
                guard !loadKeys else { return .invalid("\(keysFlag) given twice") }
                loadKeys = true
                index += 1
                continue
            }
            guard argument == commandFlag || argument == reportFlag || audioFlags.contains(argument) else {
                index += 1
                continue
            }
            guard index + 1 < arguments.count else { return .invalid("\(argument) needs a value") }
            let value = arguments[index + 1]
            if audioFlags.contains(argument) {
                guard audioValues[argument] == nil else { return .invalid("\(argument) given twice") }
                audioValues[argument] = value
            } else if argument == commandFlag {
                guard command == nil else { return .invalid("\(argument) given twice") }
                command = value
            } else {
                guard report == nil else { return .invalid("\(argument) given twice") }
                report = value
            }
            index += 2
        }
        let audioPath = audioValues[audioFlag]
        guard let report, command != nil || audioPath != nil else { return .disabled }
        guard command == nil || audioPath == nil else {
            return .invalid("give \(commandFlag) or \(audioFlag), not both")
        }
        guard audioPath != nil || audioValues.isEmpty else {
            return .invalid("\(audioModeFlag), \(releaseAfterFlag) and \(voiceFlag) need \(audioFlag)")
        }

        let trimmed = (command ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard audioPath != nil || !trimmed.isEmpty else { return .invalid("\(commandFlag) is empty") }

        var audio: AgentTestAudioOptions?
        if let audioPath {
            guard isAbsolutePath(audioPath, on: system) else { return .invalid("\(audioFlag) must be an absolute path") }
            let rawMode = audioValues[audioModeFlag] ?? AgentTestAudioMode.hold.rawValue
            guard let mode = AgentTestAudioMode(rawValue: rawMode) else {
                return .invalid("\(audioModeFlag) must be hold, open or wake")
            }
            var releaseAfter = 0
            if let raw = audioValues[releaseAfterFlag] {
                guard mode == .hold else { return .invalid("\(releaseAfterFlag) only applies to hold") }
                guard let value = Int(raw), (0...maximumReleaseAfterMs).contains(value) else {
                    return .invalid("\(releaseAfterFlag) must be whole milliseconds between 0 and 60000")
                }
                releaseAfter = value
            }
            let rawVoice = audioValues[voiceFlag]
            let voice = rawVoice.flatMap { voices[$0] }
            guard rawVoice == nil || voice != nil else { return .invalid("\(voiceFlag) must be apple or parakeet") }
            audio = AgentTestAudioOptions(file: URL(fileURLWithPath: audioPath), mode: mode,
                                          releaseAfter: .milliseconds(releaseAfter), voice: voice)
        }
        let reportURL: URL
        do {
            reportURL = try validateReportPath(report, on: system)
        } catch {
            return .invalid("\(reportFlag): \(error)")
        }

        var script: URL?
        if let path = environment[providerVariable], !path.isEmpty {
            guard isAbsolutePath(path, on: system) else { return .invalid("\(providerVariable) must be an absolute path") }
            script = URL(fileURLWithPath: path)
        }

        var timeout = defaultTimeout
        if let raw = environment[timeoutVariable], !raw.isEmpty {
            guard let seconds = Int(raw), seconds > 0, Duration.seconds(seconds) <= maximumTimeout else {
                return .invalid("\(timeoutVariable) must be whole seconds between 1 and 600")
            }
            timeout = .seconds(seconds)
        }

        return .enabled(AgentTestOptions(command: trimmed,
                                         reportDirectory: reportURL,
                                         providerScript: script, timeout: timeout,
                                         loadKeys: loadKeys, audio: audio))
    }

    /// Pure syntactic validation for a report directory path.
    /// Rejects relative paths, NUL bytes, `..` traversal components and the filesystem root.
    public static func validateReportPath(_ rawPath: String, on system: HostSystem = .current) throws -> URL {
        guard isAbsolutePath(rawPath, on: system) else {
            throw VersaillesError.invalidInput("must be an absolute path")
        }
        guard !rawPath.contains("\0") else {
            throw VersaillesError.invalidInput("contains a NUL byte")
        }
        let components = rawPath.split(omittingEmptySubsequences: true) { isSeparator($0, on: system) }
        guard !components.isEmpty else {
            throw VersaillesError.invalidInput("must not be the filesystem root")
        }
        guard !components.contains("..") else {
            throw VersaillesError.invalidInput("must not contain '..' components")
        }
        // A drive root ("C:\") is the filesystem root on Windows.
        if system == .windows, components.count == 1, let only = components.first, only.count == 2, only.hasSuffix(":") {
            throw VersaillesError.invalidInput("must not be the filesystem root")
        }
        var trimmed = rawPath
        while trimmed.count > 1, let last = trimmed.last, isSeparator(last, on: system) {
            trimmed.removeLast()
        }
        return URL(fileURLWithPath: trimmed, isDirectory: true)
    }

    /// What parts the folders of a path. Elsewhere a backslash is a letter of a name.
    private static func isSeparator(_ character: Character, on system: HostSystem) -> Bool {
        character == "/" || (system == .windows && character == "\\")
    }

    /// POSIX absolute paths start with `/`; Windows absolute paths add a
    /// drive letter (`C:\` or `C:/`), which `hasPrefix("/")` alone rejects.
    private static func isAbsolutePath(_ rawPath: String, on system: HostSystem) -> Bool {
        if rawPath.hasPrefix("/") { return true }
        // Windows drive paths (C:\ or C:/) are absolute only on Windows; on
        // POSIX hosts they would resolve relative to the current directory.
        let start = Array(rawPath.prefix(3))
        guard system == .windows, start.count == 3, start[0].isLetter, start[0].isASCII, start[1] == ":" else { return false }
        return isSeparator(start[2], on: system)
    }

    /// Validates both syntax and filesystem state for a report destination.
    /// Refuses symbolic links (live or dangling) and non-directory files at the final path,
    /// while allowing standard system ancestor symlinks such as `/tmp` and `/var` on macOS.
    public static func validateReportDestination(_ rawPath: String,
                                                 fileManager: FileManager = .default) throws -> URL {
        let url = try validateReportPath(rawPath)
        let path = url.path

        // `attributesOfItem(atPath:)` uses `lstat`; trailing slashes were stripped above so a
        // symlink directory is inspected as a link rather than followed.
        do {
            let attributes = try fileManager.attributesOfItem(atPath: path)
            let type = attributes[.type] as? FileAttributeType
            if type == .typeSymbolicLink {
                throw VersaillesError.invalidInput("report path must not be a symbolic link")
            }
            if type != .typeDirectory {
                throw VersaillesError.invalidInput("report path exists and is not a directory")
            }
        } catch let error as VersaillesError {
            throw error
        } catch let nsError as NSError where nsError.domain == NSCocoaErrorDomain
            && (nsError.code == NSFileReadNoSuchFileError || nsError.code == NSFileNoSuchFileError) {
            // Destination does not exist yet; canonical parent comparison below handles ancestors.
        } catch {
            throw VersaillesError.invalidInput("cannot inspect report path")
        }

        let canonicalDestination = canonicalPathPreservingMissingTail(path, fileManager: fileManager)
        let parentURL = url.deletingLastPathComponent()
        let canonicalParent = canonicalPathPreservingMissingTail(parentURL.path, fileManager: fileManager)
        let expectedURL = URL(fileURLWithPath: canonicalParent, isDirectory: true)
            .appendingPathComponent(url.lastPathComponent, isDirectory: true)
        if canonicalDestination != expectedURL.path {
            throw VersaillesError.invalidInput("report path resolves outside its parent directory")
        }
        return url
    }

    private static func canonicalPathPreservingMissingTail(_ path: String, fileManager: FileManager) -> String {
        var current = URL(fileURLWithPath: path)
        var missingTail: [String] = []
        while current.path != "/" && !fileManager.fileExists(atPath: current.path) {
            // Windows roots ("C:/") never equal "/", and deleteLastPathComponent
            // at the root is a no-op: bail out when the path stops changing.
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            missingTail.append(current.lastPathComponent)
            current = parent
        }
        var resolved = current.resolvingSymlinksInPath()
        for component in missingTail.reversed() {
            resolved.appendPathComponent(component)
        }
        return resolved.path
    }
}
