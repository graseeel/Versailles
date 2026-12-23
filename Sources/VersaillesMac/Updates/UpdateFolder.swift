import Foundation
import VersaillesRuntime

enum UpdateInstallError: Error, Equatable { case imageDidNotOpen, appMissing, doesNotStart, notTheRunningVersion, swapFailed(Int32) }

/// What an update keeps on disk: the new version ready to go in, and the note of an exchange not yet confirmed.
struct UpdateFolder: Sendable {
    /// Written before the two copies change places and removed once the new one is open: whoever starts next, after a
    /// crash or a power cut, knows what was going on.
    struct Exchange: Codable, Equatable {
        let from: String
        let to: String
        /// Where the app lives.
        let app: URL
        /// Holds the copy that is not in use: the new one before the exchange, the old one after.
        let folder: URL
        var launches = 0

        var other: URL { folder.appending(path: app.lastPathComponent, directoryHint: .isDirectory) }
    }

    private static let prefix = "Versailles-update-"

    let root: URL

    static var standard: UpdateFolder {
        UpdateFolder(root: URL.applicationSupportDirectory.appending(path: "Versailles/Updates", directoryHint: .isDirectory))
    }

    var ready: URL { root.appending(path: "ready/Versailles.app", directoryHint: .isDirectory) }
    private var note: URL { root.appending(path: "exchange.json") }
    private var refusal: URL { root.appending(path: "refused") }

    func prepare() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    // MARK: The exchange

    var exchange: Exchange? {
        get { (try? Data(contentsOf: note)).flatMap { try? JSONDecoder().decode(Exchange.self, from: $0) } }
    }

    func write(_ exchange: Exchange?) throws {
        guard let exchange else {
            if FileManager.default.fileExists(atPath: note.path) { try FileManager.default.removeItem(at: note) }
            return
        }
        try JSONEncoder().encode(exchange).write(to: note, options: .atomic)
    }

    /// A version that did not open here: not tried again by itself.
    var refused: AppVersionNumber? { (try? String(contentsOf: refusal, encoding: .utf8)).flatMap(AppVersionNumber.init) }

    func refuse(_ version: String) { try? Data(version.utf8).write(to: refusal, options: .atomic) }

    // MARK: Temporary folders

    /// A new folder on the same disk as `app`, so the exchange is one step.
    func temporary(besides app: URL? = nil) throws -> URL {
        try prepare()
        let parent = try app.map { try Self.sameDisk(root, $0) ? root : FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: $0, create: true) } ?? root
        let folder = parent.appending(path: Self.prefix + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    /// Only deletes what `temporary` made.
    static func remove(_ folder: URL) {
        guard folder.lastPathComponent.hasPrefix(prefix) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    func discardReady() { try? FileManager.default.removeItem(at: ready.deletingLastPathComponent()) }

    /// What an interrupted download or copy left. Never while an exchange waits for its answer.
    func clean() {
        guard exchange == nil else { return }
        let left = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        left.forEach(Self.remove)
    }

    private static func sameDisk(_ a: URL, _ b: URL) throws -> Bool {
        func disk(_ url: URL) throws -> (any NSObjectProtocol)? {
            try url.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        }
        guard let one = try disk(a), let other = try disk(b) else { return false }
        return one.isEqual(other)
    }
}

/// Puts a new version in the place of the running one, and back.
struct UpdateInstaller: Sendable {
    let folder: UpdateFolder
    /// Throws unless the app at the address is this version, from the same team and approved.
    let check: @Sendable (URL, AppVersionNumber) throws -> Void
    /// Throws unless it is the same app from the same team: enough to put back what was already in use.
    let checkSigner: @Sendable (URL) throws -> Void
    /// Opens the image, hands over the folder with its files, and closes it.
    var withImage: @Sendable (URL, (URL) throws -> Void) throws -> Void = DiskImage.open
    /// Whether the program of the new version starts at all on this Mac.
    var starts: @Sendable (URL, AppVersionNumber) -> Bool = UpdateHandoff.starts

    init(folder: UpdateFolder, check: @escaping @Sendable (URL, AppVersionNumber) throws -> Void,
         checkSigner: @escaping @Sendable (URL) throws -> Void) {
        (self.folder, self.check, self.checkSigner) = (folder, check, checkSigner)
    }

    init(folder: UpdateFolder, signature: AppSignature, current: AppVersionNumber) {
        self.init(folder: folder, check: { try signature.check($0, is: $1, newerThan: current) },
                  checkSigner: { try signature.checkSigner($0, needsApproval: false) })
    }

    // MARK: Getting ready

    /// Takes the app out of the image, checks it and keeps it for later.
    func prepare(_ image: URL, version: AppVersionNumber) throws {
        let temporary = try folder.temporary()
        defer { UpdateFolder.remove(temporary) }
        let copy = temporary.appending(path: "ready/Versailles.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: false)
        try withImage(image) { files in
            let app = files.appending(path: "Versailles.app", directoryHint: .isDirectory)
            guard (try? app.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { throw UpdateInstallError.appMissing }
            try FileManager.default.copyItem(at: app, to: copy)
        }
        try check(copy, version)
        folder.discardReady()
        try FileManager.default.moveItem(at: copy.deletingLastPathComponent(), to: folder.ready.deletingLastPathComponent())
    }

    /// The version waiting to go in, checked again.
    func readyVersion() -> AppVersionNumber? {
        guard let version = AppSignature.version(of: folder.ready) else { return nil }
        do { try check(folder.ready, version) } catch {
            folder.discardReady()
            return nil
        }
        return version
    }

    // MARK: The exchange

    /// Until the exchange itself nothing of the running app was touched, and the exchange is a single step of the
    /// file system: at every moment there is a whole app in its place.
    func install(_ version: AppVersionNumber, over app: URL, from current: AppVersionNumber) throws {
        // Replaced while this one was open, by hand or by another installer: it may be newer.
        guard AppSignature.version(of: app) == current else { throw UpdateInstallError.notTheRunningVersion }
        let temporary = try folder.temporary(besides: app)
        let exchange = UpdateFolder.Exchange(from: current.description, to: version.description, app: app, folder: temporary)
        do {
            try FileManager.default.copyItem(at: folder.ready, to: exchange.other)
            try check(exchange.other, version)
            guard starts(exchange.other, version) else {
                folder.refuse(exchange.to)
                throw UpdateInstallError.doesNotStart
            }
            try folder.write(exchange)
            try Self.swap(app, exchange.other)
        } catch {
            try? folder.write(nil)
            UpdateFolder.remove(temporary)
            throw error
        }
        folder.discardReady()
    }

    /// The new version did not open: the old one goes back to its place.
    @discardableResult
    func undo(_ exchange: UpdateFolder.Exchange) -> Bool {
        do {
            // What leaves may be damaged or gone, that is why it leaves. What comes back must be whole.
            try checkSigner(exchange.other)
            guard AppSignature.version(of: exchange.other)?.description == exchange.from else { return false }
            if let there = AppSignature.information(of: exchange.app) {
                guard there["CFBundleShortVersionString"] as? String == exchange.to, there["CFBundleIdentifier"] as? String
                    == AppSignature.information(of: exchange.other)?["CFBundleIdentifier"] as? String else { return false }
            }
            if FileManager.default.fileExists(atPath: exchange.app.path(percentEncoded: false)) {
                try Self.swap(exchange.app, exchange.other)
            } else {
                try FileManager.default.moveItem(at: exchange.other, to: exchange.app)
            }
        } catch { return false }
        folder.refuse(exchange.to)
        confirm(exchange)
        return true
    }

    /// One of the two is in its place for good: the other is not needed any more.
    func confirm(_ exchange: UpdateFolder.Exchange) {
        try? folder.write(nil)
        UpdateFolder.remove(exchange.folder)
    }

    static func swap(_ a: URL, _ b: URL) throws {
        guard renamex_np(a.path(percentEncoded: false).trimmedSlash, b.path(percentEncoded: false).trimmedSlash,
                         UInt32(RENAME_SWAP)) == 0 else { throw UpdateInstallError.swapFailed(errno) }
    }

    /// The folder of the app can be changed by this person, and its disk can exchange two folders in one step.
    static func canReplace(_ app: URL) -> Bool {
        let parent = app.deletingLastPathComponent()
        let disk = try? parent.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey])
        return app.pathExtension == "app" && !AppLocation.mustMove(path: app.path(percentEncoded: false))
            && access(parent.path(percentEncoded: false), W_OK) == 0 && access(app.path(percentEncoded: false), W_OK) == 0
            && disk?.volumeSupportsSwapRenaming == true
    }
}

private extension String {
    var trimmedSlash: String { count > 1 && hasSuffix("/") ? String(dropLast()) : self }
}

/// The published image, opened out of sight and only for reading.
enum DiskImage {
    @Sendable static func open(_ image: URL, _ use: (URL) throws -> Void) throws {
        let mount = image.deletingLastPathComponent().appending(path: "image-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
        defer { rmdir(mount.path(percentEncoded: false)) }
        let path = mount.path(percentEncoded: false)
        guard run(["attach", image.path(percentEncoded: false), "-nobrowse", "-noautoopen", "-readonly", "-noverify", "-quiet",
                   "-mountpoint", path]) else { throw UpdateInstallError.imageDidNotOpen }
        defer {
            // The system may still be looking at a disk that just showed up.
            var closed = false
            for _ in 0..<5 where !closed {
                closed = run(["detach", path, "-quiet"])
                if !closed { usleep(300_000) }
            }
            if !closed { _ = run(["detach", path, "-force", "-quiet"]) }
        }
        try use(mount)
    }

    private static func run(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
