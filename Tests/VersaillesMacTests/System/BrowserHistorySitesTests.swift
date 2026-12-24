import Foundation
import SQLite3
import Testing
@testable import VersaillesMac
import VersaillesRuntime

/// The sites a short name opens come from the browsers' own history, read-only: Chromium-family and Firefox-family
/// databases made here in a temporary folder, never the person's.
@Suite("Sites the browsers' history knows")
struct BrowserHistorySitesTests {
    private static func database(_ name: String, schema: String, rows: [(String, Int)], table: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "history-\(UUID().uuidString)/Default")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: name)
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        #expect(sqlite3_open(file.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)
        for (url, visits) in rows {
            let sql = "INSERT INTO \(table) (url, visit_count) VALUES ('\(url)', \(visits))"
            #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        return file
    }

    private static func chromium(_ rows: [(String, Int)]) throws -> URL {
        try database("History", schema: "CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER)",
                     rows: rows, table: "urls")
    }

    @Test func aShortNameFindsTheSiteItsPeopleVisit() async throws {
        let file = try Self.chromium([
            ("https://x.com/home", 40), ("https://x.com/notifications", 12), ("https://www.youtube.com/watch?v=1", 30),
            ("https://lista.mercadolivre.com.br/fone", 3), ("https://www.mercadolivre.com.br/", 5),
            ("https://mail.example.org/inbox", 50), ("http://intranet.local:8080/", 9),
        ])
        let sites = BrowserHistorySites(sources: { [file] })
        #expect(sites.site(named: "x") == nil, "nothing is known before the index is built")
        await sites.rebuild()
        #expect(sites.site(named: "x") == URL(string: "https://x.com"))
        #expect(sites.site(named: "youtube") == URL(string: "https://www.youtube.com"))
        #expect(sites.site(named: "you tube") == URL(string: "https://www.youtube.com"))
        #expect(sites.site(named: "mercado livre") == URL(string: "https://www.mercadolivre.com.br"))
        // A part of a site is never the site said by name.
        #expect(sites.site(named: "mail") == nil)
        #expect(sites.site(named: "example") == nil)
        #expect(sites.site(named: "zorblax") == nil)
    }

    @Test func aFirefoxHistoryIsReadToo() async throws {
        let file = try Self.database(
            "places.sqlite", schema: "CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url TEXT, visit_count INTEGER)",
            rows: [("https://github.com/explore", 7)], table: "moz_places"
        )
        let sites = BrowserHistorySites(sources: { [file] })
        await sites.rebuild()
        #expect(sites.site(named: "github") == URL(string: "https://github.com"))
    }

    /// The most visited host wins a name two hosts share; an address only ever seen over http opens over http.
    @Test func theMostVisitedHostWins() async throws {
        let file = try Self.chromium([("https://m.exemplo.com/a", 2), ("https://www.exemplo.com/a", 9), ("http://velho.net/", 1)])
        let sites = BrowserHistorySites(sources: { [file] })
        await sites.rebuild()
        #expect(sites.site(named: "exemplo") == URL(string: "https://www.exemplo.com"))
        #expect(sites.site(named: "velho") == URL(string: "http://velho.net"))
    }

    @Test func aMissingOrBrokenHistoryIsSkipped() async throws {
        let broken = FileManager.default.temporaryDirectory.appending(path: "history-\(UUID().uuidString)")
        try Data("not a database".utf8).write(to: broken)
        let sites = BrowserHistorySites(sources: { [broken, URL(fileURLWithPath: "/nonexistent/History")] })
        await sites.rebuild()
        #expect(sites.site(named: "x") == nil)
    }

    @Test(arguments: [
        ("x.com", "x"), ("www.youtube.com", "youtube"), ("m.facebook.com", "facebook"), ("bbc.co.uk", "bbc"),
        ("www.mercadolivre.com.br", "mercadolivre"), ("t.co", "t"),
    ])
    func theNameOfAHost(host: String, key: String) {
        #expect(BrowserHistoryIndex.key(forHost: host) == key)
    }

    @Test(arguments: ["mail.google.com", "news.ycombinator.com", "192.168.0.1", "localhost"])
    func aHostWithNoNameToSay(host: String) {
        #expect(BrowserHistoryIndex.key(forHost: host) == nil)
    }

    /// The first request after the app opens may come before the first index: it waits for it, never longer than the limit,
    /// and never when there is nothing to wait for.
    @Test func theFirstIndexIsWaitedForOnlyWhileItIsBuilt() async throws {
        let file = try Self.chromium([("https://x.com/home", 40)])
        let quick = BrowserHistorySites(sources: { Thread.sleep(forTimeInterval: 0.1); return [file] }, isAllowed: { true })
        #expect(await !quick.firstIndexArrived(), "nothing is being built")
        quick.refreshIfStale()
        #expect(quick.site(named: "x") == nil)
        #expect(await quick.firstIndexArrived(within: .seconds(20)))
        #expect(quick.site(named: "x") == URL(string: "https://x.com"))
        #expect(await !quick.firstIndexArrived(), "it is there already")

        // This one is not over until the test says so: the answer comes because the limit holds, however slow the machine.
        let building = DispatchSemaphore(value: 0)
        let slow = BrowserHistorySites(sources: { building.wait(); return [file] }, isAllowed: { true })
        slow.refreshIfStale()
        #expect(await !slow.firstIndexArrived(within: .milliseconds(100)))
        building.signal()
    }

    /// Nothing could be read, as when the system refuses every folder: that empty index stands as long as any other,
    /// and a request starts no new search.
    @Test func anEmptyIndexIsNotLookedForAgainAtEveryRequest() async {
        let looked = OSAllocatedCounter()
        let sites = BrowserHistorySites(sources: { looked.increment(); return [] }, isAllowed: { true })
        await sites.rebuild()
        for _ in 0..<3 {
            sites.refreshIfStale()
            // A build that started is still on its way or has looked already.
            #expect(!sites.isBuilding)
            #expect(sites.site(named: "x") == nil)
            #expect(await !sites.firstIndexArrived())
        }
        #expect(looked.value == 1)
    }

    /// The person's choice (`PrivacySettings.useBrowserHistory`) is read at every call: off, no file is opened and
    /// the index is dropped; on again, the next build finds the sites. No restart in between.
    @Test func theChoiceAppliesWithoutRestartingTheApp() async throws {
        let name = "BrowserHistorySitesTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let file = try Self.chromium([("https://x.com/home", 40)])
        let opened = OSAllocatedCounter()
        let sites = BrowserHistorySites(
            sources: { opened.increment(); return [file] },
            isAllowed: { UserDefaults(suiteName: name).map { PrivacySettings.isUsingBrowserHistory(in: $0) } ?? true }
        )
        // Nothing saved: on.
        await sites.rebuild()
        #expect(sites.site(named: "x") == URL(string: "https://x.com"))
        #expect(opened.value == 1)

        // Off: the index is gone at once, and a new build opens no file.
        PrivacySettings(useBrowserHistory: false).save(to: defaults)
        #expect(sites.site(named: "x") == nil)
        await sites.rebuild()
        sites.refreshIfStale()
        #expect(opened.value == 1, "no history file is looked for while it is off")
        #expect(sites.site(named: "x") == nil)

        // On again.
        PrivacySettings(useBrowserHistory: true).save(to: defaults)
        await sites.rebuild()
        #expect(sites.site(named: "x") == URL(string: "https://x.com"))
        #expect(opened.value == 2)
    }
}

private final class OSAllocatedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
