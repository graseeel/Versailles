import Foundation

/// Tolerant, deterministic local matching for installed application names.
public struct AppNameMatcher: Sendable {
    /// Short spoken alias table. Values are display names or bundle identifiers.
    public static let defaultAliases: [String: String] = [
        "chrome": "Google Chrome",
        "google chrome": "Google Chrome",
        "zap": "WhatsApp",
        "whatsapp": "WhatsApp",
        "calculadora": "com.apple.calculator",
        "calculator": "com.apple.calculator",
        "correio": "com.apple.mail",
        "ajustes": "com.apple.systempreferences",
        "configuracoes": "com.apple.systempreferences",
        "preferencias do sistema": "com.apple.systempreferences",
        "settings": "com.apple.systempreferences",
        "system settings": "com.apple.systempreferences",
        "word": "Microsoft Word",
        "excel": "Microsoft Excel",
        "terminal": "Terminal",
        "finder": "Finder",
        "xcode": "Xcode",
        "spotify": "Spotify",
    ]

    private struct IndexedApp: Sendable {
        let app: InstalledApp
        /// The display name first, then every alternate name, normalized and without repeats.
        let normalizedNames: [String]
        let normalizedBundleID: String
        /// How properly installed the app is (`standing(ofPath:homeDirectory:)`).
        let standing: Int
        /// Only for an app that shares its display name with another one: "Name (folder)", the name that says
        /// which of them is meant. Several apps with one name are told apart by it, never by guessing again.
        let label: String?
    }

    /// An app that answers to the name being looked up, and how well: 0 when it is the display name (or the
    /// label), 1 when it is only another name of the app (for example the name of its file).
    private struct Candidate: Sendable {
        let entry: IndexedApp
        let quality: Int
        var viaLabel = false
    }

    private let indexedApps: [IndexedApp]
    private let aliases: [String: String]

    /// `homeDirectory`: the person's home folder, where `~/Applications` counts as properly installed.
    public init(
        apps: [InstalledApp],
        aliases: [String: String] = AppNameMatcher.defaultAliases,
        homeDirectory: String = NSHomeDirectory()
    ) {
        let base = apps.map { app -> (app: InstalledApp, names: [String], bundle: String) in
            let primary = AppNameMatcher.normalize(app.displayName)
            var names = [primary]
            for alternate in app.alternateNames {
                let normalized = AppNameMatcher.normalize(alternate)
                if !normalized.isEmpty, !names.contains(normalized) { names.append(normalized) }
            }
            return (app, names, AppNameMatcher.normalize(app.bundleID))
        }
        let labels = AppNameMatcher.labels(for: base.map(\.app), homeDirectory: homeDirectory)
        self.indexedApps = base.map { row in
            IndexedApp(
                app: row.app,
                normalizedNames: row.names,
                normalizedBundleID: row.bundle,
                standing: AppNameMatcher.standing(ofPath: row.app.path, homeDirectory: homeDirectory),
                label: labels[row.app]
            )
        }
        self.aliases = aliases.reduce(into: [:]) { result, row in
            result[AppNameMatcher.normalize(row.key)] = row.value
        }
    }

    /// How properly an app is installed, from where it lives: 2 in the system's application folders
    /// (`/Applications`, `/System`), 1 in the person's own `~/Applications`, 0 anywhere else (a download, a
    /// build folder, a scratch copy). When several apps answer to one name, the higher standing is the one meant.
    static func standing(ofPath path: String, homeDirectory: String) -> Int {
        if path.hasPrefix("/Applications/") || path.hasPrefix("/System/") { return 2 }
        let home = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        if !home.isEmpty, path.hasPrefix(home + "/Applications/") { return 1 }
        return 0
    }

    /// "Name (folder)" for every app that shares its normalized display name with another one: the folder
    /// when the folders differ, the whole path when they do not.
    private static func labels(for apps: [InstalledApp], homeDirectory: String) -> [InstalledApp: String] {
        var groups: [String: [InstalledApp]] = [:]
        for app in apps { groups[normalize(app.displayName), default: []].append(app) }
        let home = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        func abbreviated(_ path: String) -> String {
            guard !home.isEmpty, path == home || path.hasPrefix(home + "/") else { return path }
            return "~" + path.dropFirst(home.count)
        }
        var result: [InstalledApp: String] = [:]
        for (_, members) in groups where Set(members).count > 1 {
            let unique = Array(Set(members))
            let folders = unique.map { abbreviated(URL(fileURLWithPath: $0.path).deletingLastPathComponent().path) }
            let foldersTell = Set(folders).count == unique.count
            for (app, folder) in zip(unique, folders) {
                result[app] = "\(app.displayName) (\(foldersTell ? folder : abbreviated(app.path)))"
            }
        }
        return result
    }

    public func hasAlias(_ input: String) -> Bool {
        aliases[Self.normalize(input)] != nil
    }

    /// Whether the display name of another installed app goes on from `input` ("safari technology preview"
    /// after "safari"): the person may still be saying it. An app that sits lower than the one `input` names,
    /// such as a build folder's copy ("Tracker Dev" after "Tracker"), does not count: nobody means it by the short name.
    public func isNameContinued(_ input: String) -> Bool {
        let query = Self.normalize(input)
        guard !query.isEmpty else { return false }
        let own = matchExact(input)?.path
        let ownStanding = indexedApps.first { $0.app.path == own }?.standing ?? 0
        return indexedApps.contains { entry in
            entry.standing >= ownStanding && entry.normalizedNames[0].hasPrefix(query + " ")
        }
    }

    /// Exact identity lookup for execution: no aliases, prefixes, or edit distance.
    ///
    /// Several apps can answer to one exact name (an installed app and a development copy whose file has the
    /// same name, two copies of one app). The display name beats a file name used as an alternate name, an app
    /// in the system folders beats a copy in a loose folder, and what is still tied is settled by a fixed
    /// order and answered with the app's label (`displayName` becomes "Name (folder)"), which `matchExact`
    /// takes back, so the person can be told which one was opened.
    public func matchExact(_ input: String) -> InstalledApp? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidates = indexedApps.compactMap { entry -> Candidate? in
            let app = entry.app
            if app.bundleID.caseInsensitiveCompare(trimmed) == .orderedSame
                || app.displayName.caseInsensitiveCompare(trimmed) == .orderedSame {
                return Candidate(entry: entry, quality: 0)
            }
            if let label = entry.label, label.caseInsensitiveCompare(trimmed) == .orderedSame {
                return Candidate(entry: entry, quality: 0, viaLabel: true)
            }
            if app.alternateNames.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                return Candidate(entry: entry, quality: 1)
            }
            return nil
        }
        return pick(candidates, guess: true)
    }

    /// Returns one installed app, or nil when the name is unknown or tied between apps that are not the same
    /// name. The exact tiers (bundle identifier, alias, whole name) settle several apps of one name as
    /// `matchExact` does; the tolerant tiers (prefix, joined letters, whole word, small spelling errors)
    /// only narrow by name quality and standing, and a tie that remains is left to the caller.
    public func match(_ input: String) -> InstalledApp? {
        if case let .app(app) = lookup(input) { return app }
        return nil
    }

    /// The app whose whole name or alias is `input`, whatever the case and the accents; nil for a prefix, a part or a
    /// near miss, which `match` accepts.
    public func matchWhole(_ input: String) -> InstalledApp? {
        let query = Self.normalize(input)
        guard !query.isEmpty,
              aliases[query] != nil || indexedApps.contains(where: { $0.normalizedNames.contains(query) }) else { return nil }
        // The alias and whole-name tiers of `lookup` come before the tolerant ones and settle it.
        return match(input)
    }

    /// The installed apps that answer equally well to `input` when `match` found none for that reason alone: the
    /// name is the start (or one whole word, or the same letters) of several apps' names and nothing sets one
    /// above the others ("System" for "System Settings" and "System Information"). Empty when `match` found an
    /// app, when no app answers, and when the doubt is only of spelling (a tie between near misses is for
    /// `similarApps`). Sorted by display name; the apps that share one name are told apart by their labels.
    public func tiedApps(for input: String, limit: Int = 3) -> [InstalledApp] {
        guard case let .tied(candidates) = lookup(input) else { return [] }
        let ordered = candidates.sorted {
            let names = $0.entry.app.displayName.localizedCaseInsensitiveCompare($1.entry.app.displayName)
            if names != .orderedSame { return names == .orderedAscending }
            return Self.isBefore($0.entry.app, $1.entry.app)
        }
        return ordered.prefix(limit).map { present($0, guessed: true) }
    }

    /// What a name came to: one app, a tie among the apps that answer to it equally well, or nothing.
    private enum Lookup {
        case app(InstalledApp)
        case tied([Candidate])
        case none
    }

    private func lookup(_ input: String) -> Lookup {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .none }

        let query = Self.normalize(trimmed)
        guard !query.isEmpty else { return .none }

        func found(_ app: InstalledApp?) -> Lookup { app.map(Lookup.app) ?? .none }
        /// A tolerant tier: one app answers, or the tie that remains is reported (never guessed).
        func settled(_ candidates: [Candidate]) -> Lookup {
            if let unique = pick(candidates, guess: false) { return .app(unique) }
            let tied = narrow(candidates)
            return tied.count > 1 ? .tied(tied) : .none
        }

        let bundleMatches = indexedApps.compactMap { entry -> Candidate? in
            let matched = entry.app.bundleID.caseInsensitiveCompare(trimmed) == .orderedSame
                || entry.normalizedBundleID == query
            return matched ? Candidate(entry: entry, quality: 0) : nil
        }
        if !bundleMatches.isEmpty { return found(pick(bundleMatches, guess: true)) }

        if let target = aliases[query] {
            let normalizedTarget = Self.normalize(target)
            let targetMatches = indexedApps.compactMap { entry -> Candidate? in
                if entry.app.bundleID.caseInsensitiveCompare(target) == .orderedSame
                    || entry.normalizedBundleID == normalizedTarget {
                    return Candidate(entry: entry, quality: 0)
                }
                guard let index = entry.normalizedNames.firstIndex(of: normalizedTarget) else { return nil }
                return Candidate(entry: entry, quality: index == 0 ? 0 : 1)
            }
            return found(pick(targetMatches, guess: true))
        }

        let exactMatches = indexedApps.compactMap { entry -> Candidate? in
            if entry.normalizedNames.first == query { return Candidate(entry: entry, quality: 0) }
            if let label = entry.label, Self.normalize(label) == query {
                return Candidate(entry: entry, quality: 0, viaLabel: true)
            }
            return entry.normalizedNames.contains(query) ? Candidate(entry: entry, quality: 1) : nil
        }
        if !exactMatches.isEmpty { return found(pick(exactMatches, guess: true)) }

        func tier(_ matches: (String) -> Bool) -> [Candidate] {
            indexedApps.compactMap { entry -> Candidate? in
                guard let index = entry.normalizedNames.firstIndex(where: matches) else { return nil }
                // The display name counts as the better name even when an alternate name matched first.
                return Candidate(entry: entry, quality: matches(entry.normalizedNames[0]) ? 0 : (index == 0 ? 0 : 1))
            }
        }

        if query.count >= 2 {
            let prefixMatches = tier { $0.hasPrefix(query) }
            if !prefixMatches.isEmpty { return settled(prefixMatches) }
        }

        // The same letters with other spaces: a recognizer hears "whats app" or "ar dia" for one word.
        let joinedQuery = Self.withoutSpaces(query)
        if joinedQuery.count >= 4 {
            let joinedMatches = tier { Self.withoutSpaces($0) == joinedQuery }
            if !joinedMatches.isEmpty { return settled(joinedMatches) }
        }

        // One whole word of one app's name ("photoshop" for "Adobe Photoshop 2025"): the person named it.
        if !query.contains(" "), query.count >= 5 {
            let wordMatches = tier { $0.split(separator: " ").contains { $0 == query } }
            if !wordMatches.isEmpty { return settled(wordMatches) }
        }

        return found(fuzzyMatch(query))
    }

    /// One app out of the candidates that all answer to the name being looked up.
    ///
    /// The candidates narrow by name quality (the display name beats an alternate name), then by standing (an
    /// app installed properly beats a loose copy). One left is the answer. Several left are a real tie: with
    /// `guess` the first in a fixed order is taken (and told apart by its label when it shares its name with
    /// the others), without it nothing is.
    private func pick(_ candidates: [Candidate], guess: Bool) -> InstalledApp? {
        let pool = narrow(candidates)
        if pool.isEmpty { return nil }
        if pool.count == 1 { return present(pool[0], guessed: false) }
        guard guess, let winner = pool.min(by: { Self.isBefore($0.entry.app, $1.entry.app) }) else { return nil }
        return present(winner, guessed: true)
    }

    /// The candidates left after the narrowing by name quality and then by standing.
    private func narrow(_ candidates: [Candidate]) -> [Candidate] {
        var seen = Set<InstalledApp>()
        var pool = candidates.filter { seen.insert($0.entry.app).inserted }
        guard let bestQuality = pool.map(\.quality).min() else { return [] }
        pool = pool.filter { $0.quality == bestQuality }
        guard let bestStanding = pool.map(\.entry.standing).max() else { return [] }
        return pool.filter { $0.entry.standing == bestStanding }
    }

    /// The fixed order that settles a real tie: the shallower path (`/Applications/X.app` before
    /// `/Applications/Folder/X.app`), then the path, then the bundle identifier.
    private static func isBefore(_ lhs: InstalledApp, _ rhs: InstalledApp) -> Bool {
        let depths = (lhs.path.split(separator: "/").count, rhs.path.split(separator: "/").count)
        if depths.0 != depths.1 { return depths.0 < depths.1 }
        if lhs.path != rhs.path { return lhs.path < rhs.path }
        return lhs.bundleID < rhs.bundleID
    }

    /// The app as it is answered: under its label when it was chosen among apps of its own name, or asked
    /// for by that label; otherwise as the catalog has it.
    private func present(_ candidate: Candidate, guessed: Bool) -> InstalledApp {
        guard let label = candidate.entry.label, guessed || candidate.viaLabel else { return candidate.entry.app }
        let app = candidate.entry.app
        return InstalledApp(
            displayName: label, bundleID: app.bundleID, path: app.path,
            alternateNames: app.alternateNames + [app.displayName]
        )
    }

    /// Installed apps whose name sounds like `input` although `match` is not sure of any, best first: the
    /// closest by pronunciation, then the one whose display name (not a file name) is closest, then the one
    /// installed most properly, then by name. Several can remain, tied; the first is the most probable.
    ///
    /// Speech recognition writes brands and foreign names by ear ("Notchon" for "Notion"), so the comparison
    /// is between pronunciations (`phoneticKey`), not spellings. Empty when nothing sounds close enough.
    public func similarApps(to input: String, limit: Int = 3) -> [InstalledApp] {
        let query = Self.normalize(input)
        guard query.count >= 3, limit > 0 else { return [] }
        let key = Self.phoneticKey(query)
        guard key.count >= 3 else { return [] }
        func distance(to name: String) -> Int? { Self.soundDistance(key, Self.phoneticKey(name)) }

        var ranked: [(entry: IndexedApp, distance: Int, quality: Int)] = []
        for entry in indexedApps {
            var best = Int.max
            var bestQuality = 1
            for (index, name) in entry.normalizedNames.enumerated() {
                let quality = index == 0 ? 0 : 1
                var found: [Int] = []
                if let whole = distance(to: name) { found.append(whole) }
                // Also each word of a long name: "premiere" for "Adobe Premiere Pro".
                let words = name.split(separator: " ").map(String.init)
                if words.count > 1 {
                    for word in words where word.count >= 4 {
                        if let part = distance(to: word) { found.append(part) }
                    }
                }
                for value in found where value < best || (value == best && quality < bestQuality) {
                    best = value
                    bestQuality = quality
                }
            }
            if best != Int.max { ranked.append((entry, best, bestQuality)) }
        }
        guard let closest = ranked.map(\.distance).min() else { return [] }
        var pool = ranked.filter { $0.distance == closest }
        if let quality = pool.map(\.quality).min() { pool = pool.filter { $0.quality == quality } }
        if let standing = pool.map(\.entry.standing).max() { pool = pool.filter { $0.entry.standing == standing } }
        var seen = Set<InstalledApp>()
        let unique = pool.filter { seen.insert($0.entry.app).inserted }
        let ordered = unique.sorted {
            let names = $0.entry.app.displayName.localizedCaseInsensitiveCompare($1.entry.app.displayName)
            if names != .orderedSame { return names == .orderedAscending }
            return Self.isBefore($0.entry.app, $1.entry.app)
        }
        // Apps that share one name are told apart by their labels.
        return ordered.prefix(limit).map { present(Candidate(entry: $0.entry, quality: $0.quality), guessed: true) }
    }

    /// How far apart two pronunciations (`phoneticKey`) are, or nil when they are too far to be one name.
    ///
    /// Three letters tolerate nothing, and four tolerate one difference only after the same first letter:
    /// one letter in a short word is often another word ("arco" for "Arc" is, "ark" is not).
    private static func soundDistance(_ key: String, _ candidate: String) -> Int? {
        let maximum = key.count <= 3 ? 0 : key.count <= 7 ? 1 : 2
        let distance = editDistance(key, candidate)
        guard distance <= maximum else { return nil }
        if distance > 0, key.count == 4, key.first != candidate.first { return nil }
        return distance
    }

    /// Whether two normalized words may be one person's name spelled in two ways: "david" and "davi", "luiz" and "luis".
    ///
    /// Stricter than for an app: a letter apart is often somebody else ("maria" and "mario", "caio" and "cairo"). Only a
    /// consonant that is hardly heard may be missing, and the last vowel but one, the one most names are stressed on, is the one
    /// written: "nelson" is not "nilson", and "felipe" is "filipe". In three letters all of them are ("lea", "lia").
    static func isSamePersonName(_ one: String, _ other: String) -> Bool {
        let keys = [phoneticKey(one), phoneticKey(other)].sorted { $0.count < $1.count }
        guard keys[0].count >= 3, soundDistance(keys[0], keys[1]) != nil, withoutQuietStops(keys[0]) == withoutQuietStops(keys[1]) else { return false }
        let vowels = [writtenVowels(one), writtenVowels(other)]
        guard keys[0].count > 3, vowels.allSatisfy({ $0.count > 1 }) else { return vowels[0] == vowels[1] }
        return vowels[0].dropLast().last == vowels[1].dropLast().last
    }

    /// The vowels of a normalized word. As in `phoneticKey`, a doubled letter is one, and the "u" of "qu" is not said.
    private static func writtenVowels(_ word: String) -> [Character] {
        var letters: [Character] = []
        for letter in word.replacingOccurrences(of: "qu", with: "k") {
            let vowel: Character = letter == "y" ? "i" : letter == "w" ? "u" : letter
            if vowel != letters.last { letters.append(vowel) }
        }
        return letters.filter("aeiou".contains)
    }

    /// A pronunciation without the stops that close a syllable: the "d" of "david", the "c" of "victor".
    private static func withoutQuietStops(_ key: String) -> String {
        let letters = Array(key)
        return String(letters.indices.filter { index in
            guard index > 0, "bdgkpt".contains(letters[index]) else { return true }
            // Before "l" and "r" it opens the next syllable: "adriana" is not "ariana".
            return index + 1 < letters.count && "aeioulr".contains(letters[index + 1])
        }.map { letters[$0] })
    }

    /// A rough pt-BR/en pronunciation of a normalized name: letters that sound alike become one letter,
    /// unstressed vowels that listeners confuse merge, and doubled letters collapse. Only for comparing
    /// two names with each other, never shown.
    static func phoneticKey(_ normalized: String) -> String {
        var text = withoutSpaces(normalized)
        // "-tion" is said "-xon" ("Notion" is heard "Nôuxon"), before the letters below change.
        for (from, to) in [("tion", "xon"), ("ph", "f"), ("th", "t"), ("sh", "x"), ("ch", "x"), ("nh", "n"),
                           ("lh", "l"), ("qu", "k"), ("ck", "k"), ("ss", "s"), ("sc", "s")] {
            text = text.replacingOccurrences(of: from, with: to)
        }
        let letters = Array(text)
        var out: [Character] = []
        for (index, letter) in letters.enumerated() {
            let next = index + 1 < letters.count ? letters[index + 1] : nil
            var mapped: Character? = letter
            switch letter {
            case "h": mapped = nil
            case "c": mapped = (next == "e" || next == "i" || next == "y") ? "s" : "k"
            case "q": mapped = "k"
            case "z": mapped = "s"
            case "w": mapped = "u"
            case "y": mapped = "i"
            case "e": mapped = "i"
            case "o": mapped = "u"
            default: break
            }
            if let mapped, mapped != out.last { out.append(mapped) }
        }
        return String(out)
    }

    private static func withoutSpaces(_ text: String) -> String {
        text.replacingOccurrences(of: " ", with: "")
    }

    public static func normalize(_ text: String) -> String {
        let decomposed = text.lowercased().decomposedStringWithCanonicalMapping
        var result = ""
        result.reserveCapacity(decomposed.count)
        var previousWasSpace = true
        for scalar in decomposed.unicodeScalars {
            if scalar.properties.generalCategory == .nonspacingMark { continue }
            if CharacterSet.alphanumerics.contains(scalar) {
                result.unicodeScalars.append(scalar)
                previousWasSpace = false
            } else if !previousWasSpace {
                result.append(" ")
                previousWasSpace = true
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    private func fuzzyMatch(_ query: String) -> InstalledApp? {
        guard query.count >= 4 else { return nil }
        let maximumDistance = query.count >= 8 ? 2 : 1
        var bestDistance = Int.max
        var best: [Candidate] = []

        for entry in indexedApps {
            let displayDistance = Self.editDistance(query, entry.normalizedNames[0])
            let alternateDistance = entry.normalizedNames.dropFirst().map { Self.editDistance(query, $0) }.min() ?? Int.max
            let distance = min(displayDistance, alternateDistance)
            guard distance <= maximumDistance else { continue }
            let candidate = Candidate(entry: entry, quality: displayDistance <= alternateDistance ? 0 : 1)
            if distance < bestDistance {
                bestDistance = distance
                best = [candidate]
            } else if distance == bestDistance {
                best.append(candidate)
            }
        }
        return pick(best, guess: false)
    }

    private static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            previous = current
        }
        return previous[b.count]
    }
}
