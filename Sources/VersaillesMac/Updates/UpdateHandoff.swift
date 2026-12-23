import Darwin
import Foundation
import VersaillesRuntime

/// What runs before any window: the passage from one version to the other. The old version waits, from the folder it was
/// moved to, for the new one to open; if it does not, it puts itself back. The same program does it, so macOS sees the
/// app changing itself and asks nothing.
public enum UpdateHandoff {
    static let probe = "--update-probe"
    static let follow = "--update-follow"
    /// Openings of a new version that never got to the end before the old one comes back.
    static let launchLimit = 3

    /// The outside world of the passage; tests bring their own.
    struct World {
        var isAlive: (Int32) -> Bool = { kill($0, 0) == 0 || errno == EPERM }
        var isRunning: (URL) -> Bool = UpdateHandoff.isRunning
        var open: (URL) -> Bool = UpdateHandoff.open
        var pause: () -> Void = { usleep(250_000) }
        /// Pauses before giving up on something: a minute.
        var patience = 240
    }

    enum Ending: Equatable { case opened, stillOpening, putBack, stuck, nothingToDo }

    /// Runs and gives the exit code when this start is part of an update; nil for an ordinary one.
    public static func runIfRequested(arguments: [String]) -> Int32? {
        if arguments.dropFirst().first == probe {
            print(AppVersion.current)
            return 0
        }
        let folder = UpdateFolder.standard
        guard let exchange = folder.exchange, let identity = AppIdentity.running(),
              let current = AppVersionNumber(AppVersion.current) else { return arguments.contains(follow) ? 1 : nil }
        let installer = UpdateInstaller(folder: folder, signature: AppSignature(identity: identity), current: current)
        if arguments.count == 3, arguments[1] == follow, let parent = Int32(arguments[2]) {
            return followed(exchange, after: parent, installer: installer) == .stuck ? 1 : 0
        }
        guard arguments.first(where: { $0.hasPrefix("--agent-test") }) == nil else { return nil }
        return begin(exchange, current: current, installer: installer, open: open) ? 0 : nil
    }

    /// An ordinary start with an exchange pending. True when this copy gave the place back and must leave.
    static func begin(_ exchange: UpdateFolder.Exchange, current: AppVersionNumber, installer: UpdateInstaller,
                      open: (URL) -> Bool) -> Bool {
        guard current.description == exchange.to else {
            // The power went before the exchange, or the old version is already back.
            try? installer.folder.write(nil)
            UpdateFolder.remove(exchange.folder)
            return false
        }
        var exchange = exchange
        exchange.launches += 1
        if exchange.launches > launchLimit, installer.undo(exchange) {
            _ = open(exchange.app)
            return true
        }
        try? installer.folder.write(exchange)
        return false
    }

    /// The old version, already out of its place: waits for `parent` to leave, opens the new one and stays until it
    /// says it is open.
    static func followed(_ exchange: UpdateFolder.Exchange, after parent: Int32, installer: UpdateInstaller,
                         world: World = World()) -> Ending {
        var left = world.patience
        while world.isAlive(parent) {
            guard left > 0 else { return .nothingToDo }
            left -= 1
            world.pause()
        }
        func putBack() -> Ending {
            guard installer.undo(exchange) else { return .stuck }
            _ = world.open(exchange.app)
            return .putBack
        }
        guard world.open(exchange.app) else { return putBack() }
        var seen = false
        for _ in 0..<world.patience {
            if installer.folder.exchange == nil { return .opened }
            let running = world.isRunning(exchange.app)
            if seen, !running { return installer.folder.exchange == nil ? .opened : putBack() }
            seen = seen || running
            world.pause()
        }
        if installer.folder.exchange == nil { return .opened }
        // Slow is not broken: a copy that is running is left alone.
        return world.isRunning(exchange.app) ? .stillOpening : putBack()
    }

    /// Starts the old copy as the one that follows the exchange.
    static func startFollowing(_ exchange: UpdateFolder.Exchange) -> Bool {
        let process = Process()
        process.executableURL = program(of: exchange.other)
        process.arguments = [follow, String(getpid())]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return (try? process.run()) != nil
    }

    /// Runs the new version's program only to hear its number: catches what does not even start on this Mac.
    @Sendable static func starts(_ app: URL, _ version: AppVersionNumber) -> Bool {
        let process = Process(), output = Pipe()
        process.executableURL = program(of: app)
        process.arguments = [probe]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        guard (try? process.run()) != nil else { return false }
        guard ended.wait(timeout: .now() + 10) == .success else {
            process.terminate()
            return false
        }
        let said = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        return process.terminationStatus == 0 && said.trimmingCharacters(in: .whitespacesAndNewlines) == version.description
    }

    private static func program(of app: URL) -> URL {
        let name = AppSignature.information(of: app)?["CFBundleExecutable"] as? String ?? "Versailles"
        return app.appending(path: "Contents/MacOS").appending(path: name)
    }

    /// A new copy: the one that follows has the same identifier, and must not be taken for the app already open.
    @Sendable static func open(_ app: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-n", app.path(percentEncoded: false)]
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    @Sendable static func isRunning(_ app: URL) -> Bool {
        let wanted = program(of: app).resolvingSymlinksInPath().path(percentEncoded: false)
        var ids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&ids, Int32(ids.count * MemoryLayout<pid_t>.stride))
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return ids.prefix(max(0, Int(count))).contains { id in
            guard id > 0, id != getpid() else { return false }
            let length = proc_pidpath(id, &buffer, UInt32(buffer.count))
            guard length > 0 else { return false }
            return URL(fileURLWithPath: String(decoding: buffer.prefix(Int(length)), as: UTF8.self)).resolvingSymlinksInPath().path(percentEncoded: false) == wanted
        }
    }
}
