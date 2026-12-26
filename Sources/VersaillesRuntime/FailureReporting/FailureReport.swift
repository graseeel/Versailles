import Foundation
import VersaillesCore

/// Non-identifying application and system metadata included in a failure report.
public struct FailureReportEnvironment: Hashable, Codable, Sendable {
    public let appVersion: String
    public let systemName: String
    public let systemVersion: String
    public let localeIdentifier: String
    public let macModel: String?

    public init(
        appVersion: String,
        systemName: String,
        systemVersion: String,
        localeIdentifier: String,
        macModel: String?
    ) {
        self.appVersion = FailureReportRedaction.label(appVersion, limit: 40)
        self.systemName = FailureReportRedaction.label(systemName, limit: 40)
        self.systemVersion = FailureReportRedaction.label(systemVersion, limit: 80)
        self.localeIdentifier = FailureReportRedaction.label(localeIdentifier, limit: 40)
        self.macModel = macModel.flatMap(FailureReportRedaction.macModel)
    }

    private enum CodingKeys: String, CodingKey {
        case appVersion, systemName, systemVersion, localeIdentifier, macModel
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            appVersion: try container.decode(String.self, forKey: .appVersion),
            systemName: try container.decode(String.self, forKey: .systemName),
            systemVersion: try container.decode(String.self, forKey: .systemVersion),
            localeIdentifier: try container.decode(String.self, forKey: .localeIdentifier),
            macModel: try container.decodeIfPresent(String.self, forKey: .macModel)
        )
    }

    /// Portable metadata; model identification is injected by the Mac adapter.
    public static func current(
        appVersion: String,
        macModel: String? = nil,
        localeIdentifier: String = Locale.current.identifier,
        processInfo: ProcessInfo = .processInfo
    ) -> FailureReportEnvironment {
        let version = processInfo.operatingSystemVersion
        return FailureReportEnvironment(
            appVersion: appVersion,
            systemName: processInfo.operatingSystemVersionString,
            systemVersion: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            localeIdentifier: localeIdentifier,
            macModel: macModel
        )
    }
}

/// The exact user-visible payload assembled before any send is attempted.
public struct FailureReportPackage: Hashable, Codable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let createdAt: Date
    public let environment: FailureReportEnvironment
    public let errors: [FailureLogEntry]
    public let comment: String?
    public let logAttachment: FailureLogAttachment?
    public let voice: FailureReportVoice?

    public init(
        createdAt: Date,
        environment: FailureReportEnvironment,
        errors: [FailureLogEntry],
        comment: String?,
        logAttachment: FailureLogAttachment?,
        voice: FailureReportVoice? = nil
    ) {
        self.voice = voice
        self.schemaVersion = Self.currentSchemaVersion
        self.createdAt = createdAt
        self.environment = environment
        self.errors = errors
        self.comment = comment.map(FailureReportRedaction.comment)
        self.logAttachment = logAttachment
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, createdAt, environment, errors, comment, logAttachment, voice
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            createdAt: try container.decode(Date.self, forKey: .createdAt),
            environment: try container.decode(FailureReportEnvironment.self, forKey: .environment),
            errors: try container.decode([FailureLogEntry].self, forKey: .errors),
            comment: try container.decodeIfPresent(String.self, forKey: .comment),
            logAttachment: try container.decodeIfPresent(FailureLogAttachment.self, forKey: .logAttachment),
            voice: try container.decodeIfPresent(FailureReportVoice.self, forKey: .voice)
        )
    }

    /// Canonical JSON bytes used both for preview and HTTP transmission.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// UTF-8 preview of every byte that the sender will transmit.
    public func preview() throws -> String {
        String(decoding: try encoded(), as: UTF8.self)
    }
}

/// Bounded log text attached after the same redaction applied before persistence.
public struct FailureLogAttachment: Hashable, Codable, Sendable {
    public static let maximumBytes = 128 * 1_024

    public let filename: String
    public let mediaType: String
    public let text: String

    public init(text: String) throws {
        self.filename = "versailles-errors.log"
        self.mediaType = "application/x-ndjson"
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        for line in lines {
            let entry = try decoder.decode(FailureLogEntry.self, from: Data(line.utf8))
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let canonical = try encoder.encode(entry)
            guard Data(line.utf8) == canonical else {
                throw VersaillesError.invalidInput("Failure log attachment must contain canonical redacted NDJSON")
            }
        }
        var suffix: [String] = []
        var byteCount = 0
        for line in lines.reversed() {
            let lineBytes = line.utf8.count + 1
            guard byteCount + lineBytes <= Self.maximumBytes else { break }
            suffix.append(line)
            byteCount += lineBytes
        }
        self.text = suffix.reversed().joined(separator: "\n") + (suffix.isEmpty ? "" : "\n")
    }

    private enum CodingKeys: String, CodingKey {
        case filename, mediaType, text
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let filename = try container.decode(String.self, forKey: .filename)
        let mediaType = try container.decode(String.self, forKey: .mediaType)
        guard filename == "versailles-errors.log", mediaType == "application/x-ndjson" else {
            throw DecodingError.dataCorruptedError(
                forKey: .filename,
                in: container,
                debugDescription: "Unexpected failure log attachment metadata"
            )
        }
        try self.init(text: try container.decode(String.self, forKey: .text))
    }

    public var byteCount: Int { text.utf8.count }
}

/// Reads local failures and builds a package without sending it.
public struct FailureReportBuilder: Sendable {
    public let store: FailureLogStore
    public let environment: FailureReportEnvironment
    public let maximumErrorCount: Int
    public let now: @Sendable () -> Date
    /// V61: read when the report is assembled. Nil leaves the package as it was.
    public let voice: (@Sendable () async -> FailureReportVoice?)?

    public init(
        store: FailureLogStore,
        environment: FailureReportEnvironment,
        maximumErrorCount: Int = 20,
        now: @escaping @Sendable () -> Date = Date.init,
        voice: (@Sendable () async -> FailureReportVoice?)? = nil
    ) {
        self.store = store
        self.environment = environment
        self.maximumErrorCount = max(0, maximumErrorCount)
        self.now = now
        self.voice = voice
    }

    /// Builds the previewable package. It never clears or sends local logs.
    public func makePackage(comment: String? = nil, includeLogAttachment: Bool = true) async throws -> FailureReportPackage {
        let errors = try await store.recentEntries(limit: maximumErrorCount)
        let attachment: FailureLogAttachment?
        if includeLogAttachment {
            let retainedErrors = try await store.allEntries()
            let logText = try retainedErrors.map { entry in
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.sortedKeys]
                let data = try encoder.encode(entry)
                return String(decoding: data, as: UTF8.self)
            }.joined(separator: "\n")
            attachment = logText.isEmpty ? nil : try FailureLogAttachment(text: logText + "\n")
        } else {
            attachment = nil
        }
        return FailureReportPackage(
            createdAt: now(),
            environment: environment,
            errors: errors,
            comment: comment,
            logAttachment: attachment,
            voice: await voice?()
        )
    }
}
