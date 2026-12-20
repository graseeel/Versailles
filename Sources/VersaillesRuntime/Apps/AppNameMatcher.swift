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
        let normalizedName: String
        let normalizedBundleID: String
    }

    private let indexedApps: [IndexedApp]
    private let aliases: [String: String]

    public init(apps: [InstalledApp], aliases: [String: String] = AppNameMatcher.defaultAliases) {
        self.indexedApps = apps.map { app in
            IndexedApp(
                app: app,
                normalizedName: AppNameMatcher.normalize(app.displayName),
                normalizedBundleID: AppNameMatcher.normalize(app.bundleID)
            )
        }
        self.aliases = aliases.reduce(into: [:]) { result, row in
            result[AppNameMatcher.normalize(row.key)] = row.value
        }
    }

    public func hasAlias(_ input: String) -> Bool {
        aliases[Self.normalize(input)] != nil
    }

    /// Exact identity lookup for execution: no aliases, prefixes, or edit distance.
    public func matchExact(_ input: String) -> InstalledApp? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let matches = indexedApps.compactMap { entry -> InstalledApp? in
            let app = entry.app
            let matched = app.bundleID.caseInsensitiveCompare(trimmed) == .orderedSame
                || app.displayName.caseInsensitiveCompare(trimmed) == .orderedSame
            return matched ? app : nil
        }
        return uniqueApp(matches)
    }

    /// Returns one unambiguous installed app, or nil when the name is unknown or tied.
    public func match(_ input: String) -> InstalledApp? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let query = Self.normalize(trimmed)
        guard !query.isEmpty else { return nil }

        let bundleMatches = indexedApps.compactMap { entry -> InstalledApp? in
            let matched = entry.app.bundleID.caseInsensitiveCompare(trimmed) == .orderedSame
                || entry.normalizedBundleID == query
            return matched ? entry.app : nil
        }
        if let unique = uniqueApp(bundleMatches) { return unique }
        if !bundleMatches.isEmpty { return nil }

        if let target = aliases[query] {
            let normalizedTarget = Self.normalize(target)
            let targetMatches = indexedApps.compactMap { entry -> InstalledApp? in
                let matched = entry.app.bundleID.caseInsensitiveCompare(target) == .orderedSame
                    || entry.normalizedBundleID == normalizedTarget
                    || entry.normalizedName == normalizedTarget
                return matched ? entry.app : nil
            }
            return uniqueApp(targetMatches)
        }

        let exactMatches = indexedApps.compactMap { entry -> InstalledApp? in
            entry.normalizedName == query ? entry.app : nil
        }
        if let unique = uniqueApp(exactMatches) { return unique }
        if !exactMatches.isEmpty { return nil }

        if query.count >= 2 {
            let prefixMatches = indexedApps.compactMap { entry -> InstalledApp? in
                entry.normalizedName.hasPrefix(query) ? entry.app : nil
            }
            if let unique = uniqueApp(prefixMatches) { return unique }
            if !prefixMatches.isEmpty { return nil }
        }

        return fuzzyMatch(query)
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
        var bestApps: [InstalledApp] = []

        for entry in indexedApps {
            let distance = editDistance(query, entry.normalizedName)
            guard distance <= maximumDistance else { continue }
            if distance < bestDistance {
                bestDistance = distance
                bestApps = [entry.app]
            } else if distance == bestDistance, !bestApps.contains(entry.app) {
                bestApps.append(entry.app)
            }
        }
        return uniqueApp(bestApps)
    }

    private func uniqueApp(_ matches: [InstalledApp]) -> InstalledApp? {
        let unique = Array(Set(matches))
        return unique.count == 1 ? unique[0] : nil
    }

    private func editDistance(_ lhs: String, _ rhs: String) -> Int {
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
