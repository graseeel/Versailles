import AppKit
import Darwin
import Foundation
@testable import VersaillesMac

/// A throwaway AppKit app in a temporary folder, for tests that really launch an app. Its name and bundle
/// identifier belong to no app of the person (the identifier is drawn at random, the name is checked); it can never become active, so opening it
/// never takes the person's keyboard; and it quits by itself after a minute.
///
/// the test Mac, 20/12/2026: a test opened "Ardia" by name, got his own running Ardia browser (the controller
/// looks among running apps by name before any folder), and force-quit it by pid. A test ends only a process it
/// launched itself: one whose bundle is this app's, inside this folder.
struct TemporaryApp {
    let root: URL
    let folder: URL
    let url: URL
    let name: String
    let bundleID: String

    /// `name`: a fixed word one can say, a different one in each test, since tests run side by side and opening
    /// by name picks a running app first.
    init(name: String, executable: Bool = true) throws {
        // A fixed word, so the fast path reads it the same way every run (a drawn word sometimes did not resolve).
        // The identifier is drawn anew; a test checks that no running app has the name.
        self.name = name
        bundleID = "dev.versailles.tests.temporary.\(UUID().uuidString.prefix(8).lowercased())"
        root = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-temporary-app-\(UUID().uuidString)")
        folder = root.appendingPathComponent("Applications")
        url = folder.appendingPathComponent("\(self.name).app", isDirectory: true)
        try Self.build(url, name: self.name, bundleID: bundleID, executable: executable)
    }

    /// Whether `app` was launched from this app's own bundle. Nothing else may ever be ended.
    func owns(_ app: NSRunningApplication?) -> Bool {
        guard let app, !app.isTerminated, app.bundleIdentifier == bundleID,
              let launched = app.bundleURL else { return false }
        return Self.canonical(launched) == Self.canonical(url)
    }

    /// Launches this app without bringing it forward and returns its process.
    func launch() async throws -> NSRunningApplication {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.createsNewApplicationInstance = true
        return try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    /// Ends the process `pid` only when this test launched it from this bundle. True when it was ended.
    @discardableResult
    func terminate(pid: pid_t) -> Bool {
        guard ownProcesses().contains(pid) else { return false }
        if let app = NSRunningApplication(processIdentifier: pid), owns(app) { return app.forceTerminate() }
        return kill(pid, SIGKILL) == 0
    }

    /// The processes running this app's own program, asked of the kernel: the executable sits inside this test's
    /// own folder, which no other process can share. (In a test process `NSWorkspace.runningApplications` is a
    /// list kept from its first read: nothing runs the main run loop that updates it.)
    func ownProcesses() -> [pid_t] {
        let program = Self.canonical(url.appendingPathComponent("Contents/MacOS/\(name)"))
        return Self.allProcesses().filter { pid in
            var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            guard length > 0 else { return false }
            let path = String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
            return Self.canonical(URL(fileURLWithPath: path)) == program
        }
    }

    /// The instances of this app running now, as apps.
    func instances() -> [NSRunningApplication] {
        ownProcesses().compactMap { NSRunningApplication(processIdentifier: $0) }
    }

    /// Ends every instance of this app still running, then deletes its folder.
    func remove() {
        for pid in ownProcesses() { terminate(pid: pid) }
        try? FileManager.default.removeItem(at: root)
    }

    /// Whether any running app answers to `name`, asked fresh of the kernel (this app's own instances aside).
    static func somethingElseRuns(named name: String, besides app: TemporaryApp? = nil) -> Bool {
        allProcesses().contains { pid in
            guard let running = NSRunningApplication(processIdentifier: pid), !running.isTerminated,
                  app?.owns(running) != true else { return false }
            return RunningApplicationName.matches(running, name: name)
        }
    }

    private static func allProcesses() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return filled > 0 ? pids.prefix(Int(filled)).filter { $0 > 0 } : []
    }

    /// One spelling per file: `/private/var/…` and `/var/…` are the same folder.
    private static func canonical(_ url: URL) -> String {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
    }

    private static func build(_ app: URL, name: String, bundleID: String, executable: Bool) throws {
        let macos = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleName": name, "CFBundleDisplayName": name, "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": name, "CFBundlePackageType": "APPL",
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        guard executable else { return }
        // It quits by itself only for a test that died: on a loaded machine a test takes over 10 s to use it.
        // LaunchServices only tracks real AppKit apps, so build a tiny one that quits by itself. The bundle reads as
        // an ordinary app (the scanner leaves out background-only ones), but the program forbids its own activation:
        // opening it never takes the front or the keyboard from the person.
        let source = macos.appendingPathComponent("main.m")
        try """
        #import <Cocoa/Cocoa.h>
        int main(void) { @autoreleasepool {
            [NSApplication sharedApplication];
            [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
            [NSTimer scheduledTimerWithTimeInterval:60 repeats:NO block:^(NSTimer *t) { [NSApp terminate:nil]; }];
            [NSApp run];
        } return 0; }
        """.write(to: source, atomically: true, encoding: .utf8)
        try run("/usr/bin/clang", ["-framework", "Cocoa", source.path, "-o", macos.appendingPathComponent(name).path])
        try FileManager.default.removeItem(at: source)
        try run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
    }
}
