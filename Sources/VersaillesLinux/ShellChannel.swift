import CLinux
import Foundation
import Glibc
import Synchronization
import VersaillesCore

/// The private way to the extension: a socket the shell made and gave to this program as it started it (`channel.js`). It is on no
/// bus and has no name, so no other program of the person can open it, listen to it or take the place of either side.
///
/// Without it this program has no screen and no hands: opened from its icon, it only asks the extension to open the one that has.
public enum ShellChannel {
    private static let end: Int32 = 3, variable = "VERSAILLES_CHANNEL", shell = "org.gnome.Shell"

    static let bus = SessionBus(connection: open())

    /// The extension started this program, and it is the one of this session.
    public static var isOpen: Bool { bus.isOpen }

    /// It was given a way that is not of the extension of this session, or not in the same version: it is of no use to anyone.
    public static var isRefused: Bool { !isOpen && wasGiven.withLock { $0 } }
    private static let wasGiven = Mutex(false)

    private static func open() -> OpaquePointer? {
        guard let version = ProcessInfo.processInfo.environment[variable] else { return nil }
        wasGiven.withLock { $0 = true }
        // Neither the socket nor the news of it goes to the programs this one starts.
        unsetenv(variable)
        guard fcntl(end, F_SETFD, FD_CLOEXEC) == 0, version == String(ShellMessage.version) else { return nil }
        versailles_keep_to_itself()
        let answer = busOfTheLogin().callNow("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                                             "GetConnectionUnixProcessID", [.text(shell)])
        guard let process = answer?[0]?.number else { return nil }
        return connect(end, to: Int32(process))
    }

    /// Which process is the shell is not asked where whoever started this program says that the bus is.
    private static func busOfTheLogin() -> SessionBus {
        #if !DEBUG
        let place = "/run/user/\(getuid())/bus"
        if access(place, F_OK) == 0 { return SessionBus(address: "unix:path=" + place) }
        #endif
        return .session
    }

    /// Nil when the other end is not of that process: whoever starts this program by hand could give it any socket.
    static func connect(_ end: Int32, to process: Int32) -> OpaquePointer? {
        guard let socket = g_socket_new_from_fd(end, nil) else { return nil }
        defer { g_object_unref(socket) }
        guard let other = g_socket_get_credentials(socket, nil) else { return nil }
        defer { g_object_unref(UnsafeMutableRawPointer(other)) }
        guard g_credentials_get_unix_pid(other, nil) == process, let stream = g_socket_connection_factory_create_connection(socket) else { return nil }
        defer { g_object_unref(stream) }
        // 1: the side that is asked who it is.
        return UnsafeMutableRawPointer(stream).withMemoryRebound(to: GIOStream.self, capacity: 1) {
            g_dbus_connection_new_sync($0, nil, GDBusConnectionFlags(rawValue: 1), nil, nil, nil)
        }
    }

    /// The extension was turned off, or the session ended.
    public static func onClose(_ work: @escaping @Sendable () -> Void) { bus.onClose(work) }

    // MARK: The program the extension did not start

    /// Asks the extension for the program that works, or for its Settings when it is open. False when there is no extension to ask.
    public static func openTheOther() -> Bool {
        // At login the two start together. An extension GNOME has not found will not come before the next one.
        for attempt in 0..<10 {
            if SessionBus.session.callNow(shell, GnomeShell.path, GnomeShell.name, "Open", []) != nil { return true }
            let known = SessionBus.session.callNow(shell, "/org/gnome/Shell", "org.gnome.Shell.Extensions", "GetExtensionInfo", [.text(GnomeShell.extensionID)])
            if known?[0]?["enabled"]?.flag != true { return false }
            if attempt < 9 { usleep(500_000) }
        }
        return false
    }

    /// The person turned the extension on while this program was open only to say that it was off.
    public static func onExtension(_ work: @escaping @Sendable () -> Void) -> AnyObject {
        SessionBus.session.listen(from: shell, interface: "org.gnome.Shell.Extensions", member: "ExtensionStateChanged") { signal in
            // 1: working.
            if signal.values[0]?.text == GnomeShell.extensionID, signal.values[1]?["state"]?.number == 1 { work() }
        }
    }

    /// Runs this same command from the shell, which gives it the way: only where `development.js` is beside the extension, and never in
    /// what people install. What it ended with, or nil when it was not run.
    public static func runForDevelopment() async -> Int32? {
        guard !isOpen else { return nil }
        // Not a word of the command goes by the bus where there is nobody to run it.
        let known = SessionBus.session.callNow(shell, "/org/gnome/Shell", "org.gnome.Shell.Extensions", "GetExtensionInfo", [.text(GnomeShell.extensionID)])
        guard let folder = known?[0]?["path"]?.text, FileManager.default.fileExists(atPath: folder + "/development.js") else { return nil }
        let program = processExecutablePath(pid: getpid()) ?? ""
        let answer = try? await SessionBus.session.call(
            shell, "/dev/versailles/Development", "dev.versailles.Development", "Run",
            [.texts([program] + CommandLine.arguments.dropFirst()), .text(FileManager.default.currentDirectoryPath), .handle(0), .handle(1), .handle(2)],
            files: [0, 1, 2], timeout: .seconds(600))
        return answer?[0]?.number.map { Int32($0) }
    }
}
