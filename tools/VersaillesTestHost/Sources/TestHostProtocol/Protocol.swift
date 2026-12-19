import Foundation

/// Client-to-server request sent over the Unix domain socket as a single NDJSON line.
public struct TestHostRequest: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case status
        case requestPermissions = "request_permissions"
        case requestMicrophonePermission = "request_microphone_permission"
        case run
    }

    public let type: Kind
    public let executable: String?
    public let arguments: [String]?
    public let cwd: String?
    public let environment: [String: String]?
    public let timeoutSeconds: Double?

    public init(
        type: Kind,
        executable: String? = nil,
        arguments: [String]? = nil,
        cwd: String? = nil,
        environment: [String: String]? = nil,
        timeoutSeconds: Double? = nil
    ) {
        self.type = type
        self.executable = executable
        self.arguments = arguments
        self.cwd = cwd
        self.environment = environment
        self.timeoutSeconds = timeoutSeconds
    }
}

/// Snapshot of TCC permissions and session metadata observed from inside `VersaillesTestHost.app`.
public struct TestHostStatus: Codable, Sendable {
    public let version: String
    public let bundleIdentifier: String
    public let executablePath: String
    public let pid: Int32
    public let uid: UInt32
    public let launchctlManagerName: String
    public let guiSessionOnConsole: Bool?
    public let guiSessionLoginDone: Bool?
    public let axIsProcessTrusted: Bool
    public let screenCaptureAccess: Bool
    public let listenEventAccess: Bool
    public let postEventAccess: Bool
    /// Name of `AVAuthorizationStatus` for `.audio`: `authorized`, `denied`,
    /// `restricted`, `notDetermined`, or `unknown` for future raw values.
    public let microphoneAuthorizationStatus: String
    public let sessionListenOnlyTapCreated: Bool
    public let activeJobCount: Int
    public let queuedJobCount: Int
    public let allowlistFilePath: String
    public let repoRootPath: String
    public let timestampISO8601: String

    public init(
        version: String,
        bundleIdentifier: String,
        executablePath: String,
        pid: Int32,
        uid: UInt32,
        launchctlManagerName: String,
        guiSessionOnConsole: Bool?,
        guiSessionLoginDone: Bool?,
        axIsProcessTrusted: Bool,
        screenCaptureAccess: Bool,
        listenEventAccess: Bool,
        postEventAccess: Bool,
        microphoneAuthorizationStatus: String,
        sessionListenOnlyTapCreated: Bool,
        activeJobCount: Int,
        queuedJobCount: Int,
        allowlistFilePath: String,
        repoRootPath: String,
        timestampISO8601: String
    ) {
        self.version = version
        self.bundleIdentifier = bundleIdentifier
        self.executablePath = executablePath
        self.pid = pid
        self.uid = uid
        self.launchctlManagerName = launchctlManagerName
        self.guiSessionOnConsole = guiSessionOnConsole
        self.guiSessionLoginDone = guiSessionLoginDone
        self.axIsProcessTrusted = axIsProcessTrusted
        self.screenCaptureAccess = screenCaptureAccess
        self.listenEventAccess = listenEventAccess
        self.postEventAccess = postEventAccess
        self.microphoneAuthorizationStatus = microphoneAuthorizationStatus
        self.sessionListenOnlyTapCreated = sessionListenOnlyTapCreated
        self.activeJobCount = activeJobCount
        self.queuedJobCount = queuedJobCount
        self.allowlistFilePath = allowlistFilePath
        self.repoRootPath = repoRootPath
        self.timestampISO8601 = timestampISO8601
    }
}

/// Server-to-client NDJSON frame streamed over the Unix domain socket.
public struct TestHostMessage: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case status
        case stdout
        case stderr
        case exit
        case error
    }

    public let type: Kind
    public let dataBase64: String?
    public let exitCode: Int32?
    public let signal: Int32?
    public let timedOut: Bool?
    public let durationMs: Double?
    public let errorMessage: String?
    public let status: TestHostStatus?

    public init(
        type: Kind,
        dataBase64: String? = nil,
        exitCode: Int32? = nil,
        signal: Int32? = nil,
        timedOut: Bool? = nil,
        durationMs: Double? = nil,
        errorMessage: String? = nil,
        status: TestHostStatus? = nil
    ) {
        self.type = type
        self.dataBase64 = dataBase64
        self.exitCode = exitCode
        self.signal = signal
        self.timedOut = timedOut
        self.durationMs = durationMs
        self.errorMessage = errorMessage
        self.status = status
    }

    public static func status(_ payload: TestHostStatus) -> TestHostMessage {
        TestHostMessage(type: .status, status: payload)
    }

    public static func stdout(_ data: Data) -> TestHostMessage {
        TestHostMessage(type: .stdout, dataBase64: data.base64EncodedString())
    }

    public static func stderr(_ data: Data) -> TestHostMessage {
        TestHostMessage(type: .stderr, dataBase64: data.base64EncodedString())
    }

    public static func exit(code: Int32, signal: Int32?, timedOut: Bool, durationMs: Double) -> TestHostMessage {
        TestHostMessage(type: .exit, exitCode: code, signal: signal, timedOut: timedOut, durationMs: durationMs)
    }

    public static func error(code: Int32, message: String) -> TestHostMessage {
        TestHostMessage(type: .error, exitCode: code, errorMessage: message)
    }
}
