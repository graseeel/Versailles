import CWinNative
import Foundation
import VersaillesRuntime
import WinSDK

typealias WindowsUpdateInstallError = UpdateRefusal

/// Checks a Windows installer and puts it in, or puts the previous folder back.
struct WindowsUpdateInstall: Sendable {
    let folder: WindowsUpdateFolder
    let current: AppVersionNumber
    let publicKey: [UInt8]
    let app: URL
    let verify: @Sendable (Data, Data, [UInt8]) -> Bool

    init(folder: WindowsUpdateFolder, current: AppVersionNumber, publicKey: [UInt8], app: URL,
         verify: @escaping @Sendable (Data, Data, [UInt8]) -> Bool = UpdateReleaseSignature.verify) {
        self.folder = folder
        self.current = current
        self.publicKey = publicKey
        self.app = app
        self.verify = verify
    }

    static var record: String {
        #if DEBUG
        if let test = ProcessInfo.processInfo.environment["VERSAILLES_INSTALL_RECORD"] { return test }
        #endif
        return "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\{9F4C2D8E-4E7B-4B9E-A5C7-7D4F12B3E109}_is1"
    }

    /// Where the installer says that it put the app. It reads this same value to choose where the next version goes.
    static func installedApp(by record: String = record) -> URL? {
        let key = wideString(record), name = wideString("Inno Setup: App Path")
        var size = DWORD(0)
        guard RegGetValueW(HKEY_CURRENT_USER, key, name, DWORD(RRF_RT_REG_SZ), nil, nil, &size) == ERROR_SUCCESS else { return nil }
        var value = [WCHAR](repeating: 0, count: Int(size) / MemoryLayout<WCHAR>.size + 1)
        guard RegGetValueW(HKEY_CURRENT_USER, key, name, DWORD(RRF_RT_REG_SZ), nil, &value, &size) == ERROR_SUCCESS else { return nil }
        let path = String(decoding: value.prefix { $0 != 0 }, as: UTF16.self)
        return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
    }

    static func isSamePlace(_ one: URL, _ other: URL) -> Bool { one.path.caseInsensitiveCompare(other.path) == .orderedSame }

    /// Run from another folder, it is not the one that the installer would replace.
    static func canReplace(_ app: URL, publicKey: [UInt8] = UpdateReleaseSignature.publicKey, installed: URL? = installedApp()) -> Bool {
        publicKey.count == 64 && installed.map { isSamePlace($0, app) } ?? false
    }

    /// The note chooses no folder: it only has to agree with the two that an update touches, or it goes.
    func pending() -> WindowsUpdateFolder.Exchange? {
        guard let exchange = folder.exchange else { return nil }
        guard Self.isSamePlace(exchange.app, app), Self.isSamePlace(exchange.folder, folder.previous) else {
            try? folder.write(nil)
            return nil
        }
        return exchange
    }

    /// Signature, name and newer version, size and digest, in that order. Anything else: the download goes.
    func check(installer: URL, version: AppVersionNumber, size: Int, digest: String, list: Data, signature: Data) throws {
        guard verify(list, signature, publicKey) else { throw UpdateRefusal.brokenSignature }
        let name = UpdateFeed.fileName(of: version, on: .windows)
        guard installer.lastPathComponent == name else { throw UpdateRefusal.wrongName }
        guard version > current else { throw UpdateRefusal.wrongVersion }
        guard UpdateFeed.digest(of: name, in: list) == digest else { throw UpdateRefusal.wrongDigest }
        guard !folder.isSwapped(installer) else { throw UpdateRefusal.swappedFolder }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: installer.path)[.size] as? NSNumber)?.intValue
        guard bytes == size else { throw UpdateRefusal.wrongSize }
        guard WindowsVoiceModels.sha256(installer) == digest else { throw UpdateRefusal.wrongDigest }
    }

    func prepare(_ installer: URL, version: AppVersionNumber, size: Int, digest: String, list: Data, signature: Data) throws {
        try check(installer: installer, version: version, size: size, digest: digest, list: list, signature: signature)
        // Put together beside, and moved whole: the app may be closed halfway, and a part of a version is not a ready one.
        let whole = try folder.temporary()
        defer { try? WindowsUpdateFolder.remove(whole) }
        let kept = whole.appending(path: installer.lastPathComponent)
        try FileManager.default.copyItem(at: installer, to: kept)
        try list.write(to: whole.appending(path: installer.lastPathComponent + ".sha256"))
        try signature.write(to: whole.appending(path: installer.lastPathComponent + ".sha256.sig"))
        try check(installer: kept, version: version, size: size, digest: digest, list: list, signature: signature)
        try folder.discardReady()
        try Self.move(whole, to: folder.ready)
    }

    func readyVersion() throws -> AppVersionNumber? {
        guard !folder.isSwapped(folder.ready) else { throw UpdateRefusal.swappedFolder }
        // It is made only when one is brought: with none there is nothing ready, and the one to bring is asked for next.
        guard FileManager.default.fileExists(atPath: folder.ready.path) else { return nil }
        guard let name = try FileManager.default.contentsOfDirectory(atPath: folder.ready.path)
            .first(where: { $0.hasPrefix("Versailles-Setup-") && $0.hasSuffix(".exe") }) else { return nil }
        let installer = folder.installer(named: name)
        let versionText = String(name.dropFirst("Versailles-Setup-".count).dropLast(4))
        do {
            let kept = AppVersionNumber(versionText)
            // Already in, and the app was closed before it threw the installer away.
            if let kept, kept == current {
                try folder.discardReady()
                return nil
            }
            guard let version = kept,
                  let list = try? Data(contentsOf: folder.ready.appending(path: name + ".sha256")),
                  let signature = try? Data(contentsOf: folder.ready.appending(path: name + ".sha256.sig")),
                  let digest = UpdateFeed.digest(of: name, in: list),
                  let size = (try? FileManager.default.attributesOfItem(atPath: installer.path)[.size] as? NSNumber)?.intValue
            else { throw UpdateRefusal.unreadable }
            try check(installer: installer, version: version, size: size, digest: digest, list: list, signature: signature)
            return version
        } catch {
            try? folder.discardReady()
            throw error
        }
    }

    /// Rechecks the kept installer after the old app has left and immediately before it runs.
    func checkReady(_ version: AppVersionNumber) throws {
        let name = UpdateFeed.fileName(of: version, on: .windows)
        let installer = folder.installer(named: name)
        let list = try Data(contentsOf: folder.ready.appending(path: name + ".sha256"))
        let signature = try Data(contentsOf: folder.ready.appending(path: name + ".sha256.sig"))
        guard let digest = UpdateFeed.digest(of: name, in: list),
              let size = (try? FileManager.default.attributesOfItem(atPath: installer.path)[.size] as? NSNumber)?.intValue
        else { throw UpdateRefusal.unreadable }
        try check(installer: installer, version: version, size: size, digest: digest, list: list, signature: signature)
    }

    /// Rechecked at the moment of opening. The old folder is kept until the new one says it is open.
    func install(_ version: AppVersionNumber, reopen: Bool) throws {
        guard let ready = try readyVersion(), ready == version else { throw UpdateRefusal.unreadable }
        let name = UpdateFeed.fileName(of: version, on: .windows)
        let installer = folder.installer(named: name)
        guard !folder.isSwapped(installer) else { throw UpdateRefusal.swappedFolder }
        try copyApp(to: folder.previous)
        let exchange = WindowsUpdateFolder.Exchange(from: current.description, to: version.description, app: app,
                                                    folder: folder.previous, reopen: reopen)
        try folder.clearReopen()
        if reopen { try WindowsUpdateHandoff.askToReopen(folder) }
        try folder.write(exchange)
        try folder.clearConfirmed()
        guard try WindowsUpdateHandoff.startFollowing(in: folder, installer: installer, reopen: reopen) else {
            try? folder.write(nil)
            throw UpdateRefusal.installerDidNotStart
        }
    }

    func copyApp(to destination: URL) throws {
        guard !folder.isSwapped(app), !folder.isSwapped(destination) else { throw UpdateRefusal.swappedFolder }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: app, to: destination)
        guard !folder.isSwapped(destination) else { throw UpdateRefusal.swappedFolder }
    }

    /// The new version did not open: the old folder goes back, and, `refusing`, that version is not offered again.
    @discardableResult
    func undo(_ exchange: WindowsUpdateFolder.Exchange, refusing: Bool = true) -> Bool {
        let previous = folder.previous
        do {
            guard !folder.isSwapped(app), !folder.isSwapped(previous),
                  WindowsSettings.installedVersion(beside: previous.appending(path: "Versailles.exe")) == exchange.from
            else { throw UpdateRefusal.swapFailed }
            let damaged = folder.root.appending(path: "Versailles-update-damaged-" + UUID().uuidString)
            if FileManager.default.fileExists(atPath: app.path) {
                try Self.move(app, to: damaged)
            }
            do {
                try Self.move(previous, to: app)
            } catch {
                if FileManager.default.fileExists(atPath: damaged.path), !FileManager.default.fileExists(atPath: app.path) {
                    try? Self.move(damaged, to: app)
                }
                throw error
            }
            // The old one is already back. What is still in use goes later, in `clean`.
            try? FileManager.default.removeItem(at: damaged)
            Self.writeDisplayVersion(exchange.from, of: app)
            if refusing { try folder.refuse(exchange.to) }
            try folder.write(nil)
            try folder.discardReady()
            try folder.clearConfirmed()
            return true
        } catch { return false }
    }

    /// Windows and the antivirus go on reading for a moment what was just copied or started, and its folder does not move meanwhile.
    static func move(_ folder: URL, to place: URL, pause: () -> Void = { Sleep(250) }) throws {
        try insisting(pause) { try FileManager.default.moveItem(at: folder, to: place) }
    }

    private static func insisting(_ pause: () -> Void, _ body: () throws -> Void) throws {
        for _ in 0..<40 {
            if (try? body()) != nil { return }
            pause()
        }
        try body()
    }

    func confirm(pause: () -> Void = { Sleep(250) }) throws {
        let previous = folder.previous
        guard !folder.isSwapped(previous) else { throw UpdateRefusal.swappedFolder }
        // The old one still runs from there, and may hold the installer, until it sees that the note is gone.
        try folder.write(nil)
        try Self.insisting(pause) {
            if FileManager.default.fileExists(atPath: previous.path) { try FileManager.default.removeItem(at: previous) }
            try folder.discardReady()
        }
        try folder.clearConfirmed()
    }

    /// Only in the record of this app: another one may be installed, and this is not its version.
    static func writeDisplayVersion(_ version: String, of app: URL, in record: String = record) {
        guard let installed = installedApp(by: record), isSamePlace(installed, app) else { return }
        record.withCString(encodedAs: UTF16.self) { path in
            var handle: HKEY?
            guard RegOpenKeyExW(HKEY_CURRENT_USER, path, 0, REGSAM(KEY_SET_VALUE), &handle) == ERROR_SUCCESS, let handle
            else { return }
            defer { RegCloseKey(handle) }
            version.withCString(encodedAs: UTF16.self) { value in
                _ = "DisplayVersion".withCString(encodedAs: UTF16.self) { name in
                    RegSetValueExW(handle, name, 0, DWORD(REG_SZ), UnsafeRawPointer(value).assumingMemoryBound(to: BYTE.self),
                                   DWORD((version.utf16.count + 1) * 2))
                }
            }
        }
    }
}
