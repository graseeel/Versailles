import AppKit
import Foundation

/// Names of one application bundle in the language of the system.
///
/// `Bundle.localizedInfoDictionary` follows the languages of the running process, and that process
/// only has the localizations of its own bundle. A Portuguese Mac therefore got "Calculator" for
/// Calculator.app. This reads the localized tables of the bundle itself against the system's
/// preferred languages (`InfoPlist.loctable` first, then each `InfoPlist.strings`).
public enum ApplicationDisplayName: Sendable {
    public struct Names: Sendable, Equatable {
        /// The name shown and spoken: system language first.
        public var display: String
        /// Other names of the same app, without the display name or repeats.
        public var alternates: [String]
    }

    public static func resolve(
        bundleURL: URL,
        infoPlist: [String: Any],
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> Names {
        let fileName = bundleURL.deletingPathExtension().lastPathComponent
        let base = name(in: infoPlist) ?? fileName
        let localized = localizedName(bundleURL: bundleURL, preferredLanguages: preferredLanguages)
        let display = localized ?? base

        var alternates: [String] = []
        for candidate in [base, name(in: infoPlist), fileName] {
            guard let candidate, !candidate.isEmpty, candidate != display, !alternates.contains(candidate) else { continue }
            alternates.append(candidate)
        }
        return Names(display: display, alternates: alternates)
    }

    private static func name(in dictionary: [String: Any]) -> String? {
        nonEmpty(dictionary["CFBundleDisplayName"] as? String) ?? nonEmpty(dictionary["CFBundleName"] as? String)
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    /// The available localizations that answer one of the preferred languages, best first.
    /// `Bundle.preferredLocalizations` alone falls back to an unrelated language (the first one) when
    /// nothing matches, which would show a Portuguese name on an English system.
    private static func matchingLocalizations(in available: [String], preferredLanguages: [String]) -> [String] {
        var found: [String] = []
        for language in preferredLanguages {
            guard let match = Bundle.preferredLocalizations(from: available, forPreferences: [language]).first,
                  languageCode(match) == languageCode(language), !found.contains(match) else { continue }
            found.append(match)
        }
        return found
    }

    private static func languageCode(_ identifier: String) -> String {
        identifier.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
    }

    private static func localizedName(bundleURL: URL, preferredLanguages: [String]) -> String? {
        let resources = bundleURL.appendingPathComponent("Contents/Resources", isDirectory: true)

        // One table for every language: `{ "pt_BR": { "CFBundleDisplayName": ... }, ... }`.
        let table = resources.appendingPathComponent("InfoPlist.loctable")
        if let data = try? Data(contentsOf: table),
           let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            let languages = root.compactMap { $0.value is [String: Any] ? $0.key : nil }
            for localization in matchingLocalizations(in: languages, preferredLanguages: preferredLanguages) {
                if let entry = root[localization] as? [String: Any], let found = name(in: entry) { return found }
            }
        }

        // One `<language>.lproj/InfoPlist.strings` per language.
        guard let bundle = Bundle(url: bundleURL) else { return nil }
        for localization in matchingLocalizations(in: bundle.localizations, preferredLanguages: preferredLanguages) {
            let strings = resources.appendingPathComponent("\(localization).lproj/InfoPlist.strings")
            if let entry = NSDictionary(contentsOf: strings) as? [String: Any], let found = name(in: entry) { return found }
        }
        return nil
    }
}

/// The system-language name of a running application.
///
/// `NSRunningApplication.localizedName` follows the languages of this process, which has no
/// Portuguese localization, so it says "Calculator" on a Portuguese Mac. The bundle's own tables
/// say "Calculadora". Results are cached per bundle and language list.
public enum RunningApplicationName: Sendable {
    private static let cache = MacLockedState<[String: String]>([:])

    public static func localized(_ application: NSRunningApplication) -> String? {
        guard let bundleURL = application.bundleURL, bundleURL.pathExtension == "app" else {
            return application.localizedName
        }
        let languages = Locale.preferredLanguages
        let key = bundleURL.path + "|" + languages.joined(separator: ",")
        if let cached = cache.read({ $0[key] }) { return cached }

        let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return application.localizedName
        }
        let name = ApplicationDisplayName.resolve(bundleURL: bundleURL, infoPlist: plist, preferredLanguages: languages).display
        cache.withValue { $0[key] = name }
        return name
    }

    /// Whether a running application answers to `name` in the system language or in its base language.
    public static func matches(_ application: NSRunningApplication, name: String) -> Bool {
        if localized(application)?.caseInsensitiveCompare(name) == .orderedSame { return true }
        return application.localizedName?.caseInsensitiveCompare(name) == .orderedSame
    }
}
