import CWinNative
import Foundation
import Testing
@testable import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows
import WinSDK

@Suite("Privacy, failure log and Report a problem")
struct WindowsReportSettingsTests {
    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-win-report-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeBench(
        directory: URL,
        languages: [String] = ["pt-BR"],
        saved: [ConfiguredProvider]? = nil,
        sender: (any FailureReportSending)? = nil,
        voice: (@Sendable () async -> FailureReportVoice?)? = nil,
        copy: (@Sendable (String) -> Bool)? = nil,
        save: (@Sendable (Data) -> Bool?)? = nil
    ) throws -> (Bench, FailureLogStore, TraceLogFile) {
        let log = FailureLogStore(directoryURL: directory, appVersion: "0.9.0", isEnabled: false)
        let trace = TraceLogFile(directoryURL: directory)
        let env = FailureReportEnvironment(
            appVersion: "0.9.0", systemName: "Windows", systemVersion: "10.0.26100", localeIdentifier: languages[0], macModel: nil
        )
        let bench = try Bench(languages: languages, saved: saved) { outside in
            outside.failureLog = log
            outside.removeTraceLogs = { trace.removeAllFiles() }
            outside.reportEnvironment = { env }
            if let voice { outside.reportVoice = voice }
            outside.reportSender = sender
            if let copy { outside.copyToClipboard = copy }
            if let save { outside.saveReportFile = save }
        }
        return (bench, log, trace)
    }

    @Test(arguments: [true, false]) func privacyPageNamesOnlyTheButtonsTheReportHas(_ canSend: Bool) async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let endpoint = URL(string: "https://reports.example.test/failures")!
        let sender = try canSend ? HTTPFailureReportSender(endpoint: endpoint, transport: MockHTTPTransport()) : nil
        let (bench, _, _) = try makeBench(directory: directory, sender: sender)
        defer { bench.end() }
        let words = SettingsLine.encode(await bench.settings.privacyPage)
        #expect(words.contains("Veja tudo antes de copiar, salvar ou enviar.") == canSend)
        #expect(words.contains("Veja tudo antes de copiar ou salvar.") == !canSend)
    }

    @Test func deleteAndTurnOffRemoveAllFourLogFilesAndKeepUnrelated() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (bench, log, _) = try makeBench(directory: directory)
        defer { bench.end() }

        let names = ["errors.log", "errors.1.log", TraceLogFile.activeFilename, TraceLogFile.rotatedFilename]
        let keep = directory.appendingPathComponent("keep.txt")

        func seed() throws {
            for name in names { try Data("x".utf8).write(to: directory.appendingPathComponent(name)) }
            try Data("keep".utf8).write(to: keep)
        }

        // 1. Delete button removes all 4 files while keeping the log enabled.
        await bench.take("privacy.log\t1")
        try seed()
        await bench.take("privacy.log.delete\t")
        for name in names {
            #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path), "delete left \(name)")
        }
        #expect(FileManager.default.fileExists(atPath: keep.path))
        #expect(await log.isEnabled == true)

        // 2. Turning the toggle off also removes all 4 files.
        try seed()
        await bench.take("privacy.log\t0")
        for name in names {
            #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path), "turn-off left \(name)")
        }
        #expect(FileManager.default.fileExists(atPath: keep.path))
        #expect(await log.isEnabled == false)
    }

    @Test func aLineRightAfterTurningOffDoesNotBringTheTraceBack() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = LockedBox<UserDefaults?>(nil)
        let trace = TraceLogFile(directoryURL: directory, isEnabled: { suite.get()?.bool(forKey: FailureLogStore.defaultsKey) ?? false })
        let bench = try Bench(languages: ["pt-BR"]) { outside in
            outside.removeTraceLogs = {
                trace.removeAllFiles()
                trace.append("uma linha logo depois de apagar")
                trace.flush()
            }
        }
        defer { bench.end() }
        suite.set(bench.defaults)
        let active = directory.appendingPathComponent(TraceLogFile.activeFilename)

        await bench.take("privacy.log\t1")
        trace.append("com a opcao ligada")
        trace.flush()
        #expect(FileManager.default.fileExists(atPath: active.path))
        await bench.take("privacy.log\t0")
        #expect(!bench.defaults.bool(forKey: FailureLogStore.defaultsKey))
        #expect(!FileManager.default.fileExists(atPath: active.path))
    }

    @Test func settingsLoadFailureIsRecordedWithSameAreaAndCodeAsMac() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (bench, log, _) = try makeBench(directory: directory)
        defer { bench.end() }

        await bench.take("privacy.log\t1")
        try Data("{not valid json".utf8).write(to: bench.store.fileURL)
        await bench.settings.readProvider()

        let entries = try await log.recentEntries()
        #expect(entries.count == 1)
        #expect(entries[0].area == .configuration)
        #expect(entries[0].code == "settings.load")
        #expect(entries[0].message == "Settings operation failed")
    }

    @Test func voiceLoadFailureIsRecordedInsteadOfLeavingSilently() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (bench, log, _) = try makeBench(directory: directory, saved: [.quebraGalho()])
        defer { bench.end() }

        await bench.settings.show(welcome: false)
        await bench.take("privacy.log\t1")
        try Data("{not valid json".utf8).write(to: bench.store.fileURL)
        await bench.take("speech.enabled\t1")

        let entries = try await log.recentEntries()
        #expect(entries.contains { $0.area == .configuration && $0.code == "settings.load" })
    }

    @Test func voiceReplyLoadFailureIsRecordedInsteadOfLeavingSilently() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (bench, log, _) = try makeBench(directory: directory, saved: [.quebraGalho()])
        defer { bench.end() }

        await bench.settings.show(welcome: false)
        await bench.take("privacy.log\t1")
        try Data("{not valid json".utf8).write(to: bench.store.fileURL)
        await bench.take("tts.enabled\t1")

        let entries = try await log.recentEntries()
        #expect(entries.contains { $0.area == .configuration && $0.code == "settings.load" })
    }

    @Test func settingsSaveFailureIsRecordedWithSameAreaAndCodeAsMac() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = FailureLogStore(directoryURL: directory, appVersion: "0.9.0", isEnabled: false)
        let bench = try Bench(secrets: FailingSecretStore()) { outside in
            outside.failureLog = log
        }
        defer { bench.end() }

        await bench.take("privacy.log\t1")
        await bench.settings.show(welcome: false)
        await bench.take("provider.edit:anthropic\t", "provider.edit.key\tchave-inventada-1234", "provider.edit.save\t")

        let entries = try await log.recentEntries()
        #expect(entries.contains { $0.area == .configuration && $0.code == "settings.save" && $0.message == "Settings operation failed" })
    }

    @Test func copySaveAndSendMatchExactPreviewThroughLocalTransport() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let endpoint = URL(string: "https://reports.example.test/failures")!
        let transport = MockHTTPTransport()
        transport.addResponse(HTTPResponse(
            statusCode: 201,
            body: Data(#"{"reference":"local-77","issueURL":"https://github.com/example/issues/77"}"#.utf8)
        ), for: endpoint)
        let sender = try HTTPFailureReportSender(endpoint: endpoint, transport: transport)

        let copied = LockedBox<String?>(nil)
        let saved = LockedBox<Data?>(nil)
        let (bench, log, _) = try makeBench(
            directory: directory,
            sender: sender,
            copy: { text in copied.set(text); return true },
            save: { data in saved.set(data); return true }
        )
        defer { bench.end() }

        await bench.take("privacy.log\t1")
        try await log.record(area: .planner, code: "planner.timeout", message: "Timed out")
        await bench.settings.showReport()
        #expect(await log.isEnabled)
        #expect(try await log.recentEntries().count == 1)
        #expect(await bench.settings.report.snapshot != nil)
        await bench.take("report.includeLog\t1")
        #expect(await bench.settings.report.includeLog)
        await bench.take("report.comment\tContato pessoa@example.com")
        #expect(await bench.settings.report.comment == "Contato pessoa@example.com")

        let linesBefore = await bench.settings.reportPage
        let preview = try #require(linesBefore.compactMap { line -> String? in
            if case let .preview(text, _) = line { return text }
            return nil
        }.first)
        #expect(!preview.contains("pessoa@example.com"))
        #expect(preview.contains("planner.timeout"))
        #expect(!preview.contains("appleModel"))

        await bench.take("report.copy\t")
        #expect(copied.get() == preview)
        await bench.take("report.save\t")
        #expect(saved.get() == Data(preview.utf8))
        await bench.take("report.send\t")
        let sending = await bench.settings.report.task
        await sending?.value
        #expect(transport.recordedRequests().map(\.body) == [Data(preview.utf8)])
        let lines = await bench.settings.reportPage
        #expect(lines.contains(.status(.ok, "Relato enviado. Obrigado. local-77")))
    }

    @Test func sendPostsExactPreviewToLocalHTTPServer() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = try LocalReportServer(
            responseBody: #"{"reference":"loopback-42","issueURL":"https://github.com/example/issues/42"}"#
        )
        defer { server.stop() }
        let sender = try HTTPFailureReportSender(endpoint: server.url("/failures"))
        let (bench, log, _) = try makeBench(directory: directory, sender: sender)
        defer { bench.end() }

        await bench.take("privacy.log\t1")
        try await log.record(area: .planner, code: "planner.timeout", message: "Timed out")
        await bench.settings.showReport()
        await bench.take("report.includeLog\t1", "report.comment\tFalha local")

        let preview = try #require(await bench.settings.reportPage.compactMap { line -> String? in
            if case let .preview(text, _) = line { return text }
            return nil
        }.first)
        await bench.take("report.send\t")
        let sending = await bench.settings.report.task
        await sending?.value

        #expect(server.lastBody() == Data(preview.utf8))
        let lines = await bench.settings.reportPage
        #expect(lines.contains(.status(.ok, "Relato enviado. Obrigado. loopback-42")))
    }

    @Test func reportEndpointAcceptsOnlyCleanHTTPSBesideExecutable() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let program = directory.appendingPathComponent("Versailles.exe")
        let file = directory.appendingPathComponent("report_url.txt")

        #expect(WindowsSettings.configuredReportEndpoint(beside: program) == nil)
        for invalid in [
            "",
            " ",
            "http://reports.example.com/failures",
            "http://127.0.0.1:8080/failures",
            "https://",
            "https://user:pass@reports.example.com/failures",
            "https://reports.example.com/failures?key=1",
            "https://reports.example.com/failures#top",
            "https://reports example.com/failures",
            "file:///tmp/report",
        ] {
            try Data("\(invalid)\n".utf8).write(to: file)
            #expect(WindowsSettings.configuredReportEndpoint(beside: program) == nil, "\(invalid)")
        }
        try Data("https://reports.example.com/failures\n".utf8).write(to: file)
        #expect(WindowsSettings.configuredReportEndpoint(beside: program)?.absoluteString == "https://reports.example.com/failures")
    }

    @Test func thePackageCarriesAValidatedReportAddressBesideTheProgram() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let package = try String(contentsOf: project.appendingPathComponent("scripts/package-windows.ps1"), encoding: .utf8)
        #expect(package.contains("[string]$ReportUrl"))
        #expect(package.contains("[switch]$ForRelease"))
        #expect(package.contains("a release package needs a report address"))
        #expect(package.contains("$env:VERSAILLES_REPORT_URL"))
        #expect(package.contains("report_url.txt"))
        #expect(package.contains("UserInfo"))
        let rejected = try #require(package.range(of: "without credentials, query or fragment"))
        let builds = try #require(package.range(of: "Building VersaillesWinApp"))
        #expect(rejected.lowerBound < builds.lowerBound)
        let installer = try String(contentsOf: project.appendingPathComponent("scripts/installer.iss"), encoding: .utf8)
        #expect(installer.contains("DeleteFile(ExpandConstant('{app}\\report_url.txt'))"))
    }

    @Test func reportPreviewIncludesVoiceDataWithoutAppleModel() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let voice = FailureReportVoice(
            appleModel: nil, recognizerFailures: 1, noise: 0.01, minimum: 0.02,
            loudestVoice: 0.3, microphone: .bluetooth, sampleRate: 48_000, channels: 1
        )
        let (bench, _, _) = try makeBench(directory: directory, voice: { voice })
        defer { bench.end() }

        await bench.settings.showReport()
        let lines = await bench.settings.reportPage
        let preview = try #require(lines.compactMap { line -> String? in
            if case let .preview(text, _) = line { return text }
            return nil
        }.first)
        #expect(preview.contains("\"voice\""))
        #expect(preview.contains("\"bluetooth\""))
        #expect(preview.contains("48000"))
        #expect(!preview.contains("appleModel"))
    }

    @Test func reportWithoutSenderHidesSendButton() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (bench, _, _) = try makeBench(directory: directory, sender: nil)
        defer { bench.end() }

        await bench.settings.loadReport()
        let lines = await bench.settings.reportPage
        #expect(!lines.contains { if case .button("report.send", _, _, _) = $0 { true } else { false } })
        #expect(lines.contains(.row("Confira o conteúdo antes de copiar ou salvar.")))
    }

    @Test func openingAgainStartsANewDraftAndBackRestoresEveryPage() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (bench, _, _) = try makeBench(directory: directory)
        defer { bench.end() }

        await bench.settings.showReport()
        await bench.take("report.comment\tPrimeiro rascunho", "report.includeLog\t1")
        let firstDate = await bench.settings.report.createdAt
        await bench.take("report.back\t")
        #expect(await !bench.settings.report.open)
        #expect(await bench.settings.lines.compactMap { if case let .page(section, _, _) = $0 { section } else { nil } } == SettingsSection.allCases)

        await bench.settings.showReport()
        #expect(await bench.settings.report.comment.isEmpty)
        #expect(await !bench.settings.report.includeLog)
        #expect(await bench.settings.report.createdAt >= firstDate)
    }

    @Test func reportIDsDoNothingWhileTheReportIsClosed() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let copied = LockedBox<String?>(nil)
        let (bench, _, _) = try makeBench(directory: directory, copy: { text in copied.set(text); return true })
        defer { bench.end() }

        await bench.settings.loadReport()
        await bench.take("report.comment\tNão deve entrar", "report.copy\t")

        #expect(await bench.settings.report.comment.isEmpty)
        #expect(copied.get() == nil)
    }

}

private struct FailingSecretStore: SecretStore {
    func secret(for ref: SecretRef) async throws -> Secret? { nil }
    func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
        throw VersaillesError.system(operation: "credential.write", code: 5)
    }
    func removeSecret(for ref: SecretRef) async throws {}
}

extension WindowsPillTests {
    /// In this suite like every test that opens the real window: the window is one for the whole process.
    @Test func reportPageFitsAndCanBeReadByScreenReaders() async throws {
        let endpoint = URL(string: "https://reports.example.test/failures")!
        let sender = try HTTPFailureReportSender(endpoint: endpoint, transport: MockHTTPTransport())
        for language in ["pt-BR", "en-US"] {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("versailles-win-report-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let log = FailureLogStore(directoryURL: directory, appVersion: "0.9.0", isEnabled: false)
            let env = FailureReportEnvironment(
                appVersion: "0.9.0", systemName: "Windows", systemVersion: "10.0.26100", localeIdentifier: language, macModel: nil
            )
            let bench = try Bench(languages: [language]) { outside in
                outside.failureLog = log
                outside.reportEnvironment = { env }
                outside.reportSender = sender
            }
            defer { bench.end() }
            await bench.take("privacy.log\t1")
            try await log.record(area: .planner, code: "planner.timeout", message: "Timed out")
            await bench.settings.showReport()
            await bench.take("report.includeLog\t1", "report.comment\tTeste do relato")
            let lines = await bench.settings.lines
            let settings = HiddenSettings(lines, .privacy)
            defer { settings.host.stop() }
            for scale in [96, 120, 144] {
                settings.size(760, 560, scale: scale)
                #expect(settings.misplaced(scale: scale) == [], "report \(language) at \(scale)")
            }
            let read = try settings.read()
            #expect(!read.contains { $0.contains(" | ?") }, "report \(language): \(read)")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_REPORT_PICTURES"] != nil), arguments: ["pt-BR", "en-US"])
    func reportPictures(_ language: String) async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VERSAILLES_REPORT_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-rep-pic-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let endpoint = URL(string: "https://reports.example.test/failures")!
        let sender = try HTTPFailureReportSender(endpoint: endpoint, transport: MockHTTPTransport())

        for light in [true, false] {
            let directory = temp.appendingPathComponent(light ? "light" : "dark", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let log = FailureLogStore(directoryURL: directory, appVersion: "0.9.0", isEnabled: false)
            let env = FailureReportEnvironment(
                appVersion: "0.9.0", systemName: "Windows", systemVersion: "10.0.26100", localeIdentifier: language, macModel: nil
            )
            let bench = try Bench(languages: [language]) { outside in
                outside.failureLog = log
                outside.reportEnvironment = { env }
                outside.reportSender = sender
            }
            defer { bench.end() }
            await bench.take("privacy.log\t1")
            try await log.record(area: .planner, code: "planner.timeout", message: "Request timed out")
            let privacyLines = await bench.settings.lines
            await bench.settings.showReport()
            #expect(await bench.settings.report.snapshot?.errors.contains { $0.code == "planner.timeout" } == true)
            await bench.take("report.includeLog\t1", "report.comment\t" + (language == "pt-BR" ? "O app não abriu o Bloco de Notas." : "The app did not open Notepad."))
            let reportLines = await bench.settings.lines
            #expect(SettingsLine.encode(reportLines).contains("planner.timeout"))
            try withWindows(light: light) {
                let settings = HiddenSettings(privacyLines, .privacy)
                defer { settings.host.stop() }
                let window = try #require(settings.window)
                settings.host.openSettings(SettingsLine.encode(privacyLines), section: .privacy, hidden: false)
                settings.settle()
                SetWindowDisplayAffinity(window, DWORD(WDA_NONE))
                defer { SetWindowDisplayAffinity(window, DWORD(WDA_EXCLUDEFROMCAPTURE)) }
                SetWindowPos(window, HWND(bitPattern: -1), 40, 40, 860, 680, UINT(SWP_SHOWWINDOW))
                let mode = light ? "light" : "dark"
                try desktopPicture(of: window).write(to: folder.appendingPathComponent("\(language)-\(mode)-privacy.png"))
                settings.host.openSettings(SettingsLine.encode(reportLines), section: .privacy, hidden: false)
                settings.settle()
                SetWindowPos(window, HWND(bitPattern: -1), 40, 40, 860, 680, UINT(SWP_SHOWWINDOW))
                for field in settings.controls("EDIT") where settings.text(field).contains("planner.timeout") {
                    SendMessageW(field, UINT(EM_SCROLL), WPARAM(SB_BOTTOM), 0)
                }
                settings.settle()
                try desktopPicture(of: window).write(to: folder.appendingPathComponent("\(language)-\(mode)-report.png"))
            }
        }
    }
}

private func desktopPicture(of window: HWND) throws -> Data {
    var frame = RECT()
    guard GetWindowRect(window, &frame) else { throw VersaillesError.system(operation: "capture.rect", code: lastWin32Error()) }
    _ = DwmFlush()
    let config = CaptureConfiguration(display: nil, maxDimension: 4_096, format: .png, idleFPS: 1, activeFPS: 1,
                                      changeThreshold: 0, excludeOwnWindows: false, showsCursor: false)
    let (pixels, _) = try WindowsScreenSource(outOfReach: { nil }).take(config)
    let display = pixels.frame
    let left = max(display.left, frame.left), top = max(display.top, frame.top)
    let right = min(display.right, frame.right), bottom = min(display.bottom, frame.bottom)
    let width = Int(right - left), height = Int(bottom - top)
    guard width > 0, height > 0 else { throw VersaillesError.system(operation: "capture.empty", code: 0) }
    let screenWidth = Int(display.right - display.left)
    var rgba: [UInt8] = []
    rgba.reserveCapacity(width * height * 4)
    for y in Int(top - display.top)..<Int(bottom - display.top) {
        let row = y * screenWidth * 4 + Int(left - display.left) * 4
        rgba.append(contentsOf: pixels.buffer[row..<(row + width * 4)])
    }
    // ScreenPixels stores BGRA with an unused byte; PNG wants RGBA opaque.
    for at in stride(from: 0, to: rgba.count, by: 4) { (rgba[at], rgba[at + 2], rgba[at + 3]) = (rgba[at + 2], rgba[at], 255) }
    return PNGEncoder.encodeRGBA(width: width, height: height, rgba: rgba)
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func set(_ newValue: Value) { lock.withLock { value = newValue } }
}

/// Minimal 127.0.0.1 HTTP server that records the exact POST body sent by `HTTPFailureReportSender`.
private final class LocalReportServer: @unchecked Sendable {
    private let listenSocket: SOCKET
    private let lock = NSLock()
    private var body: Data?
    private var stopping = false
    private let responseBody: String
    private var thread: Thread?
    let port: UInt16

    init(responseBody: String) throws {
        self.responseBody = responseBody
        var wsa = WSADATA()
        guard WSAStartup(0x0202, &wsa) == 0 else { throw VersaillesError.system(operation: "WSAStartup", code: -1) }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd != INVALID_SOCKET else { throw VersaillesError.system(operation: "socket", code: -1) }
        listenSocket = fd
        var yes: Int32 = 1
        _ = withUnsafePointer(to: &yes) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<Int32>.size) {
                setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, $0, Int32(MemoryLayout<Int32>.size))
            }
        }
        var address = Self.loopbackAddress(port: 0)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, Int32(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 4) == 0 else {
            _ = closesocket(fd)
            throw VersaillesError.system(operation: "listen", code: -1)
        }
        var len = Int32(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        port = UInt16(bigEndian: address.sin_port)
        let acceptThread = Thread { [weak self] in self?.serve() }
        thread = acceptThread
        acceptThread.start()
    }

    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }
    func lastBody() -> Data? { lock.withLock { body } }

    func stop() {
        let already = lock.withLock { () -> Bool in
            let current = stopping
            stopping = true
            return current
        }
        guard !already else { return }
        let wake = socket(AF_INET, SOCK_STREAM, 0)
        if wake != INVALID_SOCKET {
            var address = Self.loopbackAddress(port: port.bigEndian)
            _ = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(wake, $0, Int32(MemoryLayout<sockaddr_in>.size))
                }
            }
            _ = closesocket(wake)
        }
        if let thread {
            for _ in 0..<100 where thread.isExecuting { Thread.sleep(forTimeInterval: 0.001) }
        }
        _ = closesocket(listenSocket)
    }

    private static func loopbackAddress(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_family = UInt16(AF_INET)
        address.sin_port = port
        withUnsafeMutablePointer(to: &address.sin_addr) { pointer in
            pointer.withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee = UInt32(0x7f00_0001).bigEndian }
        }
        return address
    }

    private func serve() {
        while !lock.withLock({ stopping }) {
            let client = accept(listenSocket, nil, nil)
            guard client != INVALID_SOCKET else { break }
            defer { _ = closesocket(client) }
            guard !lock.withLock({ stopping }) else { break }
            let received = Self.readRequestBody(client)
            if !received.isEmpty { lock.withLock { body = received } }
            let payload = Data(responseBody.utf8)
            let header = "HTTP/1.1 201 Created\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
            Self.sendAll(Data(header.utf8) + payload, to: client)
        }
    }

    private static func sendAll(_ data: Data, to fd: SOCKET) {
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let count = Int(send(fd, base.advanced(by: sent), Int32(data.count - sent), 0))
                if count <= 0 { break }
                sent += count
            }
        }
    }

    private static func readRequestBody(_ fd: SOCKET) -> Data {
        var buffer = Data()
        var chunk = [CChar](repeating: 0, count: 4096)
        var headerEnd: Range<Data.Index>?
        var contentLength = 0
        while true {
            let n = Int(recv(fd, &chunk, Int32(chunk.count), 0))
            if n <= 0 { break }
            chunk.withUnsafeBytes { buffer.append(contentsOf: $0.prefix(n)) }
            if headerEnd == nil, let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                headerEnd = end
                let headers = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                for line in headers.split(separator: "\r\n") {
                    let lower = line.lowercased()
                    if lower.hasPrefix("content-length:"),
                       let parsed = Int(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) {
                        contentLength = parsed
                    } else if lower.hasPrefix("expect:") && lower.contains("100-continue") {
                        Self.sendAll(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), to: fd)
                    }
                }
            }
            if let end = headerEnd, buffer.count - end.upperBound >= contentLength {
                return Data(buffer[end.upperBound..<(end.upperBound + contentLength)])
            }
        }
        return Data()
    }
}
