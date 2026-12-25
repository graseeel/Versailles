import Foundation
import VersaillesCore

/// Stable, non-sensitive subsystems that can appear in a failure report.
public enum FailureArea: String, CaseIterable, Hashable, Codable, Sendable {
    case voice
    case planner
    case action
    case permission
    case observation
    case provider
    case configuration
    case reporting
    case other
}

/// One already-redacted failure log entry.
public struct FailureLogEntry: Hashable, Codable, Sendable {
    public let occurredAt: Date
    public let appVersion: String
    public let area: FailureArea
    public let code: String
    public let message: String

    public init(occurredAt: Date, appVersion: String, area: FailureArea, code: String, message: String) {
        self.occurredAt = occurredAt
        self.appVersion = FailureReportRedaction.label(appVersion, limit: 40)
        self.area = area
        self.code = FailureReportRedaction.label(code)
        self.message = FailureReportRedaction.message(message)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            occurredAt: try container.decode(Date.self, forKey: .occurredAt),
            appVersion: try container.decode(String.self, forKey: .appVersion),
            area: try container.decode(FailureArea.self, forKey: .area),
            code: try container.decode(String.self, forKey: .code),
            message: try container.decode(String.self, forKey: .message)
        )
    }
}

/// Opt-in local failure logging with a bounded number of bounded JSON Lines files.
///
/// No entry is written while disabled. Disabling removes only the log files owned by
/// this store, never other items in the injected directory. The actor serializes
/// append, rotation, reading and removal.
public actor FailureLogStore {
    public static let defaultsKey = "storeFailureLogs"
    public static let defaultMaximumFileCount = 3
    public static let defaultMaximumFileBytes = 512 * 1_024

    /// Default log directory: `%LOCALAPPDATA%\Versailles` on Windows (falling back to `%APPDATA%`),
    /// `~/Library/Logs/Versailles` elsewhere.
    public static func defaultDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        #if os(Windows)
        if let root = environment["LOCALAPPDATA"] ?? environment["APPDATA"], !root.isEmpty {
            return URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent("Versailles", isDirectory: true)
        }
        return URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("Versailles", isDirectory: true)
        #else
        return URL.homeDirectory.appending(path: "Library/Logs/Versailles")
        #endif
    }

    public private(set) var isEnabled: Bool
    public let directoryURL: URL
    public let appVersion: String
    public let maximumFileCount: Int
    public let maximumFileBytes: Int

    private let now: @Sendable () -> Date

    public init(
        directoryURL: URL,
        appVersion: String,
        isEnabled: Bool = false,
        maximumFileCount: Int = defaultMaximumFileCount,
        maximumFileBytes: Int = defaultMaximumFileBytes,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.directoryURL = directoryURL
        self.appVersion = FailureReportRedaction.label(appVersion, limit: 40)
        self.isEnabled = isEnabled
        self.maximumFileCount = max(1, maximumFileCount)
        self.maximumFileBytes = max(1, maximumFileBytes)
        self.now = now
    }

    /// Changes the explicit local opt-in. Turning it off deletes all owned log files.
    public func setEnabled(_ enabled: Bool) throws {
        if enabled {
            #if os(Windows)
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            #else
            try FileManager.default.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            #endif
            isEnabled = true
        } else {
            try removeAllFiles()
            isEnabled = false
        }
    }

    /// Appends one redacted entry, rotating before a write would exceed the file limit.
    /// Does nothing when logging is disabled.
    public func record(area: FailureArea, code: String, message: String) throws {
        guard isEnabled else { return }
        let entry = FailureLogEntry(
            occurredAt: now(),
            appVersion: appVersion,
            area: area,
            code: code,
            message: message
        )
        try append(entry)
    }

    /// Removes every file owned by this store. Other directory contents are untouched.
    public func removeAllFiles() throws {
        for url in ownedFileURLsIncludingPreviousConfigurations() {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Returns up to `limit` newest entries in chronological order.
    public func recentEntries(limit: Int = 20) throws -> [FailureLogEntry] {
        guard limit > 0 else { return [] }
        let decoder = Self.makeDecoder()
        var newestFirst: [FailureLogEntry] = []

        for url in existingOwnedFileURLsNewestFirst() {
            let data = try Data(contentsOf: url)
            let lines = data.split(separator: 0x0A).reversed()
            for line in lines {
                guard let entry = try? decoder.decode(FailureLogEntry.self, from: Data(line)) else { continue }
                newestFirst.append(entry)
                if newestFirst.count == limit {
                    return newestFirst.reversed()
                }
            }
        }
        return newestFirst.reversed()
    }

    /// Returns all retained entries oldest-first for a bounded attachment.
    public func allEntries() throws -> [FailureLogEntry] {
        try recentEntries(limit: Int.max)
    }

    /// URLs currently present, ordered from active file to oldest generation.
    public func existingLogFileURLs() -> [URL] {
        existingOwnedFileURLsNewestFirst()
    }

    private func append(_ entry: FailureLogEntry) throws {
        #if os(Windows)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        #else
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        #endif
        let encoder = Self.makeEncoder()
        var line = try encoder.encode(entry)
        line.append(0x0A)
        guard line.count <= maximumFileBytes else {
            throw VersaillesError.invalidInput("Failure log entry exceeds the configured file size limit")
        }

        let activeURL = fileURL(generation: 0)
        let currentSize = (try? FileManager.default.attributesOfItem(atPath: activeURL.path)[.size] as? Int) ?? 0
        if currentSize > 0 && currentSize + line.count > maximumFileBytes {
            try rotate()
        }

        if FileManager.default.fileExists(atPath: activeURL.path) {
            let handle = try FileHandle(forWritingTo: activeURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            #if os(Windows)
            guard FileManager.default.createFile(atPath: activeURL.path, contents: line) else {
                throw VersaillesError.system(operation: "failure-log.create", code: -1)
            }
            #else
            guard FileManager.default.createFile(
                atPath: activeURL.path,
                contents: line,
                attributes: [.posixPermissions: 0o600]
            ) else {
                throw VersaillesError.system(operation: "failure-log.create", code: -1)
            }
            #endif
        }
    }

    private func rotate() throws {
        let manager = FileManager.default
        let oldest = fileURL(generation: maximumFileCount - 1)
        if manager.fileExists(atPath: oldest.path) {
            try manager.removeItem(at: oldest)
        }
        if maximumFileCount > 1 {
            for generation in stride(from: maximumFileCount - 2, through: 0, by: -1) {
                let source = fileURL(generation: generation)
                guard manager.fileExists(atPath: source.path) else { continue }
                try manager.moveItem(at: source, to: fileURL(generation: generation + 1))
            }
        }
    }

    private func existingOwnedFileURLsNewestFirst() -> [URL] {
        (0..<maximumFileCount)
            .map { fileURL(generation: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func ownedFileURLsIncludingPreviousConfigurations() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directoryURL.path)) ?? []
        return names
            .filter { name in
                guard name != "errors.log" else { return true }
                guard name.hasPrefix("errors."), name.hasSuffix(".log") else { return false }
                let generation = name.dropFirst("errors.".count).dropLast(".log".count)
                return !generation.isEmpty && generation.allSatisfy(\.isNumber)
            }
            .map { directoryURL.appendingPathComponent($0) }
    }

    private func fileURL(generation: Int) -> URL {
        let name = generation == 0 ? "errors.log" : "errors.\(generation).log"
        return directoryURL.appendingPathComponent(name)
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
