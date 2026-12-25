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
        var pause: () -> Void = { Sleep(250) }
        var patience = 240
    }

    enum Ending: Equatable { case opened, stillOpening, putBack, stuck, nothingToDo }

    /// Runs and gives the exit code when this start is part of an update; nil for an ordinary one.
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
        guard let exchange = folder.exchange, let current = AppVersionNumber(exchange.from),
              let destination = AppVersionNumber(exchange.to) else { return 1 }
        let installer = folder.ready.appending(path: UpdateFeed.fileName(of: destination, on: .windows))
        let reopen = arguments.contains("--reopen") || FileManager.default.fileExists(atPath: folder.reopen.path)
        #if DEBUG
        let key = folder.publicKey() ?? UpdateReleaseSignature.publicKey
        #else
        let key = UpdateReleaseSignature.publicKey
        #endif
        let install = WindowsUpdateInstall(folder: folder, current: current, publicKey: key,
                                           app: exchange.app)
        return followed(exchange, after: parent, installer: installer, reopen: reopen, install: install) == .stuck ? 1 : 0
    }

    /// An ordinary start with an exchange pending. True when this copy gave the place back and must leave.
    static func begin(_ exchange: WindowsUpdateFolder.Exchange, current: AppVersionNumber,
                      install: WindowsUpdateInstall) -> Bool {
        guard current.description == exchange.to else {
            try? install.folder.write(nil)
            if !install.folder.isSwapped(exchange.folder), FileManager.default.fileExists(atPath: exchange.folder.path) {
                try? FileManager.default.removeItem(at: exchange.folder)
            }
            return false
        }
        var exchange = exchange
        exchange.launches += 1
        if exchange.launches > launchLimit, install.undo(exchange) {
            _ = open(exchange.app)
            return true
        }
        try? install.folder.write(exchange)
        return false
    }

    static func confirmIfOpen(folder: WindowsUpdateFolder, current: AppVersionNumber?) -> AppVersionNumber? {
        guard let exchange = folder.exchange, exchange.to == current?.description,
              let current else { return nil }
        do {
            try folder.markConfirmed()
            let install = WindowsUpdateInstall(folder: folder, current: current,
                                               publicKey: UpdateReleaseSignature.publicKey, app: exchange.app)
            try install.confirm(exchange)
            return current
        } catch { return nil }
    }

    static func followed(_ exchange: WindowsUpdateFolder.Exchange, after parent: DWORD, installer: URL, reopen: Bool,
                         install: WindowsUpdateInstall, world: World = World()) -> Ending {
        var left = world.patience
        while world.isAlive(parent) {
            guard left > 0 else { return .nothingToDo }
            left -= 1
            world.pause()
        }
        func putBack() -> Ending {
            guard install.undo(exchange) else { return .stuck }
            _ = world.open(exchange.app)
            return .putBack
        }
        do {
            guard let destination = AppVersionNumber(exchange.to) else { return putBack() }
            try install.checkReady(destination)
        } catch { return putBack() }
        guard world.runInstaller(installer, reopen) else { return putBack() }
        if !reopen { return .opened }
        var seen = false
        for _ in 0..<world.patience {
            if install.folder.isConfirmed || install.folder.exchange == nil { return .opened }
            let running = world.isRunning(exchange.app)
            if seen, !running { return install.folder.exchange == nil ? .opened : putBack() }
            seen = seen || running
            world.pause()
        }
        if install.folder.isConfirmed || install.folder.exchange == nil { return .opened }
        return world.isRunning(exchange.app) ? .stillOpening : putBack()
    }

    static func startFollowing(_ exchange: WindowsUpdateFolder.Exchange, installer: URL) throws -> Bool {
        guard let folder = try? WindowsUpdateFolder.standard() else { throw UpdateRefusal.unreadable }
        guard !folder.isSwapped(installer), !folder.isSwapped(exchange.folder) else { throw UpdateRefusal.swappedFolder }
        let follower = exchange.folder.appending(path: "Versailles.exe")
        var arguments = [follow, String(GetCurrentProcessId())]
        if exchange.reopen { arguments.append("--reopen") }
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
        guard (try? process.run()) != nil else { return false }
        if wait { process.waitUntilExit(); return process.terminationStatus == 0 }
        return true
    }
}
