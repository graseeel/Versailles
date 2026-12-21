import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore

@Suite("FailureLogStore")
struct FailureLogStoreTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-failure-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func disabledByDefaultWritesNothingAndEnableDeleteCycle() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FailureLogStore(directoryURL: directory, appVersion: "1.2.3")

        try await store.record(area: .voice, code: "disabled", message: "must not be written")
        #expect(await store.isEnabled == false)
        #expect(try await store.recentEntries().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)

        try await store.setEnabled(true)
        try await store.record(area: .planner, code: "parse_failed", message: "Could not parse action")
        #expect(try await store.recentEntries().count == 1)
        try await store.setEnabled(false)
        #expect(try await store.recentEntries().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func rotationKeepsThreeBoundedFilesAndNewestEntries() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FailureLogStore(
            directoryURL: directory,
            appVersion: "1.2.3",
            isEnabled: true,
            maximumFileCount: 3,
            maximumFileBytes: 600
        )
        for index in 0..<30 {
            try await store.record(
                area: .action,
                code: "action_\(index)",
                message: String(repeating: "x", count: 80)
            )
        }

        let urls = await store.existingLogFileURLs()
        #expect(urls.count == 3)
        for url in urls {
            let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int
            #expect(size != nil && size! <= 600)
        }
        let entries = try await store.recentEntries(limit: 100)
        #expect(entries.count < 30)
        #expect(entries.last?.code == "action_29")
        #expect(entries.map(\.code) == entries.map(\.code).sorted())
    }

    @Test func disablingDeletesOnlyOwnedLogs() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let unrelated = directory.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: unrelated)
        let store = FailureLogStore(directoryURL: directory, appVersion: "1", isEnabled: true)
        try await store.record(area: .other, code: "one", message: "failure")

        try await store.setEnabled(false)
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["keep.txt"])
    }

    @Test func realLeakCasesAreRedactedBeforePersistence() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FailureLogStore(directoryURL: directory, appVersion: "1.2.3", isEnabled: true)
        try await store.record(area: .voice, code: "bad error/code\nforged", message: "Fala: abra meu banco")
        try await store.record(
            area: .action,
            code: "credentials",
            message: "Digitei senha=supersecret123 para pessoa@example.com"
        )
        try await store.record(
            area: .observation,
            code: "private_path",
            message: "Falha em /Users/maria/Documents/segredo.txt"
        )
        try await store.record(
            area: .provider,
            code: "private_numbers",
            message: "Telefone +55 11 98765-4321 cartão 4111 1111 1111 1111"
        )
        try await store.record(
            area: .configuration,
            code: "private_tokens",
            message: "Authorization: Bearer abcdefghijklmnopqrst token=abcdef1234567890"
        )

        let persisted = try readAllLogs(from: directory)
        let leakedValues = [
            "abra meu banco", "Digitei senha", "supersecret123", "pessoa@example.com",
            "maria", "segredo.txt", "98765", "4111", "abcdefghijklmnopqrst",
            "abcdef1234567890", "bad error/code",
        ]
        for value in leakedValues {
            #expect(!persisted.contains(value), "Leaked \(value) in \(persisted)")
        }
        let entries = try await store.recentEntries()
        #expect(entries.contains { $0.message.contains("~/<redacted>") })
        #expect(entries.allSatisfy { !$0.message.contains("\n") && !$0.code.contains("\n") })
        #expect(entries.contains { $0.message == "<redacted-content>" })
    }

    @Test func disablingAlsoRemovesGenerationsFromOlderConfiguration() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("old".utf8).write(to: directory.appendingPathComponent("errors.7.log"))
        try Data("keep".utf8).write(to: directory.appendingPathComponent("errors.backup.log"))
        let store = FailureLogStore(
            directoryURL: directory,
            appVersion: "1",
            isEnabled: true,
            maximumFileCount: 2
        )

        try await store.setEnabled(false)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("errors.7.log").path))
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("errors.backup.log").path))
    }

    @Test func modelIdentifierExcludesSerialNumbers() {
        #expect(FailureReportRedaction.macModel("Mac16,1") == "Mac16,1")
        #expect(FailureReportRedaction.macModel("C02XXXXXXXXJGH5") == nil)
        #expect(FailureReportRedaction.macModel("Mac16,1 serial C02XXXXXXXXJGH5") == nil)
        #expect(FailureReportRedaction.macModel("C02XL0ABJGH5,1") == nil)
    }

    @Test func naturalLanguageSecretsNamesAndPathsAreRemoved() {
        for input in [
            "Minha senha é supersecret123",
            "password is hunter2",
            "Falei com Maria Silva sobre o banco",
            "Falha em C:\\Users\\maria\\Documents\\secret.txt",
            "Falha em /private/var/tmp/maria/secret.txt",
        ] {
            let cleaned = FailureReportRedaction.message(input)
            #expect(!cleaned.contains("supersecret123"), Comment(rawValue: cleaned))
            #expect(!cleaned.contains("hunter2"), Comment(rawValue: cleaned))
            #expect(!cleaned.contains("Maria Silva"), Comment(rawValue: cleaned))
            #expect(!cleaned.contains("maria"), Comment(rawValue: cleaned))
            #expect(!cleaned.contains("secret.txt"), Comment(rawValue: cleaned))
        }
    }

    @Test func optionalCommentReceivesTheSameLeakProtection() {
        let comment = "Meu e-mail é pessoa@example.com; arquivo /Users/maria/notas.txt; telefone 11987654321"
        let cleaned = FailureReportRedaction.comment(comment)
        #expect(!cleaned.contains("pessoa@example.com"))
        #expect(!cleaned.contains("maria"))
        #expect(!cleaned.contains("notas.txt"))
        #expect(!cleaned.contains("11987654321"))
    }

    private func readAllLogs(from directory: URL) throws -> String {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { try String(contentsOf: $0, encoding: .utf8) }
            .joined()
    }
}
