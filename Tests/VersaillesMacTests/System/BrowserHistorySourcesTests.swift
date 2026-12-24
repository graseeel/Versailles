import Foundation
import Testing
@testable import VersaillesMac

/// Where the histories are looked for, in trees made here in a temporary folder, never the person's Library.
@Suite("Where the browsers' histories are looked for")
struct BrowserHistorySourcesTests {
    /// The histories of the tree, under `Library`.
    private static let histories = [
        "Application Support/Default/History",
        "Application Support/Fox/Profiles/abc.default/places.sqlite",
        "Application Support/Linked File/Default/History",
        "Application Support/Maker/Browser/Default/History",
        "Application Support/Maker/Browser/Profile 2/History",
        "Application Support/Maker/Numbered/Profile 1/History",
        "Application Support/Maker/User Data/Default/History",
        "Application Support/Profiles/xyz/places.sqlite",
        "Application Support/Solo/Default/History",
        "Application Support/Solo/Profile 3/History",
        "Safari/History.db",
    ]

    /// Everything else in it: files of the same names that are no history, and what is never looked into.
    private static let others = [
        "Application Support/Maker/Browser/Local State",
        "Application Support/Maker/Numbered/Local State",
        "Application Support/Fox/profiles.ini",
        // Five levels down.
        "Application Support/Maker/Browser/User Data/Default/History",
        // Not in a profile folder.
        "Application Support/Maker/Browser/History",
        "Application Support/Fox/places.sqlite",
        "Application Support/Fox/Profiles/places.sqlite",
        // Hidden: by name, then by flag (the folder of one, the file of the other).
        "Application Support/.hidden/Default/History",
        "Application Support/Flagged/Default/History",
        "Application Support/Quiet/Default/History",
        // Inside packages.
        "Application Support/Packed.app/Default/History",
        "Application Support/Maker/Packed.bundle/Default/History",
        // An app that is no browser.
        "Application Support/Editor/Cache/entry",
        "Application Support/Editor/Extensions/one/readme",
    ]

    private static func tree() throws -> URL {
        let files = FileManager.default
        let home = files.temporaryDirectory.appending(path: "sources-\(UUID().uuidString)", directoryHint: .isDirectory)
        let library = home.appending(path: "Library", directoryHint: .isDirectory)
        func make(_ url: URL) throws {
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        let linked = "Application Support/Linked File/Default/History"
        for name in histories + others where name != linked { try make(library.appending(path: name)) }
        // A history that is a link to a file that may be read, and a folder that is a link: never followed.
        let elsewhere = home.appending(path: "Elsewhere", directoryHint: .isDirectory)
        try make(elsewhere.appending(path: "Default/History"))
        try files.createDirectory(at: library.appending(path: "Application Support/Linked File/Default"),
                                  withIntermediateDirectories: true)
        try files.createSymbolicLink(at: library.appending(path: linked),
                                     withDestinationURL: elsewhere.appending(path: "Default/History"))
        try files.createSymbolicLink(at: library.appending(path: "Application Support/Linked Folder"),
                                     withDestinationURL: elsewhere)
        for name in ["Application Support/Flagged", "Application Support/Quiet/Default/History"] {
            #expect(chflags(library.appending(path: name).path(percentEncoded: false), UInt32(UF_HIDDEN)) == 0)
        }
        return home
    }

    /// The path under `Library`, however the temporary folder was spelled.
    private static func underLibrary(_ path: String) -> String {
        let name = path.range(of: "/Library/").map { String(path[$0.upperBound...]) } ?? path
        return name.hasSuffix("/") ? String(name.dropLast()) : name
    }

    private static func underLibrary(_ urls: [URL]) -> [String] {
        urls.map { underLibrary($0.path(percentEncoded: false)) }.sorted()
    }

    /// The walk this one replaced: where everything may be read, both find the same files.
    private static func enumerated(_ home: URL) -> [URL] {
        let library = home.appending(path: "Library", directoryHint: .isDirectory)
        let support = library.appending(path: "Application Support", directoryHint: .isDirectory)
        var found: [URL] = []
        let manager = FileManager.default
        if let enumerator = manager.enumerator(at: support, includingPropertiesForKeys: [.isDirectoryKey],
                                               options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            for case let url as URL in enumerator {
                if enumerator.level >= 4 { enumerator.skipDescendants() }
                let name = url.lastPathComponent
                let parent = url.deletingLastPathComponent().lastPathComponent
                if name == "History", parent == "Default" || parent.hasPrefix("Profile ") {
                    found.append(url)
                } else if name == "places.sqlite", url.deletingLastPathComponent().deletingLastPathComponent()
                    .lastPathComponent == "Profiles" {
                    found.append(url)
                }
            }
        }
        found.append(library.appending(path: "Safari/History.db"))
        return found.filter { manager.isReadableFile(atPath: $0.path(percentEncoded: false)) }
    }

    @Test func whereAllMayBeReadTheSameHistoriesAreFoundAsBefore() throws {
        let home = try Self.tree()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Self.underLibrary(BrowserHistorySources.locate(home: home))
        #expect(now == Self.histories.sorted())
        #expect(now == Self.underLibrary(Self.enumerated(home)))
    }

    /// Only what can hold a history is listed: every app's own folder, and further down what has the shape of a
    /// browser's data.
    @Test func foldersThatCannotHoldAHistoryAreNotListed() throws {
        let home = try Self.tree()
        defer { try? FileManager.default.removeItem(at: home) }
        var listed: [String] = []
        _ = BrowserHistorySources.locate(home: home, children: { folder in
            listed.append(Self.underLibrary(folder.path(percentEncoded: false)))
            return BrowserHistorySources.children(of: folder)
        })
        #expect(listed.sorted() == [
            "Application Support",
            "Application Support/Default",
            "Application Support/Editor",
            "Application Support/Fox",
            "Application Support/Fox/Profiles",
            "Application Support/Fox/Profiles/abc.default",
            "Application Support/Linked File",
            "Application Support/Linked File/Default",
            "Application Support/Maker",
            "Application Support/Maker/Browser",
            "Application Support/Maker/Browser/Default",
            "Application Support/Maker/Browser/Profile 2",
            "Application Support/Maker/Numbered",
            "Application Support/Maker/Numbered/Profile 1",
            "Application Support/Maker/User Data",
            "Application Support/Maker/User Data/Default",
            "Application Support/Profiles",
            "Application Support/Profiles/xyz",
            "Application Support/Quiet",
            "Application Support/Quiet/Default",
            "Application Support/Solo",
            "Application Support/Solo/Default",
            "Application Support/Solo/Profile 3",
        ])
    }

    /// A folder the system refuses is never listed, nor anything inside it, and every listing is asked for first.
    @Test(arguments: [
        "Application Support",
        "Application Support/Solo",
        "Application Support/Maker/Browser",
        "Application Support/Maker/Browser/Default",
        "Application Support/Fox/Profiles",
    ])
    func aRefusedFolderIsNeverListedAndTheRestIsStillFound(refused: String) throws {
        let home = try Self.tree()
        defer { try? FileManager.default.removeItem(at: home) }
        var asked: Set<String> = [], listed: [String] = []
        let found = BrowserHistorySources.locate(home: home, isReadable: { path in
            let name = Self.underLibrary(path)
            asked.insert(name)
            return name != refused && !name.hasPrefix(refused + "/")
        }, children: { folder in
            let name = Self.underLibrary(folder.path(percentEncoded: false))
            #expect(asked.contains(name), "\(name) was listed before asking")
            listed.append(name)
            return BrowserHistorySources.children(of: folder)
        })
        #expect(!listed.contains { $0 == refused || $0.hasPrefix(refused + "/") })
        #expect(Self.underLibrary(found) == Self.histories.filter { !$0.hasPrefix(refused + "/") }.sorted())
    }

    /// A history the system refuses is not handed on to be opened.
    @Test(arguments: [
        "Application Support/Solo/Default/History", "Application Support/Fox/Profiles/abc.default/places.sqlite",
        "Safari/History.db",
    ])
    func aRefusedHistoryIsNotHandedOn(refused: String) throws {
        let home = try Self.tree()
        defer { try? FileManager.default.removeItem(at: home) }
        let found = BrowserHistorySources.locate(home: home, isReadable: { path in
            Self.underLibrary(path) != refused && BrowserHistorySources.isReadable(path)
        })
        #expect(Self.underLibrary(found) == Self.histories.filter { $0 != refused }.sorted())
    }

    /// The same with the real permissions of the file system, and the check the app really makes.
    @Test func withoutPermissionAFolderIsNotListedAndAHistoryIsNotHandedOn() throws {
        let home = try Self.tree()
        // Folders that are listed whatever is in them: only the permission keeps them out.
        let locked = ["Application Support/Maker", "Application Support/Solo/Default"]
        let file = "Application Support/Profiles/xyz/places.sqlite"
        func path(_ name: String) -> String { home.appending(path: "Library/\(name)").path(percentEncoded: false) }
        defer {
            for name in locked { chmod(path(name), 0o700) }
            try? FileManager.default.removeItem(at: home)
        }
        for name in locked + [file] { #expect(chmod(path(name), 0) == 0) }
        var listed: [String] = []
        let found = BrowserHistorySources.locate(home: home, children: { folder in
            listed.append(Self.underLibrary(folder.path(percentEncoded: false)))
            return BrowserHistorySources.children(of: folder)
        })
        #expect(listed.contains("Application Support/Solo"))
        #expect(!listed.contains { name in locked.contains { name == $0 || name.hasPrefix($0 + "/") } })
        #expect(Self.underLibrary(found) == Self.histories.filter { name in
            name != file && !locked.contains { name.hasPrefix($0 + "/") }
        }.sorted())
    }
}
