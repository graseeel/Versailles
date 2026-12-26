import CWinNative
import Foundation
import VersaillesRuntime
import WinSDK

/// What runs before any window: the passage from one version to the other. The old version waits, from the folder it was
/// copied to, for the new one to open; if it does not, it puts itself back.
public enum WindowsUpdateHandoff {
    static let probe = "--update-probe"
    static let follow = "--update-follow"
    /// Openings of a new version that never got to the end before the old one comes back.
    static let launchLimit = 3

    struct World {
        var isAlive: (DWORD) -> Bool = { pid in
            let process = OpenProcess(DWORD(SYNCHRONIZE), false, pid)
            guard process != nil else { return false }
            defer { CloseHandle(process) }
            return WaitForSingleObject(process, 0) == WAIT_TIMEOUT
        }
        var isRunning: (URL) -> Bool = { app in
            WindowsLaunch.placeIsTaken() && FileManager.default.fileExists(atPath: app.appending(path: "Versailles.exe").path)
        }
        var open: (URL) -> Bool = WindowsUpdateHandoff.open
        var runInstaller: (URL, Bool) -> Bool = WindowsUpdateHandoff.runInstaller
        var answer: (URL) -> Answer = { WindowsUpdateHandoff.answer(of: $0) }
        var isShuttingDown: () -> Bool = { GetSystemMetrics(Int32(SM_SHUTTINGDOWN)) != 0 }
        var pause: () -> Void = { Sleep(250) }
        var patience = 240
    }

    /// What a new version says when it is started only to see whether it starts. `unknown`: something else cut it short.
    enum Answer { case starts, broken, unknown }
    enum Ending: Equatable { case opened, stillOpening, putBack, stuck, nothingToDo }

    /// Runs and gives the exit code when this start is part of an update; nil for an ordinary one. The one that follows is the copy
    /// in `previous`: its version is the one being replaced, but its folder is not the one of the app.
    public static func runIfRequested(arguments: [String] = CommandLine.arguments) -> Int32? {
        runIfRequested(arguments: arguments, folder: WindowsUpdateFolder.standard)
    }

    static func runIfRequested(arguments: [String], folder standard: () throws -> WindowsUpdateFolder) -> Int32? {
        if arguments.dropFirst().first == probe {
            print(WindowsSettings.installedVersion() ?? "dev")
            return 0
        }
        guard arguments.count >= 3, arguments[1] == follow, let parent = DWORD(arguments[2]) else { return nil }
        // Only an update needs it. With no folder an ordinary start goes on, and `UpdateModel.live` turns the updates off.
        guard let folder = try? standard() else { return 1 }
        // An app opened by its icon has its own folder as the current one and passes it on: Windows would not let it be put back.
        _ = FileManager.default.changeCurrentDirectoryPath(folder.root.path)
        guard let app = WindowsUpdateInstall.installedApp(),
              let current = WindowsSettings.installedVersion().flatMap(AppVersionNumber.init) else { return 1 }
        let reopen = arguments.contains("--reopen") || FileManager.default.fileExists(atPath: folder.reopen.path)
        #if DEBUG
        let key = folder.publicKey() ?? UpdateReleaseSignature.publicKey
        #else
        let key = UpdateReleaseSignature.publicKey
        #endif
        let install = WindowsUpdateInstall(folder: folder, current: current, publicKey: key, app: app)
        guard let exchange = install.pending() else { return 1 }
        guard exchange.from == current.description else {
            try? folder.write(nil)
            return 1
        }
        return followed(exchange, after: parent, reopen: reopen, install: install) == .stuck ? 1 : 0
    }

    /// An ordinary start with an exchange pending. True when this copy gave the place back and must leave.
    static func begin(_ exchange: WindowsUpdateFolder.Exchange, current: AppVersionNumber,
                      install: WindowsUpdateInstall) -> Bool {
        guard current.description == exchange.to else {
            try? install.folder.write(nil)
            let previous = install.folder.previous
            if !install.folder.isSwapped(previous), FileManager.default.fileExists(atPath: previous.path) {
                try? FileManager.default.removeItem(at: previous)
            }
            return false
        }
        var exchange = exchange
        exchange.launches += 1
        if exchange.launches > launchLimit, install.undo(exchange) {
            _ = open(install.app)
            return true
        }
        try? install.folder.write(exchange)
        return false
    }

    static func confirmIfOpen(_ install: WindowsUpdateInstall) -> AppVersionNumber? {
        guard let exchange = install.pending(), exchange.to == install.current.description else { return nil }
        do {
            try install.folder.markConfirmed()
            try install.confirm()
            return install.current
        } catch { return nil }
    }

    static func followed(_ exchange: WindowsUpdateFolder.Exchange, after parent: DWORD, reopen: Bool,
                         install: WindowsUpdateInstall, world: World = World()) -> Ending {
        var left = world.patience
        while world.isAlive(parent) {
            guard left > 0 else { return .nothingToDo }
            left -= 1
            world.pause()
        }
        func putBack() -> Ending {
            // Cut short by Windows on its way out, the installer says nothing about the version: it may come again.
            guard install.undo(exchange, refusing: !world.isShuttingDown()) else { return .stuck }
            if reopen { _ = world.open(install.app) }
            return .putBack
        }
        guard let destination = AppVersionNumber(exchange.to) else { return putBack() }
        let installer = install.folder.installer(named: UpdateFeed.fileName(of: destination, on: .windows))
        let installed = try? holding(installer) {
            try install.checkReady(destination)
            return world.runInstaller(installer, reopen)
        }
        guard installed == true else { return putBack() }
        // Nobody opens it now, and one that does not even start never gets to count its openings. In doubt the new one stays.
        // When it opens again, the installer has just started it, and what is seen below says more.
        if !reopen {
            let isBroken = world.answer(install.app) == .broken
                || WindowsSettings.installedVersion(beside: install.app.appending(path: "Versailles.exe")) != exchange.to
            let isInUse = world.isRunning(install.app) || install.folder.exchange == nil
            return isBroken && !isInUse && !world.isShuttingDown() ? putBack() : .opened
        }
        var seen = false
        for _ in 0..<world.patience {
            if install.folder.isConfirmed || install.folder.exchange == nil { return .opened }
            let running = world.isRunning(install.app)
            if seen, !running { return install.folder.exchange == nil ? .opened : putBack() }
            seen = seen || running
            world.pause()
        }
        if install.folder.isConfirmed || install.folder.exchange == nil { return .opened }
        return world.isRunning(install.app) ? .stillOpening : putBack()
    }

    /// Others may read the file, as Windows does to run it, but not write, replace or delete it until `body` ends.
    static func holding<Result>(_ file: URL, _ body: () throws -> Result) throws -> Result {
        let handle = CreateFileW(wideString(file.path), DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING),
                                 DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        guard handle != INVALID_HANDLE_VALUE else { throw UpdateRefusal.unreadable }
        defer { CloseHandle(handle) }
        return try body()
    }

    /// Starts the program only for it to leave at once. By then Windows has loaded every library of it, and it opened nothing.
    static func answer(of app: URL, within patience: DWORD = 60_000) -> Answer {
        guard !WindowsUpdateFolder.swappedByShortcut(app) else { return .unknown }
        let program = wideString(app.appending(path: "Versailles.exe").path)
        var line = wideString("Versailles.exe " + probe)
        var startup = STARTUPINFOW(), process = PROCESS_INFORMATION()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        // The program inherits it: with a library missing, Windows would put a message on the screen and wait for the person.
        let before = SetErrorMode(UINT(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX))
        defer { SetErrorMode(before) }
        guard CreateProcessW(program, &line, nil, nil, false, DWORD(CREATE_NO_WINDOW), nil, nil, &startup, &process) else {
            let error = Int32(bitPattern: GetLastError())
            return [ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND, ERROR_BAD_EXE_FORMAT, ERROR_EXE_MACHINE_TYPE_MISMATCH].contains(error)
                ? .broken : .unknown
        }
        CloseHandle(process.hThread)
        defer { CloseHandle(process.hProcess) }
        var code = DWORD(0)
        switch WaitForSingleObject(process.hProcess, patience) {
        case WAIT_OBJECT_0: return GetExitCodeProcess(process.hProcess, &code) ? answer(toEndingWith: code) : .unknown
        case DWORD(WAIT_TIMEOUT):
            TerminateProcess(process.hProcess, 1)
            WaitForSingleObject(process.hProcess, 5_000)
            return .broken
        default: return .unknown
        }
    }

    /// Only an error of Windows itself says that the program fell: a missing library, a crash. The rest is of who ended it.
    static func answer(toEndingWith code: DWORD) -> Answer {
        // Ended with the console, and not begun because the session was ending.
        let cutShort: [DWORD] = [0xC000_013A, 0xC000_026B]
        if code == 0 { return .starts }
        return code >= 0xC000_0000 && !cutShort.contains(code) ? .broken : .unknown
    }

    static func startFollowing(in folder: WindowsUpdateFolder, installer: URL, reopen: Bool) throws -> Bool {
        guard !folder.isSwapped(installer), !folder.isSwapped(folder.previous) else { throw UpdateRefusal.swappedFolder }
        let follower = folder.previous.appending(path: "Versailles.exe")
        var arguments = [follow, String(GetCurrentProcessId())]
        if reopen { arguments.append("--reopen") }
        return start(follower, arguments)
    }

    static func askToReopen(_ folder: WindowsUpdateFolder) throws {
        guard !folder.isSwapped(folder.reopen) else { throw UpdateRefusal.swappedFolder }
        try Data("1".utf8).write(to: folder.reopen, options: .atomic)
    }

    static func open(_ app: URL) -> Bool {
        guard !WindowsUpdateFolder.swappedByShortcut(app) else { return false }
        return start(app.appending(path: "Versailles.exe"), ["--quiet"])
    }

    static func runInstaller(_ installer: URL, _ reopen: Bool) -> Bool {
        guard !WindowsUpdateFolder.swappedByShortcut(installer) else { return false }
        var arguments = ["/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART"]
        if reopen { arguments.append("/reopen=1") }
        return start(installer, arguments, wait: true)
    }

    private static func start(_ program: URL, _ arguments: [String], wait: Bool = false) -> Bool {
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // A damaged executable can otherwise keep the rollback waiting for a dialog.
        // Only this thread launches it. Other threads may be starting unrelated programs.
        do {
            var previous: DWORD = 0
            let mode = GetThreadErrorMode() | DWORD(SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX)
            guard SetThreadErrorMode(mode, &previous) else { return false }
            defer { SetThreadErrorMode(previous, nil) }
            try process.run()
        } catch { return false }
        if wait { process.waitUntilExit(); return process.terminationStatus == 0 }
        return true
    }
}
