import Foundation
import Testing
@testable import VersaillesRuntime

@Suite("TraceLogFile")
struct TraceLogFileTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-trace-log-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func redactsSecretsSpeechWindowContentAndHomePathsWithSpaces() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = TraceLogFile(
            directoryURL: directory,
            uptime: { 42.125 },
            homeDirectories: [#"C:\Users\Ana Maria"#, "/Users/João Silva"]
        )

        let hostile = [
            "api_key=sk-proj-1234567890abcdefghijklmnop",
            "senha: super-secret-password",
            "password=hunter2-secret",
            "fala: abre o banco e transfere cem reais",
            "speech: open my private bank account",
            "transcript: confidential words spoken",
            "título da janela: Extrato Bancário Privado",
            "window title: Private Bank Statement",
            "conteúdo da tela: saldo secreto",
            "screen content: hidden message body",
            #"erro em C:\Users\Ana Maria\Documents\relatorio.docx"#,
            "erro em file:///C:/Users/Ana%20Maria/Documents/segredo.txt",
            "erro em /Users/João Silva/Desktop/conta.pdf",
        ]
        for line in hostile { file.append(line) }
        file.append("parakeet: ready in 412 ms")
        file.flush()

        let text = try String(contentsOf: directory.appendingPathComponent(TraceLogFile.activeFilename), encoding: .utf8)
        for forbidden in [
            "sk-proj-", "super-secret-password", "hunter2-secret", "transfere cem reais",
            "private bank account", "confidential words", "Extrato Bancário", "Private Bank",
            "saldo secreto", "hidden message body", "Ana Maria", "Maria", "relatorio.docx",
            "segredo.txt", "João", "Silva", "conta.pdf",
        ] {
            #expect(!text.contains(forbidden), "leaked: \(forbidden)")
        }
        #expect(text.contains("t=42.125 parakeet: ready in 412 ms"))
    }

    @Test func rotatesWhenFileWouldExceedLimit() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = TraceLogFile(directoryURL: directory, maximumFileBytes: 200, uptime: { 1.0 })

        for index in 0..<20 {
            file.append("router: event=\(index) duration=12ms")
        }
        file.flush()

        let active = directory.appendingPathComponent(TraceLogFile.activeFilename)
        let rotated = directory.appendingPathComponent(TraceLogFile.rotatedFilename)
        let activeSize = (try FileManager.default.attributesOfItem(atPath: active.path)[.size] as? Int) ?? 0
        let rotatedSize = (try FileManager.default.attributesOfItem(atPath: rotated.path)[.size] as? Int) ?? 0
        #expect(activeSize > 0 && activeSize <= 200)
        #expect(rotatedSize > 0 && rotatedSize <= 200)
        let text = try String(contentsOf: active, encoding: .utf8)
        #expect(text.contains("event=19"))
    }

    @Test func unwritablePathNeverThrows() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // A regular file where a directory is expected makes createDirectory fail silently.
        let blocker = directory.appendingPathComponent("not-a-folder")
        try Data("x".utf8).write(to: blocker)
        let file = TraceLogFile(directoryURL: blocker)
        file.append("router: safe diagnostic")
        file.flush()
    }

    @Test func removeAllFilesDeletesTraceFilesAndLeavesOthers() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = TraceLogFile(directoryURL: directory)
        let keep = directory.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: keep)
        try Data("a".utf8).write(to: directory.appendingPathComponent(TraceLogFile.activeFilename))
        try Data("b".utf8).write(to: directory.appendingPathComponent(TraceLogFile.rotatedFilename))

        file.removeAllFiles()

        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(TraceLogFile.activeFilename).path))
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(TraceLogFile.rotatedFilename).path))
        #expect(FileManager.default.fileExists(atPath: keep.path))
    }

    @Test func aLineQueuedBeforeTurningOffDoesNotRecreateTheFileAfterDelete() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let enabled = LockedBox(false)
        let active = directory.appendingPathComponent(TraceLogFile.activeFilename)
        let file = TraceLogFile(directoryURL: directory, isEnabled: { enabled.get() })

        // The queue is held by a line that is not kept, or this one could be asked about before the option turns off.
        let holds = DispatchSemaphore(value: 0), goesOn = DispatchSemaphore(value: 0)
        file.append("segura a fila") { _ in
            holds.signal()
            goesOn.wait()
        }
        holds.wait()
        enabled.set(true)
        try Data("a".utf8).write(to: active)
        file.append("anota antes de desligar")
        enabled.set(false)
        try FileManager.default.removeItem(at: active)
        goesOn.signal()
        file.flush()

        #expect(!FileManager.default.fileExists(atPath: active.path))
    }

    /// As the app erases: a line that was already found on when the option turned off is written, and goes with the file.
    @Test func turnedOffAndErasedInTheMiddleOfALineNothingIsLeft() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let enabled = LockedBox(true)
        let file = TraceLogFile(directoryURL: directory, isEnabled: { enabled.get() })

        let holds = DispatchSemaphore(value: 0), goesOn = DispatchSemaphore(value: 0)
        file.append("no meio da escrita") { _ in
            holds.signal()
            goesOn.wait()
        }
        holds.wait()
        file.append("atras dela na fila")
        enabled.set(false)
        goesOn.signal()
        file.removeAllFiles()
        file.flush()

        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(TraceLogFile.activeFilename).path))
    }

    @Test func nothingIsCreatedWhileDisabled() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = TraceLogFile(directoryURL: directory, isEnabled: { false })
        file.append("nao escreve")
        file.flush()
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(TraceLogFile.activeFilename).path))
    }

    /// The log of an agent test is the standard error of the app, as on the Mac: whoever ran it asked for it.
    @Test func whileDisabledTheOutputStillGetsTheLineAndTheFileDoesNot() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = TraceLogFile(directoryURL: directory, isEnabled: { false }, uptime: { 7.5 }), output = LockedBox("")
        file.append("pedido senha: secret-value") { output.set($0) }
        file.flush()
        #expect(output.get().hasPrefix("t=7.500 pedido"))
        #expect(!output.get().contains("secret-value"))
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(TraceLogFile.activeFilename).path))
    }

    @Test func appendRunsRedactionAndCallbackOffCallerThread() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = TraceLogFile(directoryURL: directory, uptime: { 7.5 })
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private var lines: [String] = []
            func append(_ line: String) { lock.withLock { lines.append(line) } }
            func all() -> [String] { lock.withLock { lines } }
        }
        let box = Box()
        file.append("senha: secret-value ok") { formatted in
            box.append(formatted)
        }
        file.flush()
        let lines = box.all()
        #expect(lines.count == 1)
        #expect(lines[0].hasPrefix("t=7.500 "))
        #expect(!lines[0].contains("secret-value"))
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func set(_ newValue: Value) { lock.withLock { value = newValue } }
}
