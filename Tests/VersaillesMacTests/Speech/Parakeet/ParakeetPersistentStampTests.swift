import CryptoKit
import Foundation
import Testing
@testable import VersaillesMac

private final class HashCount: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    func bump() { lock.lock(); value += 1; lock.unlock() }
}

@Suite("Parakeet persistent verification stamps", .serialized)
struct ParakeetPersistentStampTests {
    private struct Fixture {
        let root: URL
        let model: URL
        let file: URL
        let content: Data
        let entry: ParakeetModelFile
        let hashes = HashCount()

        /// A new manager over the same directory, like a fresh app launch.
        func launch() -> ParakeetModelManager {
            let hashes = hashes
            return ParakeetModelManager(modelDirectory: model, files: [entry]) { file, url, manager in
                hashes.bump()
                try ParakeetIntegrity.verify(file: file, at: url, fileManager: manager)
            }
        }
    }

    private func makeFixture(size: Int = 3_000_000) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = root.appendingPathComponent("model")
        try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
        var content = Data((0..<256).map { UInt8(truncatingIfNeeded: $0 &* 29 &+ 3) })
        while content.count < size { content.append(content) }
        content = Data(content.prefix(size))
        let file = model.appendingPathComponent("a.bin")
        try content.write(to: file)
        let digest = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
        return Fixture(root: root, model: model, file: file, content: content,
                       entry: ParakeetModelFile(path: "a.bin", size: Int64(size), sha256: digest))
    }

    @Test func secondLaunchTrustsTheStampWithoutHashing() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        #expect(await f.launch().state == .ready)
        #expect(f.hashes.count == 1)
        #expect(FileManager.default.fileExists(atPath: f.model.appendingPathComponent(ParakeetVerificationStamps.fileName).path))
        for _ in 0..<3 { #expect(await f.launch().state == .ready) }
        #expect(f.hashes.count == 1)
    }

    @Test func contentChangedWithSameSizeIsRehashedAndRejected() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        #expect(await f.launch().state == .ready)
        var tampered = f.content
        tampered[100] ^= 0xFF
        try tampered.write(to: f.file)
        #expect(await f.launch().state == .notDownloaded)
        #expect(f.hashes.count == 2)
    }

    @Test func inPlaceEditThatKeepsSizeButChangesMtimeIsCaught() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        #expect(await f.launch().state == .ready)
        let handle = try FileHandle(forUpdating: f.file)
        try handle.seek(toOffset: 500)
        try handle.write(contentsOf: Data([0xAB]))  // in place: same inode, same size
        try handle.close()
        #expect(await f.launch().state == .notDownloaded)
    }

    @Test func missingOrCorruptStampFallsBackToAFullVerification() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let stamps = f.model.appendingPathComponent(ParakeetVerificationStamps.fileName)
        #expect(await f.launch().state == .ready)
        try FileManager.default.removeItem(at: stamps)
        #expect(await f.launch().state == .ready)
        #expect(f.hashes.count == 2)
        try Data("not json".utf8).write(to: stamps)
        #expect(await f.launch().state == .ready)
        #expect(f.hashes.count == 3)
        #expect(await f.launch().state == .ready)  // rewritten by the previous launch
        #expect(f.hashes.count == 3)
    }

    @Test func stampForAnotherManifestDigestIsNotTrusted() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        #expect(await f.launch().state == .ready)
        let stamps = f.model.appendingPathComponent(ParakeetVerificationStamps.fileName)
        var text = try String(contentsOf: stamps, encoding: .utf8)
        text = text.replacingOccurrences(of: f.entry.sha256, with: String(repeating: "0", count: 64))
        try text.write(to: stamps, atomically: true, encoding: .utf8)
        #expect(await f.launch().state == .ready)
        #expect(f.hashes.count == 2)
    }

    @Test func removeDeletesTheStamps() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let manager = f.launch()
        #expect(await manager.state == .ready)
        try await manager.remove()
        #expect(!FileManager.default.fileExists(atPath: f.model.path))
        #expect(await manager.state == .notDownloaded)
    }

    @Test func stampFileSurvivesARoundTrip() throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let signature = try #require(FileSignature(url: f.file, fileManager: .default))
        let stamps = ParakeetVerificationStamps(entries: [.init(path: "a.bin", sha256: f.entry.sha256, signature: signature)])
        let url = f.root.appendingPathComponent("stamps.json")
        stamps.save(to: url, fileManager: .default)
        #expect(ParakeetVerificationStamps.load(from: url) == stamps)
    }

    @Test func hashingKeepsTheFootprintFlat() throws {
        let f = try makeFixture(size: 64 * 1024 * 1024)
        defer { try? FileManager.default.removeItem(at: f.root) }
        let before = Self.residentBytes()
        try ParakeetIntegrity.verify(file: f.entry, at: f.file)
        let growth = Self.residentBytes() - before
        print("verify 64 MiB: resident growth \(growth / 1024) KiB")
        #expect(growth < 24 * 1024 * 1024)
    }

    private static func residentBytes() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return Int(info.phys_footprint)
    }
}
