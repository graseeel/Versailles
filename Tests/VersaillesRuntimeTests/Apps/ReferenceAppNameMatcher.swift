import Foundation
@testable import VersaillesRuntime

/// The app-name lookup as it was before the names were indexed: every lookup works everything out again.
/// Kept only as the reference of the equivalence test. It shares `normalize` and `standing` with the product,
/// which the index does not change.
struct ReferenceAppNameMatcher {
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

    private struct Candidate: Sendable {
        let entry: IndexedApp
        let quality: Int
        var viaLabel = false
    }

    private let indexedApps: [IndexedApp]
    private let aliases: [String: String]

    init(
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
        let labels = Self.labels(for: base.map(\.app), homeDirectory: homeDirectory)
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

    private static func labels(for apps: [InstalledApp], homeDirectory: String) -> [InstalledApp: String] {
        var groups: [String: [InstalledApp]] = [:]
        for app in apps { groups[AppNameMatcher.normalize(app.displayName), default: []].append(app) }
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

    func isNameContinued(_ input: String) -> Bool {
        let query = AppNameMatcher.normalize(input)
        guard !query.isEmpty else { return false }
        let own = matchExact(input)?.path
        let ownStanding = indexedApps.first { $0.app.path == own }?.standing ?? 0
        return indexedApps.contains { entry in
            entry.standing >= ownStanding && entry.normalizedNames[0].hasPrefix(query + " ")
        }
    }

    func matchExact(_ input: String) -> InstalledApp? {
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

    func match(_ input: String) -> InstalledApp? {
        if case let .app(app) = lookup(input) { return app }
        return nil
    }

    func matchWhole(_ input: String) -> InstalledApp? {
        let query = AppNameMatcher.normalize(input)
        guard !query.isEmpty,
              aliases[query] != nil || indexedApps.contains(where: { $0.normalizedNames.contains(query) }) else { return nil }
        // The alias and whole-name tiers of `lookup` come before the tolerant ones and settle it.
        return match(input)
    }

    func tiedApps(for input: String, limit: Int = 3) -> [InstalledApp] {
        guard case let .tied(candidates) = lookup(input) else { return [] }
        let ordered = candidates.sorted {
            let names = $0.entry.app.displayName.localizedCaseInsensitiveCompare($1.entry.app.displayName)
            if names != .orderedSame { return names == .orderedAscending }
            return Self.isBefore($0.entry.app, $1.entry.app)
        }
        return ordered.prefix(limit).map { present($0, guessed: true) }
    }

    private enum Lookup {
        case app(InstalledApp)
        case tied([Candidate])
        case none
    }

    private func lookup(_ input: String) -> Lookup {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .none }

        let query = AppNameMatcher.normalize(trimmed)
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
            let normalizedTarget = AppNameMatcher.normalize(target)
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
            if let label = entry.label, AppNameMatcher.normalize(label) == query {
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

    private func pick(_ candidates: [Candidate], guess: Bool) -> InstalledApp? {
        let pool = narrow(candidates)
        if pool.isEmpty { return nil }
        if pool.count == 1 { return present(pool[0], guessed: false) }
        guard guess, let winner = pool.min(by: { Self.isBefore($0.entry.app, $1.entry.app) }) else { return nil }
        return present(winner, guessed: true)
    }

    private func narrow(_ candidates: [Candidate]) -> [Candidate] {
        var seen = Set<InstalledApp>()
        var pool = candidates.filter { seen.insert($0.entry.app).inserted }
        guard let bestQuality = pool.map(\.quality).min() else { return [] }
        pool = pool.filter { $0.quality == bestQuality }
        guard let bestStanding = pool.map(\.entry.standing).max() else { return [] }
        return pool.filter { $0.entry.standing == bestStanding }
    }

    private static func isBefore(_ lhs: InstalledApp, _ rhs: InstalledApp) -> Bool {
        let depths = (lhs.path.split(separator: "/").count, rhs.path.split(separator: "/").count)
        if depths.0 != depths.1 { return depths.0 < depths.1 }
        if lhs.path != rhs.path { return lhs.path < rhs.path }
        return lhs.bundleID < rhs.bundleID
    }

    private func present(_ candidate: Candidate, guessed: Bool) -> InstalledApp {
        guard let label = candidate.entry.label, guessed || candidate.viaLabel else { return candidate.entry.app }
        let app = candidate.entry.app
        return InstalledApp(
            displayName: label, bundleID: app.bundleID, path: app.path,
            alternateNames: app.alternateNames + [app.displayName]
        )
    }

    func similarApps(to input: String, limit: Int = 3) -> [InstalledApp] {
        let query = AppNameMatcher.normalize(input)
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

    private static func soundDistance(_ key: String, _ candidate: String) -> Int? {
        let maximum = key.count <= 3 ? 0 : key.count <= 7 ? 1 : 2
        let distance = editDistance(key, candidate)
        guard distance <= maximum else { return nil }
        if distance > 0, key.count == 4, key.first != candidate.first { return nil }
        return distance
    }

    private static func withoutSpaces(_ text: String) -> String {
        text.replacingOccurrences(of: " ", with: "")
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
}
