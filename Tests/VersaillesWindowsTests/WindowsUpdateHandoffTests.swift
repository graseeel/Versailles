import Foundation
import Testing
import VersaillesRuntime
@testable import VersaillesWindows
import WinSDK

/// Who chooses the folders, the version and the file of an update: the app and its installer, never the note between them.
@Suite struct WindowsUpdateHandoffTests {
    @Test func aNoteThatNamesAnotherFolderIsThrownAway() throws {
        let bench = try Bench(running: "0.0.3", kept: "0.0.2")
        defer { bench.end() }
        let other = try bench.folderOfThePerson()
        let install = try bench.install(running: "0.0.3")
        for (app, copy) in [(other, bench.folder.previous), (bench.app, other), (other, other)] {
            try bench.folder.write(.init(from: "0.0.2", to: "0.0.3", app: app, folder: copy))
            #expect(install.pending() == nil)
            #expect(bench.folder.exchange == nil)
            #expect(WindowsUpdateHandoff.confirmIfOpen(install) == nil)
        }
        #expect(try bench.version(in: bench.app) == "0.0.3" && bench.version(in: bench.folder.previous) == "0.0.2")
        #expect(bench.isWhole(other))
    }

    /// Even past `pending`, what is deleted and moved is not what the note says.
    @Test func whatIsDeletedAndMovedNeverComesFromTheNote() throws {
        for launches in [0, WindowsUpdateHandoff.launchLimit] {
            let bench = try Bench(running: "0.0.3", kept: "0.0.2")
            defer { bench.end() }
            let other = try bench.folderOfThePerson()
            let forged = WindowsUpdateFolder.Exchange(from: "0.0.2", to: launches == 0 ? "0.0.4" : "0.0.3", app: other, folder: other)
            let install = try bench.install(running: "0.0.3")
            if launches == 0 {
                #expect(!WindowsUpdateHandoff.begin(forged, current: install.current, install: install))
                #expect(!FileManager.default.fileExists(atPath: bench.folder.previous.path))
            } else {
                #expect(install.undo(forged))
                #expect(try bench.version(in: bench.app) == "0.0.2")
            }
            #expect(bench.isWhole(other))
        }
    }

    @Test func theSamePlaceIsKnownInAnyLetterCaseAndWithOrWithoutTheLastBar() {
        let place = URL(fileURLWithPath: #"C:\Users\ana\AppData\Local\Programs\Versailles"#, isDirectory: true)
        #expect(WindowsUpdateInstall.isSamePlace(place, URL(fileURLWithPath: #"c:\users\ANA\AppData\Local\Programs\versailles\"#)))
        #expect(!WindowsUpdateInstall.isSamePlace(place, URL(fileURLWithPath: #"C:\Users\ana\AppData\Local\Programs"#)))
    }

    @Test func nobodyChangesTheInstallerBetweenTheCheckAndItsEnd() throws {
        let bench = try Bench(running: "0.0.2", kept: "0.0.2")
        defer { bench.end() }
        let installer = try bench.ready("0.0.3")
        let exchange = WindowsUpdateFolder.Exchange(from: "0.0.2", to: "0.0.3", app: bench.app, folder: bench.folder.previous)
        try bench.folder.write(exchange)
        func opens(_ access: DWORD) -> Bool {
            let handle = CreateFileW(wideString(installer.path), access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                                     DWORD(OPEN_EXISTING), 0, nil)
            guard handle != INVALID_HANDLE_VALUE else { return false }
            return CloseHandle(handle)
        }
        let moved = bench.folder.root.appending(path: "moved")
        var opensMeanwhile: [Bool] = []
        let ending = try WindowsUpdateHandoff.followed(
            exchange, after: 1, reopen: false, install: bench.install(running: "0.0.2"),
            world: .init(isAlive: { _ in false }, runInstaller: { _, _ in
                opensMeanwhile = [opens(DWORD(GENERIC_READ)), opens(DWORD(GENERIC_WRITE)), opens(DWORD(DELETE)),
                                  MoveFileExW(wideString(bench.folder.ready.path), wideString(moved.path), 0)]
                try? Data("0.0.3".utf8).write(to: bench.app.appending(path: "version.txt"))
                return true
            }, answer: { _ in .starts }, pause: {}))
        #expect(ending == .opened)
        #expect(opensMeanwhile == [true, false, false, false], "to read, to write, to delete, and its folder moved away")
        #expect(opens(DWORD(GENERIC_WRITE)) && opens(DWORD(DELETE)), "free again once it ended")
    }

    /// Someone who can still write in it when it is checked could write after that.
    @Test func anInstallerThatSomeoneHasOpenToWriteIsNotRun() throws {
        let bench = try Bench(running: "0.0.2", kept: "0.0.2")
        defer { bench.end() }
        let installer = try bench.ready("0.0.3")
        let writer = CreateFileW(wideString(installer.path), DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                                 nil, DWORD(OPEN_EXISTING), 0, nil)
        try #require(writer != INVALID_HANDLE_VALUE)
        defer { CloseHandle(writer) }
        let exchange = WindowsUpdateFolder.Exchange(from: "0.0.2", to: "0.0.3", app: bench.app, folder: bench.folder.previous)
        var runs = 0
        let ending = try WindowsUpdateHandoff.followed(
            exchange, after: 1, reopen: false, install: bench.install(running: "0.0.2"),
            world: .init(isAlive: { _ in false }, open: { _ in true }, runInstaller: { _, _ in runs += 1; return true }, pause: {}))
        #expect(ending == .putBack && runs == 0)
    }

    /// Putting a folder back used to write its version in the record of whichever Versailles was installed.
    @Test func theVersionPutBackIsWrittenOnlyInTheRecordOfItsApp() throws {
        let bench = try Bench(running: "0.0.3", kept: "0.0.2")
        defer { bench.end() }
        try bench.record(bench.folderOfThePerson())
        WindowsUpdateInstall.writeDisplayVersion("0.0.2", of: bench.app, in: bench.record)
        #expect(bench.recordedVersion == nil)
        try bench.record(bench.app)
        WindowsUpdateInstall.writeDisplayVersion("0.0.2", of: bench.app, in: bench.record)
        #expect(bench.recordedVersion == "0.0.2")
    }

    /// The copy that follows the installer runs from the old folder, and leaves only after the new version says that it is open.
    @Test func whatTheOldVersionLeftGoesOnceItIsNoLongerInUse() throws {
        let bench = try Bench(running: "0.0.3", kept: "0.0.2")
        defer { bench.end() }
        let installer = try bench.ready("0.0.3")
        try bench.folder.write(.init(from: "0.0.2", to: "0.0.3", app: bench.app, folder: bench.folder.previous))
        try bench.folder.markConfirmed()
        var inUse = [bench.folder.previous.appending(path: "Versailles.exe"), installer].map {
            CreateFileW(wideString($0.path), DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        try #require(!inUse.contains(INVALID_HANDLE_VALUE))
        defer { inUse.forEach { CloseHandle($0) } }
        try bench.install(running: "0.0.3").confirm {
            #expect(bench.folder.exchange == nil, "what tells the old one to leave comes first")
            inUse.popLast().map { _ = CloseHandle($0) }
        }
        #expect(!FileManager.default.fileExists(atPath: bench.folder.previous.path))
        #expect(!FileManager.default.fileExists(atPath: bench.folder.ready.path) && !bench.folder.isConfirmed)
    }

    /// The installer of the version that is already here is no refusal: the next one is brought in its place.
    @Test func aVersionAlreadyInIsNotReadyAndIsThrownAway() throws {
        let bench = try Bench(running: "0.0.3", kept: "0.0.2")
        defer { bench.end() }
        _ = try bench.ready("0.0.3")
        #expect(try bench.install(running: "0.0.3").readyVersion() == nil)
        #expect(!FileManager.default.fileExists(atPath: bench.folder.ready.path))
    }

    @Test func aFolderThatSomeoneIsStillReadingMovesWhenTheyEnd() throws {
        let bench = try Bench(running: "0.0.3", kept: "0.0.2")
        defer { bench.end() }
        let place = bench.root.appending(path: "place"), previous = bench.folder.previous
        let reader = CreateFileW(wideString(previous.appending(path: "Versailles.exe").path), DWORD(GENERIC_READ),
                                 DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING), 0, nil)
        try #require(reader != INVALID_HANDLE_VALUE)
        var pauses = 0
        #expect(throws: (any Error).self) { try WindowsUpdateInstall.move(previous, to: place) { pauses += 1 } }
        #expect(pauses == 40 && FileManager.default.fileExists(atPath: previous.path), "it gives up in the end, and all is where it was")
        pauses = 0
        try WindowsUpdateInstall.move(previous, to: place) {
            pauses += 1
            if pauses == 3 { CloseHandle(reader) }
        }
        #expect(pauses == 3)
        #expect(try bench.version(in: place) == "0.0.2")
    }

    // MARK: - Put in on leaving

    struct Leaving: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var answer = WindowsUpdateHandoff.Answer.starts, version = "0.0.3"
        var isInstalled = true, isShuttingDown = false, isOpen = false
        let stays: Bool, isRefused: Bool
    }

    @Test(arguments: [
        Leaving(testDescription: "it starts", stays: true, isRefused: false),
        Leaving(testDescription: "it does not start", answer: .broken, stays: false, isRefused: true),
        Leaving(testDescription: "files of two versions", version: "0.0.2", stays: false, isRefused: true),
        Leaving(testDescription: "nobody knows", answer: .unknown, stays: true, isRefused: false),
        Leaving(testDescription: "Windows is leaving", answer: .broken, isShuttingDown: true, stays: true, isRefused: false),
        Leaving(testDescription: "the person already opened it", answer: .broken, isOpen: true, stays: true, isRefused: false),
        Leaving(testDescription: "the installer fails", isInstalled: false, stays: false, isRefused: true),
        Leaving(testDescription: "Windows cuts the installer short", isInstalled: false, isShuttingDown: true, stays: false, isRefused: false),
    ])
    func onLeavingTheNewVersionStaysOnlyIfItStartsAndNothingOpens(_ scene: Leaving) throws {
        let bench = try Bench(running: "0.0.2", kept: "0.0.2")
        defer { bench.end() }
        try bench.ready("0.0.3")
        let exchange = WindowsUpdateFolder.Exchange(from: "0.0.2", to: "0.0.3", app: bench.app, folder: bench.folder.previous)
        try bench.folder.write(exchange)
        let mark = bench.app.appending(path: "new.txt")
        var opened: [URL] = []
        let ending = try WindowsUpdateHandoff.followed(
            exchange, after: 1, reopen: false, install: bench.install(running: "0.0.2"),
            world: .init(isAlive: { _ in false }, isRunning: { _ in scene.isOpen }, open: { opened.append($0); return true },
                         runInstaller: { _, _ in
                             try? Data(scene.version.utf8).write(to: bench.app.appending(path: "version.txt"))
                             try? Data().write(to: mark)
                             return scene.isInstalled
                         }, answer: { _ in scene.answer }, isShuttingDown: { scene.isShuttingDown }, pause: {}))
        #expect(ending == (scene.stays ? .opened : .putBack))
        #expect(opened.isEmpty, "the person asked to leave")
        #expect(FileManager.default.fileExists(atPath: mark.path) == scene.stays)
        #expect(bench.folder.refused == (scene.isRefused ? AppVersionNumber("0.0.3") : nil))
        #expect((bench.folder.exchange != nil) == scene.stays, "it is only sure when it opens")
    }

    @Test func onlyAFallOfTheProgramItselfIsAFault() {
        func answer(_ code: DWORD) -> WindowsUpdateHandoff.Answer { WindowsUpdateHandoff.answer(toEndingWith: code) }
        #expect(answer(0) == .starts)
        // A library missing, one that is not a library, a crash, a trap of Swift.
        for code: DWORD in [0xC000_0135, 0xC000_007B, 0xC000_0005, 0xC000_001D] { #expect(answer(code) == .broken) }
        // Ended by another program, by Windows shutting down, with the console, and the session ending before it began.
        for code: DWORD in [1, 0x4001_0004, 0xC000_013A, 0xC000_026B] { #expect(answer(code) == .unknown) }
    }

    // MARK: - The app itself, started from the copy

    /// Beside the tests, in the folder of the build.
    private static let program = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        .appending(path: "VersaillesWinApp.exe")
    private static let hasProgram = FileManager.default.fileExists(atPath: program.path)

    /// The one that follows is not in the folder of the app: only the installer says where that is.
    @Test(.enabled(if: hasProgram), .timeLimit(.minutes(1)))
    func theCopyThatFollowsFindsTheAppAndRunsTheSignedInstaller() async throws {
        // As the installer, which here does nothing, would have left it.
        let bench = try Bench(running: "0.0.3", kept: "0.0.2", program: Self.program)
        defer { bench.end() }
        try bench.record(bench.app)
        try bench.ready("0.0.3", signedBy: PassingKey())
        let exchange = WindowsUpdateFolder.Exchange(from: "0.0.2", to: "0.0.3", app: bench.app, folder: bench.folder.previous)
        try bench.folder.write(exchange)
        #expect(await bench.follow() == 0)
        #expect(bench.folder.exchange == exchange, "it stays until the new version says that it opened")
        #expect(bench.folder.refused == nil && FileManager.default.fileExists(atPath: bench.folder.previous.path), "nothing was put back")
    }

    /// What makes a version not open, each as it is in the folder of the app.
    enum Break: CaseIterable { case notAProgram, noProgram, libraryThatIsNotOne }

    @Test(.enabled(if: hasProgram), .timeLimit(.minutes(1)), arguments: Break.allCases)
    func aSignedVersionThatDoesNotStartGivesThePlaceBack(_ kind: Break) async throws {
        let bench = try Bench(running: "0.0.3", kept: "0.0.2", program: Self.program)
        defer { bench.end() }
        try bench.breakApp(kind)
        try bench.record(bench.app)
        try bench.ready("0.0.3", signedBy: PassingKey())
        try bench.folder.write(.init(from: "0.0.2", to: "0.0.3", app: bench.app, folder: bench.folder.previous))
        #expect(await bench.follow() == 0)
        #expect(try bench.version(in: bench.app) == "0.0.2")
        #expect(bench.folder.refused == AppVersionNumber("0.0.3") && bench.folder.exchange == nil)
    }

    @Test(.enabled(if: hasProgram), .timeLimit(.minutes(1)))
    func theProgramAnswersWithoutWaitingForAnybody() throws {
        let bench = try Bench(running: "0.0.3", kept: "0.0.2", program: Self.program)
        defer { bench.end() }
        #expect(WindowsUpdateHandoff.answer(of: bench.app) == .starts)
        #expect(WindowsUpdateHandoff.answer(of: bench.app, within: 0) == .broken, "no answer in time")
        try bench.breakApp(.libraryThatIsNotOne)
        let clock = ContinuousClock(), start = clock.now
        #expect(WindowsUpdateHandoff.answer(of: bench.app) == .broken)
        #expect(clock.now - start < .seconds(30), "no message of Windows waits for the person")
    }

    enum Forgery: CaseIterable { case app, copy, olderThanItIs, notInstalled, installedElsewhere }

    @Test(.enabled(if: hasProgram), .timeLimit(.minutes(1)), arguments: Forgery.allCases)
    func theCopyThatFollowsThrowsAForgedNoteAway(_ forgery: Forgery) async throws {
        let bench = try Bench(running: "0.0.3", kept: "0.0.3", program: Self.program)
        defer { bench.end() }
        let other = try bench.folderOfThePerson(), previous = bench.folder.previous
        if forgery != .notInstalled { try bench.record(forgery == .installedElsewhere ? other : bench.app) }
        let to = forgery == .olderThanItIs ? "0.0.2" : "0.0.4"
        try bench.ready(to, signedBy: PassingKey())
        try bench.folder.write(.init(from: forgery == .olderThanItIs ? "0.0.1" : "0.0.3", to: to,
                                     app: forgery == .app ? other : bench.app, folder: forgery == .copy ? other : previous))
        #expect(await bench.follow() == 1)
        #expect((bench.folder.exchange == nil) == (forgery != .notInstalled))
        #expect(try bench.version(in: bench.app) == "0.0.3" && bench.version(in: previous) == "0.0.3")
        #expect(bench.isWhole(other))
    }

    /// Its folder moves away, but Windows does not delete a program that runs.
    @Test(.enabled(if: hasProgram), .timeLimit(.minutes(1)))
    func aBrokenVersionStillRunningDoesNotKeepTheOldOneAway() async throws {
        let bench = try Bench(running: "0.0.2", kept: "0.0.2", program: Self.program)
        defer { bench.end() }
        try bench.record(bench.app)
        let exchange = WindowsUpdateFolder.Exchange(from: "0.0.2", to: "0.0.3", app: bench.app, folder: bench.folder.previous)
        try bench.folder.write(exchange)
        try Data().write(to: bench.app.appending(path: "new.txt"))
        let running = try #require(bench.start(from: bench.app, after: GetCurrentProcessId(), in: bench.root))
        defer {
            TerminateProcess(running, 1)
            WaitForSingleObject(running, 10_000)
            CloseHandle(running)
        }
        try await Task.sleep(for: .seconds(1))
        #expect(try bench.install(running: "0.0.2").undo(exchange))
        #expect(WaitForSingleObject(running, 0) == DWORD(WAIT_TIMEOUT))
        #expect(!FileManager.default.fileExists(atPath: bench.app.appending(path: "new.txt").path))
        #expect(bench.folder.refused == AppVersionNumber("0.0.3") && bench.folder.exchange == nil)
    }

    /// With the folder of the app held, a broken version could not be taken away.
    @Test(.enabled(if: hasProgram), .timeLimit(.minutes(1)))
    func theCopyThatFollowsLetsGoOfTheFolderOfTheApp() async throws {
        let bench = try Bench(running: "0.0.2", kept: "0.0.2", program: Self.program)
        defer { bench.end() }
        try bench.record(bench.app)
        try bench.folder.write(.init(from: "0.0.2", to: "0.0.3", app: bench.app, folder: bench.folder.previous))
        // This process is the old version, still open: the copy waits.
        let running = try #require(bench.start(from: bench.folder.previous, after: GetCurrentProcessId(), in: bench.app))
        defer {
            TerminateProcess(running, 1)
            WaitForSingleObject(running, 10_000)
            CloseHandle(running)
        }
        // Before it starts it holds nothing, and the move would prove nothing.
        try await Task.sleep(for: .seconds(1))
        var isFree = false
        for _ in 0..<150 where !isFree {
            isFree = MoveFileExW(wideString(bench.app.path), wideString(bench.root.appending(path: "moved").path), 0)
            if !isFree { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(isFree)
        #expect(WaitForSingleObject(running, 0) == DWORD(WAIT_TIMEOUT), "it is still there, waiting")
    }

    /// An app, its copy and the folder of the updates, all in a folder of their own.
    private struct Bench {
        let root = FileManager.default.temporaryDirectory.appending(path: "handoff-" + UUID().uuidString)
        let record = "Software\\VersaillesTests-" + UUID().uuidString
        let folder: WindowsUpdateFolder
        var app: URL { root.appending(path: "app", directoryHint: .isDirectory) }

        init(running: String, kept: String, program: URL? = nil) throws {
            let data = root.appending(path: "Versailles"), name = "Update-" + UUID().uuidString
            folder = WindowsUpdateFolder(root: data.appending(path: name, directoryHint: .isDirectory))
            try folder.prepare()
            try Data(name.utf8).write(to: data.appending(path: "update-folder"))
            for (place, version) in [(app, running), (folder.previous, kept)] {
                try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
                try Data(version.utf8).write(to: place.appending(path: "version.txt"))
                try Data(version.utf8).write(to: place.appending(path: "Versailles.exe"))
            }
            if let program {
                for place in [app, folder.previous] {
                    let copy = place.appending(path: "Versailles.exe")
                    try FileManager.default.removeItem(at: copy)
                    try FileManager.default.copyItem(at: program, to: copy)
                }
            }
        }

        func breakApp(_ kind: Break) throws {
            let program = app.appending(path: "Versailles.exe")
            switch kind {
            case .notAProgram: try Data("MZ".utf8).write(to: program)
            case .noProgram: try FileManager.default.removeItem(at: program)
            // Windows looks beside the program first.
            case .libraryThatIsNotOne: try Data("MZ".utf8).write(to: app.appending(path: "Foundation.dll"))
            }
        }

        func end() {
            try? FileManager.default.removeItem(at: root)
            RegDeleteTreeW(HKEY_CURRENT_USER, wideString(record))
        }

        func install(running version: String) throws -> WindowsUpdateInstall {
            WindowsUpdateInstall(folder: folder, current: try #require(AppVersionNumber(version)), publicKey: [], app: app,
                                 verify: { _, _, _ in true })
        }

        func version(in place: URL) throws -> String { try String(contentsOf: place.appending(path: "version.txt"), encoding: .utf8) }

        func folderOfThePerson() throws -> URL {
            let other = root.appending(path: "documents", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            try Data("keep".utf8).write(to: other.appending(path: "keep.txt"))
            return other
        }

        func isWhole(_ other: URL) -> Bool {
            (try? FileManager.default.contentsOfDirectory(atPath: other.path)) == ["keep.txt"]
        }

        /// The installer is the command prompt of Windows: with nothing to read it leaves at once, and says that all went well.
        @discardableResult
        func ready(_ version: String, signedBy key: PassingKey? = nil) throws -> URL {
            try FileManager.default.createDirectory(at: folder.ready, withIntermediateDirectories: true)
            let installer = folder.installer(named: "Versailles-Setup-\(version).exe")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: #"C:\Windows\System32\cmd.exe"#), to: installer)
            let list = Data("\(try #require(WindowsVoiceModels.sha256(installer)))  \(installer.lastPathComponent)\n".utf8)
            try list.write(to: folder.installer(named: installer.lastPathComponent + ".sha256"))
            try (key?.sign(list) ?? Data("x".utf8)).write(to: folder.installer(named: installer.lastPathComponent + ".sha256.sig"))
            if let key { try folder.writePublicKey(key.publicKey.map { String(format: "%02x", $0) }.joined()) }
            return installer
        }

        /// As the installer writes it.
        func record(_ app: URL) throws {
            let path = wideString(app.path.replacingOccurrences(of: "/", with: "\\"))
            try #require(RegSetKeyValueW(HKEY_CURRENT_USER, wideString(record), wideString("Inno Setup: App Path"), DWORD(REG_SZ), path,
                                         DWORD(path.count * MemoryLayout<WCHAR>.size)) == ERROR_SUCCESS)
        }

        var recordedVersion: String? {
            var value = [WCHAR](repeating: 0, count: 64), size = DWORD(128)
            guard RegGetValueW(HKEY_CURRENT_USER, wideString(record), wideString("DisplayVersion"), DWORD(RRF_RT_REG_SZ), nil, &value,
                               &size) == ERROR_SUCCESS else { return nil }
            return String(decoding: value.prefix { $0 != 0 }, as: UTF16.self)
        }

        private var place: [String: String] { ["LOCALAPPDATA": root.path, "VERSAILLES_INSTALL_RECORD": record] }

        /// Starts the copy as the old version does when it leaves.
        func start(from folder: URL, after parent: DWORD, in current: URL) -> HANDLE? {
            launch(folder.appending(path: "Versailles.exe"), [WindowsUpdateHandoff.follow, String(parent)], place, in: current)
        }

        /// The same, to its end. No process has the number 1: the old version already left.
        func follow() async -> DWORD? { await exitCode(of: folder.previous.appending(path: "Versailles.exe"), [WindowsUpdateHandoff.follow, "1"], place) }
    }
}
