import Foundation
#if canImport(SQLite3)
import os
import SQLite3
#else
import CWinNative
#endif
import VersaillesRuntime

/// The sites this Mac's browsers already know, from their own history, so a short name that is no installed app
/// ("abre o X") opens the site the person visits. No site is listed in the product.
///
/// - Read only, local only: each history database is opened read-only and immutable (the browser keeps it locked
///   while it runs; nothing is ever written to it), and only the address and the visit count are read.
/// - Nothing is logged but counts. Hosts and addresses never leave this type except as the one site asked for.
/// - The histories are found by shape, not by browser name: a Chromium-family `History` file in a profile folder
///   (`Default`, `Profile N`), a Firefox-family `places.sqlite`, Safari's `History.db` (readable only with Full Disk
///   Access; without it, it is skipped).
/// - Off by choice: with `PrivacySettings.useBrowserHistory` false no history file is opened and the index in
///   memory is dropped. The choice is read at every call, so it applies without restarting the app.
/// - Nothing is read before the setup is finished (`setupFinished`): the setup says so and has the switch.
/// - The index is built in the background, the first time when the app opens, and refreshed at most every
///   `refreshInterval`; a lookup never waits for it. Until the first build ends nothing is known, and a request for a
///   name nothing else knows may wait for that build (`firstIndexArrived`).
public final class BrowserHistorySites: Sendable {
    public static let shared = BrowserHistorySites(waitsForSetup: true)

    /// How old the index may get before the next invocation rebuilds it.
    static let refreshInterval: Duration = .seconds(600)
    /// Rows read per history, the most visited first.
    static let rowsPerHistory = 20_000

    private struct State: Sendable {
        var index = BrowserHistoryIndex(entries: [])
        var builtAt: ContinuousClock.Instant?
        var building = false
        var waitsForSetup = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let sources: @Sendable () -> [URL]
    private let isAllowed: @Sendable () -> Bool

    init(
        sources: @escaping @Sendable () -> [URL] = { BrowserHistorySources.locate() },
        isAllowed: @escaping @Sendable () -> Bool = { PrivacySettings.isUsingBrowserHistory() },
        waitsForSetup: Bool = false
    ) {
        self.sources = sources
        self.isAllowed = isAllowed
        state.withLock { $0.waitsForSetup = waitsForSetup }
    }

    /// The person saw the switch and the setup is over: from now on the histories may be read, and the first index starts.
    public func setupFinished() {
        state.withLock { $0.waitsForSetup = false }
        refreshIfStale()
    }

    /// Whether the person allows the histories to be used. When not, what was read is dropped on the spot.
    private func allowed() -> Bool {
        guard !state.withLock({ $0.waitsForSetup }) else { return false }
        guard isAllowed() else {
            state.withLock { state in
                state.index = BrowserHistoryIndex(entries: [])
                state.builtAt = nil
            }
            return false
        }
        return true
    }

    /// The home page of the site the histories know by `name` (normalized words, "x", "mercado livre"), or nil.
    public func site(named name: String) -> URL? {
        guard allowed() else { return nil }
        return state.withLock { $0.index }.site(named: name)
    }

    /// Starts a rebuild in the background when the index is missing or older than `refreshInterval`.
    public func refreshIfStale() {
        guard allowed() else { return }
        let start: Bool = state.withLock { state in
            guard !state.building else { return false }
            if let builtAt = state.builtAt, builtAt.duration(to: .now) < Self.refreshInterval { return false }
            state.building = true
            return true
        }
        guard start else { return }
        // The first one may have a person waiting for it.
        let isFirst = state.withLock { $0.builtAt == nil }
        Task.detached(priority: isFirst ? .userInitiated : .utility) { [self] in
            await rebuild()
        }
    }

    /// Waits for the first index, `limit` at most, when it is being built. True when it arrived meanwhile; false at once
    /// when there is an index already, when none is being built and when the histories may not be used.
    public func firstIndexArrived(within limit: Duration = .milliseconds(600)) async -> Bool {
        guard allowed(), state.withLock({ $0.building && $0.builtAt == nil }) else { return false }
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            // Cancelled: the request is over.
            guard (try? await Task.sleep(for: .milliseconds(10))) != nil else { return false }
            if state.withLock({ $0.builtAt != nil }) { return true }
        }
        return false
    }

    /// A rebuild is on its way. Internal for tests.
    var isBuilding: Bool { state.withLock { $0.building } }

    /// Reads every history found and replaces the index. Internal for tests.
    func rebuild() async {
        var entries: [BrowserHistoryIndex.Entry] = []
        if allowed() {
            for file in sources() {
                // Switched off while reading: stop, and keep nothing.
                guard isAllowed() else { break }
                entries += BrowserHistoryReader.visits(in: file, limit: Self.rowsPerHistory)
            }
        }
        // Allowed at the end too, or what was read is thrown away.
        let index = allowed() ? BrowserHistoryIndex(entries: entries) : BrowserHistoryIndex(entries: [])
        state.withLock { state in
            state.index = index
            state.builtAt = index.count == 0 && !isAllowed() ? nil : .now
            state.building = false
        }
        ShortcutTrace.log("browser history: sites=\(index.count)", level: .debug, category: "router")
    }
}

/// Spoken name → the site's home page, built from history rows.
struct BrowserHistoryIndex: Sendable {
    struct Entry: Sendable, Hashable {
        var url: URL
        var visits: Int
    }

    private struct Site: Sendable {
        var host: String
        var secure: Bool
        var visits: Int
    }

    private var sites: [String: Site] = [:]

    var count: Int { sites.count }

    init(entries: [Entry]) {
        // Visits per host, and per spoken key the host with the most of them.
        var hosts: [String: Site] = [:]
        for entry in entries {
            guard let scheme = entry.url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = entry.url.host(percentEncoded: false)?.lowercased(), Self.key(forHost: host) != nil else {
                continue
            }
            var site = hosts[host] ?? Site(host: host, secure: false, visits: 0)
            site.visits += max(entry.visits, 1)
            site.secure = site.secure || scheme == "https"
            hosts[host] = site
        }
        for site in hosts.values {
            guard let key = Self.key(forHost: site.host) else { continue }
            if let known = sites[key], known.visits >= site.visits { continue }
            sites[key] = site
        }
    }

    /// The home page of the site called `name`, or nil.
    func site(named name: String) -> URL? {
        guard let key = Self.spokenKey(name), let site = sites[key] else { return nil }
        return URL(string: "\(site.secure ? "https" : "http")://\(site.host)")
    }

    /// The name people say for a host: the label before its public suffix ("x.com" → "x",
    /// "www.mercadolivre.com.br" → "mercadolivre"). Only a site's own host, with at most "www." or "m." before it:
    /// "mail.example.com" is a part of a site, never the site said by name. Nil for an address with no name to say.
    static func key(forHost host: String) -> String? {
        var labels = host.split(separator: ".").map(String.init)
        guard labels.count >= 2, !labels.contains(where: \.isEmpty), Int(labels[labels.count - 1]) == nil else {
            return nil
        }
        if ["www", "m"].contains(labels[0]), labels.count >= 3 { labels.removeFirst() }
        // A two-part public suffix: a country code after a short generic label ("com.br", "co.uk", "org.br").
        let last = labels[labels.count - 1]
        let suffixCount = labels.count >= 3 && last.count == 2 && labels[labels.count - 2].count <= 3 ? 2 : 1
        guard labels.count == suffixCount + 1 else { return nil }
        let name = labels[0]
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } ? name.replacingOccurrences(of: "-", with: "") : nil
    }

    /// A spoken name as a key: its letters and digits only ("mercado livre" → "mercadolivre").
    static func spokenKey(_ name: String) -> String? {
        let key = String(name.lowercased().filter { $0.isLetter || $0.isNumber })
        return key.isEmpty ? nil : key
    }
}

#if canImport(Darwin)
/// Finds history databases by their shape under the person's Library.
///
/// Nothing is listed or opened before `access(R_OK)` says it may be. macOS 27 refuses the data folders of some
/// browsers: asking is silent, but listing one puts a "data access blocked" warning with this app's name on the
/// screen. A refused folder is left alone, with all that is in it.
enum BrowserHistorySources {
    /// Asks whether `path` may be read without opening it, so a refusal is silent.
    static func isReadable(_ path: String) -> Bool { access(path, R_OK) == 0 }

    /// What is directly inside `folder`, hidden entries aside.
    static func children(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                      options: [.skipsHiddenFiles])) ?? []
    }

    static func locate(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        isReadable: (String) -> Bool = BrowserHistorySources.isReadable,
        children: (URL) -> [URL] = BrowserHistorySources.children(of:)
    ) -> [URL] {
        let library = home.appending(path: "Library", directoryHint: .isDirectory)
        var found: [URL] = []
        // Chromium family: <vendor>/[<product>/][User Data/]<profile>/History, at most four levels down.
        func search(_ folder: URL, level: Int) {
            guard isReadable(folder.path(percentEncoded: false)), level == 0 || mayHoldHistory(folder, level: level) else {
                return
            }
            for url in children(folder) {
                let name = url.lastPathComponent
                if name == "History", isProfile(folder.lastPathComponent) {
                    found.append(url)
                } else if name == "places.sqlite", folder.deletingLastPathComponent().lastPathComponent == "Profiles" {
                    found.append(url)
                }
                // A link is no directory here, so it is never followed.
                if level < 3, (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    search(url, level: level + 1)
                }
            }
        }
        search(library.appending(path: "Application Support", directoryHint: .isDirectory), level: 0)
        found.append(library.appending(path: "Safari/History.db"))
        return found.filter { isReadable($0.path(percentEncoded: false)) }
    }

    /// Whether a history can turn up in `folder`, `level` levels under Application Support. Asked only of a folder
    /// that may be read.
    private static func mayHoldHistory(_ folder: URL, level: Int) -> Bool {
        if (try? folder.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true { return false }
        let name = folder.lastPathComponent
        // Every app's own folder is listed: a browser may sit inside its maker's.
        if level == 1 || isProfile(name) || folder.deletingLastPathComponent().lastPathComponent == "Profiles" {
            return true
        }
        // One further down, only what has the shape of a browser's data.
        guard level == 2 else { return false }
        return name == "Profiles" || name == "User Data" || ["Local State", "Default"].contains {
            FileManager.default.fileExists(atPath: folder.appending(path: $0).path(percentEncoded: false))
        }
    }

    private static func isProfile(_ name: String) -> Bool {
        name == "Default" || name.hasPrefix("Profile ")
    }
}

#endif

/// Reads addresses and visit counts from one history database, read-only and immutable.
enum BrowserHistoryReader {
    /// The queries each kind of history answers; the first whose table exists is used.
    static let queries = [
        "SELECT url, visit_count FROM urls WHERE visit_count > 0 ORDER BY visit_count DESC LIMIT ?",
        "SELECT url, visit_count FROM moz_places WHERE visit_count > 0 ORDER BY visit_count DESC LIMIT ?",
        "SELECT url, visit_count FROM history_items WHERE visit_count > 0 ORDER BY visit_count DESC LIMIT ?",
    ]

    static func visits(in file: URL, limit: Int) -> [BrowserHistoryIndex.Entry] {
        guard var components = URLComponents(url: file, resolvingAgainstBaseURL: false) else { return [] }
        components.scheme = "file"
        // `immutable`: no lock is taken and the journal is not read, so the browser's own lock never blocks it.
        components.queryItems = [URLQueryItem(name: "immutable", value: "1")]
        guard let uri = components.string else { return [] }
        var database: OpaquePointer?
        defer { sqlite3_close_v2(database) }
        guard sqlite3_open_v2(uri, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { return [] }
        for query in queries {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK else {
                sqlite3_finalize(statement)
                continue
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int(statement, 1, Int32(clamping: limit))
            var entries: [BrowserHistoryIndex.Entry] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let text = sqlite3_column_text(statement, 0), let url = URL(string: String(cString: text)) else {
                    continue
                }
                entries.append(BrowserHistoryIndex.Entry(url: url, visits: Int(sqlite3_column_int64(statement, 1))))
            }
            return entries
        }
        return []
    }
}
