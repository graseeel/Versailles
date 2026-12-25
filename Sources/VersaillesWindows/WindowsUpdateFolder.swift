import Foundation
import VersaillesRuntime
import WinSDK

/// What an update keeps on disk: the installer ready to go in, and the note of an exchange not yet confirmed.
struct WindowsUpdateFolder: Sendable {
    struct Exchange: Codable, Equatable {
        let from: String
        let to: String
        /// Where the app lives.
        let app: URL
        /// Holds the copy that is not in use: the old one, until the new one opens.
        let folder: URL
        var launches = 0
        var reopen = false
    }

    private static let prefix = "Versailles-update-"

    let root: URL

    static func standard() throws -> WindowsUpdateFolder {
        let base = ProcessInfo.processInfo.environment["LOCALAPPDATA"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: NSHomeDirectory())
        let data = base.appending(path: "Versailles", directoryHint: .isDirectory)
        let marker = data.appending(path: "update-folder")
        guard !swappedByShortcut(data), !swappedByShortcut(marker) else { throw UpdateRefusal.swappedFolder }
        if let name = try? String(contentsOf: marker, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), isSimpleName(name) {
            return WindowsUpdateFolder(root: data.appending(path: name, directoryHint: .isDirectory))
        }
        let name = "Update-" + UUID().uuidString
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        guard !swappedByShortcut(marker) else { throw UpdateRefusal.swappedFolder }
        try Data((name + "\n").utf8).write(to: marker, options: .atomic)
        return WindowsUpdateFolder(root: data.appending(path: name, directoryHint: .isDirectory))
    }

    private static func isSimpleName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 80 && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
            && UUID(uuidString: String(name.dropFirst("Update-".count))) != nil
    }

    var ready: URL { root.appending(path: "ready", directoryHint: .isDirectory) }
    var previous: URL { root.appending(path: "previous", directoryHint: .isDirectory) }
    private var note: URL { root.appending(path: "exchange.json") }
    private var refusal: URL { root.appending(path: "refused") }
    private var confirmed: URL { root.appending(path: "confirmed") }
    var reopen: URL { root.appending(path: "reopen") }
    private var publicKeyFile: URL { root.appending(path: "public.hex") }

    func publicKey() -> [UInt8]? {
        guard !isSwapped(publicKeyFile) else { return nil }
        return (try? String(contentsOf: publicKeyFile, encoding: .utf8)).flatMap(UpdateReleaseSignature.key(from:))
    }

    func writePublicKey(_ text: String) throws {
        guard UpdateReleaseSignature.key(from: text) != nil else { throw UpdateRefusal.unreadable }
        guard !isSwapped(publicKeyFile) else { throw UpdateRefusal.swappedFolder }
        try text.write(to: publicKeyFile, atomically: true, encoding: .utf8)
        guard !isSwapped(publicKeyFile) else { throw UpdateRefusal.swappedFolder }
    }

    /// True when the place, or any folder enclosing it, is a shortcut (a junction or a symbolic link).
    static func swappedByShortcut(_ url: URL) -> Bool {
        let parts = url.path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
        guard !parts.isEmpty else { return false }
        var prefix: String
        var rest: [String]
        if url.path.hasPrefix("\\\\") || url.path.hasPrefix("//") {
            guard parts.count >= 2 else { return false }
            prefix = "\\\\" + parts[0] + "\\" + parts[1]
            rest = Array(parts.dropFirst(2))
        } else if parts[0].hasSuffix(":") {
            prefix = parts[0] + "\\"
            rest = Array(parts.dropFirst())
        } else {
            prefix = "\\"
            rest = parts
        }
        func check(_ place: String) -> Bool {
            place.withCString(encodedAs: UTF16.self) { name in
                let attributes = GetFileAttributesW(name)
                // 0x400 is a reparse point: a junction, a symbolic link, and the like.
                return attributes != DWORD(0xFFFF_FFFF) && attributes & DWORD(0x400) != 0
            }
        }
        if check(prefix) { return true }
        for part in rest {
            if !prefix.hasSuffix("\\") { prefix += "\\" }
            prefix += part
            if check(prefix) { return true }
        }
        return false
    }

    func isSwapped(_ url: URL) -> Bool { Self.swappedByShortcut(url) }

    func prepare() throws {
        guard !isSwapped(root) else { throw UpdateRefusal.swappedFolder }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard !isSwapped(root) else { throw UpdateRefusal.swappedFolder }
    }

    var exchange: Exchange? {
        guard !isSwapped(note) else { return nil }
        return (try? Data(contentsOf: note)).flatMap { try? JSONDecoder().decode(Exchange.self, from: $0) }
    }

    func write(_ exchange: Exchange?) throws {
        guard !isSwapped(note) else { throw UpdateRefusal.swappedFolder }
        guard let exchange else {
            if FileManager.default.fileExists(atPath: note.path) { try FileManager.default.removeItem(at: note) }
            return
        }
        try JSONEncoder().encode(exchange).write(to: note, options: .atomic)
        guard !isSwapped(note) else { throw UpdateRefusal.swappedFolder }
    }

    var refused: AppVersionNumber? {
        guard !isSwapped(refusal) else { return nil }
        return (try? String(contentsOf: refusal, encoding: .utf8)).flatMap(AppVersionNumber.init)
    }

    func refuse(_ version: String) throws {
        guard !isSwapped(refusal) else { throw UpdateRefusal.swappedFolder }
        try Data(version.utf8).write(to: refusal, options: .atomic)
    }

    func markConfirmed() throws {
        guard !isSwapped(confirmed) else { throw UpdateRefusal.swappedFolder }
        try Data("1".utf8).write(to: confirmed, options: .atomic)
    }

    var isConfirmed: Bool { !isSwapped(confirmed) && FileManager.default.fileExists(atPath: confirmed.path) }

    func clearConfirmed() throws {
        guard !isSwapped(confirmed) else { throw UpdateRefusal.swappedFolder }
        if FileManager.default.fileExists(atPath: confirmed.path) { try FileManager.default.removeItem(at: confirmed) }
    }

    func clearReopen() throws {
        guard !isSwapped(reopen) else { throw UpdateRefusal.swappedFolder }
        if FileManager.default.fileExists(atPath: reopen.path) { try FileManager.default.removeItem(at: reopen) }
    }

    func temporary() throws -> URL {
        try prepare()
        let folder = root.appending(path: Self.prefix + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        guard !isSwapped(folder) else { throw UpdateRefusal.swappedFolder }
        return folder
    }

    static func remove(_ folder: URL) throws {
        guard folder.lastPathComponent.hasPrefix(prefix) else { return }
        guard !swappedByShortcut(folder) else { throw UpdateRefusal.swappedFolder }
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    func discardReady() throws {
        guard !isSwapped(ready) else { throw UpdateRefusal.swappedFolder }
        if FileManager.default.fileExists(atPath: ready.path) { try FileManager.default.removeItem(at: ready) }
    }

    func clean() throws {
        guard !isSwapped(root) else { throw UpdateRefusal.swappedFolder }
        guard exchange == nil, FileManager.default.fileExists(atPath: root.path) else { return }
        let left = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        for item in left where item.lastPathComponent.hasPrefix(Self.prefix) { try Self.remove(item) }
    }

    func installer(named name: String) -> URL { ready.appending(path: name) }
}
