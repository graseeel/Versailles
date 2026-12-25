import Foundation

/// Bounded, single-line diagnostic trace written in the background to `trace.log`.
///
/// Redaction, formatting, stderr output and disk writes all run on a utility serial
/// queue so audio, keyboard and UI callers never pay regex or I/O cost on their thread.
public final class TraceLogFile: @unchecked Sendable {
    public static let defaultMaximumFileBytes = 512 * 1_024
    public static let activeFilename = "trace.log"
    public static let rotatedFilename = "trace.1.log"
    public static let ownedFilenames = [activeFilename, rotatedFilename]

    public let directoryURL: URL
    public let maximumFileBytes: Int

    private let queue = DispatchQueue(label: "dev.versailles.trace-log", qos: .utility)
    private let uptime: @Sendable () -> TimeInterval
    private let homeDirectories: [String]
    private let isEnabled: @Sendable () -> Bool

    public init(
        directoryURL: URL,
        isEnabled: @escaping @Sendable () -> Bool = { true },
        maximumFileBytes: Int = defaultMaximumFileBytes,
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        homeDirectories: [String] = FailureReportRedaction.currentHomeDirectories()
    ) {
        self.directoryURL = directoryURL
        self.maximumFileBytes = max(128, maximumFileBytes)
        self.uptime = uptime
        self.homeDirectories = homeDirectories
        self.isEnabled = isEnabled
    }

    /// Formats and redacts one line for both stderr and `trace.log`.
    public func format(_ line: String, at stamp: TimeInterval? = nil) -> String {
        let time = String(format: "%.3f", stamp ?? uptime())
        let safe = FailureReportRedaction.message(line, homeDirectories: homeDirectories)
        return "t=\(time) \(safe)"
    }

    /// Queues a raw line; redaction, formatting, optional stderr output and disk write all happen off the caller's thread.
    /// `alsoWrite` gets every line, as the standard error does on the Mac: an agent test keeps its log from there. Only the
    /// file asks `isEnabled`.
    public func append(_ line: String, alsoWrite: (@Sendable (String) -> Void)? = nil) {
        let stamp = uptime()
        queue.async { [self] in
            let isKept = isEnabled()
            guard isKept || alsoWrite != nil else { return }
            let formatted = format(line, at: stamp)
            alsoWrite?(formatted)
            guard isKept else { return }
            write(Data("\(formatted)\n".utf8))
        }
    }

    /// Waits for queued writes to finish and deletes `trace.log` and `trace.1.log`. Other files are untouched.
    public func removeAllFiles() {
        queue.sync {
            Self.removeOwnedFiles(in: directoryURL)
        }
    }

    /// Deletes `trace.log` and `trace.1.log` in `directoryURL`. Other files are untouched.
    public static func removeOwnedFiles(in directoryURL: URL) {
        let manager = FileManager.default
        for name in ownedFilenames {
            let url = directoryURL.appendingPathComponent(name)
            if manager.fileExists(atPath: url.path) {
                try? manager.removeItem(at: url)
            }
        }
    }

    /// Waits for queued writes to finish. Intended for tests only.
    public func flush() {
        queue.sync {}
    }

    private func write(_ data: Data) {
        guard data.count <= maximumFileBytes else { return }
        let manager = FileManager.default
        do {
            #if os(Windows)
            try manager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            #else
            try manager.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            #endif
            let activeURL = directoryURL.appendingPathComponent(Self.activeFilename)
            let rotatedURL = directoryURL.appendingPathComponent(Self.rotatedFilename)
            let currentSize = (try? manager.attributesOfItem(atPath: activeURL.path)[.size] as? Int) ?? 0
            if currentSize > 0 && currentSize + data.count > maximumFileBytes {
                if manager.fileExists(atPath: rotatedURL.path) {
                    try? manager.removeItem(at: rotatedURL)
                }
                try? manager.moveItem(at: activeURL, to: rotatedURL)
            }
            if manager.fileExists(atPath: activeURL.path) {
                let handle = try FileHandle(forWritingTo: activeURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                #if os(Windows)
                _ = manager.createFile(atPath: activeURL.path, contents: data)
                #else
                _ = manager.createFile(
                    atPath: activeURL.path,
                    contents: data,
                    attributes: [.posixPermissions: 0o600]
                )
                #endif
            }
        } catch {
            // Logging must never break or crash a request.
        }
    }
}
