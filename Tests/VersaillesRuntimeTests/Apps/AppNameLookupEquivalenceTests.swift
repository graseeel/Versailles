import Foundation
import Testing
@testable import VersaillesRuntime

/// The indexed lookups answer what the plain ones did (`ReferenceAppNameMatcher`): the same app, order, ties and
/// labels. Names and queries are made by rule, so a failure repeats.
@Suite("AppNameMatcher lookup equivalence")
struct AppNameLookupEquivalenceTests {
    private static let home = "/Users/test"

    // Chosen for what can go wrong: accents, short and long names, several words, case folding beyond ASCII,
    // other scripts, emoji, names that normalize to nothing and names that sound alike.
    private static let names = [
        "Notion", "Safari", "Safari Technology Preview", "Slack", "Arc", "Ardia", "Mail", "Notas", "Notes", "Música",
        "Prévia", "Calendário", "Calculadora", "Google Chrome", "WhatsApp", "Microsoft Word", "Microsoft Excel",
        "Adobe Premiere Pro", "Adobe Photoshop 2025", "System Settings", "System Information", "Ajustes do Sistema",
        "Utilitário de Disco", "Monitor de Atividade", "Gravador de Voz", "Terminal", "Finder", "Xcode", "Spotify",
        "TV", "Go", "X", "R", "Zoom", "Zoon", "Photo Booth", "QuickTime Player", "1Password 7 - Password Manager",
        "C++ Builder", "Visual Studio Code", "Tracker", "Tracker Dev", "Tracker Development Build With A Very Long Name",
        "Straße", "ﬁnder Tools", "\u{212A}elvin Meter", "İstanbul Guide", "Ωmega", "Яндекс Браузер", "微信", "네이버 웨일",
        "メモ帳", "เพลง", "المصحف", "🎵 Music Box", "Bolt⚡️", "✨", "——", "Phone Station", "Fone Stasion", "Nation", "Naxon",
    ] + ["Editor", "Agenda", "Foto", "Som", "Mapa"].flatMap { first in ["Fácil", "Pro", "Azul"].map { "\(first) \($0)" } }

    private static let bundles = [
        "Calculadora": "com.apple.calculator", "Mail": "com.apple.mail", "System Settings": "com.apple.systempreferences",
    ]

    private static let folders = [
        "/Applications", "/System/Applications", "\(home)/Applications", "\(home)/Downloads",
        "/Applications/Utilities", "/Volumes/Disk/build",
    ]

    /// Every name once, with other names that rotate (none, another app's, empty or repeated, shared by many);
    /// every fifth installed a second time elsewhere, some a third time in the same folder, some listed twice.
    private static let apps: [InstalledApp] = {
        var apps: [InstalledApp] = []
        for (i, name) in names.enumerated() {
            let others: [[String]] = [
                [], [names[(i * 7 + 3) % names.count]], ["", name], ["\(name) Beta", "✨"],
                [name.folding(options: .diacriticInsensitive, locale: nil), "App \(i % 4)"],
            ]
            let folder = folders[i % folders.count]
            let app = InstalledApp(
                displayName: name, bundleID: bundles[name] ?? "com.example.\(i % 3 == 0 ? "Alpha" : "beta")\(i)",
                path: "\(folder)/\(name).app", alternateNames: others[i % others.count])
            apps.append(app)
            if i % 5 == 0 {
                apps.append(InstalledApp(
                    displayName: name, bundleID: "com.example.copy\(i)",
                    path: "\(folders[(i / 5 + 1) % folders.count])/Copies/\(name).app"))
            }
            if i % 10 == 0 {
                apps.append(InstalledApp(displayName: name, bundleID: app.bundleID, path: "\(folder)/\(name) 2.app"))
            }
            if i % 11 == 0 { apps.append(app) }
        }
        return apps
    }()

    /// The ways a name is said or written back: as it is, in other cases, cut, joined, split, misspelled by
    /// one or two letters, and by ear.
    private static func variants(of name: String) -> [(Int) -> String] {
        let letters = Array(name)
        func edited(_ seed: Int, _ edit: (inout [Character], Int) -> Void) -> String {
            var copy = letters
            if !copy.isEmpty { edit(&copy, seed % copy.count) }
            return String(copy)
        }
        let words = name.split(separator: " ").map(String.init)
        return [
            { _ in name },
            { _ in name.uppercased() },
            { _ in "  \(name.lowercased()) " },
            { _ in name.folding(options: .diacriticInsensitive, locale: nil) },
            { _ in String(letters.prefix(letters.count / 2 + 1)) },
            { seed in String(letters.prefix(1 + seed % 4)) },
            { _ in words.first ?? "" },
            { seed in words.isEmpty ? "" : words[seed % words.count] },
            { _ in words.joined() },
            { _ in String(letters.prefix(letters.count / 2)) + " " + String(letters.dropFirst(letters.count / 2)) },
            { seed in edited(seed) { $0.remove(at: $1) } },
            { seed in edited(seed) { $0.insert("a", at: $1) } },
            { seed in edited(seed) { $0[$1] = "e" } },
            { seed in edited(seed) { $0.swapAt($1, ($1 + 1) % $0.count) } },
            { seed in edited(seed) { $0.remove(at: $1); if !$0.isEmpty { $0[0] = "b" } } },
            { seed in edited(seed) { $0.insert(contentsOf: "rs", at: $1) } },
            { _ in
                [("tion", "xon"), ("ph", "f"), ("th", "t"), ("c", "k"), ("o", "u"), ("e", "i"), ("s", "z")]
                    .reduce(name.lowercased()) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
            },
            { _ in name + "s" },
        ]
    }

    private static let queries: [String] = {
        var queries = [
            "", " ", "\n", "a", "é", "x", "go", "tv", "🎵", "⚡️", "✨", "(", "ss", "微", "браузер", "strasse", "STRASSE",
            "finder", "kelvin", "istanbul", "notchon", "nouxon", "premiere", "photoshop", "zap", "chrome", "word",
            "calculadora", "ajustes", "settings", "configurações", "system", "editor", "facil", "app 1", "COM.APPLE.MAIL",
            "com apple calculator", "abre o meu projeto novo", "tracker", "safari", "safari technology", "kelvin meter",
            "finder tools", "istanbul guide", "STRASSE (/Applications)",
        ]
        let kinds = variants(of: "").count
        for (i, app) in apps.enumerated() {
            for turn in 0..<3 {
                // Another kind each turn, another name (display or alternate) and another spot to edit.
                let spoken = [app.displayName] + app.alternateNames
                let name = spoken[turn % spoken.count]
                queries.append(variants(of: name)[(i + turn * 6) % kinds](i + turn * 3))
            }
            if i % 3 == 0 { queries.append(app.bundleID.uppercased()) }
            // Labels, as an app of a shared name is answered: by folder, by whole path, `~` for the home folder.
            if names.firstIndex(of: app.displayName).map({ $0 % 5 == 0 }) == true {
                let path = app.path.hasPrefix(home + "/") ? "~" + app.path.dropFirst(home.count) : app.path
                let folder = String(path[..<(path.lastIndex(of: "/") ?? path.endIndex)])
                queries += ["\(app.displayName) (\(folder))", "\(app.displayName) (\(path))".uppercased()]
            }
        }
        var seen = Set<String>()
        return queries.filter { seen.insert($0).inserted }
    }()

    @Test func everyLookupAnswersAsThePlainOneDid() {
        let matcher = AppNameMatcher(apps: Self.apps, homeDirectory: Self.home)
        let reference = ReferenceAppNameMatcher(apps: Self.apps, homeDirectory: Self.home)
        var differences: [String] = []
        var found = 0, missed = 0, exact = 0, whole = 0, tied = 0, similar = 0, labelled = 0, continued = 0

        for (number, query) in Self.queries.enumerated() {
            func same<Value: Equatable>(_ lookup: String, _ new: Value, _ old: Value) {
                if new != old { differences.append("\(lookup)(\(query.debugDescription)): \(new) instead of \(old)") }
            }
            let match = matcher.match(query)
            same("match", match, reference.match(query))
            let matchExact = matcher.matchExact(query)
            same("matchExact", matchExact, reference.matchExact(query))
            let matchWhole = matcher.matchWhole(query)
            same("matchWhole", matchWhole, reference.matchWhole(query))
            let isContinued = matcher.isNameContinued(query)
            same("isNameContinued", isContinued, reference.isNameContinued(query))
            let tiedApps = matcher.tiedApps(for: query, limit: 10)
            same("tiedApps", tiedApps, reference.tiedApps(for: query, limit: 10))
            let similarApps = matcher.similarApps(to: query, limit: 10)
            same("similarApps", similarApps, reference.similarApps(to: query, limit: 10))
            // A limit only cuts the ordered list, and the plain lookups are slow: the short ones are sampled.
            if number % 12 == 0 {
                for limit in [0, 1, 3] {
                    same("tiedApps \(limit)", matcher.tiedApps(for: query, limit: limit), reference.tiedApps(for: query, limit: limit))
                    same("similarApps \(limit)", matcher.similarApps(to: query, limit: limit), reference.similarApps(to: query, limit: limit))
                }
            }

            found += match == nil ? 0 : 1
            missed += match == nil ? 1 : 0
            exact += matchExact == nil ? 0 : 1
            whole += matchWhole == nil ? 0 : 1
            tied += tiedApps.isEmpty ? 0 : 1
            similar += similarApps.isEmpty ? 0 : 1
            labelled += match?.displayName.hasSuffix(")") == true ? 1 : 0
            continued += isContinued ? 1 : 0
        }

        #expect(differences.isEmpty, "\(differences.count) differences, first: \(differences.prefix(5))")
        // The comparison means something only if every kind of answer comes up.
        #expect(Self.apps.count > 90 && Self.queries.count > 300)
        #expect(found > 150 && missed > 50 && exact > 80 && whole > 50)
        #expect(tied > 10 && similar > 100 && labelled > 30 && continued > 10)
    }

    /// The sound key tries only the rules whose letters are there; it says what trying every one says.
    @Test func theSoundKeyIsTheOneEveryRuleGives() {
        let pieces = ["ti", "on", "t", "p", "h", "s", "c", "n", "l", "q", "u", "k", "a", "e", "y", "z", "w", " ", "é", "\u{301}", "\r\n"]
        var words = [""]
        for _ in 0..<3 { words = words.flatMap { word in pieces.map { word + $0 } } }
        let different = words.filter { AppNameMatcher.phoneticKey($0) != ReferenceAppNameMatcher.phoneticKey($0) }
        #expect(different.isEmpty, "\(different.count) differences, first: \(different.prefix(5).map(\.debugDescription))")
    }

    /// The same words are looked up many times while the person speaks, so a lookup by sound works out how what
    /// was said sounds, and nothing about how each installed app's name sounds.
    @Test func aLookupBySoundWorksOutOnlyTheSoundOfWhatWasSaid() {
        let matcher = AppNameMatcher(apps: Self.apps, homeDirectory: Self.home)
        let worked = SoundKeyCount()
        AppNameMatcher.$onSoundKey.withValue({ worked.add() }) {
            _ = matcher.similarApps(to: "notchon")
            _ = matcher.similarApps(to: "premier pro")
        }
        #expect(worked.value == 2)
    }
}

private final class SoundKeyCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}
