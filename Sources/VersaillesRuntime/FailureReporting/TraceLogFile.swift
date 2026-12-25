import Foundation

/// Bounded, single-line diagnostic trace written in the background to `trace.log`.
///
/// Every line passes through `FailureReportRedaction.message` before it touches disk.
/// Writes run on a utility serial queue and swallow I/O failures so logging never slows
/// down or crashes a request.
public final class TraceLogFile: @unchecked Sendable {
    public static let defaultMaximumFileBytes = 512 * 1_024
    public static let activeFilename = "trace.log"
    public static let rotatedFilename = "trace.1.log"

    public let directoryURL: URL
    public let maximumFileBytes: Int

    private let queue = DispatchQueue(label: "dev.versailles.trace-log", qos: .utility)
    private let uptime: @Sendable () -> TimeInterval
    private let homeDirectories: [String]

    public init(
        directoryURL: URL,
        maximumFileBytes: Int = defaultMaximumFileBytes,
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        homeDirectories: [String] = FailureReportRedaction.currentHomeDirectories()
    ) {
        self.directoryURL = directoryURL
        self.maximumFileBytes = max(128, maximumFileBytes)
        self.uptime = uptime
        self.homeDirectories = homeDirectories
    }

    /// Formats and redacts one line for both stderr and `trace.log`.
    public func format(_ line: String) -> String {
        let stamp = String(format: "%.3f", uptime())
        let safe = FailureReportRedaction.message(line, homeDirectories: homeDirectories)
        return "t=\(stamp) \(safe)"
    }

    /// Queues an already-formatted line (must come from `format(_:)`) without blocking the caller.
    public func appendFormatted(_ formattedLine: String) {
        let data = Data("\(formattedLine)\n".utf8)
        queue.async { [self] in
            write(data)
        }
    }

    /// Redacts, stamps and queues a diagnostic line without blocking the caller.
    public func append(_ line: String) {
        appendFormatted(format(line))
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
